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
wait_hmi_data() {  # wait until the HMI shows fresh data from all RTUs
  local t=0
  until curl -sf --max-time 2 http://127.0.0.1:28080/api/snapshot 2>/dev/null | python3 -c '
import json,sys; s=json.load(sys.stdin); ages=[float(p["age"]) for p in s["points"] if p["kind"] not in ("switch","fault_ind","trip")]
sys.exit(0 if s["leader"] and len(ages)>=80 and max(ages)<5 else 1)' 2>/dev/null; do
    sleep 1; t=$((t+1)); [ $t -gt ${1:-300} ] && { echo "HMI not showing fresh data"; return 1; }
  done
}
