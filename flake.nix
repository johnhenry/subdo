{
  description = "subdo: run commands as agent users, with a NixOS module that declares them";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

  outputs = { self, nixpkgs }:
    let
      systems = [ "x86_64-linux" "aarch64-linux" ];
      forAll = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      packages = forAll (pkgs: rec {
        subdo = pkgs.callPackage ./nix/package.nix { };
        default = subdo;
      });

      nixosModules = rec {
        subdo = ./nix/module.nix;
        default = subdo;
      };

      checks = forAll (pkgs: {
        package = self.packages.${pkgs.stdenv.hostPlatform.system}.subdo;
        module = pkgs.testers.runNixOSTest ./nix/test.nix;
        module-names = pkgs.testers.runNixOSTest ./nix/test-names.nix;
        module-eval = import ./nix/test-eval.nix { inherit nixpkgs pkgs; };
      });
    };
}
