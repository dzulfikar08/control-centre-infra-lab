# shared helpers for lab scripts
STEP_N=0; T_START=$(date +%s.%N)
step() {  # step "description" cmd...   (one manual operator action)
  STEP_N=$((STEP_N+1)); local d=$1; shift
  printf '\n\033[1;33m[step %02d] %s\033[0m\n$ %s\n' "$STEP_N" "$d" "$*"
  local t0=$(date +%s.%N); "$@"; local rc=$?
  python3 -c "import sys; print(f\"  -> {float(sys.argv[1])-float(sys.argv[2]):.1f} s\")" "$(date +%s.%N)" "$t0"
  return $rc
}
elapsed() { python3 -c "import sys; print(f\"{float(sys.argv[1])-float(sys.argv[2]):.1f}\")" "$(date +%s.%N)" "$T_START"; }
record() {  # record <file> <name> <value> <unit> <note>
  local f=measurements/$1.csv
  [ -f "$f" ] || echo "date,name,value,unit,note" > "$f"
  echo "$(date -Iseconds),$2,$3,$4,$5" >> "$f"
}
wait_hmi_data() {  # wait until the HMI shows fresh data from all RTUs (via scripts/probe.py)
  local t0=$(date +%s) limit=${1:-300} r site age
  while true; do
    r=$(python3 scripts/probe.py); read -r _ site age _ <<< "$r"
    if [ "$site" != "-" ] && python3 -c "import sys; sys.exit(0 if float('$age') < 5 else 1)" 2>/dev/null; then
      echo "  HMI live: leader=$site, data age ${age}s"; return 0; fi
    [ $(( $(date +%s) - t0 )) -gt "$limit" ] && { echo "HMI not showing fresh data after ${limit}s"; return 1; }
    [ $(( ($(date +%s) - t0) % 10 )) -eq 0 ] && echo "  ... waiting ($(( $(date +%s) - t0 ))s) leader=$site age=$age"
    sleep 1
  done
}
wait_version() {  # wait until every gridcc workload runs image tag $1 and is ready
  local tag=$1 limit=${2:-600} t0=$(date +%s)
  while true; do
    local bad=$(for ns in ccl-control ccl-dmz ccl-enterprise; do   # field devices are not part of the release
      kubectl -n $ns get pods -o jsonpath='{range .items[*]}{.spec.containers[0].image}{" "}{.status.containerStatuses[0].ready}{" "}{.metadata.deletionTimestamp}{"\n"}{end}'; done | grep 'ccl/app' | grep -vc ":$tag true $")
    [ "$bad" = 0 ] && { echo "  all workloads on $tag and ready"; return 0; }
    [ $(( $(date +%s) - t0 )) -gt "$limit" ] && { echo "timeout waiting for $tag"; return 1; }
    sleep 1
  done
}
