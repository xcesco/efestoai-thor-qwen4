#!/bin/bash
# GPU mutex acceptance test — "viceversa" (watcher) path.
# Scenario: pico running (baseline, via make up => guard stopped qwen4 first),
# then qwen4 is started as the user would => the pico-mutex watcher must stop
# pico-qwen4 within ~5s and qwen4 must recover (R-16 crash-loop containment).
# Final state must be: pico stopped, qwen4 running. Evidence in EV/.
set -u
cd /home/odino/git/pico-qwen4 || exit 1
EV=benchmarks/results/mutex-acceptance-20261221
mkdir -p "$EV"

{
  echo "# GPU mutex acceptance test (viceversa/watcher path) — $(date -u +%FT%TZ)"
  echo "## pre-state"
  docker ps -a --format '{{.Names}}\t{{.Status}}' | grep -E 'qwen4|pico' || true
  ./scripts/gpu-mutex.sh status || true
  echo "## qwen4 chat/completions requests in last 5m (traffic check before stop)"
  docker logs --since 5m qwen4 2>&1 | grep -cE 'POST /v1/(chat/completions|completions)' || true
} > "$EV/00-pre.txt" 2>&1

# 1. bring pico up through the authorized path (guard stops qwen4 + marker)
make up PROFILE=standard > "$EV/01-make-up.log" 2>&1
echo "make_up_rc=$?" >> "$EV/01-make-up.log"

# 2. wait for pico healthy (max 5 min)
for i in $(seq 1 60); do
    curl -fsS --max-time 3 http://127.0.0.1:8030/health >/dev/null 2>&1 && break
    sleep 5
done
{ echo "pico_health_utc: $(date -u +%FT%TZ)"
  curl -s --max-time 5 http://127.0.0.1:8030/health; echo " rc=$?"; } > "$EV/02-pico-health.txt" 2>&1

# 3. viceversa trigger: start qwen4 exactly as the user would
{ echo "qwen4_start_utc: $(date -u +%FT%TZ)"
  docker start qwen4 2>&1; echo "rc=$?"; } > "$EV/03-trigger.txt" 2>&1

# 4. watch resolution: pico must leave running/restarting (watcher stop), max 5 min
: > "$EV/04-timeline.txt"
for i in $(seq 1 60); do
    pst=$(docker inspect -f '{{.State.Status}}' pico-qwen4 2>/dev/null || echo missing)
    qst=$(docker inspect -f '{{.State.Status}}' qwen4 2>/dev/null || echo missing)
    echo "t+$((i*5))s pico=$pst qwen4=$qst" >> "$EV/04-timeline.txt"
    case $pst in running|restarting|created) sleep 5 ;; *) break ;; esac
done

# 5. wait for qwen4 healthy (max 5 min)
for i in $(seq 1 60); do
    curl -fsS --max-time 3 http://127.0.0.1:8000/health >/dev/null 2>&1 && break
    sleep 5
done
{ echo "qwen4_health_utc: $(date -u +%FT%TZ)"
  curl -s --max-time 5 -o /dev/null -w 'http_code=%{http_code}\n' http://127.0.0.1:8000/health; echo "rc=$?"; } > "$EV/05-qwen4-health.txt" 2>&1

# 6. evidence
docker logs pico-mutex > "$EV/06-watcher-log.txt" 2>&1
{ echo "## qwen4"
  docker inspect qwen4 -f 'started={{.State.StartedAt}} finished={{.State.FinishedAt}} restarts={{.RestartCount}} status={{.State.Status}}' 2>&1
  echo "## pico-qwen4"
  docker inspect pico-qwen4 -f 'started={{.State.StartedAt}} finished={{.State.FinishedAt}} restarts={{.RestartCount}} status={{.State.Status}} exitcode={{.State.ExitCode}} oom={{.State.OOMKilled}}' 2>&1
  echo "## qwen4 last 25 log lines (startup/restart window)"
  docker logs --tail 25 qwen4 2>&1; } > "$EV/07-inspect.txt" 2>&1

# 7. cleanup: restore-qwen4 removes the marker (qwen4 already up => no-op), then status
{ ./scripts/gpu-mutex.sh restore-qwen4 2>&1
  echo "## post-state"
  ./scripts/gpu-mutex.sh status 2>&1
  echo "end_utc: $(date -u +%FT%TZ)"; } > "$EV/08-post-status.txt" 2>&1

echo "ACCEPTANCE_DONE rc=0"