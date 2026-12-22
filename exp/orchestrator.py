#!/usr/bin/env python3
"""Orchestratore campagna comparativa DFlash2 (D00/D01/D02) — deterministico.

Non richiede chiamate a un LLM: la sequenza è fissa e le decisioni sono
regole (timeout, errori, instabilità). Sopravvive alla disconnessione SSH
(lanciato con setsid+nohup da exp/launch.sh) e al terminale di Claude Code.

Sequenza:
  preflight -> D00 (boot/health/smoke/suite + riferimento spec-off)
            -> D01 (idem, controllo: stessi pesi di D00)
            -> D02 (idem)
            -> restore (produzione D00 originale + verifiche + bench breve)
            -> report (Markdown it + PNG + HTML)
            -> done

Ogni passo ha timeout; lo stato è consultabile in exp/state/state.json;
lock su exp/state/campaign.lock; SIGTERM/SIGINT -> ripristino nel finally;
watchdog indipendente (exp/watchdog.sh) se l'orchestratore muore.

Uso:
  python3 -I exp/orchestrator.py --run-id df2-exp-20261222 [--quick]
                                 [--dry-run] [--simulate-error STEP]
                                 [--launch-delay 120] [--resume]
"""
import argparse
import fcntl
import json
import os
import shutil
import signal
import subprocess
import sys
import time
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

EXP = Path(__file__).resolve().parent          # <worktree>/exp
ROOT = EXP.parent                              # worktree root
MAIN_REPO = Path("/home/odino/git/pico-qwen4")  # repo principale (produzione)
STATE_DIR = EXP / "state"
LOG_DIR = EXP / "logs"

CONTAINER = "pico-qwen4"
PORT = 8000
BASE = f"http://127.0.0.1:{PORT}"

# Configurazioni candidate: profilo production invariato, cambia SOLO il
# drafter (principio di isolamento delle variabili).
CANDIDATES = [
    {"id": "D00", "drafter": "Qwen4-35B-A3B-DFlash2-Agent",
     "note": "baseline: drafter e configurazione attualmente in produzione"},
    {"id": "D01", "drafter": "Qwen4-35B-A3B-DFlash2-Agent",
     "note": "dari-ai DFlash2-Agent: STESSI PESI di D00 (la produzione usa già "
             "questo drafter) -> controllo di rumore di misura"},
    {"id": "D02", "drafter": "Qwen4-35B-A3B-DFlash2-v1",
     "note": "omkardamame DFlash2-v1 (on-policy, agent-focused)"},
]
REF_DRAFTER = "spec-off"   # dir inesistente -> entrypoint omette --dflash2

# Timeout (secondi) per passo.
T_PREFLIGHT = 300
T_STOP = 120
T_BOOT = 900
T_HEALTH = 600
T_SMOKE = 300
T_SUITE = 5400
T_REF = 1200
T_RESTORE_VERIFY = 900
T_REPORT = 900
T_CAMPAIGN = 10 * 3600
HANG_LIMIT = 7200          # watchdog: oltre => orchestratore hang


class Orchestrator:
    def __init__(self, args):
        self.args = args
        self.run_id = args.run_id
        self.results = ROOT / "benchmarks" / "results" / self.run_id
        self.state_file = STATE_DIR / "state.json"
        self.lock_fh = None
        self.terminate = False
        self._deadline = time.monotonic() + T_CAMPAIGN
        self.state = {
            "run_id": self.run_id,
            "status": "init",
            "phase": "-",
            "candidate": "-",
            "step": "-",
            "step_started_utc": None,
            "started_utc": datetime.now(timezone.utc).isoformat(),
            "updated_utc": None,
            "history": [],
            "dry_run": args.dry_run,
            "quick": args.quick,
            "simulate_error": args.simulate_error,
        }
        self.env = self._load_env()

    # ------------------------------------------------------------- state io

    def _load_env(self):
        env = {}
        env_file = ROOT / ".env"
        if env_file.exists():
            for line in env_file.read_text().splitlines():
                line = line.strip()
                if line and not line.startswith("#") and "=" in line:
                    k, v = line.split("=", 1)
                    env[k.strip()] = v.strip()
        env.setdefault("PICO_PORT", str(PORT))
        env["PICO_BENCH_HOST"] = "127.0.0.1"
        return env

    def log(self, msg):
        ts = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        print(f"[{ts}] {msg}", flush=True)

    def save_state(self):
        self.state["updated_utc"] = datetime.now(timezone.utc).isoformat()
        tmp = self.state_file.with_suffix(".tmp")
        tmp.write_text(json.dumps(self.state, indent=1, ensure_ascii=False))
        tmp.replace(self.state_file)

    def set_phase(self, phase, candidate="-", step="-"):
        self.state["phase"] = phase
        self.state["candidate"] = candidate
        self.state["step"] = step
        self.state["step_started_utc"] = \
            datetime.now(timezone.utc).isoformat()
        self.save_state()

    def record(self, step, candidate, status, note="", t0=None, t1=None):
        self.state["history"].append({
            "step": step, "candidate": candidate, "status": status,
            "note": note[:400],
            "t0": t0, "t1": t1,
            "utc": datetime.now(timezone.utc).isoformat()})
        self.save_state()

    # ------------------------------------------------------------- signals

    def install_signals(self):
        def handler(signum, _frame):
            self.log(f"segnale {signum.name if hasattr(signum,'name') else signum} "
                     "-> terminazione pulita (ripristino nel finally)")
            self.terminate = True
        signal.signal(signal.SIGTERM, handler)
        signal.signal(signal.SIGINT, handler)

    # ------------------------------------------------------------- helpers

    def sh(self, cmd, timeout=None, cwd=None, env_extra=None, check=True):
        """Esegue un comando; in dry-run stampa senza eseguire."""
        if self.args.dry_run:
            self.log(f"[dry-run] $ ({cwd or ROOT}) {' '.join(map(str, cmd))}")
            return ""
        env = os.environ.copy()
        env["PICO_API_KEY"] = self.env.get("PICO_API_KEY", "")
        env["PICO_PORT"] = str(self.env.get("PICO_PORT", PORT))
        if env_extra:
            env.update(env_extra)
        self.log(f"$ ({cwd or ROOT}) {' '.join(map(str, cmd))}")
        r = subprocess.run(cmd, cwd=str(cwd or ROOT), env=env,
                           timeout=timeout, capture_output=True, text=True)
        if check and r.returncode != 0:
            raise RuntimeError(f"rc={r.returncode}: {' '.join(map(str, cmd))[:200]}\n"
                               f"stderr: {r.stderr[-500:]}")
        return r.stdout

    def http_get(self, path, timeout=10):
        req = urllib.request.Request(BASE + path,
                                     headers={"Authorization":
                                              f"Bearer {self.env.get('PICO_API_KEY','')}"})
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return r.read().decode()

    def wait_health(self, timeout):
        t0 = time.monotonic()
        while time.monotonic() - t0 < timeout:
            if self.terminate:
                raise RuntimeError("terminate durante health wait")
            try:
                body = self.http_get("/health", timeout=5)
                if '"ok"' in body or "ok" in body:
                    return body
            except Exception:
                pass
            time.sleep(5)
        raise RuntimeError(f"health non raggiunto entro {timeout}s")

    def docker_stop_rm(self):
        self.sh(["docker", "stop", "-t", "30", CONTAINER], timeout=T_STOP, check=False)
        self.sh(["docker", "rm", CONTAINER], timeout=60, check=False)

    def compose_up(self, drafter_name, extra_env=None):
        env_extra = {"PICO_DFLASH2_NAME": drafter_name}
        if extra_env:
            env_extra.update(extra_env)
        self.sh(["docker", "compose", "--profile", "production", "up", "-d"],
                timeout=T_BOOT, env_extra=env_extra)

    def verify_drafter_loaded(self, drafter_name):
        """Verifica dai log del container quale drafter è stato caricato.

        L'entrypoint stampa 'starting pico-qwen4: ... dflash2=<dir>' e il
        motore 'Loading DFlash2 drafter (...) from <dir>'. Per il riferimento
        spec-off (--no-dflash) NON deve esserci alcuna riga di loading.
        """
        # il motore stampa "Engine ready" solo a pesi caricati: poll fino
        # a T_BOOT, altrimenti la riga di loading non c'è ancora (boot ~60-120s)
        deadline = time.monotonic() + T_BOOT
        out = ""
        while time.monotonic() < deadline:
            # il motore scrive su stderr: unire i due stream, altrimenti
            # "Engine ready" non compare mai nell'output catturato
            out = self.sh(["sh", "-c", f"docker logs {CONTAINER} 2>&1"],
                          timeout=60, check=False)
            if "Engine ready" in out:
                break
            time.sleep(10)
        loading = [l for l in out.splitlines() if "Loading DFlash2 drafter" in l]
        starting = [l for l in out.splitlines() if "starting pico-qwen4" in l]
        dir_arg = starting[0].split("dflash2=")[1].split()[0] if starting else None
        ready = "Engine ready" in out
        if drafter_name == REF_DRAFTER:
            ok = not loading and ready
            detail = f"dir_arg={dir_arg} loading_lines={len(loading)} ready={ready}"
        else:
            ok = any(f"/models/{drafter_name}" in l for l in loading) and ready
            detail = (loading[0] if loading else
                      f"dir_arg={dir_arg} (nessuna riga di loading, ready={ready})")
        return ok, detail

    def bench_suite(self, candidate, out_dir, sections=None, ref_mode=False,
                    quick=None):
        quick = self.args.quick if quick is None else quick
        cmd = ["python3", "-I", str(EXP / "bench_suite.py"),
               "--base-url", BASE, "--candidate", candidate,
               "--out", str(out_dir), "--run-id", self.run_id]
        if ref_mode:
            cmd += ["--ref-mode"]
        elif sections:
            cmd += ["--sections", sections]
        if quick:
            cmd += ["--quick"]
        else:
            cmd += ["--replicates", "3"]
        self.sh(cmd, timeout=T_SUITE if not ref_mode else T_REF)

    def simulate(self, step):
        """--simulate-error: fallisce il passo indicato (validazione stato)."""
        if self.args.simulate_error and self.args.simulate_error == step:
            raise RuntimeError(f"simulated error in {step}")

    # ------------------------------------------------------------- steps

    def step_preflight(self):
        self.set_phase("preflight", step="preflight")
        pre = self.results / "preflight"
        pre.mkdir(parents=True, exist_ok=True)
        checks = []

        def chk(name, fn):
            try:
                detail = fn()
                checks.append({"name": name, "status": "ok", "detail": str(detail)[:300]})
            except Exception as e:
                checks.append({"name": name, "status": "fail", "error": str(e)[:300]})

        if self.args.dry_run:
            self.log("[dry-run] preflight: verifiche di esistenza (no docker)")
            for c in CANDIDATES:
                d = ROOT / "models" / c["drafter"]
                chk(f"checkpoint {c['id']} ({c['drafter']})", lambda d=d: d.exists())
            chk("immagine docker", lambda: shutil.which("docker") is not None)
            (pre / "checks.json").write_text(json.dumps(checks, indent=1))
            self.record("preflight", "-", "ok" if all(
                c["status"] == "ok" for c in checks) else "fail",
                note=f"{len(checks)} check")
            return

        chk("docker disponibile", lambda: self.sh(["docker", "version"],
                                                  timeout=30)[:60])
        chk("immagine produzione", lambda: self.sh(
            ["docker", "image", "inspect", "pico-qwen4-jetson-thor:runtime",
             "--format", "{{.Id}}"], timeout=30).strip())
        for c in CANDIDATES:
            d = ROOT / "models" / c["drafter"]
            chk(f"checkpoint {c['id']} ({c['drafter']})",
                lambda d=d: (d / "model.safetensors").stat().st_size)
        # spazio disco
        st = shutil.disk_usage(str(ROOT))
        chk("spazio disco >= 20G", lambda: st.free // (1 << 30))
        # snapshot baseline
        (pre / "docker-ps.txt").write_text(
            self.sh(["docker", "ps", "-a", "--format",
                     "table {{.Names}}\t{{.Image}}\t{{.Status}}"], timeout=30))
        (pre / "compose-config.yml").write_text(
            self.sh(["docker", "compose", "--profile", "production", "config"],
                    timeout=60))
        env_masked = {k: ("***" if "KEY" in k else v) for k, v in self.env.items()}
        (pre / "env.json").write_text(json.dumps(env_masked, indent=1))
        (pre / "system.txt").write_text(self.sh(
            ["bash", "-c",
             "nvidia-smi --query-gpu=name,driver_version --format=csv,noheader; "
             "nvpmodel -q 2>/dev/null | head -3; "
             "grep -i hugepages /proc/meminfo | head -4; "
             "free -h | head -2; df -h / | tail -1"], timeout=30))
        (pre / "checks.json").write_text(json.dumps(checks, indent=1))
        fails = [c for c in checks if c["status"] == "fail"]
        self.record("preflight", "-", "ok" if not fails else "fail",
                    note=f"{len(checks)-len(fails)}/{len(checks)} check ok")
        if fails:
            raise RuntimeError(f"preflight: {fails[0]}")

    def step_candidate(self, cand):
        cid = cand["id"]
        out = self.results / cid
        out.mkdir(parents=True, exist_ok=True)
        # 1. arresto controllato del container corrente
        self.set_phase(f"boot-{cid}", cid, "stop-current")
        self.simulate(f"stop-{cid}")
        t0 = time.monotonic()
        self.docker_stop_rm()
        self.record(f"stop-{cid}", cid, "ok", t0=round(time.monotonic()-t0, 1))
        # 2. avvio configurazione candidato
        self.set_phase(f"boot-{cid}", cid, "compose-up")
        self.simulate(f"boot-{cid}")
        t0 = time.monotonic()
        self.compose_up(cand["drafter"])
        self.record(f"boot-{cid}", cid, "ok", t0=round(time.monotonic()-t0, 1))
        # 3. health + verifica drafter caricato
        self.set_phase(f"boot-{cid}", cid, "health")
        self.simulate(f"health-{cid}")
        t0 = time.monotonic()
        self.wait_health(T_HEALTH)
        ok, loaded = self.verify_drafter_loaded(cand["drafter"])
        (out / "drafter-loaded.txt").write_text(f"expected={cand['drafter']}\n"
                                                f"loaded={loaded}\nok={ok}\n")
        if not ok:
            raise RuntimeError(f"drafter non confermato nei log: {loaded}")
        self.record(f"health-{cid}", cid, "ok", note=f"loaded={loaded}",
                    t0=round(time.monotonic()-t0, 1))
        # 4. smoke test funzionali
        self.set_phase(f"smoke-{cid}", cid, "smoke")
        self.simulate(f"smoke-{cid}")
        t0 = time.monotonic()
        self.bench_suite(cid, out, sections="smoke")
        self.record(f"smoke-{cid}", cid, "ok", t0=round(time.monotonic()-t0, 1))
        # 5. benchmark completi
        self.set_phase(f"suite-{cid}", cid, "suite")
        self.simulate(f"suite-{cid}")
        t0 = time.monotonic()
        self.bench_suite(cid, out)
        self.record(f"suite-{cid}", cid, "ok", t0=round(time.monotonic()-t0, 1))

    def step_ref_nospec(self):
        """Riferimento spec-off (target senza drafter) — solo dopo D00."""
        cid = "REF-NOSPEC"
        out = self.results / cid
        out.mkdir(parents=True, exist_ok=True)
        self.set_phase("boot-ref", cid, "stop-current")
        self.simulate("stop-ref")
        self.docker_stop_rm()
        self.set_phase("boot-ref", cid, "compose-up")
        self.simulate("boot-ref")
        # --no-dflash via PICO_EXTRA_ARGS: il motore salta il drafter anche se
        # la dir puntasse a un percorso esistente (doppia garanzia).
        self.compose_up(REF_DRAFTER, {"PICO_EXTRA_ARGS": "--no-dflash"})
        self.set_phase("boot-ref", cid, "health")
        self.wait_health(T_HEALTH)
        ok, loaded = self.verify_drafter_loaded(REF_DRAFTER)
        (out / "drafter-loaded.txt").write_text(
            f"expected=spec-off (--no-dflash)\nloaded={loaded}\nok={ok}\n")
        if not ok:
            raise RuntimeError(f"spec-off non confermato: {loaded}")
        self.set_phase("ref-suite", cid, "ref")
        self.simulate("ref")
        self.bench_suite(cid, out, ref_mode=True)
        self.set_phase("stop-ref", cid, "stop")
        self.docker_stop_rm()

    def step_restore(self):
        self.set_phase("restore", "D00", "restore")
        self.simulate("restore")
        t0 = time.monotonic()
        # ripristino ORIGINALE: compose del repo principale (produzione)
        if self.args.dry_run:
            self.sh(["bash", str(EXP / "restore.sh")], timeout=T_RESTORE_VERIFY)
        else:
            r = subprocess.run(["bash", str(EXP / "restore.sh")],
                               capture_output=True, text=True, timeout=T_RESTORE_VERIFY)
            if r.returncode != 0:
                # un retry: il restore può fallire se il container è a metà boot
                self.log(f"restore.sh rc={r.returncode}, retry tra 30s")
                time.sleep(30)
                r = subprocess.run(["bash", str(EXP / "restore.sh")],
                                   capture_output=True, text=True,
                                   timeout=T_RESTORE_VERIFY)
            (self.results / "restore.log").write_text(
                r.stdout + "\n--- stderr ---\n" + r.stderr)
            if r.returncode != 0:
                raise RuntimeError(f"restore.sh rc={r.returncode}: {r.stderr[-300:]}")
        self.record("restore", "D00", "ok", t0=round(time.monotonic()-t0, 1))
        # verifiche obbligatorie del ripristino
        self.set_phase("restore-verify", "D00", "health+api")
        t0 = time.monotonic()
        self.wait_health(T_HEALTH)
        models = json.loads(self.http_get("/v1/models"))
        model = models["data"][0]["id"]
        # richiesta OpenAI
        req = urllib.request.Request(
            BASE + "/v1/chat/completions",
            json.dumps({"model": model, "max_tokens": 64, "temperature": 0.0,
                        "messages": [{"role": "user", "content": "OK?"}]}).encode(),
            {"Content-Type": "application/json",
             "Authorization": f"Bearer {self.env.get('PICO_API_KEY','')}"})
        with urllib.request.urlopen(req, timeout=300) as r:
            oai = json.loads(r.read().decode())
        # il motore ha thinking attivo di default: con pochi token il testo
        # visibile può essere vuoto e i token finiscono in reasoning_content
        msg = oai["choices"][0]["message"]
        assert msg.get("content") or msg.get("reasoning_content"), "OpenAI vuota"
        # richiesta Anthropic con streaming
        req = urllib.request.Request(
            BASE + "/v1/messages",
            json.dumps({"model": model, "max_tokens": 64, "stream": True,
                        "messages": [{"role": "user", "content": "Di' OK."}]}).encode(),
            {"Content-Type": "application/json", "x-api-key":
             self.env.get("PICO_API_KEY", "")})
        n_bytes = 0
        with urllib.request.urlopen(req, timeout=300) as r:
            for _ in r:
                n_bytes += 1
        assert n_bytes > 1, "Anthropic streaming vuoto"
        (self.results / "restore-verify.txt").write_text(
            f"health=ok\nmodel={model}\nopenai_tokens="
            f"{oai['usage']['completion_tokens']}\nanthropic_stream_lines={n_bytes}\n")
        self.record("restore-verify", "D00", "ok",
                    note=f"openai+anthropic-stream ok", t0=round(time.monotonic()-t0, 1))
        # benchmark breve post-ripristino
        self.set_phase("restore-bench", "D00", "quick-bench")
        t0 = time.monotonic()
        self.bench_suite("RESTORE-VERIFY", self.results / "RESTORE-VERIFY",
                         sections="smoke,single", quick=True)
        self.record("restore-bench", "D00", "ok", t0=round(time.monotonic()-t0, 1))

    def step_report(self):
        self.set_phase("report", "-", "report")
        t0 = time.monotonic()
        self.sh(["python3", "-I", str(EXP / "make_report.py"),
                 "--results-dir", str(self.results), "--run-id", self.run_id],
                timeout=T_REPORT)
        self.record("report", "-", "ok", t0=round(time.monotonic()-t0, 1))

    # ------------------------------------------------------------- main loop

    def run(self):
        STATE_DIR.mkdir(parents=True, exist_ok=True)
        LOG_DIR.mkdir(parents=True, exist_ok=True)
        self.install_signals()
        # lock contro esecuzioni concorrenti
        self.lock_fh = open(STATE_DIR / "campaign.lock", "w")
        try:
            fcntl.flock(self.lock_fh, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            self.log("ALTRA ESECUZIONE: lock tenuto -> esci (rc=3)")
            return 3
        self.lock_fh.write(str(os.getpid()))
        self.lock_fh.flush()

        self.state["status"] = "running"
        self.state["pid"] = os.getpid()
        self.save_state()
        self.log(f"=== campagna {self.run_id} avviata (pid {os.getpid()}) ===")

        # ritardo iniziale: consente a Claude Code di terminare la comunicazione
        delay = self.args.launch_delay
        if delay and not self.args.dry_run:
            self.log(f"attesa iniziale {delay}s prima di arrestare il modello...")
            t_end = time.monotonic() + delay
            while time.monotonic() < t_end and not self.terminate:
                time.sleep(5)

        try:
            self.step_preflight()
            # riferimento greedy con drafter OFF: deve precedere i candidati
            # così la sezione quality di ciascuno trova ref-greedy.json
            try:
                self.step_ref_nospec()
                self.record("ref-nospec", "REF-NOSPEC", "ok")
            except Exception as e:
                self.log(f"ERRORE REF-NOSPEC (riferimento spec-off): {e}")
                self.record("ref-nospec", "REF-NOSPEC", "fail", note=str(e))
            for cand in CANDIDATES:
                if self.terminate:
                    raise RuntimeError("terminate: candidati saltati")
                if time.monotonic() > self._deadline:
                    raise RuntimeError("campaign timeout")
                try:
                    self.step_candidate(cand)
                    self.record(f"candidate-{cand['id']}", cand["id"], "ok")
                except Exception as e:
                    # errore di un singolo candidato: registra e procedi
                    self.log(f"ERRORE candidato {cand['id']}: {e}")
                    self.record(f"candidate-{cand['id']}", cand["id"], "fail",
                                note=str(e))
                    if "instabilit" in str(e).lower() or "health" in str(e).lower():
                        # instabilità del sistema: rollback immediato
                        self.log("instabilità rilevata -> rollback immediato")
                        try:
                            self.step_restore()
                        except Exception as e2:
                            self.log(f"rollback d'urgenza fallito: {e2}")
                # arresto del container del candidato (la fase successiva
                # lo arresterebbe comunque; esplicito per chiarezza)
                if not self.args.dry_run:
                    self.docker_stop_rm()
            self.step_restore()
            self.step_report()
            self.state["status"] = "done"
            self.record("campaign", "-", "done")
        except Exception as e:
            self.log(f"ERRORE FATALE: {e}")
            self.state["status"] = "failed"
            self.record("campaign", "-", "failed", note=str(e))
            try:
                self.step_restore()
                self.state["status"] = "restored-after-failure"
            except Exception as e2:
                self.log(f"restore post-failure fallito: {e2}")
                self.state["status"] = "failed-unrestored"
        finally:
            self.save_state()
            self.log(f"=== campagna {self.run_id} terminata: "
                     f"{self.state['status']} ===")
        return 0 if self.state["status"] in ("done", "restored-after-failure") else 1


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--run-id", default=f"df2-exp-{datetime.now().strftime('%Y%m%d')}")
    ap.add_argument("--quick", action="store_true",
                    help="suite ridotta (replicates=1, sezioni smoke)")
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--simulate-error", default="",
                    help="nome del passo da far fallire (validazione stato)")
    ap.add_argument("--launch-delay", type=int, default=120,
                    help="attesa iniziale prima di arrestare il modello (s)")
    ap.add_argument("--resume", action="store_true",
                    help="riprendi da state.json se presente (stesso run-id)")
    args = ap.parse_args()
    orch = Orchestrator(args)
    if args.resume and orch.state_file.exists():
        prev = json.loads(orch.state_file.read_text())
        if prev.get("run_id") == args.run_id and prev.get("status") == "running":
            orch.state["history"] = prev.get("history", [])
            orch.log(f"resume da {args.run_id}: {len(orch.state['history'])} step")
    sys.exit(orch.run())


if __name__ == "__main__":
    main()