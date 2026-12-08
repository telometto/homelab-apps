{
  pkgs,
  lib,
  systems,
}:
let
  valid = builtins.all (
    guest:
    let
      c = guest.config;
    in
    builtins.all (a: a.assertion) c.assertions
    && c.services.qemuGuest.enable
    && c.services.openssh.settings.PasswordAuthentication == false
    && c.services.openssh.settings.PermitRootLogin == "no"
    && !c.services.cloud-init.settings.ssh_deletekeys
    && c.services.cloud-init.settings.ssh_genkeytypes == [ ]
    && c.networking.firewall.enable
    && c.fileSystems."/".device == "/dev/disk/by-label/nixos"
    && !(c ? microvm)
    && c.kubevirtGuest.stateVolumes == { }
    && c.nix.gc.automatic
    && c.nix.gc.options == ""
    &&
      c.nix.settings.trusted-users == [
        "root"
        "guest-admin"
      ]
    && !c.systemd.services.kubevirt-guest-rollback.restartIfChanged
    && !c.systemd.services.kubevirt-guest-rollback.stopIfChanged
    && !c.systemd.services.kubevirt-guest-recover.restartIfChanged
    && !c.systemd.services.kubevirt-guest-recover.stopIfChanged
    && !(c ? virtualisation && c.virtualisation ? memorySize)
  ) (builtins.attrValues systems);
  unitNames = [
    "kubevirt-groundwork.service"
    "run-kubevirt\\x2dgroundwork\\x2dconfig.mount"
    "kubevirt-guest-recover.service"
    "kubevirt-guest-rollback.service"
    "kubevirt-guest-rollback.timer"
  ];
  units = pkgs.writeText "nixos-guest-units.json" (
    builtins.toJSON (
      builtins.listToAttrs (
        map (name: {
          name = "/etc/systemd/system/${name}";
          value = systems.matrix-synapse.config.systemd.units.${name}.text;
        }) unitNames
      )
    )
  );
  python = pkgs.python3.withPackages (p: [ p.pyyaml ]);
in
{
  runtime = import ./runtime.nix {
    inherit pkgs;
    cloudSettings = systems.foundation.config.services.cloud-init.settings;
  };
  contract =
    assert valid;
    pkgs.runCommand "kubevirt-nixos-guest-contract"
      {
        nativeBuildInputs = [
          python
          pkgs.systemd
        ];
      }
      ''
        export PYTHONDONTWRITEBYTECODE=1
        python -m unittest discover -s ${../.}/tests -v
        export ACTUAL_PILOT_TEST_LIBREDIRECT=${pkgs.libredirect}/lib/libredirect.so
        python - <<'PY'
        import json, sys
        sys.path.insert(0, "${../../../tests/actual-pilot}")
        from test_recovery import verify_guest_units
        with open("${units}") as source:
            units = json.load(source)
        verify_guest_units(units, ${builtins.toJSON unitNames})
        PY
        touch "$out"
      '';
}
