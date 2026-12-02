{
  description = "Ananth's dev environment: reusable Nix modules and personal NixOS/nix-darwin hosts";

  inputs = {
    # Keep the Nixpkgs 26.11 revision used for the Darwin Marksman workaround.
    nixpkgs.url = "github:NixOS/nixpkgs/b758f1622588b4d5ce019971748a68be80e5943c";

    anomalyco-homebrew-tap = {
      url = "github:anomalyco/homebrew-tap";
      flake = false;
    };

    askpass-homebrew-tap = {
      url = "github:theseal/homebrew-ssh-askpass";
      flake = false;
    };

    # Live tree of systemd jobs on the boot console, in the initrd and stage 2.
    # Imported by the hosts with a VT to draw on, via modules/nixos/bootvine.nix.
    bootvine = {
      url = "git+https://codeberg.org/wvhulle/bootvine";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # The Homebrew binary itself. Pinned directly (rather than left as a
    # transitive input of nix-homebrew) so it can be bumped in lockstep with
    # the homebrew-core/homebrew-cask taps via `nix flake update brew-src`.
    # The taps' formula/cask install DSL must be parseable by this brew.
    brew-src = {
      url = "github:Homebrew/brew";
      flake = false;
    };

    # Determinate Nix manages the daemon on discovery, replacing nix-darwin's
    # native Nix management (see hosts/discovery.nix).
    determinate.url = "https://flakehub.com/f/DeterminateSystems/determinate/3";

    git-hooks = {
      url = "github:cachix/git-hooks.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    homebrew-bundle = {
      url = "github:homebrew/homebrew-bundle";
      flake = false;
    };

    homebrew-cask = {
      url = "github:homebrew/homebrew-cask";
      flake = false;
    };

    homebrew-core = {
      url = "github:homebrew/homebrew-core";
      flake = false;
    };

    nix-darwin = {
      url = "github:nix-darwin/nix-darwin/master";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nix-homebrew = {
      url = "github:zhaofengli-wip/nix-homebrew";
      inputs.brew-src.follows = "brew-src";
    };

    nix-index-database = {
      url = "github:nix-community/nix-index-database";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nixvim = {
      url = "github:nix-community/nixvim";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # ChromeOS Baguette ("containerless Crostini") support: the guest-side
    # integration module (vshd, maitred, garcon, sommelier) plus the btrfs
    # rootfs image builders. See hosts/chromebook.nix.
    nixos-crostini = {
      url = "github:ananthb/nixos-crostini";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    scurry = {
      url = "github:ananthb/scurry";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = {
    self,
    nixpkgs,
    nix-darwin,
    git-hooks,
    ...
  } @ inputs: let
    username = "ananth";

    # The Baguette VM's account has to match the one ChromeOS creates for
    # Linux, which is derived from the signed-in Google account and is `antsub`
    # on this device rather than the `ananth` used everywhere else.
    chromebookUsername = "antsub";

    systems = [
      # nixpkgs 26.11 dropped x86_64-darwin support; only aarch64 Macs remain.
      "aarch64-darwin"
      "aarch64-linux"
      "x86_64-linux"
    ];
    forAllSystems = nixpkgs.lib.genAttrs systems;

    # Pre-instantiate nixpkgs per system with the unfree allowlist and overrides.
    pkgsFor = system:
      import nixpkgs {
        inherit system;
        overlays = nixpkgs.lib.optionals (system == "aarch64-darwin") [
          (_final: prev: {
            # The source-built .NET 9 runtime pulls in Swift Collections,
            # whose Darwin build fails when rewriting dylib install names.
            marksman = prev.marksman.override {
              dotnetCorePackages =
                prev.dotnetCorePackages
                // {runtime_9_0 = prev.dotnetCorePackages.runtime_9_0-bin;};
            };
          })
        ];
        config.allowUnfreePredicate = pkg:
          builtins.elem (nixpkgs.lib.getName pkg) [
            "1password"
            "antigravity-cli"
            "discord"
            "google-chrome"
            "slack"
            "terraform"
            "vault"
            "vault-bin"
          ];
      };

    nixosModules = {
      options = ./modules/options.nix;
      nix-settings = ./modules/nixos/nix-settings.nix;
    };

    homeManagerModules = {
      default = ./modules/home;
      options = ./modules/home/options.nix;
      shell = ./modules/home/shell.nix;
      # Compose the editor module here so consumers of this flake output get
      # the nixvim module too, without having to pass our `inputs` through
      # their own specialArgs.
      dev = {
        imports = [
          inputs.nixvim.homeModules.nixvim
          ./modules/home/dev.nix
        ];
      };
    };

    darwinModules = {
      # Platform-agnostic option declarations; aliased so darwin hosts can
      # import them without going through nixosModules.
      options = ./modules/options.nix;
      hardening = ./modules/darwin/hardening.nix;
      # Wrap homebrew + host modules so they close over this flake's own inputs
      # for nix-homebrew / home-manager and their tap sources.
      homebrew = _: {
        imports = [
          inputs.nix-homebrew.darwinModules.nix-homebrew
          ./modules/darwin/homebrew.nix
        ];
        nix-homebrew.taps = {
          "homebrew/homebrew-core" = inputs.homebrew-core;
          "homebrew/homebrew-cask" = inputs.homebrew-cask;
          "homebrew/homebrew-bundle" = inputs.homebrew-bundle;
        };
      };
      host = _: {
        imports = [
          inputs.home-manager.darwinModules.home-manager
          ./modules/darwin/host.nix
        ];
      };
    };

    mkDarwinHost = {
      hostname,
      system,
      extraModules ? [],
    }: let
      pkgs = pkgsFor system;
    in
      nix-darwin.lib.darwinSystem {
        specialArgs = {
          inherit system hostname username inputs;
        };
        modules =
          extraModules
          ++ [
            {nixpkgs.pkgs = pkgs;}
            darwinModules.options
            darwinModules.host
            darwinModules.homebrew
            darwinModules.hardening
            ./hosts/${hostname}.nix
          ];
      };

    moonlander = (pkgsFor "aarch64-darwin").callPackage ./keyboards/moonlander {};
  in {
    inherit nixosModules homeManagerModules darwinModules;

    darwinConfigurations.discovery = mkDarwinHost {
      hostname = "discovery";
      system = "aarch64-darwin";
    };

    # The Chromebook's ChromeOS Baguette VM. Unlike coderNixos above this is a
    # real nixosConfigurations output: the guest rebuilds itself in place with
    # `nixos-rebuild switch --flake .#chromebook`, which resolves that attr.
    nixosConfigurations.chromebook = nixpkgs.lib.nixosSystem {
      specialArgs = {
        inherit inputs;
        username = chromebookUsername;
        hostname = "chromebook";
        system = "aarch64-linux";
      };
      modules = [
        {nixpkgs.pkgs = pkgsFor "aarch64-linux";}
        ./hosts/chromebook.nix
      ];
    };

    packages = {
      # Compressed btrfs rootfs for `vmc create --vm-type BAGUETTE --source`.
      # Buildable on any aarch64-linux host, including from inside the VM itself.
      aarch64-linux.baguette-zimage =
        self.nixosConfigurations.chromebook.config.system.build.btrfsImageCompressed;

      # ZSA Moonlander firmware from keyboards/moonlander. Flash with
      #   nix run .#flash-moonlander
      aarch64-darwin.moonlander-firmware = moonlander.firmware;
    };

    apps.aarch64-darwin.flash-moonlander = {
      type = "app";
      program = nixpkgs.lib.getExe moonlander.flash;
    };

    formatter = forAllSystems (system: nixpkgs.legacyPackages.${system}.alejandra);

    checks = forAllSystems (
      system: let
        pkgs = nixpkgs.legacyPackages.${system};
        formatterPkg = self.formatter.${system};
      in {
        pre-commit = self.devShells.${system}.default.passthru.preCommitCheck;
        formatting = pkgs.runCommand "check-formatting" {buildInputs = [formatterPkg];} ''
          ${pkgs.lib.getExe formatterPkg} --check ${self}
          touch $out
        '';
        statix = pkgs.runCommand "check-statix" {buildInputs = [pkgs.statix];} ''
          statix check ${self}
          touch $out
        '';
        deadnix = pkgs.runCommand "check-deadnix" {buildInputs = [pkgs.deadnix];} ''
          deadnix --fail ${self}
          touch $out
        '';
      }
    );

    devShells = forAllSystems (
      system: let
        pkgs = nixpkgs.legacyPackages.${system};
        formatterPkg = self.formatter.${system};
        preCommitCheck = git-hooks.lib.${system}.run {
          src = ./.;
          hooks = {
            alejandra.enable = true;
            statix.enable = true;
            deadnix.enable = true;
          };
        };
      in {
        default = pkgs.mkShell {
          inherit (preCommitCheck) shellHook;
          passthru = {inherit preCommitCheck;};
          packages =
            preCommitCheck.enabledPackages
            ++ [
              formatterPkg
              pkgs.statix
              pkgs.deadnix
              pkgs.gh
              pkgs.sops
            ];
        };
      }
    );
  };
}
