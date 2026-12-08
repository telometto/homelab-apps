# matrix-synapse migration groundwork

This slot is populated; its application runtime is **unimplemented**. The host
registration is disabled, both Flux layers are suspended, the VM is halted,
readiness always fails, and guest egress is denied.

Owned files: this directory and the corresponding disabled host registration.
Shared catalog/generator/layers remain coordinator-owned. See
[`../README.md`](../README.md) for the contract and checks. The public
[`app/plan.json`](app/plan.json) records exact source provenance, disk budgets,
legacy identities/shares and service-specific gates. It contains no credentials.

Implement the owned runtime, private credential delivery, real readiness,
storage ownership/restore and approved peer policy before asking for a live
preview. No guest application, legacy disk, external share or host device is
installed or attached here. Fresh blank disks mirror declared budgets, not
measured use. Backups remain deferred to the later rsync.net design.

The guest OS is NixOS. No NixOS image is published or pinned yet; the root
DataVolume is deliberately blank, `imageReady` is false, and this VM cannot
boot an application. Keep both layers suspended and the VM halted. Never use
a Debian fallback or make up an image digest. Build the owned generation via
`guests/nixos` and review/pin its published container disk before live testing.
NoCloud carries only public-key administration input; software, networking
and units belong to the NixOS generation. Retained-root changes use the staged
generation update/confirmation/rollback workflow in `guests/nixos/README.md`.
Native TCP port-forward cannot forward the WireGuard UDP port; any UDP test
transport and gateway/leak acceptance must be reviewed separately.
