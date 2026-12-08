# Disposable local NixOS test guests only; no cluster or production connections.
{ pkgs, cloudSettings }:
pkgs.testers.runNixOSTest {
  name = "kubevirt-guest-generation-runtime";
  nodes.guest = { lib, pkgs, ... }: {
    imports = [ ../modules/base.nix ];
    kubevirtGuest.serviceId = "foundation";
    services.cloud-init.enable = lib.mkForce false;
    environment.systemPackages = [ pkgs.cloud-init ];
    environment.etc."cloud/cloud.cfg".source =
      (pkgs.formats.yaml { }).generate "guest-cloud.cfg"
        cloudSettings;
    environment.etc."cloud/cloud.cfg.d/00-network.cfg".text = "network: {config: disabled}\n";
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
    with subtest("NoCloud reseeding preserves NixOS-owned SSH host keys"):
        guest.wait_for_unit("sshd.service")
        fingerprint = guest.succeed("ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub")
        guest.succeed("mkdir -p /var/lib/cloud/seed/nocloud")
        guest.succeed("printf '#cloud-config\\nusers: [guest-admin]\\n' > /var/lib/cloud/seed/nocloud/user-data")
        for instance in ["fixture-one", "fixture-two"]:
            guest.succeed("cloud-init clean --logs")
            guest.succeed(f"printf 'instance-id: {instance}\\nlocal-hostname: guest\\n' > /var/lib/cloud/seed/nocloud/meta-data")
            guest.succeed("cloud-init init --local", timeout=60)
            guest.succeed("cloud-init init", timeout=60)
            guest.succeed("cloud-init modules --mode=config", timeout=60)
            guest.succeed("test -e /var/lib/cloud/instance/sem/config_ssh")
            assert guest.succeed("ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub") == fingerprint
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
