# nix-build guests/nixos -A images.foundation --no-out-link
{
  nixpkgs ? import ./nixpkgs.nix,
  system ? "x86_64-linux",
}:
let
  pkgs = import nixpkgs { inherit system; };
  inherit (pkgs) lib;
  profiles = builtins.fromJSON (builtins.readFile ./profiles.json);
  serviceCheckFiles = lib.filterAttrs (
    name: kind: kind == "regular" && lib.hasSuffix ".check.nix" name
  ) (builtins.readDir ./services);
  serviceChecks = lib.mapAttrs' (
    filename: _:
    let
      name = lib.removeSuffix ".check.nix" filename;
    in
    lib.nameValuePair name (
      import (./services + "/${filename}") {
        inherit pkgs;
        guest = systems.${name};
      }
    )
  ) serviceCheckFiles;
  mkGuest =
    name: profile:
    import (nixpkgs + "/nixos/lib/eval-config.nix") {
      inherit system;
      modules = [
        ./modules/base.nix
        {
          kubevirtGuest.serviceId = name;
          networking.hostName = profile.namespace;
        }
      ]
      ++ lib.optional (builtins.pathExists (./services + "/${name}.nix")) (./services + "/${name}.nix");
    };
  systems = lib.mapAttrs mkGuest ({ foundation.namespace = "kubevirt-foundation"; } // profiles);
  images = lib.mapAttrs (
    name: guest:
    import (nixpkgs + "/nixos/lib/make-disk-image.nix") {
      inherit pkgs lib;
      inherit (guest) config;
      name = "kubevirt-nixos-${name}";
      format = "qcow2";
      partitionTableType = "legacy";
      diskSize = "auto";
      additionalSpace = "1024M";
    }
  ) systems;
  # A scratch container disk: no registry credentials or publication side effects.
  containerDisks = lib.mapAttrs (
    name: image:
    (pkgs.dockerTools.buildImage {
      name = "kubevirt-nixos-${name}";
      tag = "build";
      copyToRoot = pkgs.runCommand "${name}-disk-root" { } ''
        mkdir -p "$out/disk"
        cp ${image}/nixos.qcow2 "$out/disk/disk.qcow2"
      '';
      extraCommands = "chmod 0444 disk/disk.qcow2";
      uid = 107;
      gid = 107;
      config.User = "107";
    }).overrideAttrs
      (old: {
        # Store paths embedded INSIDE the qcow2 belong to the guest. Do not copy
        # that closure a second time into the outer scratch container image.
        layerClosure = pkgs.writeText "container-disk-outer-closure" "";
        buildCommand = "touch layerFiles\n" + old.buildCommand;
      })
  ) images;
in
{
  inherit systems images containerDisks;
  generations = lib.mapAttrs (_: guest: guest.config.system.build.toplevel) systems;
  checks = (import ./tests { inherit pkgs lib systems; }) // serviceChecks;
}
