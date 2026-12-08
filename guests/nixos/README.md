# Independently built NixOS KubeVirt guests

This entry point imports only its public, pinned nixpkgs input. It does not
evaluate a physical host or fetch `nix-secrets`. KubeVirt owns CPU, memory,
network attachment and VM power state; each guest owns its complete Nix store,
software and NixOS generations. Actual's existing guest is unchanged.

Build without activating anything:

```sh
nix-build guests/nixos -A checks.contract --no-out-link
nix-build guests/nixos -A generations.foundation --no-out-link
nix-build guests/nixos -A images.foundation --no-out-link
nix-build guests/nixos -A containerDisks.foundation --no-out-link
```

The BIOS/virtio qcow2 image has a writable, growing ext4 root. Image construction
requires a Linux builder with QEMU (KVM is recommended); application and configuration checks do not
prove an image has booted. Container disks contain `/disk/disk.qcow2`, owned by
UID/GID 107, following the [KubeVirt image contract](https://kubevirt.io/user-guide/storage/disks_and_volumes/).
Images have no administrative keys, password login or production secrets.
NoCloud is restricted to initial public SSH key provisioning for `guest-admin`;
ordinary configuration updates must use a built NixOS generation.
NoCloud is explicitly forbidden from deleting or generating SSH host keys;
NixOS/OpenSSH owns them on the retained root, including after reseeding.

Each service ID is baked into its generation. State mounts are opt-in, use
explicit virtio serials and never format disks. Empty retained volumes require a
separately reviewed initialization plan. Identity, SSH host keys and the Nix
database stay on the retained root. There is no host-store sharing, TAP setup,
MicroVM constructor import or guest CPU/memory declaration.

## Independent updates and rollback

After separate live authorization, copy a locally built generation over a
private, host-key-verified SSH connection using `nix copy --to ssh-ng://...`.
`guest-admin` is an explicitly trusted Nix user because it already has
passwordless sudo; this permits importing locally built closures over that
authenticated connection. Binary-cache signature requirements stay enabled.
The operator needs a reviewed NoCloud public key, an explicit private TCP
transport and the guest's independently verified SSH host key. No service
manifest opens administration ingress yet. The update helper runs inside the
guest as root:

1. `kubevirt-guest-generation stage /nix/store/...-nixos-system-...` checks the
   baked service ID, roots old/new closures, starts a three-minute rollback
   deadline and activates the candidate with `test` in a cancellable systemd
   job limited to 90 seconds. Deadline recovery stops that job before acquiring
   the update lock, including all processes in the activation job's control group.
2. Independently reconnect through SSH and perform the owned application health
   checks. `confirm` makes that exact generation the boot default.
3. An activation error, deadline expiry or reboot before confirmation restores
   the previous generation. `rollback` also explicitly rejects a pending update.

The helper serializes transactions and refuses mismatched identities. Until
confirmation, the boot profile remains the old generation. Keep at least the
previous working system generation; the weekly GC does not prune
system profile generations. Collection is limited to ten minutes at 25% CPU.
An OS rollback never reverses database migrations
or replaces application disks. Service-specific reversible state/schema gates
remain mandatory. Test against disposable guest disks before any live use.

## Publication and acceptance gates

The initial artifact destination and private SSH transport are still operator
decisions. No registry publication, live apply, VM start or host activation is
part of these commands. Unpublished NixOS roots must remain explicitly blocked;
never substitute a fabricated digest or silently use the older Debian image.
After publication, pin the actual OCI manifest digest in an owned service PR,
verify CDI import/retention, and run boot, DHCP, serial/agent, restart, persistence
and failed-update rollback acceptance in an isolated preview.
