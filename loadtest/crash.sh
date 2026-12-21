#!/usr/bin/env bash
# Kills a worker mid-sale in a separate, temporary stack. Fails if any order is lost or oversold.
set -euo pipefail
cd "$(dirname "$0")/.."
export SALE_STOCK=3000 PORT=8081
dc() { docker compose -p sale-crash "$@"; }
trap 'dc down -v >/dev/null 2>&1' EXIT

started=$(dc up --build -d --wait 2>&1) || { echo "$started"; exit 1; }
# No "| head -1" here: Docker can fail with exit code 255 if head closes the pipe first.
workers=$(dc ps -q worker)
victim=${workers%%$'\n'*}
dc run --rm --no-deps -T loadtest 2>&1 & test=$!

# Freeze the worker and check it is holding orders. If not, let it run on and try again.
unfinished=0
for _ in $(seq 200); do
  docker pause "$victim" >/dev/null
  unfinished=$(dc exec -T redis redis-cli XPENDING sale:orders workers - + 100 "${victim:0:12}" | grep -c "${victim:0:12}" || true)
  [ "$unfinished" -gt 0 ] && break
  docker unpause "$victim" >/dev/null
  sleep 0.05
done
docker kill "$victim" >/dev/null

wait "$test"
[ "$unfinished" -gt 0 ] || { echo "The worker never held an order, so recovery was not tested."; exit 1; }
echo "Killed a worker holding $unfinished unfinished orders. All were recovered."
