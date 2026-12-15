{
  sources ? import ./npins,
  domovoy ? (if sources ? domovoy then sources.domovoy else ../domovoy),
  system ? builtins.currentSystem,
}:
let
  pkgs = import sources.nixpkgs { inherit system; };
  nixos = import ./system.nix { inherit sources domovoy; };
in
{
  inherit nixos;
  toplevel = nixos.config.system.build.toplevel;
  esphome = import ./esphome/package.nix { inherit pkgs; };
  sops = pkgs.sops;

  fmt = pkgs.writeShellApplication {
    name = "rpi5-home-format";
    runtimeInputs = [
      pkgs.findutils
      pkgs.nixfmt
    ];
    text = ''
      find . -type f -name '*.nix' -not -path './.git/*' -not -path './npins/*' -print0 \
        | xargs -0 --no-run-if-empty nixfmt
    '';
  };

  shell = pkgs.mkShell {
    packages = [
      pkgs.bash
      pkgs.gnumake
      pkgs.git
      pkgs.npins
      pkgs.nixfmt
      pkgs.sops
    ];
  };
}
