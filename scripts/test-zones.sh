#!/usr/bin/env bash
# Prove the zone model: real TCP connections from inside each zone, compared with the expected result.
# Exit code = number of unexpected results.
cd "$(dirname "$0")/.."
TESTS=(
# expect  from-namespace  from-workload               to-host                              port  conduit / reason
"ALLOWED  ccl-dmz         deploy/hmi                  scada-fe.ccl-control.svc             8080  C2 DMZ->control read API"
"ALLOWED  ccl-control     deploy/scada-fe-main        rtu-sub-hv.ccl-field.svc             2404  C1 control->field IEC 104"
"ALLOWED  ccl-enterprise  deploy/enterprise-client    hmi.ccl-dmz.svc                      8080  C3 enterprise->DMZ web"
"ALLOWED  ccl-control     deploy/gridapps             historian.ccl-control.svc            5432  control internal: historian"
"ALLOWED  ccl-control     deploy/gridapps             scada-fe-cmd.ccl-control.svc         8081  control internal: commands"
"BLOCKED  ccl-enterprise  deploy/enterprise-client    scada-fe.ccl-control.svc             8080  enterprise may not skip the DMZ"
"BLOCKED  ccl-enterprise  deploy/enterprise-client    rtu-feeder1.ccl-field.svc            2404  enterprise -> field"
"BLOCKED  ccl-dmz         deploy/hmi                  rtu-feeder1.ccl-field.svc            2404  DMZ -> field"
"BLOCKED  ccl-dmz         deploy/hmi                  historian.ccl-control.svc            5432  DMZ -> historian"
"BLOCKED  ccl-dmz         deploy/hmi                  scada-fe-cmd.ccl-control.svc         8081  DMZ -> command port (read-only HMI)"
"BLOCKED  ccl-field       deploy/gridsim              historian.ccl-control.svc            5432  field never initiates"
"BLOCKED  ccl-field       deploy/gridsim              hmi.ccl-dmz.svc                      8080  field -> DMZ"
"BLOCKED  ccl-dmz         deploy/hmi                  kubernetes.default.svc               443   DMZ -> Kubernetes API"
)
probe='import socket,sys
try:
    socket.create_connection((sys.argv[1], int(sys.argv[2])), timeout=3).close(); print("ALLOWED")
except Exception as e:
    print("BLOCKED" if isinstance(e, (TimeoutError, socket.timeout, ConnectionRefusedError, OSError)) else "ERROR")'
fail=0
printf '%-8s %-8s %-6s %-44s %s\n' RESULT EXPECT "" "FLOW" "WHY"
for t in "${TESTS[@]}"; do
  read -r exp ns src host port why <<< "$t"
  got=$(kubectl -n "$ns" exec "$src" -- python -c "$probe" "$host" "$port" 2>/dev/null | tail -1)
  [ "$got" = "$exp" ] && ok=PASS || { ok=FAIL; fail=$((fail+1)); }
  printf '%-8s %-8s %-6s %-44s %s\n' "$got" "$exp" "$ok" "${ns#ccl-}/${src#deploy/} -> ${host%%.svc}:$port" "$why"
done
echo; echo "$(( ${#TESTS[@]} - fail ))/${#TESTS[@]} flows as expected"
exit $fail
