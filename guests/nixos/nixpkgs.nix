# Public guest build pin; deliberately independent of nix-config/nix-secrets.
builtins.fetchTree {
  type = "tarball";
  url = "https://releases.nixos.org/nixos/unstable/nixos-26.11pre1125864.2786a2a72088/nixexprs.tar.zst";
  narHash = "sha256-pAEASBc6wof0S58XcSEdZoQ2iFQDkCnZwH+wFLrkd1Q=";
}
