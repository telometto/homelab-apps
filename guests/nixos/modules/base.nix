{
  config,
  lib,
  pkgs,
  modulesPath,
  ...
}:
let
  cfg = config.kubevirtGuest;
  generation = pkgs.writeScriptBin "kubevirt-guest-generation" ''
    #!${pkgs.python3}/bin/python3
    import os
    import sys
    os.environ["PATH"] = ${
      builtins.toJSON (
        lib.makeBinPath [
          pkgs.nix
          pkgs.systemd
        ]
      )
    }
    sys.path.insert(0, "${../scripts}")
    from generation import main
    main()
  '';
in
{
  imports = [
    "${modulesPath}/profiles/minimal.nix"
    "${modulesPath}/profiles/qemu-guest.nix"
  ];

  options.kubevirtGuest = {
    serviceId = lib.mkOption { type = lib.types.strMatching "[a-z][a-z0-9-]{0,40}"; };
    runtimeImplemented = lib.mkOption {
      type = lib.types.bool;
      default = false;
    };
    stateVolumes = lib.mkOption {
      default = { };
      description = "Reviewed ext4 filesystems keyed by mount point; never format a disk.";
      type = lib.types.attrsOf (lib.types.strMatching "[a-zA-Z0-9-]{1,20}");
    };
  };

  config = {
    assertions = [
      {
        assertion = builtins.all (mount: lib.hasPrefix "/var/lib/" mount) (
          builtins.attrNames cfg.stateVolumes
        );
        message = "Guest state mounts must be explicit /var/lib paths.";
      }
    ];
    system.stateVersion = "26.11";
    boot = {
      loader.grub = {
        enable = true;
        device = "/dev/vda";
        configurationLimit = 5;
      };
      loader.timeout = 5;
      kernelParams = [ "console=ttyS0,115200n8" ];
      growPartition = true;
    };
    fileSystems = {
      "/" = {
        device = "/dev/disk/by-label/nixos";
        fsType = "ext4";
        autoResize = true;
      };
    }
    // lib.mapAttrs (_: serial: {
      device = "/dev/disk/by-id/virtio-${serial}";
      fsType = "ext4";
      options = [
        "nodev"
        "nosuid"
      ];
    }) cfg.stateVolumes;

    networking = {
      useDHCP = false;
      useNetworkd = true;
      firewall = {
        enable = true;
        allowedTCPPorts = [ 22 ];
      };
    };
    systemd.network = {
      enable = true;
      networks."10-virtio" = {
        matchConfig.Driver = "virtio_net";
        networkConfig = {
          DHCP = "ipv4";
          IPv6AcceptRA = false;
          LinkLocalAddressing = "ipv4";
        };
        dhcpV4Config = {
          ClientIdentifier = "mac";
          UseMTU = true;
        };
      };
    };
    services = {
      qemuGuest.enable = true;
      openssh = {
        enable = true;
        settings = {
          PermitRootLogin = "no";
          PasswordAuthentication = false;
          KbdInteractiveAuthentication = false;
        };
      };
      cloud-init = {
        enable = true;
        network.enable = false;
        settings = {
          datasource_list = [ "NoCloud" ];
          ssh_pwauth = false;
          disable_root = true;
          preserve_hostname = true;
          # NoCloud provisions public user keys; NixOS owns retained host keys.
          ssh_deletekeys = false;
          ssh_genkeytypes = [ ];
        };
      };
      resolved.enable = true;
      journald.settings.Journal = {
        SystemMaxUse = "128M";
        RuntimeMaxUse = "32M";
      };
    };
    users.users.guest-admin = {
      isNormalUser = true;
      extraGroups = [ "wheel" ];
      hashedPassword = "!";
    };
    users.users.root.hashedPassword = "!";
    # Keys arrive only through a separately reviewed NoCloud seed. No embedded key.
    security.sudo.wheelNeedsPassword = false;
    environment = {
      systemPackages = [
        generation
        pkgs.python3
        pkgs.nix
      ];
      etc."kubevirt-guest/service-id".text = cfg.serviceId + "\n";
      etc."kubevirt-guest/update-protocol".text = "1\n";
    };
    nix = {
      settings = {
        experimental-features = [
          "nix-command"
          "flakes"
        ];
        auto-optimise-store = true;
        # This administrator already has passwordless sudo. Keep cache
        # signatures required for every other user and binary cache.
        trusted-users = [
          "guest-admin"
        ];
      };
      # Keep all system generations until an operator explicitly prunes them.
      # No --delete-old/--delete-older-than: those prune system generations.
      gc = {
        automatic = true;
        dates = "weekly";
        options = "";
      };
    };
    systemd = {
      services.nix-gc.serviceConfig = {
        TimeoutStartSec = "10min";
        CPUQuota = "25%";
      };
      services.kubevirt-guest-rollback = {
        description = "Revert an unconfirmed guest generation";
        restartIfChanged = false;
        stopIfChanged = false;
        serviceConfig.Type = "oneshot";
        path = [
          pkgs.nix
          pkgs.systemd
        ];
        script = "${generation}/bin/kubevirt-guest-generation rollback";
      };
      mounts = lib.optional (cfg.serviceId != "foundation" && !cfg.runtimeImplemented) {
        what = "/dev/disk/by-label/GROUNDCFG";
        where = "/run/kubevirt-groundwork-config";
        type = "iso9660";
        options = "ro,nodev,nosuid,noexec";
      };
      services.kubevirt-groundwork = lib.mkIf (cfg.serviceId != "foundation" && !cfg.runtimeImplemented) {
        description = "Identity-checked, unimplemented service reservation";
        wantedBy = [ "multi-user.target" ];
        requires = [
          "run-kubevirt\\x2dgroundwork\\x2dconfig.mount"
          "kubevirt-guest-recover.service"
        ];
        after = [
          "run-kubevirt\\x2dgroundwork\\x2dconfig.mount"
          "kubevirt-guest-recover.service"
        ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${pkgs.python3}/bin/python3 ${../scripts/loader.py} --service ${cfg.serviceId}";
          RemainAfterExit = true;
        };
      };
      timers.kubevirt-guest-rollback = {
        description = "Deadline for independently confirming a guest update";
        timerConfig = {
          OnActiveSec = "3min";
          AccuracySec = "1s";
          Unit = "kubevirt-guest-rollback.service";
        };
      };
      # A reboot before confirmation restores the previous boot generation.
      services.kubevirt-guest-recover = {
        description = "Recover an interrupted guest update before applications start";
        wantedBy = [ "multi-user.target" ];
        after = [ "local-fs.target" ];
        before = [ "cloud-final.service" ];
        restartIfChanged = false;
        stopIfChanged = false;
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        path = [
          pkgs.nix
          pkgs.systemd
        ];
        script = "${generation}/bin/kubevirt-guest-generation rollback";
      };
    };
    systemd.tmpfiles.rules = [ "d /var/lib/kubevirt-guest 0700 root root -" ];
  };
}
