#!/usr/bin/env python3
"""Automatic tests for the unified benchmark client (Epic #26 / issue #27).

Everything runs against a local mock SSE server (no GPU needed):
variable chunk sizes, mid-stream errors, timeouts, API-key auth, EOS
finish reasons, usage-missing records, aggregate metrics, percentiles,
resume/checkpoints, frozen-prompt determinism and the SPEED-Bench freeze
script. Run with:  python3 -m pytest tests/jetson-bench -v
"""
import importlib.util
import json
import subprocess
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[2]
CLIENT = REPO / "benchmarks" / "runner" / "jetson_bench.py"


def load_client():
    spec = importlib.util.spec_from_file_location("jetson_bench", CLIENT)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


JB = load_client()

# ---------------------------------------------------------------- mock server

MOCK = {"mode": "ok", "require_auth": False, "delay": 0.0,
        "auth_seen": [], "requests": 0}


@pytest.fixture(autouse=True)
def reset_mock():
    MOCK.update(mode="ok", require_auth=False, delay=0.0)
    MOCK["auth_seen"].clear()
    MOCK["requests"] = 0


class MockHandler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        length = int(self.headers.get("Content-Length", 0))
        body = json.loads(self.rfile.read(length) or b"{}")
        MOCK["requests"] += 1
        MOCK["auth_seen"].append(self.headers.get("Authorization"))
        mode = MOCK["mode"]

        if MOCK["require_auth"] and not self.headers.get("Authorization"):
            self.send_response(401)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(b'{"error":{"message":"invalid_api_key"}}')
            return

        # strict content validation (T02 regression guard): the client must
        # send plain strings. A (id, prompt) tuple serializes as a JSON
        # array — vLLM rejects it on chat (HTTP 400 ValidatorIterator) and
        # silently batches it as 2 prompts on completions (~2x inflation).
        bad = False
        if self.path == "/v1/chat/completions":
            for m in body.get("messages") or []:
                if not isinstance(m.get("content"), str):
                    bad = True
        elif not isinstance(body.get("prompt"), str):
            bad = True
        if bad:
            self.send_response(400)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(b'{"error":{"message":"4 validation errors for '
                             b'ValidatorIterator"}}')
            return

        if mode == "http500":
            self.send_response(500)
            self.end_headers()
            self.wfile.write(b"boom")
            return

        if mode == "reasoning_field":
            # vLLM-style streaming: reasoning under delta.reasoning
            # (written inline: the `send` helper is defined further down)
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            for obj in (
                {"choices": [{"delta": {"reasoning": "think"}, "index": 0,
                             "finish_reason": None}]},
                {"choices": [{"delta": {"content": "ans"}, "index": 0,
                             "finish_reason": "stop"}]},
                {"choices": [], "usage": {"prompt_tokens": 3,
                                          "completion_tokens": 5}},
            ):
                self.wfile.write(b"data: " + json.dumps(obj).encode()
                                 + b"\n\n")
            self.wfile.flush()
            self.wfile.write(b"data: [DONE]\n\n")
            return

        if mode == "fail_first" and MOCK["requests"] == 1:
            # only the very first request fails (probe-1 error, probe-2 ok)
            self.send_response(500)
            self.end_headers()
            self.wfile.write(b"boom")
            return

        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()

        def send(obj):
            try:
                self.wfile.write(b"data: " + json.dumps(obj).encode() + b"\n\n")
                self.wfile.flush()
            except BrokenPipeError:
                pass  # client timed out / closed early: expected in some tests

        def delta(text, finish=None):
            send({"choices": [{"delta": {"content": text}, "index": 0,
                               "finish_reason": finish}]})

        if MOCK["delay"]:
            import time as _t
            _t.sleep(MOCK["delay"])

        if mode == "cut":
            # mid-stream cut: some deltas, no finish, no usage, no [DONE]
            delta("he")
            delta("llo")
            self.wfile.flush()
            return

        # normal variable-chunk stream: chunk sizes 1, 3, 2 tokens + a
        # reasoning delta, then finish, then usage, then [DONE]
        if body.get("stream"):
            delta("on")                 # 1-token chunk
            delta("e two", "stop")      # multi-token chunk carrying finish
            delta(" reason", None)      # late reasoning delta (ITL source)
            send({"choices": [], "usage": {
                "prompt_tokens": 11, "completion_tokens": 7,
                "total_tokens": 18,
                "prompt_tokens_details": {"cached_tokens": 4},
                "completion_tokens_details": {"reasoning_tokens": 2}}})
            self.wfile.write(b"data: [DONE]\n\n")
            return
        # non-streaming fallback (unused by the client today)
        send({"choices": [{"message": {"content": "x"}, "index": 0,
                           "finish_reason": "stop"}],
              "usage": {"prompt_tokens": 1, "completion_tokens": 1}})


@pytest.fixture(scope="module")
def server():
    srv = ThreadingHTTPServer(("127.0.0.1", 0), MockHandler)
    t = threading.Thread(target=srv.serve_forever, daemon=True)
    t.start()
    yield f"http://127.0.0.1:{srv.server_address[1]}"
    srv.shutdown()


def run_unit_mock(server, prompts, concurrency=1, api_key="", timeout=5.0,
                  path="/v1/chat/completions", max_tokens=8):
    res = JB.run_unit(prompts, base_url=server, path=path, model="qwen4",
                      api_key=api_key, timeout=timeout,
                      concurrency=concurrency, max_tokens=max_tokens,
                      ignore_eos=False, temperature=0.0, seed=42)
    return res, JB.aggregate(res["records"], res["window_s"])


# ------------------------------------------------------------------- tests

def test_variable_chunks_tokens_come_from_usage(server):
    MOCK.update(mode="ok", require_auth=False, delay=0.0)
    res, agg = run_unit_mock(server, ["hello world"])
    r = res["records"][0]
    # 4 SSE deltas but usage says 7 completion tokens: usage wins
    assert r["n_deltas"] == 3
    assert agg["total_completion_tokens"] == 7
    assert agg["n_ok"] == 1 and agg["n_error"] == 0
    assert r["finish_reason"] == "stop"
    assert agg["finish_reasons"] == {"stop": 1}
    u = JB.usage_fields(r)
    assert u["prompt_tokens"] == 11 and u["cached_tokens"] == 4
    assert u["reasoning_tokens"] == 2
    # output tok/s = usage tokens / window (never delta counts)
    assert agg["output_tok_s"] == pytest.approx(7 / res["window_s"], rel=0.01)


def test_tpot_and_ttft_defined(server):
    MOCK.update(mode="ok")
    res, agg = run_unit_mock(server, ["x"])
    r = res["records"][0]
    assert r["ttft_s"] is not None and r["ttft_s"] >= 0
    assert r["e2e_s"] >= r["ttft_s"]
    # tpot = (e2e - ttft)/(completion_tokens - 1), tokens=7 > 1
    assert agg["tpot_s"]["mean"] == pytest.approx(
        (r["e2e_s"] - r["ttft_s"]) / 6, abs=1e-5)
    assert agg["itl_s"]["p50"] is not None


def test_http_error_recorded(server):
    MOCK.update(mode="http500")
    res, agg = run_unit_mock(server, ["x", "y"])
    assert agg["n_error"] == 2 and agg["n_ok"] == 0
    assert all("HTTP 500" in r["error"] for r in res["records"])
    assert agg["output_tok_s"] == 0 or agg["total_completion_tokens"] == 0


def test_timeout_error_recorded(server):
    MOCK.update(mode="ok", delay=1.0)
    res, agg = run_unit_mock(server, ["x"], timeout=0.2)
    assert agg["n_error"] == 1
    err = res["records"][0]["error"].lower()
    assert "timeout" in err or "timed out" in err


def test_auth_required_and_key_sent(server):
    MOCK.update(mode="ok", require_auth=True)
    res, agg = run_unit_mock(server, ["x"], api_key="")
    assert agg["n_error"] == 1 and "401" in res["records"][0]["error"]
    res, agg = run_unit_mock(server, ["x"], api_key="secretkey")
    assert agg["n_ok"] == 1
    assert MOCK["auth_seen"][-1] == "Bearer secretkey"
    assert JB.mask("secretkey") == "secr...ey"
    assert "secretkey" not in json.dumps(JB.mask("secretkey"))


def test_usage_missing_not_counted_as_tokens(server):
    MOCK.update(mode="cut")
    res, agg = run_unit_mock(server, ["x"])
    # stream cut: no usage -> tokens not invented, explicit counter
    assert agg["usage_missing"] == 1
    assert agg["total_completion_tokens"] == 0
    assert agg["n_ok"] == 1  # stream itself did not fail


def test_reasoning_delta_counts_as_delta(server):
    """vLLM streams reasoning under delta.reasoning (Pico uses
    reasoning_content): reasoning deltas must set TTFT and feed n_deltas/ITL
    — same treatment for both runtimes; tokens still come from usage."""
    MOCK.update(mode="reasoning_field")
    res, agg = run_unit_mock(server, ["x"])
    r = res["records"][0]
    assert r["n_deltas"] == 2
    assert r["ttft_s"] is not None  # first delta is the reasoning chunk
    assert len(r["itls_s"]) == 1
    assert agg["total_completion_tokens"] == 5  # from usage, not deltas


def test_percentiles_known_values():
    vals = list(range(1, 101))  # 1..100
    assert JB.percentile(vals, 50) == pytest.approx(50.5, abs=0.01)
    assert JB.percentile(vals, 0) == 1
    assert JB.percentile(vals, 100) == 100
    assert JB.percentile([], 50) is None


def test_concurrency_continuous_arrivals(server):
    MOCK.update(mode="ok", delay=0.05)
    prompts = ["x"] * 8
    res, agg = run_unit_mock(server, prompts, concurrency=4)
    assert agg["n_ok"] == 8
    # window must be shorter than fully-sequential (8 * 0.05s delay)
    assert res["window_s"] < 8 * 0.05


def test_resume_skips_completed_units(server, tmp_path):
    """Full CLI run twice: second run must skip completed units."""
    MOCK.update(mode="ok")
    out = tmp_path / "run1"
    base_cmd = [sys.executable, str(CLIENT),
                "--base-url", server, "--model", "qwen4",
                "--suites", "throughput", "--num-requests", "2",
                "--warmup-throughput", "1", "--output-tokens", "4",
                "--concurrency", "1", "--replicates", "1",
                "--output-dir", str(out)]
    r1 = subprocess.run(base_cmd, capture_output=True, text=True, timeout=120)
    assert r1.returncode == 0, r1.stderr
    cp = json.loads((out / "checkpoints.json").read_text())
    assert any("throughput" in k for k in cp["completed"])
    n_raw_1 = len((out / "raw-results.jsonl").read_text().splitlines())
    r2 = subprocess.run(base_cmd, capture_output=True, text=True, timeout=120)
    assert r2.returncode == 0, r2.stderr
    assert "[skip]" in r2.stdout
    # raw file must not grow with duplicated records on resume
    n_raw_2 = len((out / "raw-results.jsonl").read_text().splitlines())
    assert n_raw_2 == n_raw_1
    # summary + manifest exist and the key is masked, never leaked
    summary = json.loads((out / "summary.json").read_text())
    assert summary["medians_by_unit"]
    manifest = (out / "manifest.json").read_text()
    assert "secretkey" not in manifest


def test_force_reruns(server, tmp_path):
    MOCK.update(mode="ok")
    out = tmp_path / "run2"
    cmd = [sys.executable, str(CLIENT), "--base-url", server,
           "--model", "qwen4", "--suites", "throughput",
           "--num-requests", "1", "--warmup-throughput", "1",
           "--output-tokens", "4", "--concurrency", "1",
           "--replicates", "1", "--output-dir", str(out)]
    subprocess.run(cmd + ["--force"], capture_output=True, text=True,
                   timeout=120)
    r = subprocess.run(cmd + ["--force"], capture_output=True, text=True,
                       timeout=120)
    assert r.returncode == 0
    assert "[skip]" not in r.stdout  # --force ignores checkpoints


def test_throughput_prompt_generator_determinism(tmp_path):
    gen = REPO / "benchmarks" / "runner" / "gen_throughput_prompts.py"
    a = tmp_path / "a.json"
    b = tmp_path / "b.json"
    c = tmp_path / "c.json"
    for out, seed in ((a, 42), (b, 42), (c, 43)):
        r = subprocess.run([sys.executable, str(gen), "--seed", str(seed),
                            "--num-prompts", "3", "--input-tokens", "64",
                            "--out", str(out)], capture_output=True,
                           text=True, timeout=60)
        assert r.returncode == 0, r.stderr
    da = json.loads(a.read_text())
    db = json.loads(b.read_text())
    dc = json.loads(c.read_text())
    assert [p["sha256"] for p in da["prompts"]] == \
           [p["sha256"] for p in db["prompts"]]
    assert [p["sha256"] for p in da["prompts"]] != \
           [p["sha256"] for p in dc["prompts"]]


def test_freeze_speedbench_script(tmp_path):
    pytest.importorskip("pyarrow")
    import pyarrow as pa
    import pyarrow.parquet as pq
    # fixture: 880 qualitative rows (80 writing + 80 summarization + 720 other)
    qrows = []
    for i in range(880):
        if i < 80:
            cat, prompt = "writing", f"write prompt {i}"
        elif i < 160:
            cat = "summarization"
            prompt = ("FULL BENCHMARK DATA SHOULD BE FETCHED FROM THE SOURCE "
                      "USING SPECDEC_BENCH\n\nSummarize:\n\n{article}")
        else:
            cat, prompt = "coding", f"code {i}"
        qrows.append({"question_id": f"q{i}", "category": cat,
                      "sub_category": None, "turns": [prompt],
                      "source": "src", "src_id": f"s{i}",
                      "difficulty": None, "multiturn": False})
    qp = tmp_path / "qual.parquet"
    pq.write_table(pa.Table.from_pylist(qrows), str(qp))
    cnn = tmp_path / "cnn.parquet"
    pq.write_table(pa.Table.from_pylist(
        [{"id": f"s{i}", "article": f"ARTICLE{i}"} for i in range(160)]),
        str(cnn))
    outdir = tmp_path / "sb"
    r = subprocess.run([sys.executable,
                        str(REPO / "benchmarks" / "runner" /
                            "freeze_speedbench.py"),
                        "--qualitative-parquet", str(qp),
                        "--cnn-test-parquet", str(cnn),
                        "--outdir", str(outdir)],
                       capture_output=True, text=True, timeout=120)
    assert r.returncode == 0, r.stderr
    w = [json.loads(l) for l in
         (outdir / "writing.jsonl").read_text().splitlines()]
    s = [json.loads(l) for l in
         (outdir / "summarization.jsonl").read_text().splitlines()]
    assert len(w) == 80 and len(s) == 80
    # dataset order preserved
    assert [r["question_id"] for r in w] == [f"q{i}" for i in range(80)]
    # marker stripped and {article} substituted
    assert "FULL BENCHMARK" not in s[0]["prompt"]
    # first summarization sample is fixture row i=80 -> src_id s80
    assert s[0]["prompt"] == "Summarize:\n\nARTICLE80"
    meta = json.loads((outdir / "FREEZE-MANIFEST.json").read_text())
    assert meta["checksums"]["writing.jsonl"]


def test_longctx_workload_resolver():
    wl = JB.resolve_longctx_workload(32768)
    assert wl["context_target_tokens"] == 32768
    wl = JB.resolve_longctx_workload(255000)
    assert wl["context_target_tokens"] >= 250000
    wl = JB.resolve_longctx_workload(131072)
    assert wl["context_target_tokens"] == 131072


def _run_longctx_cli(server, out, mode):
    MOCK.update(mode=mode)
    return subprocess.run(
        [sys.executable, str(CLIENT), "--base-url", server,
         "--model", "qwen4", "--suites", "longctx",
         "--longctx-sizes", "32768", "--longctx-output-tokens", "4",
         "--replicates", "1", "--output-dir", str(out)],
        capture_output=True, text=True, timeout=120)


def test_longctx_probe1_error_drives_exit1(server, tmp_path):
    """T02 defect fix: a probe-1 failure must surface in n_err_total /
    exit 1 even when probe-2 succeeds (errors never disappear)."""
    out = tmp_path / "longctx-p1err"
    r = _run_longctx_cli(server, out, "fail_first")
    assert r.returncode == 1, r.stdout + r.stderr
    summary = json.loads((out / "summary.json").read_text())
    assert summary["n_request_errors"] == 1  # only probe-1 failed


def test_longctx_all_probe_errors_counted(server, tmp_path):
    """Both probes failing: the unit contributes 2 errors (probe-1 +
    probe-2), both probe unit summaries are recorded."""
    out = tmp_path / "longctx-allerr"
    r = _run_longctx_cli(server, out, "http500")
    assert r.returncode == 1, r.stdout + r.stderr
    summary = json.loads((out / "summary.json").read_text())
    assert summary["n_request_errors"] == 2
    raw = [json.loads(l) for l in
           (out / "raw-results.jsonl").read_text().splitlines()]
    units = [x for x in raw if x.get("kind") == "unit_summary"]
    assert len(units) == 2  # probe-1 and probe-2 both recorded
    assert {u["phase"] for u in units} == {"probe-1", "probe-2"}
    assert all(u["n_error"] == 1 for u in units)

def test_loaders_return_plain_prompt_strings():
    """T02 regression: i loader devono restituire stringhe nude di prompt.
    La vecchia forma (id, prompt) viene serializzata come array JSON e i
    server stretti (vLLM) la rifiutano con HTTP 400 (ValidatorIterator)."""
    prompts = JB.load_throughput_prompts()
    assert prompts and all(isinstance(p, str) for p in prompts)
    for subset in ("writing", "summarization"):
        recs = JB.load_speedbench(subset)
        assert recs and all(isinstance(p, str) for p in recs)
