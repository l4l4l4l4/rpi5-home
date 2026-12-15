{
  sources ? import ./npins,
  domovoy ? sources.domovoy,
  rev ? null,
  system ? "aarch64-linux",
}:
import "${sources.nixpkgs}/nixos/lib/eval-config.nix" {
  inherit system;
  specialArgs = {
    inherit domovoy rev;
    nixos-hardware = sources.nixos-hardware;
  };
  modules = [
    ./hosts/rpi5-home/default.nix
    "${sources.sops-nix}/modules/sops"
    ./modules/domovoy.nix
  ];
}
