# 02 · From plain KVM to KubeVirt (OpenShift Virtualization in miniature)

> Personal learning lab. One tiny VM (CirrOS, 51 MB of data), one hypervisor in a container. The
> mechanics are the real ones; the scale is not.

## Why this milestone exists

Control-centre products are often delivered as **many VMs on KVM/libvirt**, managed per host with
scripts and runbooks. OpenShift Virtualization (based on the upstream KubeVirt project) runs those same VMs
*as Kubernetes objects*, next to containers, with the same GitOps, RBAC, network policy and monitoring.
The move matters because:
- one platform and one operating model for the VM parts and the containerised parts;
- declarative operations (a VM is YAML in Git) instead of host-by-host `virsh`;
- a gradual path: lift VMs first, containerise components later.

## Part 1: the legacy baseline, "KVM by hand"

```mermaid
flowchart LR
  ans["Ansible<br/>(laptop)"] -- SSH --> host
  subgraph host["kvm-host-01 (container: libvirt + QEMU/KVM, /dev/kvm passed through)"]
    vm["legacy-app-01<br/>CirrOS · qcow2 · NoCloud seed<br/>virbr0 NAT 192.168.122.0/24"]
  end
```

- [`tools/kvm/Dockerfile`](../tools/kvm/Dockerfile): Alpine with libvirt, QEMU, sshd. Privileged, because
  libvirt manages a bridge, iptables and cgroups like on a real host. Nothing installed on the laptop.
- [`ansible/kvm-provision.yml`](../ansible/kvm-provision.yml): copy the approved image → create the qcow2
  disk → create the cloud-init seed → ensure the NAT network → define and start the domain → wait for the DHCP lease and
  SSH → "commission the application" (write a marker file onto the VM's disk) → install the ops SSH key.
  Idempotent: a second run changes nothing.

```bash
make kvm-up && make kvm-provision     # fresh: 21.4–23.7 s
scripts/kvm-show.sh
```

![legacy](screenshots/02-kvm-legacy.png)
*The VM as the hypervisor admin sees it: `virsh list`, the qcow2 disk, the DHCP lease, and inside the guest the marker file written by Ansible.*

Four real problems on the way (all fixed in the code, all typical of legacy estates):
1. **The guest waited minutes for a cloud metadata server** before starting SSH. Fix: a NoCloud
   seed ISO, as you'd ship with any image.
2. **CirrOS parses NoCloud `meta-data` as JSON**, not YAML ("json2fstree failed"). Read the guest's
   serial console log; don't guess.
3. **Zombie QEMU processes.** QEMU daemonises, so its parent becomes the container's PID 1 (`tail`),
   which never reaps it. libvirt then can't kill a "running" VM. Fix: `docker run --init`. (The same PID-1
   lesson as milestone 1, in a different form.)
4. The Alpine `openssh-server` package has no `ssh` client, which `sshpass` needs.

## Part 2: the move into KubeVirt

KubeVirt v1.10 and CDI v1.67 are installed from the site registry, pinned to the MAIN site node
(only that node needs the ~1 GB of virtualisation images).

![platform](screenshots/02-kubevirt-platform.png)
*KubeVirt Deployed; CDI running; the node exposes `devices.kubevirt.io/kvm`, so VMs use hardware virtualisation, not emulation.*

Air-gap lesson: the KubeVirt operator deploys images that are not in its own manifest
(`virt-exportproxy`, `virt-template-apiserver`/`-controller` at their own version, v0.3.0). With egress
blocked they sat in `ImagePullBackOff` until mirrored. And my own disk "cleanup" (`crictl rmi --prune`) had
deleted kind's storage helper image, which only runs when a volume is created, so the first import hung
on provisioning. **In an air-gapped site, "unused" images are not unneeded.** Both are now in
[`scripts/images.sh`](../scripts/images.sh), the single image list the bundle is built from.

### The migration ([`scripts/migrate-vm.sh`](../scripts/migrate-vm.sh))

```mermaid
sequenceDiagram
  participant A as Ansible
  participant K as kvm-host-01
  participant C as CDI importer
  participant V as KubeVirt
  A->>K: virsh shutdown (ACPI), wait "shut off"
  A->>K: qemu-img convert -c (root disk), copy seed ISO, SHA256SUMS -> /srv/export (HTTP)
  Note over K: service is DOWN from here
  C->>K: DataVolume x2: HTTP import -> PVC (Service + EndpointSlice -> host IP)
  V->>V: VirtualMachine legacy-app-01 (same disks, masquerade network)
  V-->>A: virtctl ssh: commissioned.txt is there
```

![migration](screenshots/02-migration.png)
*A real run: shutdown + export 9.0 s, import of both disks 14.7 s, VM running 4.5 s later, SSH 11.6 s later, data verified.*

![vm](screenshots/02-vm-under-kubevirt.png)
*After: `vm`, `vmi` and `dv` objects, the virt-launcher pod on the main site node, `domain type='kvm'`, and the marker written on the KVM host. The source VM stays defined but shut off, as the rollback path.*

| Measured (`measurements/kvm-*.csv`) | Value |
|---|---|
| Provision a VM on KVM with Ansible (fresh) | 21.4–23.7 s (3 runs) |
| Cold migration service downtime (shutdown → SSH answering on KubeVirt) | **40.4 s** |
| …of which disk import (51 MB actual, 1 GiB virtual) | 14.7 s |

Downtime in a cold migration scales with **disk data size and network bandwidth**: 51 MB here,
hundreds of GB for a real application server. That's exactly why MTV offers warm migration.

## What Red Hat's Migration Toolkit for Virtualization (MTV) does at scale

MTV (upstream: Forklift) automates exactly the steps above for whole estates:
- **Providers:** connects to the source (VMware vSphere, Red Hat Virtualization/oVirt, OpenStack, OVA,
  another OpenShift Virtualization), and inventories VMs, disks, networks and datastores.
- **Mappings:** source network → target network (pod network or Multus/NAD VLANs); source datastore →
  target StorageClass.
- **Migration plans:** many VMs at once, with hooks (Ansible pre/post), scheduling and cutover windows.
- **Cold migration:** like this lab: stop, copy, start.
- **Warm migration:** copy disks while the VM runs (changed-block tracking, incremental snapshots), then a
  short final sync at cutover, so downtime is minutes regardless of disk size.
- **Guest conversion:** `virt-v2v` injects virtio drivers and removes the old hypervisor's tools
  (e.g. VMware Tools) so the guest boots on KVM. CirrOS already had virtio, so the lab didn't need it.
- Validation rules that warn before a plan runs (unsupported OS, shared disks, snapshots, …).

**What I'd watch as a PM:** for KVM *to* KubeVirt, the source is already KVM/qcow2, so it's the easy case.
The work is in networks (VLAN mapping, static IPs, MAC preservation), storage classes and performance
(RWX for live migration), and the per-VM validation of the vendor's own applications.

## What differs on real OpenShift

| Lab | OpenShift Virtualization |
|---|---|
| KubeVirt + CDI YAML from the release page | **OpenShift Virtualization operator** (HyperConverged CR) from OperatorHub, mirrored with oc-mirror |
| kind `local-path`, RWO, single node | ODF/Ceph or SAN CSI with **RWX block**, which **live migration** between nodes needs |
| Pod network + masquerade | Multus + NetworkAttachmentDefinitions (bridge/OVN localnet) so VMs keep their VLANs/IPs |
| Namespace `privileged` | SCCs managed by the operator; virt-launcher runs non-root |
| `virtctl ssh` | the same, plus the web console, VNC, templates, `DataSource` golden images |
| Cold migration script | MTV plans (cold or warm) with network/storage mappings |

## How a PM would talk about this

- "For the KVM → OpenShift Virtualization move I'd measure **downtime per VM class** (small app server vs
  database) and **manual steps per VM**, and decide cold vs warm per class. In the lab: 40 s cold for a tiny VM,
  fully scripted. The real number is dominated by disk size, so warm migration is the default for anything big."
- "The hidden risk in a disconnected migration is not the VMs, it's the **platform's image list**. Three
  operator images were missing from the manifests. Prove completeness with egress blocked before the project, not on site."
- "Migration isn't the end state. Once VMs are Kubernetes objects, the GitOps, zone policies and patching
  from milestones 3–7 apply to them too. That's the business case."

## Interview questions

**Q: What is KubeVirt in one sentence?**
A: A Kubernetes add-on that runs each VM as a QEMU/KVM process inside a pod (virt-launcher), so VMs are
managed through the Kubernetes API like any other workload.

**Q: Cold vs warm migration?**
A: Cold: stop the VM, copy the disks, start on the target. Downtime is copy time. Warm: copy while it runs,
then stop and sync only the changes. Downtime is minutes. MTV does both.

**Q: What is CDI?**
A: The Containerized Data Importer fills PVCs with VM disk images from HTTP, registries or uploads, or by
cloning. DataVolumes are its "PVC + where the data comes from" object.

**Q: What does live migration need?**
A: Shared storage the target node can attach (RWX), a compatible CPU model on both nodes, and a migration network.
The lab's single-node local storage can't do it, by design.

## After the migration: the VM is owned by GitOps

The import manifest ([`deploy/vms/legacy-app-01.yaml`](../deploy/vms/legacy-app-01.yaml)) is a one-off: namespace,
export endpoint and the two DataVolumes. The `VirtualMachine` itself lives in
[`deploy/vms/managed/`](../deploy/vms/managed/legacy-app-01.yaml), and the last step of `make migrate-vm` hands it to
the Argo CD app `legacy-vms` ([`deploy/gitops/application-vms.yaml`](../deploy/gitops/application-vms.yaml)). Argo CD
adopts the running VM without restarting it. From then on, a change to the VM (more memory, another disk) is a commit
to the site Git repo, the same as a container upgrade, and a change made by hand with `kubectl` is reverted (self-heal).

![legacy-vms](screenshots/02-argocd-legacy-vms.png)
*The `legacy-vms` app in Argo CD: VirtualMachine → VirtualMachineInstance → the `virt-launcher` pod the VM runs in.
The pod shows Progressing rather than Healthy because KubeVirt creates it with `restartPolicy: Never`, which Argo
CD treats like a job; the app as a whole is Healthy.*

**Is it really a VM?** The nodes, and every container, report the laptop's kernel (`7.2.11-arch1-1`); inside
the VM `uname -r` says `5.15.0-117-generic`, and the `virt-launcher` pod runs `/usr/libexec/qemu-kvm`. Layers before
and after the move:

| | Lab | Real site |
|---|---|---|
| Before | laptop › container (KVM host) › VM › app | server › KVM › VM › app |
| After | laptop › container (k8s node) › pod › VM › app | server › OpenShift node › pod › VM › app |

The VM and what runs in it don't change; that's "lift and shift". Here the "app" is only a marker file in a
CirrOS test image (which has no systemd); a real one would be a service inside the guest.

## What does the pod around the VM cost? (measured 2026-12-07)

Memory from the cgroups and `/proc` on the nodes, one sample each ([`measurements/kubevirt-overhead.csv`](../measurements/kubevirt-overhead.csv)):

| | Plain KVM host | KubeVirt |
|---|---|---|
| Guest RAM configured | 256 MiB | 256 MiB |
| QEMU process (RSS) | 205.6 MiB (75 s after boot) | 170.1 MiB (up ~1 h) |
| Helper processes | 19.9 MiB (libvirtd + virtlogd), **shared by all VMs on the host** | 66.5 MiB (virt-launcher + virtqemud + virtlogd), **per VM** |
| Reserved by the scheduler | – | **521 MiB** (256 MiB guest + 265 MiB overhead estimate), 100m CPU |
| Platform, once per cluster | – | KubeVirt 808 MiB + CDI 154 MiB (anonymous memory; 1.4 GiB incl. page cache) |

How to read it:
- **Running the VM costs about the same.** The QEMU numbers differ because QEMU only backs guest memory the guest
  has touched, and the samples were taken at different uptimes. One sample each doesn't show either one is cheaper.
- **Per VM, KubeVirt adds about 47–67 MiB** of helpers (66.5 MiB, minus the 19.9 MiB a KVM host shares across its VMs), because each VM gets its own set inside its pod; on
  plain KVM those are shared.
- **For capacity planning, the reservation matters more than usage.** The scheduler sets aside 521 MiB for a
  256 MiB VM. That overhead estimate is relatively large for a tiny VM and small for a large one.
- **The fixed cost is the platform:** about 1 GiB for KubeVirt and CDI, paid once. It pays off only if you
  run enough VMs, or if dropping a separate virtualisation stack saves more than that.
