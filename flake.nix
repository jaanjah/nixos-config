# TODO: Look into https://flake.parts
{
  description = "jaan's NixOS configuration";

  inputs = {
    nix-index-database = {
      url = "github:nix-community/nix-index-database";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nixcord = {
      url = "github:kaylorben/nixcord";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    plasma-manager = {
      url = "github:nix-community/plasma-manager";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.home-manager.follows = "home-manager";
    };
    pre-commit-hooks = {
      url = "github:cachix/git-hooks.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    quadlet-nix.url = "github:SEIAROTg/quadlet-nix";
    # Claude Code and Codex, see modules/profiles/dev.nix. Built against our
    # nixpkgs, so upstream's binary cache does not apply.
    llm-agents = {
      url = "github:numtide/llm-agents.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # nixpkgs' deadlock-mod-manager trails upstream by a major version, so
    # take the package from upstream's own flake. Pinned to a release tag;
    # bump it here to update.
    # @link https://github.com/deadlock-mod-manager/deadlock-mod-manager
    deadlock-mod-manager = {
      url = "github:deadlock-mod-manager/deadlock-mod-manager/v2.3.0";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      nix-index-database,
      quadlet-nix,
      home-manager,
      plasma-manager,
      ...
    }@inputs:
    let
      supportedSystems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = nixpkgs.lib.genAttrs supportedSystems;
      mkHost =
        {
          hostname,
          system ? "x86_64-linux",
          username ? "jaan",
          modules ? [ ],
        }:
        let
          specialArgs = {
            inherit hostname username;
            inherit inputs;
          };
        in
        nixpkgs.lib.nixosSystem {
          inherit specialArgs system;
          modules = modules ++ [
            nix-index-database.nixosModules.nix-index
            home-manager.nixosModules.home-manager
            {
              home-manager.useGlobalPkgs = true;
              home-manager.useUserPackages = true;
              home-manager.extraSpecialArgs = inputs // specialArgs;
              home-manager.backupFileExtension = "bak";
              home-manager.sharedModules = [
                inputs.nixcord.homeModules.nixcord
                plasma-manager.homeModules.plasma-manager
              ];
              home-manager.users.${username} = import ./users/${username}/home.nix;
            }
            quadlet-nix.nixosModules.quadlet
          ];
        };
    in
    {
      nixosConfigurations = {
        draakon = mkHost {
          hostname = "draakon";
          modules = [
            ./hosts/draakon
          ];
        };
      };

      checks = forAllSystems (system: {
        claude-hooks =
          let
            pkgs = nixpkgs.legacyPackages.${system};
            hooks = import ./modules/claude-code/hooks.nix { inherit pkgs; };
          in
          pkgs.runCommand "claude-hooks-test"
            {
              nativeBuildInputs = builtins.attrValues hooks ++ [
                pkgs.git
                pkgs.gitleaks
                pkgs.jq
              ];
            }
            ''
              export HOME=$TMPDIR
              export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
              export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
              bash ${./modules/claude-code/hooks/test-hooks.sh}
              touch $out
            '';
        pre-commit-check = inputs.pre-commit-hooks.lib.${system}.run {
          src = ./.;
          hooks = {
            nixfmt = {
              enable = true;
              excludes = [
                "hardware-configuration\\.nix$"
                "plasma\\.nix$"
              ];
            };
            deadnix = {
              enable = true;
              excludes = [
                "hardware-configuration\\.nix$"
              ];
            };
            flake-check = {
              enable = true;
              name = "nix flake check";
              entry = "nix flake check --no-write-lock-file";
              pass_filenames = false;
              stages = [ "pre-push" ];
            };
          };
        };
        agent-git-hooks =
          let
            pkgs = nixpkgs.legacyPackages.${system};
          in
          pkgs.runCommand "agent-git-hooks-test"
            {
              nativeBuildInputs = [
                pkgs.git
                pkgs.jq
              ];
              HOOKS = import ./home/programs/agent-git-hooks { inherit pkgs; };
            }
            ''
              export HOME=$TMPDIR
              export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
              export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
              bash ${./home/programs/agent-git-hooks/test.sh}
              touch $out
            '';
        git-sync =
          let
            pkgs = nixpkgs.legacyPackages.${system};
          in
          pkgs.runCommand "git-sync-test"
            {
              nativeBuildInputs = [
                (import ./home/programs/git-sync { inherit pkgs; })
                pkgs.git
              ];
            }
            ''
              export HOME=$TMPDIR
              export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
              export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
              bash ${./home/programs/git-sync/test.sh}
              touch $out
            '';
      });

      # `nix develop` installs the hooks; run them manually with
      # `nix develop -c pre-commit run --all-files`.
      devShells = forAllSystems (system: {
        default =
          let
            pkgs = nixpkgs.legacyPackages.${system};
            inherit (self.checks.${system}.pre-commit-check) shellHook enabledPackages;
          in
          pkgs.mkShell {
            inherit shellHook;
            buildInputs = enabledPackages;
          };
      });
    };
}
