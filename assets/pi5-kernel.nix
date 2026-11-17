{ pkgs, nixos-hardware, ... }:

pkgs.callPackage "${nixos-hardware}/raspberry-pi/common/kernel.nix" {
  rpiVersion = 5;
  # Keep the vendor drivers without downgrading the deployed 6.18.57 kernel.
  argsOverride = {
    version = "6.18.60";
    modDirVersion = "6.18.60";
    src = pkgs.fetchFromGitHub {
      owner = "raspberrypi";
      repo = "linux";
      rev = "a4985478de14b3a83c8e04fed68377c1bdae735d";
      hash = "sha256-ZpNnpbKGLustdQY3SEyW6a2Gc1VzUwMbni2SL6Xe920=";
    };
  };
}
