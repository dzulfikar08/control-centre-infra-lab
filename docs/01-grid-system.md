# 01 · The grid control centre, containerised

> Personal learning lab: an **EMS/ADMS-style grid control centre** in miniature. Simulated grid,
> open-source power-system maths (pandapower), no vendor product, UI or data.

The infra milestones need a realistic workload. This one has the same shape as a real control
centre: field devices behind a telecontrol protocol, a redundant SCADA front-end, a historian,
network applications that issue switching commands, and an operator view.

## Architecture

```mermaid
flowchart LR
  subgraph field["ccl-field (zone: field)"]
    sim["gridsim<br/>pandapower CIGRE MV<br/>+ 3 RTUs (IEC 104 :2404)"]
  end
  subgraph control["ccl-control (zone: control)"]
    feM["scada-fe-main<br/>site=main"]
    feB["scada-fe-backup<br/>site=backup"]
    hist[("historian<br/>PostgreSQL")]
    apps["gridapps<br/>SE · N-1 · FLISR"]
  end
  subgraph dmz["ccl-dmz (zone: DMZ)"]
    hmi["hmi x2<br/>read-only web"]
  end
  feM -- "IEC 104 (leader only)" --> sim
  feM & feB -- "lock + writes / reads" --> hist
  apps -- reads --> hist
  apps -- "switch commands :8081" --> feM
  hmi -- "GET /api/snapshot :8080" --> feB
  user(("operator<br/>browser")) --> hmi
```

| Component | Zone | Code | What it does |
|---|---|---|---|
| gridsim | field | [`gridsim.py`](../app/ccl/gridsim.py) | Power flow every 2 s (CIGRE MV benchmark: 110/20 kV, 2 transformers, 2 feeders, 15 buses, 3 open tie switches) with a daily load curve. Line faults get an IEC 60909 short-circuit calculation: lines carrying >600 A of fault current raise their **fault indicator**, then the most selective breaker trips. Three IEC 104 outstations (CA 1–3) publish 117 points and accept switch commands. |
| scada-fe ×2 | control | [`fe.py`](../app/ccl/fe.py) | IEC 104 master. **Main/backup**: both replicas compete for a PostgreSQL advisory lock. The leader polls the RTUs, writes the historian and evaluates alarms. The standby serves reads and forwards commands to the leader. |
| historian | control | PostgreSQL 17 | `points_latest`, `measurements`, `alarms`, `events`, `ems_results`, `leader`. |
| gridapps | control | [`gridapps.py`](../app/ccl/gridapps.py) | **State estimation** (WLS, χ² bad-data test), **N-1** (every line/transformer out, power flow, and "can a tie switch restore it?"), **FLISR** (locate → isolate → restore). Inputs come from SCADA only, never from the simulator. |
| hmi ×2 | DMZ | [`hmi.py`](../app/ccl/hmi.py), [`hmi.html`](../app/ccl/static/hmi.html) | One-line diagram, alarms, EMS/ADMS panels, events. **Read-only**: it can only GET three endpoints from the front-end. |

The IEC 104 codec ([`iec104.py`](../app/ccl/iec104.py)) is hand-written and minimal: APCI framing,
M_SP/M_DP/M_ME_NC, C_DC (switch command), C_IC (general interrogation), k=12/t1=15 s flow control.
It has no TLS (IEC 62351-3) and no select-before-operate. In the lab the link is protected by the zone policy of
milestone 6. Real projects would use lib60870 or a vendor stack.

## How to run it (the manual way)

```bash
make install-manual      # = scripts/install-manual.sh: 14 numbered runbook steps
open http://127.0.0.1:28080/
make fault LINE=9        # fault on Line 3-8, watch FLISR
make reset-grid          # back to normal switching state
make failover            # freeze the MAIN site, measure the takeover
make failback
```

The install is deliberately a numbered runbook (`step "…" command`). It is the **before** picture
for milestone 3: an engineer typing and checking 14 things in order.

![pods](screenshots/01-pods-per-zone.png)
*Look at the NODE column: front-ends are pinned one per site, the HMI is spread over both sites, and the historian and RTUs sit on `core`.*

![iec104](screenshots/01-iec104-sessions.png)
*Three RTUs, 117 points. Only the leader (main) opens 104 sessions; the backup just starts its API. The short "connected / closed" pair is the kubelet's TCP readiness probe.*

## Normal state

![normal](screenshots/01-hmi-normal.png)
*Tie switches S1, S2, S3 are open (green outline). The state estimator converges with J far below the χ² threshold. N-1 shows that every feeder line outage is restorable through a tie, but a transformer outage is a loss of supply: the two 20 kV busbars have no coupler.*

## Bad data and the state estimator

`make baddata` multiplies one telemetered value (IOA 209 = active power on Line 3-8) in the RTU.

![bad data](screenshots/01-hmi-bad-data.png)
*With the value doubled: J = 211 against a χ² (99 %) threshold of 63.7, and the largest residual is exactly the corrupted point, L3-8.P.*

Two findings from building this:
- **Without pseudo-measurements the error is invisible.** In a radial feeder with no load
  telemetry, each line flow is a *critical measurement*: the estimator hides any error in the
  unmeasured load downstream and the residual is exactly zero. The estimator therefore adds
  zero-injection constraints (buses with no load) and load pseudo-measurements from the profile (±30 %).
- **A 30 % error still passes** (J = 28.9 < 63.7), because the redundancy comes from uncertain
  pseudo-measurements. Real distribution SE has the same limit. Better detection needs more
  real measurements (smart-meter or RMU telemetry), which is a field investment, not a software setting.

## A fault, and FLISR

`make fault LINE=4` puts a fault on Line 5-6. Protection trips **CB-F1** (the feeder breaker, not
the transformer breaker: selectivity), and every line between the source and the fault sees fault current.

![tripped](screenshots/01-hmi-fault-tripped.png)
*Seconds after the trip: 5 of 15 buses are energised, the fault-indicator path is red, there are 16 alarms, and the feeder head breaker is open.*

FLISR then works only on SCADA data:
1. **Locate**: the fault-indicator line farthest from the source → the faulted *section*, i.e. everything between remote-controlled switches.
2. **Isolate**: open the boundary switches. If a command fails, FLISR **aborts** and leaves the decision to the operator. That was tested: closing a tie onto an un-isolated fault is the classic FLISR accident.
3. **Restore upstream**: re-close the tripped feeder breaker.
4. **Restore downstream**: try every open tie switch with a power flow and close the best one (most load restored, then lowest loading, no limit violations).

![restored](screenshots/01-hmi-flisr-restored.png)
*Done in 15.3 s. B4–B6 stay dark: there is no sectionaliser between B3 and B6, so the smallest isolable section is three lines long (0.89 MW unserved).*

For Line 3-8 (`LINE=9`) the section is one line, and FLISR restores everything else through S1. The log listed
S1 (max loading 22 %), S3 (45 %) and S2 (45 %) and picked S1. Total 21.6 s, most of it deliberate 3 s
waits for SCADA to confirm each switch.

> **PM angle:** the unserved energy after a fault is set by **where the remote-controlled switches
> are**, not by software speed. FLISR value = switch placement + telecontrol + good data.

## Main / backup failover

The leader holds a PostgreSQL advisory lock and heart-beats into a `leader` row. The test
(`scripts/failover-test.sh`) **freezes** the main site node with `docker pause`: no clean
shutdown, TCP peers just go silent. Then it polls the HMI every 0.5 s.

![before](screenshots/01-failover-before.png)
*Before: leader on the MAIN site (green).*

![timeline](screenshots/01-failover-timeline.png)
*Real run: site loss at t=0, the backup fences the stale leader after its 6 s lease, takes the lock, reconnects 104 and runs a general interrogation, with fresh data at t+9.7 s.*

![after](screenshots/01-failover-after.png)
*After: leader on the BACKUP site (amber); the data age is back under 1 s.*

### Measured (from [`measurements/failover.csv`](../measurements/failover.csv))

| Metric | Value | What it means |
|---|---|---|
| SCADA leader takeover | **9.7 s** | lease (6 s) + fencing + 104 reconnect + interrogation |
| HMI fresh data again | **9.7 s** | the HMI showed "NO DATA" during this window |
| EMS/FLISR results again | **62 s** | gridapps is a single instance; Kubernetes needs ~50 s to declare the node dead, plus the 10 s toleration |

### Three real lessons from getting this to work

1. **TCP keepalive does not detect a hung peer.** The first run *never* failed over: after
   170 s the frozen leader still held the lock. A frozen process's kernel still ACKs keepalive probes
   (`ss` showed `lastack: 822 ms`). The fix is an **application-level lease plus fencing**: the
   standby terminates the stale leader's database session (`pg_terminate_backend`) when the
   heartbeat is older than 6 s. The leader also writes through *that same session*, so a fenced
   leader that wakes up cannot write stale data. (`tcp_user_timeout` was also added for the
   network-loss case, where unacknowledged data otherwise waits ~15 min for retransmission timeouts.)
2. **PID 1 ignores SIGTERM.** Python as a container's PID 1 does not exit on SIGTERM, so old pods
   lingered 30 s in `Terminating` and one even won the leader election during a test.
   All entrypoints now exit on SIGTERM ([`common.py`](../app/ccl/common.py)).
3. **A frozen 104 master can block the outstation.** Without the k-window, the RTU keeps sending
   to a master that never confirms. The RTU now stops at k=12 unconfirmed frames and drops the session after t1=15 s,
   as IEC 104 specifies.

**Simplification to be honest about:** the historian is a single PostgreSQL instance on the `core`
node. A real backup control centre has its own replicated database (streaming replication,
or the vendor's own replication), and the lock/lease would live in a quorum system that survives the loss
of either site.

## How a PM would talk about this

- "SCADA failover is 10 s, but the network applications come back after 62 s, because they
  run single-instance and depend on the platform's node-failure detection. That is a roadmap item:
  active/standby for the apps, or tuned node-failure timers. It is also an SLA we should *state* in tenders
  rather than leave implicit."
- "Our failover test found a case that a planned switchover never shows: a hung, not dead, server.
  I'd make *frozen-node* tests part of every release's acceptance, not only *stopped-node* tests."
- "FLISR results depend on field assets (switch placement) as much as on software. When a
  customer asks for faster restoration, the answer may be telecontrol on two more RMUs."

## Interview questions

**Q: What is the difference between EMS and ADMS?**
A: EMS runs the transmission grid: state estimation, contingency analysis, AGC, economic
dispatch. ADMS runs distribution: FLISR, volt/var optimisation, switching orders, outage management.
Both sit on SCADA. The lab runs SE and N-1 on a 20 kV network for brevity.

**Q: Why does a control centre need state estimation if it has measurements?**
A: Measurements are noisy, some are missing and some are wrong. WLS finds the most likely
grid state that fits them, and the residuals expose bad data (try `make baddata`). Every
downstream application (N-1, dispatch) runs on the estimated state, not on raw telemetry.

**Q: How do you avoid split brain between main and backup?**
A: A single arbiter (here the historian lock; in real systems a quorum or a dedicated
redundancy manager), a lease with a timeout, and **fencing**: the old primary must be prevented
from acting, not just asked to stop. Then test it with a *hung* node, not only a stopped one.

**Q: What does IEC 104 give you and not give you?**
A: Telecontrol over TCP/IP: spontaneous and interrogated data, commands, sequence numbers and
flow control (k/w, t1–t3). No security of its own. Security comes from IEC 62351-3 (TLS) and from
network segmentation (milestone 6).
