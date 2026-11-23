#!/usr/bin/env bash
# Samples the staging box while the k6 test runs (WIP D6). Run it ON the EC2 instance, over SSH, before k6 starts:
#
#   ssh ubuntu@staging.ottermeet.io 'bash -s -- 5' < loadtest/monitor.sh      # Ctrl-C when k6 is done
#   scp -r ubuntu@staging.ottermeet.io:ottermeet-monitor-* loadtest/results/  # then bring the CSVs back
#
# Needs only bash, awk, docker (the ubuntu user is in the docker group on a Kamal host). Nothing is installed.
# Writes ~/ottermeet-monitor-<UTC timestamp>/ with one CSV per source, one row per sample, UTC timestamps that line up
# with the k6 console lines:
#   host.csv        CPU split (user/system/iowait/STEAL), load, memory available, swap used and swap in/out per second
#   containers.csv  docker stats per container: CPU % and memory (the api limit is 640m, web 384m, db 384m, redis 160m)
#   redis.csv       used memory, peak, clients, ops/s, evicted keys, rejected connections, AOF rewrite state
#   postgres.csv    transactions/s (commit+rollback), tuples read/written per second, connections, active queries
set -u
INTERVAL="${1:-5}"
OUT="$HOME/ottermeet-monitor-$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$OUT"
echo "writing to $OUT every ${INTERVAL}s (Ctrl-C to stop)" >&2

REDIS_CT="${REDIS_CONTAINER:-ottermeet-api-redis}"
DB_CT="${DB_CONTAINER:-ottermeet-api-db}"
PG_USER="${PG_USER:-ottermeet}"
PG_DB="${PG_DB:-ottermeet_staging}"

# INT/TERM must exit, or the handler would return into the loop below and Ctrl-C would do nothing.
trap 'kill $(jobs -p) 2>/dev/null; echo "stopped; files in $OUT" >&2' EXIT
trap 'exit 130' INT TERM

now() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# --- containers: docker stats takes a second or two per call, so it gets its own loop
(
  echo "ts,container,cpu_pct,mem_mib,mem_limit_mib" > "$OUT/containers.csv"
  while true; do
    ts=$(now)
    docker stats --no-stream --format '{{.Name}} {{.CPUPerc}} {{.MemUsage}}' 2>/dev/null | awk -v ts="$ts" '
      function mib(s) { v = s + 0; if (s ~ /GiB/) v *= 1024; else if (s ~ /KiB/) v /= 1024; else if (s ~ /MiB/) ; else v /= 1048576; return v }
      { split($0, a, " "); cpu = a[2]; sub("%", "", cpu); printf "%s,%s,%s,%.1f,%.1f\n", ts, a[1], cpu, mib(a[3]), mib(a[5]) }' >> "$OUT/containers.csv"
    sleep "$INTERVAL"
  done
) &

# --- redis
(
  echo "ts,used_mb,peak_mb,clients,ops_per_sec,evicted_keys,rejected_connections,aof_rewrite_in_progress" > "$OUT/redis.csv"
  while true; do
    docker exec "$REDIS_CT" sh -c 'REDISCLI_AUTH="$REDIS_PASSWORD" redis-cli info' 2>/dev/null | tr -d '\r' | awk -F: -v ts="$(now)" '
      /^used_memory:/ {u=$2} /^used_memory_peak:/ {p=$2} /^connected_clients:/ {c=$2}
      /^instantaneous_ops_per_sec:/ {o=$2} /^evicted_keys:/ {e=$2} /^rejected_connections:/ {r=$2}
      /^aof_rewrite_in_progress:/ {a=$2}
      END { if (u != "") printf "%s,%.1f,%.1f,%s,%s,%s,%s,%s\n", ts, u/1048576, p/1048576, c, o, e, r, a }' >> "$OUT/redis.csv"
    sleep "$INTERVAL"
  done
) &

# --- postgres (cumulative counters; the per-second rates are the deltas between rows, filled in below)
(
  echo "ts,xact_total,tup_returned,tup_fetched,tup_inserted,tup_updated,tup_deleted,connections,active_queries" > "$OUT/postgres.csv"
  while true; do
    row=$(docker exec "$DB_CT" psql -U "$PG_USER" -d "$PG_DB" -At -F, -c "
      SELECT d.xact_commit + d.xact_rollback, d.tup_returned, d.tup_fetched, d.tup_inserted, d.tup_updated, d.tup_deleted,
             d.numbackends, (SELECT count(*) FROM pg_stat_activity WHERE datname = d.datname AND state = 'active' AND pid <> pg_backend_pid())
      FROM pg_stat_database d WHERE d.datname = current_database()" 2>/dev/null)
    [ -n "$row" ] && echo "$(now),$row" >> "$OUT/postgres.csv"
    sleep "$INTERVAL"
  done
) &

# --- host: CPU (incl. steal), load, memory, swap
echo "ts,cpu_user,cpu_system,cpu_iowait,cpu_steal,cpu_idle,load1,mem_available_mb,swap_used_mb,swap_in_pages_s,swap_out_pages_s" > "$OUT/host.csv"
read_cpu() { awk '/^cpu /{print $2+$3, $4, $6, $9, $5, $2+$3+$4+$5+$6+$7+$8+$9}' /proc/stat; }  # user+nice, system, iowait, steal, idle, total
read_swap() { awk '/^pswpin/{i=$2} /^pswpout/{o=$2} END{print i, o}' /proc/vmstat; }
prev_cpu=($(read_cpu)); prev_swap=($(read_swap))
while true; do
  sleep "$INTERVAL"
  cur_cpu=($(read_cpu)); cur_swap=($(read_swap))
  total=$(( cur_cpu[5] - prev_cpu[5] )); [ "$total" -gt 0 ] || total=1
  pct() { awk -v a="$1" -v t="$total" 'BEGIN{printf "%.1f", a * 100 / t}'; }
  mem=$(awk '/^MemAvailable:/{printf "%.0f", $2/1024}' /proc/meminfo)
  swap=$(awk '/^SwapTotal:/{t=$2} /^SwapFree:/{f=$2} END{printf "%.0f", (t-f)/1024}' /proc/meminfo)
  echo "$(now),$(pct $(( cur_cpu[0] - prev_cpu[0] ))),$(pct $(( cur_cpu[1] - prev_cpu[1] ))),$(pct $(( cur_cpu[2] - prev_cpu[2] ))),$(pct $(( cur_cpu[3] - prev_cpu[3] ))),$(pct $(( cur_cpu[4] - prev_cpu[4] ))),$(cut -d' ' -f1 /proc/loadavg),$mem,$swap,$(( (cur_swap[0] - prev_swap[0]) / INTERVAL )),$(( (cur_swap[1] - prev_swap[1]) / INTERVAL ))" >> "$OUT/host.csv"
  prev_cpu=("${cur_cpu[@]}"); prev_swap=("${cur_swap[@]}")
done
