# Owned by the independent SearxNG preview PR; no MicroVM/host imports.
{ pkgs, ... }:
let
  preview = ../../../clusters/blizzard-actual-pilot/searx-preview;
  runner = preview + "/guest/runner.py";
  python = "${pkgs.python3}/bin/python3";
  mount = "run-searx\\x2dpreview\\x2dconfig.mount";
in
{
  kubevirtGuest.runtimeImplemented = true;
  networking.firewall.allowedTCPPorts = [ 8080 ];
  virtualisation.podman.enable = true;
  # The previous Debian bootstrap enabled AppArmor for its container runtime.
  security.apparmor.enable = true;
  environment.systemPackages = [
    pkgs.valkey
    pkgs.curl
  ];
  environment.etc."searx-preview/valkey.conf".source = preview + "/guest/valkey.conf";
  users.groups.searx-preview-cache = { };
  users.users.searx-preview-cache = {
    isSystemUser = true;
    group = "searx-preview-cache";
  };
  systemd.mounts = [
    {
      what = "/dev/disk/by-label/SEARXCFG";
      where = "/run/searx-preview-config";
      type = "iso9660";
      options = "ro,nodev,nosuid,noexec";
    }
  ];
  systemd.services = {
    searx-preview-cache = {
      description = "Disposable loopback-only SearxNG preview cache";
      before = [ "searx-preview.service" ];
      serviceConfig = {
        Type = "simple";
        User = "searx-preview-cache";
        Group = "searx-preview-cache";
        RuntimeDirectory = "searx-preview-cache";
        RuntimeDirectoryMode = "0700";
        ExecStart = "${pkgs.valkey}/bin/valkey-server /etc/searx-preview/valkey.conf";
        Restart = "on-failure";
        RestartSec = 3;
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        ReadWritePaths = [ "/run/searx-preview-cache" ];
        UMask = "0077";
      };
    };
    searx-preview = {
      description = "Private pinned SearxNG migration preview";
      wantedBy = [ "multi-user.target" ];
      requires = [
        mount
        "searx-preview-cache.service"
        "kubevirt-guest-recover.service"
      ];
      after = [
        mount
        "searx-preview-cache.service"
        "kubevirt-guest-recover.service"
        "network-online.target"
      ];
      wants = [ "network-online.target" ];
      unitConfig = {
        StartLimitIntervalSec = 600;
        StartLimitBurst = 3;
      };
      serviceConfig = {
        Type = "simple";
        ExecStartPre = [
          "${python} ${runner} prepare"
          "${python} ${runner} wait-cache"
        ];
        ExecStart = "${python} ${runner} run";
        ExecStop = "-${pkgs.podman}/bin/podman stop --time 30 searx-preview";
        Restart = "on-failure";
        RestartSec = 10;
        TimeoutStartSec = 360;
        TimeoutStopSec = 45;
      };
    };
  };
}
