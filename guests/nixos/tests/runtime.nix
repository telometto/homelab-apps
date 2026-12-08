# Disposable local NixOS test guests only; no cluster or production connections.
{ pkgs }:
pkgs.testers.runNixOSTest {
  name = "kubevirt-guest-generation-runtime";
  nodes.guest = { lib, pkgs, ... }: {
    imports = [ ../modules/base.nix ];
    kubevirtGuest.serviceId = "foundation";
    services.cloud-init.enable = lib.mkForce false;
    virtualisation = {
      memorySize = 1536;
      writableStore = true;
    };
    nix.settings.substituters = lib.mkForce [ ];
    environment.etc."guest-variant".text = "base";
    specialisation.candidate.configuration.environment.etc."guest-variant".text =
      lib.mkForce "candidate";
    specialisation.hanging.configuration.system.activationScripts.hang = {
      deps = [ "etc" ];
      text = ''
        if test -e /run/enable-hang; then
          touch /run/activation-hanging
          ${pkgs.coreutils}/bin/sleep 300
        fi
      '';
    };
  };
  testScript = ''
    guest.start()
    guest.wait_for_unit("multi-user.target")
    original = guest.succeed("readlink -f /run/current-system").strip()
    candidate = guest.succeed(f"readlink -f {original}/specialisation/candidate").strip()
    hanging = guest.succeed(f"readlink -f {original}/specialisation/hanging").strip()
    guest.succeed(f"nix-env --profile /nix/var/nix/profiles/system --set {original}")

    with subtest("stage and confirm an independently built generation"):
        guest.succeed(f"kubevirt-guest-generation stage {candidate}")
        guest.succeed("grep -qx candidate /etc/guest-variant")
        guest.succeed(f"test $(readlink -f /nix/var/nix/profiles/system) = {original}")
        guest.succeed("kubevirt-guest-generation confirm")
        guest.succeed(f"test $(readlink -f /nix/var/nix/profiles/system) = {candidate}")
        guest.succeed("test ! -e /var/lib/kubevirt-guest/update.json")

    with subtest("deadline recovery can cancel a blocked activation before taking its lock"):
        guest.succeed("touch /run/enable-hang")
        guest.succeed(f"kubevirt-guest-generation stage {hanging} >/tmp/stage.log 2>&1 &")
        guest.wait_until_succeeds("test -e /run/activation-hanging")
        guest.succeed("systemctl start kubevirt-guest-rollback.service", timeout=60)
        guest.wait_until_succeeds("test ! -e /var/lib/kubevirt-guest/update.json")
        guest.succeed("grep -qx candidate /etc/guest-variant")
        guest.succeed(f"test $(readlink -f /nix/var/nix/profiles/system) = {candidate}")
        guest.succeed("rm -f /run/enable-hang")

    with subtest("unconfirmed generation is recovered after guest reboot"):
        guest.succeed(f"kubevirt-guest-generation stage {original}")
        guest.succeed("test -e /var/lib/kubevirt-guest/update.json")
        guest.crash()
        guest.start()
        guest.wait_for_unit("multi-user.target")
        guest.wait_until_succeeds("test ! -e /var/lib/kubevirt-guest/update.json")
        guest.succeed("grep -qx candidate /etc/guest-variant")
        guest.succeed(f"test $(readlink -f /nix/var/nix/profiles/system) = {candidate}")
  '';
}
