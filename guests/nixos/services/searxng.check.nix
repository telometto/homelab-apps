{ pkgs, guest }:
let
  c = guest.config;
  preview = ../../../clusters/blizzard-actual-pilot/searx-preview;
  pin = builtins.fromJSON (builtins.readFile (preview + "/app/app.json"));
  names = [
    "searx-preview.service"
    "searx-preview-cache.service"
    "run-searx\\x2dpreview\\x2dconfig.mount"
    "kubevirt-guest-recover.service"
  ];
  units = pkgs.writeText "searx-nixos-units.json" (
    builtins.toJSON (
      builtins.listToAttrs (
        map (name: {
          name = "/etc/systemd/system/${name}";
          value = c.systemd.units.${name}.text;
        }) names
      )
    )
  );
  python = pkgs.python3.withPackages (p: [ p.pyyaml ]);
in
assert c.kubevirtGuest.serviceId == "searxng";
assert c.kubevirtGuest.runtimeImplemented;
assert c.virtualisation.podman.enable;
assert c.security.apparmor.enable;
assert
  pkgs.lib.sort builtins.lessThan c.networking.firewall.allowedTCPPorts == [
    22
    8080
  ];
assert builtins.match "ghcr.io/searxng/searxng@sha256:[0-9a-f]{64}" pin.image != null;
assert builtins.elem "kubevirt-guest-recover.service" c.systemd.services.searx-preview.requires;
assert c.systemd.services.searx-preview-cache.serviceConfig.ProtectSystem == "strict";
assert builtins.length c.systemd.services.searx-preview.serviceConfig.ExecStartPre == 2;
assert pkgs.lib.hasSuffix " prepare" (
  builtins.head c.systemd.services.searx-preview.serviceConfig.ExecStartPre
);
assert pkgs.lib.hasSuffix " wait-cache" (
  pkgs.lib.last c.systemd.services.searx-preview.serviceConfig.ExecStartPre
);
pkgs.runCommand "searx-nixos-service-contract"
  {
    nativeBuildInputs = [
      python
      pkgs.systemd
    ];
  }
  ''
    export PYTHONDONTWRITEBYTECODE=1
    export ACTUAL_PILOT_TEST_LIBREDIRECT=${pkgs.libredirect}/lib/libredirect.so
    python - <<'PY'
    import json, sys
    sys.path.insert(0, "${../../../tests/actual-pilot}")
    from test_recovery import verify_guest_units
    with open("${units}") as source:
        units = json.load(source)
    verify_guest_units(units, ${builtins.toJSON names})
    PY
    touch "$out"
  ''
