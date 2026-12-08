# NixOS guest preparation decisions

Prepared for the 8 December 2026 migration work. No deployment or production
state/secret access is authorized. Existing VM-specific branches and PR numbers
remain independent. Shared host base: `dev-kubevirt` / nix-config#5894 (with the
synchronized `dev/kubevirt` alias). Shared application base:
`dev/kubevirt-groundwork` / homelab-apps#14.

## Working design

Use the public `guests/nixos` entry point, pinned independently of the private
host flake, to build self-contained NixOS qcow2/container disks and ordinary
system generations. KubeVirt owns resources and power state. Use generation
deployment to a retained root, with a bounded activation, independent SSH
reconnection and explicit confirmation, timed rollback and interrupted-update
recovery. Keep service state on its existing reviewed retained filesystem(s).

SearxNG keeps the existing pinned SearxNG container and loopback Valkey/cache
behavior while NixOS replaces Debian provisioning. Actual stays the historical
reference. Other services remain unimplemented, halted, Flux-suspended and
host-disabled. A root image without an actual published digest remains blank
and `imageReady: false`; never synthesize a digest or use a Debian fallback.

## Questions for the operator

| Branch / PR | Decision needed | Proposed direction | Effect while unanswered |
|---|---|---|---|
| `dev/kubevirt-groundwork` / homelab-apps#14, `dev-kubevirt` / nix-config#5894 | Which registry/repository and publication policy should hold the NixOS container disks? | A dedicated GHCR repository, immutable per-source tags and actual OCI digest pins; CI currently produces downloadable build artifacts only. | Source, generation and local image checks can proceed; no image is published or enabled for CDI. |
| SearxNG PR pair homelab-apps#13 / nix-config#7321, then each VM's own pair | Which private SSH transport, administration public key and host-key verification procedure should be used? | An explicitly reviewed private virtctl/SSH path. `guest-admin` has key-only SSH, sudo and explicit Nix trust. | No key or administration NetworkPolicy ingress is enabled; no guest receives an update. |
| Shared guest foundation / homelab-apps#14 | What system-generation retention count or age should be used before fleet rollout? | Preserve rollback generations for now and choose bounded pruning after measuring the 20 GiB root budget. Weekly GC is time/CPU-bounded and does not prune system generations. | Guest roots may accumulate generations; check capacity before live preview and design pruning before routine fleet updates. |
| SearxNG PR pair | When should isolated live acceptance begin, and what approved host/GitOps revision should it use? | Review coexistence first, publish/pin the fresh NixOS disk, then authorize a separate isolated preview. | Host pilot stays disabled; no Flux resume, VM start/restart, routing change or cutover. |

## Acceptance still required

Local build/runtime fixtures do not establish Kubernetes/CDI/Flux acceptance.
Before a live SearxNG preview: verify current host/main/input integration,
production-network coexistence, fresh disk path/capacity, selected GitOps ref,
private administrative access and its verified host key. Prove CDI import,
BIOS/virtio boot, DHCP after launcher MAC changes, serial/agent readiness,
retained root/SSH/application identity, settings reversal and pinned application
image reversal. Exercise a real timed update failure and reboot recovery over
the approved SSH transport. Check search/preferences, limiter rejection,
cache readiness, private HTTP access and denied private/metadata destinations.
Keep production MicroVMs and public routes unchanged throughout. Application
schema/state rollback, VPN/media/GPU gates and backups remain separately owned.
