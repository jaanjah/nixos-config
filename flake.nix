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
        # The status line shows model, effort, context, 5-hour and weekly
        # usage with no settings file.
        claude-hud =
          let
            pkgs = nixpkgs.legacyPackages.${system};
          in
          pkgs.runCommand "claude-hud-test"
            {
              nativeBuildInputs = [ (pkgs.callPackage ./packages/claude-hud.nix { }) ];
              input = builtins.toJSON {
                model.display_name = "Opus";
                effort.level = "high";
                context_window.used_percentage = 8;
                rate_limits = {
                  five_hour.used_percentage = 24;
                  seven_day.used_percentage = 41;
                };
              };
            }
            ''
              export HOME=$TMPDIR
              shown=$(claude-hud <<<"$input")
              for part in Opus high 8% 24% 41%; do
                grep -qF "$part" <<<"$shown" || { echo "status line lacks $part: $shown"; exit 1; }
              done
              touch $out
            '';
        # Building the mod runs its install check: only Claude and Codex are
        # in it. This adds its installer: it mirrors the mod into its own
        # folder and leaves a folder that is not its own alone.
        herdr-usage-limits =
          let
            pkgs = nixpkgs.legacyPackages.${system};
            mod = pkgs.callPackage ./packages/herdr-usage-limits.nix { };
          in
          pkgs.runCommand "herdr-usage-limits-test" { nativeBuildInputs = [ mod.install ]; } ''
            export HOME=$TMPDIR
            dest=$HOME/.config/herdr-app/mods/usage-limits

            herdr-usage-limits-install
            diff -r ${mod} $dest

            touch $dest/helpers/opencode-go.sh $dest/jsconfig.json
            herdr-usage-limits-install
            test ! -e $dest/helpers/opencode-go.sh
            test -e $dest/jsconfig.json

            rm $dest/.nixos-config
            touch $dest/helpers/mine.sh
            herdr-usage-limits-install
            test -e $dest/helpers/mine.sh

            mv $dest $TMPDIR/elsewhere
            touch $TMPDIR/elsewhere/.nixos-config
            ln -s $TMPDIR/elsewhere $dest
            herdr-usage-limits-install
            test -e $TMPDIR/elsewhere/helpers/mine.sh
            touch $out
          '';
        # The one-time Codex status line migration changes the exact old line
        # and nothing else.
        codex-status-line =
          let
            pkgs = nixpkgs.legacyPackages.${system};
          in
          pkgs.runCommand "codex-status-line-test"
            {
              nativeBuildInputs = [ (import ./home/programs/codex-status-line.nix { inherit pkgs; }) ];
              old = ''status_line = ["context-used", "five-hour-limit", "weekly-limit"]'';
              new = ''status_line = ["model-with-reasoning", "context-used", "five-hour-limit", "weekly-limit"]'';
            }
            ''
              export HOME=$TMPDIR
              config=$HOME/.codex/config.toml

              codex-status-line
              test ! -e $config

              mkdir $HOME/.codex
              printf '%s\n' 'model = "x"' '[tui]' "$old" 'theme = "y"' >real.toml
              ln -s $PWD/real.toml $config
              codex-status-line
              printf '%s\n' 'model = "x"' '[tui]' "$new" 'theme = "y"' | diff - real.toml
              test -L $config

              printf '%s\n' '[tui]' 'status_line = ["weekly-limit"]' "x = '$old'" >real.toml
              cp real.toml kept.toml
              codex-status-line
              diff kept.toml real.toml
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
