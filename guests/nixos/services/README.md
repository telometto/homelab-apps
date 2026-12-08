# Owned guest software

Each VM's existing independent branch owns `SERVICE.nix` and
`SERVICE.check.nix` in this directory, alongside its application manifests.
Namespace/build-slot metadata in `../profiles.json` does not implement a runtime.
Actual is deliberately outside these profiles.

The constructor imports an owned NixOS module only when it exists. An owned
check receives `pkgs` and the evaluated `guest`, and is exposed as
`checks.SERVICE` by the public build entry point. Keep resource allocation and
VM lifecycle in KubeVirt. Reuse suitable service declarations without importing
MicroVM infrastructure, host-store shares or private host inputs.

Keep `runtimeImplemented` false for unfinished profiles. An implemented profile
must supply its own service/readiness/state/identity and rollback checks. This
flag is source metadata; it does not establish published-image or live readiness.
