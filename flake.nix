{
  description = "eldar-os: Ben's NixOS workstation and the home of Eldar";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
    # For the odd package the release above has too old a version of (opencode).
    nixpkgs-unstable.url = "github:NixOS/nixpkgs/nixos-unstable";
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    microvm = {
      url = "github:microvm-nix/microvm.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # The agent user eldar's dotfiles (chezmoi source); public, no secrets.
    dotfiles = {
      url = "github:1kevgriff/dotfiles/main";
      flake = false;
    };
  };

  outputs = { nixpkgs, nixpkgs-unstable, disko, sops-nix, microvm, dotfiles, ... }: {
    nixosConfigurations.eldar-os = nixpkgs.lib.nixosSystem {
      specialArgs = { inherit dotfiles nixpkgs-unstable; };
      modules = [
        disko.nixosModules.disko
        sops-nix.nixosModules.sops
        ./modules/apply
        ./modules/secrets.nix
        ./modules/chezmoi.nix
        microvm.nixosModules.host
        ./modules/eldar-vm.nix
        ./modules/supervisor.nix
        ./modules/tailnet-proxy.nix
        ./hosts/eldar-os
      ];
    };

    # `nix run .#disko` uses the disko pinned in flake.lock (scripts/install.sh).
    packages.x86_64-linux.disko = disko.packages.x86_64-linux.disko;
  };
}
