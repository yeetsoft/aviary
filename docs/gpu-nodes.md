# GPU nodes

## Summary

An operator who wants agent runners to use local models puts a GPU in a
YeetBox. A YeetBox runs Windows with Hyper-V and a node is a Linux virtual
machine on it ([`guide/concepts.md`](guide/concepts.md)), so the GPU has to
cross the hypervisor before a pod can use it. This page compares the three ways
that can happen, recommends one, and says what Provision 0 and the k3s install
would change for it.

**The recommendation:** hand the whole GPU to the node's virtual machine with
Hyper-V Discrete Device Assignment (DDA), on a YeetBox that runs Windows Server.
A YeetBox that runs a Windows client edition has no documented route to DDA; its
route is the third one, a Linux machine with no hypervisor. The Windows Server
call is the one to read hardest.

This is a design. **Nothing here was run.** There was no GPU, and no script was
changed. Microsoft's pages were fetched and read while this was written; every
statement about Hyper-V below links to the page it comes from. Where a page says
nothing, this page says so rather than filling the gap. The
[list at the end](#what-is-not-checked) names what is still open.

## The three ways

| | 1. Whole device to the VM (DDA) | 2. GPU partitioning | 3. Linux on the YeetBox, no hypervisor |
|---|---|---|---|
| What it is | The physical GPU is dismounted from the host and given to one VM. The guest drives it with the vendor's own driver. | Hyper-V splits one GPU into fractions and gives each VM one. | The YeetBox runs Linux. The node is the machine itself. The GPU belongs to the operating system that runs k3s. |
| Windows editions | Microsoft's [DDA page][dda] lists Windows Server 2016, 2019, 2022 and 2025 and Azure Local. It does not list Windows 10 or 11, and no Microsoft page found says DDA works or fails on Windows 11 Pro. Hyper-V itself needs Pro or Enterprise on a client, [not Home][hv-client]. | Microsoft's [partitioning page][part] lists Windows Server 2025 only. | None. This box does not run Windows. |
| Hardware | Microsoft's [planning page][dda-plan] asks for server-class hardware that gives the operating system control of the PCIe fabric, with a root complex that supports Access Control Services. Some vendors [block consumer cards][dda] in a VM. | The page lists data-center GPUs only: NVIDIA A2, A10, A16, A40, L2, L4, L40, L40S, RTX Pro 6000 Blackwell Server Edition and AMD Radeon PRO V710. It needs SR-IOV. | Whatever the vendor's Linux driver supports. |
| Guest driver | The vendor's driver, installed in the guest "like normal" ([DDA page][dda]). Microsoft says DDA can serve Linux VMs ["subject to support"][accel]. | The vendor's partitioning driver. For live migration with NVIDIA, vGPU software 18 or later ([partitioning page][part]). | The vendor's driver, installed on the host itself. |
| Guest container toolkit | The NVIDIA Container Toolkit, which k3s [looks for][k3s-nvidia]. | The same. | The same. |
| Linux guests Microsoft lists | Not listed on the DDA pages. | Ubuntu 18.04, 20.04 and 22.04 ([partitioning page][part]). The node image is Ubuntu 24.04 or Debian 13 (see [`Get-GoldenImage.ps1`](../scripts/hyperv/Get-GoldenImage.ps1)), so neither is listed. | Not Microsoft's concern. |
| Checkpoints | Microsoft's [planning page][dda-plan] lists "VM Save/Restore" as unavailable and does not name checkpoints. Which kinds of checkpoint that rules out is an inference this page does not make. Nodes already have automatic checkpoints off ([`New-AerieVM.ps1`](../scripts/hyperv/New-AerieVM.ps1)). | The partitioning page does not mention checkpoints or save and restore. Not checked beyond that. | No VM, so no checkpoint of the node. |
| Moving the VM | No live migration, and no high-availability cluster ([planning page][dda-plan]). | Live migration is supported from Windows Server 2025 with the requirements on the [partitioning page][part]. | No VM to move. |
| Sharing one GPU | The whole device goes into one VM ([planning page][dda-plan]). | Several VMs each get a fraction. | One operating system, so one node. |
| Other things given up | No dynamic memory ([planning page][dda-plan]). Trusted tenants only, unless the vendor ships a mitigation driver. The stop action must be `TurnOff` ([DDA page][dda]). | Windows Server 2025 and a short list of data-center GPUs. | No Hyper-V on that box, so no Hyper-V runner and no Provision 0 for it. |

On sharing, the repository already settles the question. Each YeetBox holds one
node, so there is nothing to split a GPU between. What partitioning would buy
is not wanted, and the Windows Server 2025 requirement, the GPU list and the
Ubuntu list all count against it.

## The recommended path

**DDA to a Linux node VM, on a YeetBox that runs Windows Server.**

- **It keeps the shape Aviary has.** Provision 0 builds the VM, and the k3s
  install reaches it over SSH. The GPU is one more device on a VM that already
  exists.
- **It uses the vendor's own driver in the guest**, installed as on a physical
  machine ([DDA page][dda]), rather than a partitioning driver.
- **What it costs, nodes already pay.** No live migration, no dynamic memory and
  no high-availability cluster are all true of a node today: it is pinned to its
  YeetBox with static memory ([`New-AerieVM.ps1`](../scripts/hyperv/New-AerieVM.ps1)).
  The stop action is the one real change; see below.

Why the others were set aside:

- **Partitioning.** It needs Windows Server 2025 and a data-center GPU from a
  short list, its Linux guests stop at Ubuntu 22.04 while the node image is newer,
  and with one node per YeetBox there is nothing to partition between.
- **Linux with no hypervisor.** It is the right route for a YeetBox that cannot
  use DDA, and the document below says so, but it removes the YeetBox from
  everything built on Hyper-V. It is a fallback, not the first choice.

**A YeetBox on a Windows client edition.** DDA is not documented for it, so this
page does not recommend it there. The route for that box is the third column: a
Linux machine with no hypervisor, joined to the cluster as a worker. Be plain
with the operator about the price: that box then runs no Hyper-V and no Windows
runner. Whether [`Install-K3sNode.ps1`](../scripts/k3s/Install-K3sNode.ps1) can
join such a machine over SSH from another YeetBox is not checked.

## What Provision 0 changes

Provision 0 is [`provision-0-new-node.yml`](../.github/workflows/provision-0-new-node.yml).
It passes inputs through
[`Initialize-AerieNode.ps1`](../scripts/hyperv/Initialize-AerieNode.ps1) to
[`New-AerieVM.ps1`](../scripts/hyperv/New-AerieVM.ps1). No code changes in this
story; this is what the follow-on work would do.

**One new optional input: the PCI location path of the GPU, blank for none.** It
differs for every host, so it is an input and never a value in a file. It goes in
both the `workflow_dispatch` and the `workflow_call` block, which
`make workflows-callable` keeps level. A location path looks like
`PCIROOT(20)#PCI(0300)#PCI(0000)#PCI(0800)#PCI(0000)` ([DDA page][dda]).

**Handing the device over.** With a path set, the VM script follows the steps
on the [DDA page][dda], in this order:

1. Set the stop action to `TurnOff`.
2. Turn on guest-controlled cache types, and set the 32-bit and greater-than-32-bit
   MMIO space. Microsoft gives the sample values for one GPU and says they may
   need to be raised if the guest reports too few resources.
3. Disable the device on the host.
4. Dismount it with `Dismount-VMHostAssignableDevice`, with `-Force` only if the
   vendor ships no mitigation driver.
5. Assign it with `Add-VMAssignableDevice`.

Preflight refuses a host that is not running Windows Server, and a device that
the host reports it cannot dismount, before anything is built.

**Handing it back.** Per the [DDA page][dda], the VM is stopped, then
`Remove-VMAssignableDevice` and `Mount-VMHostAssignableDevice` return the device
to the host, which can then re-enable it. Both `recreate_vm` and
[`Remove-K3sNode.ps1`](../scripts/k3s/Remove-K3sNode.ps1) would do this first.
If they did not, a destroyed VM would leave the GPU dismounted from the host and
assigned to nothing.

**The stop action, the one real conflict.** Today a node is told to shut down
cleanly when its host does (`ShutDown`, in
[`New-AerieVM.ps1`](../scripts/hyperv/New-AerieVM.ps1)).
[`Test-NodeVm.ps1`](../scripts/hyperv/Test-NodeVm.ps1) fails any other value,
because "Save/TurnOff both leave etcd to recover from a state it did not
choose". DDA needs `TurnOff`. Three consequences follow:

- The node check must accept `TurnOff` for a node that has a GPU, and still
  refuse it for one that does not.
- A host reboot would then power the node off without asking the guest.
  [`Set-UpdateRebootSchedule.ps1`](../scripts/hyperv/Set-UpdateRebootSchedule.ps1)
  makes Windows Update reboot a host at a fixed hour, even through a signed-in
  session, and the stagger workflow only sets that schedule. Nothing in it drains
  the node first.
- So the GPU node needs a clean stop before its host's reboot hour, or the
  operator accepts a hard power-off once a week. Which is a decision for the
  follow-on work. It is not made here.

**In the guest.** The vendor's driver, then the NVIDIA Container Toolkit
([install guide][toolkit]). The cloud-init `extra_packages` input can carry
packages from the distribution's own repositories, but the toolkit has its own
package source and the driver may need building against the running kernel; how
each gets onto the guest is open.

## What the k3s install changes

**The label.** The install needs no code change to label a node.
[`Install-K3sNode.ps1`](../scripts/k3s/Install-K3sNode.ps1) already takes
`-NodeLabel`, passes it as `--node-label`, and reconciles the live Node object
afterwards. The operator passes `example.com/gpu=<model>` in place of the
default `example.com/gpu=none`, with a prefix of their own. A label value is
at most 63 characters of letters, digits, `-`, `_` and `.`, so a model is written
like `rtx-4090`, not `RTX 4090`.

**The runtime.** k3s [adds the `nvidia` runtime to containerd](https://docs.k3s.io/advanced#nvidia-container-runtime)
on its own when it finds the NVIDIA container runtime executables on the node. A pod must then
ask for it with `runtimeClassName: nvidia`, unless the operator made it the
default. Whether to make it the default is open.

**Scheduling.** The cluster learns that a node has a GPU from NVIDIA's
[device plugin](https://github.com/NVIDIA/k8s-device-plugin). Its README asks
for driver 570.86.15 or later and container toolkit 1.7.0 or later. It adds
`nvidia.com/gpu` as a resource, which a pod requests like memory.

In this repository it would be one more file beside
[`kube-vip.yaml`](../deploy/cluster/infrastructure/controllers/kube-vip.yaml),
listed in that folder's
[`kustomization.yaml`](../deploy/cluster/infrastructure/controllers/kustomization.yaml),
with the chart version pinned like the others. It would carry a node selector
on the GPU label, so that it runs only on nodes that have one and does not sit
failing on the rest.

## The label scheme, unchanged

The scheme is the one in
[`scripts/k3s/README.md`](../scripts/k3s/README.md#node-labels), and this
design changes none of it. `example.com/gpu=<model>` is the label, `none` is the
default, and **placement rules key off the label, never off a node name.**

The device plugin has an optional feature-discovery part that writes labels of
its own under `nvidia.com/gpu.*`. Those do not replace Aviary's. They are
NVIDIA's description of the device; Aviary's label stays the one a `nodeSelector`
asks for, so that it survives the vendor changing its labels, and survives a
node being rebuilt with a different card.

## What is not checked

- No GPU was available, and nothing here was run. No sentence on this page says
  that DDA, the driver, the toolkit or the device plugin works on any machine.
- Whether DDA works on a Windows client edition. Microsoft's pages do not list it.
- Whether a Generation 2 guest with Secure Boot on, as
  [`New-AerieVM.ps1`](../scripts/hyperv/New-AerieVM.ps1) builds it, will load the
  vendor's kernel module.
- Which kinds of Hyper-V checkpoint a DDA VM can take. Microsoft's page names save
  and restore only.
- How the driver and toolkit are installed in the guest, and how a node is
  stopped cleanly before a host reboot.
- Whether `Install-K3sNode.ps1` can join a Linux machine that is not a VM.

## Follow-on work

Not filed from this story. In the order it would be built: the Provision 0 input
and the VM script; the node check and the hand-back in `Remove-K3sNode.ps1`;
the guest driver and toolkit; the device plugin manifest. Each needs a GPU in a
YeetBox to test against, which is why none of it is built here.

[dda]: https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/deploy/deploying-graphics-devices-using-dda
[dda-plan]: https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/plan/plan-for-deploying-devices-using-discrete-device-assignment
[part]: https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/gpu-partitioning
[accel]: https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/plan/plan-for-gpu-acceleration-in-windows-server
[hv-client]: https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/get-started/install-hyper-v
[k3s-nvidia]: https://docs.k3s.io/advanced#nvidia-container-runtime
[toolkit]: https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html
