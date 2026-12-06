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
    addr = socket.getaddrinfo(sys.argv[1], int(sys.argv[2]), proto=socket.IPPROTO_TCP)[0][4]
except OSError:
    print("DNSFAIL"); sys.exit()
try:
    socket.create_connection(addr, timeout=3).close(); print("ALLOWED")
except (TimeoutError, socket.timeout):
    print("BLOCKED timeout")
except ConnectionRefusedError:
    print("BLOCKED refused")
except OSError as e:
    print("BLOCKED", type(e).__name__)'
fail=0
printf '%-16s %-8s %-5s %-58s %s\n' RESULT EXPECT "" "FLOW" "WHY"
for t in "${TESTS[@]}"; do
  read -r exp ns src host port why <<< "$t"
  out=$(kubectl -n "$ns" exec "$src" -- python -c "$probe" "$host" "$port" 2>/dev/null | tail -1)
  got=${out%% *}; how=${out#"$got"}
  [ "$got" = "$exp" ] && ok=PASS || { ok=FAIL; fail=$((fail+1)); }
  printf '%-16s %-8s %-5s %-58s %s\n' "$got$how" "$exp" "$ok" "${ns#ccl-}/${src#deploy/} -> ${host%%.svc}:$port" "$why"
done
echo; echo "$(( ${#TESTS[@]} - fail ))/${#TESTS[@]} flows as expected"
exit $fail
