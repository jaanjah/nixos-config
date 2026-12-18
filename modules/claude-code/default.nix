# Claude Code managed settings: /etc/claude-code/managed-settings.json has the
# highest precedence and is root-owned, so Claude can't loosen these rules on
# its own. Lists merge with ~/.claude/settings.json, which keeps plugins,
# "don't ask again" approvals and other per-user state.
# @link https://code.claude.com/docs/en/managed-settings.md
# @link https://code.claude.com/docs/en/sandboxing.md
{
  config,
  lib,
  pkgs,
  ...
}:
let
  hooks = import ./hooks.nix { inherit pkgs; };
  agentGitHooks = import ../../home/programs/agent-git-hooks { inherit pkgs; };
  command = drv: name: {
    type = "command";
    command = "${drv}/bin/${name}";
  };

  settings = {
    # Config from the environment outranks a repo's own, so the agent hooks
    # (commit trailers, see home/programs/agent-git-hooks) also run where the
    # repo sets core.hooksPath, and a repo can't turn on an fsmonitor command.
    env = {
      GIT_CONFIG_COUNT = "2";
      GIT_CONFIG_KEY_0 = "core.hooksPath";
      GIT_CONFIG_VALUE_0 = "${agentGitHooks}";
      GIT_CONFIG_KEY_1 = "core.fsmonitor";
      GIT_CONFIG_VALUE_1 = "false";
    };

    permissions = {
      # With the sandbox on these also apply to Bash, not just the Read tool.
      # The sandbox resolves symlinks below the working directory and masks
      # their targets, so a pattern must not match a link to a system file:
      # `*.pem` caught a container layer's cert.pem and masked the host's CA
      # bundle, which broke TLS in every sandboxed command.
      deny = [
        "Read(./.env)"
        "Read(./.env.*)"
        "Read(./secrets/**)"
        "Read(./**/*key*.pem)"
        "Read(./**/*.key)"
        # sandbox.credentials below masks it for Bash only; Read, Glob and
        # Grep run outside the sandbox and need this rule.
        "Read(~/.config/sops/age/**)"
        # mail-rules: the Proton Bridge password can read, move, delete and
        # send all mail, so only Jaan runs the CLIs that use it (`!` commands
        # bypass these rules). The command patterns are best effort: the real
        # barrier is that the sandbox blocks the Secret Service socket and
        # hides the Bridge's own files (sandbox.credentials below).
        "Read(~/.config/protonmail/**)"
        "Read(~/.local/share/protonmail/**)"
        "Bash(bun run census*)"
        "Bash(bun run sync-folders*)"
        "Bash(bun run backfill*)"
        "Bash(bun src/cli/census.ts*)"
        "Bash(bun src/cli/sync-folders.ts*)"
        "Bash(bun src/cli/backfill.ts*)"
        "Bash(secret-tool *protonmail-bridge*)"
      ];
      # Herdr commands that only read or arrange the window. herdr-core starts
      # programs outside the sandbox, past its credential masks and network
      # allowlist, so anything that starts a program or types
      # into one (hc run/exec/send/keys/file, --argv, terminal.send_key, mod
      # checks) must stay off this list and keep the auto-mode check.
      allow = [
        "Bash(herdr-app ls)"
        "Bash(herdr-app status)"
        "Bash(herdr-app commands)"
        "Bash(herdr-app do space.rename *)"
        "Bash(herdr-app do space.move *)"
        "Bash(herdr-app do space.select *)"
        "Bash(herdr-app do tab.rename *)"
        "Bash(herdr-app do tab.move *)"
        "Bash(herdr-app do tab.select *)"
        "Bash(herdr-app do pane.focus *)"
        "Bash(herdr-app do pane.rename *)"
        "Bash(herdr-app do pane.zoom *)"
        "Bash(herdr-app do pane.resize *)"
        "Bash(herdr-app do pane.swap *)"
        "Bash(herdr-app do agent.focus *)"
        "Bash(herdr-app do agent.select *)"
        "Bash(hc ls *)"
        "Bash(hc get *)"
        "Bash(hc read *)"
        "Bash(hc wait *)"
        "Bash(hc templates)"
        "Bash(hc machine ls *)"
      ];
      ask = [
        "Bash(fj release create *)"
        "Bash(fj release edit *)"
        "Bash(fj release delete *)"
        "Bash(fj release asset *)"
        "Bash(fj tag create *)"
        "Bash(fj tag delete *)"
        "Bash(fj pr merge *)"
        "Bash(fj repo delete *)"
        # The same on GitHub, and T3 Code's own merge tool.
        "Bash(gh release create *)"
        "Bash(gh release edit *)"
        "Bash(gh release delete *)"
        "Bash(gh pr merge *)"
        "Bash(gh repo delete *)"
        "mcp__t3-code__pull_request_merge"
      ];
    };

    sandbox = {
      enabled = true;
      autoAllowBashIfSandboxed = true;
      # These can't work sandboxed, so they run with the user's access, but
      # through the regular permission flow (the auto-mode check) instead of
      # auto-approval; the ask rules and guard-git still apply. Rootless
      # Podman needs user namespaces. gh and fj read tokens from the keyring
      # over D-Bus and nix talks to the daemon, both Unix sockets the sandbox
      # blocks; allowing those sockets instead would hand every sandboxed
      # process the keyring and an exfiltration path through the daemon. Herdr's
      # herdr-app and hc talk to its window and core over Unix sockets too. ssh
      # rejects its config files when the sandbox shows root as nobody.
      # allowNestedUserNamespaces is deliberately not used: it lets sandboxed
      # code escape.
      excludedCommands = [
        "podman *"
        "gh *"
        "fj *"
        "nix *"
        "nh *"
        "herdr-app *"
        "hc *"
        "git fetch"
        "git fetch *"
        "git pull"
        "git pull *"
        "git push"
        "git push *"
        "git ls-remote *"
      ];
      filesystem.allowWrite = [
        "~/.cache/nix"
        "~/.npm"
        "~/.bun"
        # prek's home for sandboxed commits (PREK_HOME in the agent git
        # hooks). Nothing that runs outside the sandbox reads it.
        "~/.cache/prek-agent"
        # Clones of every project except nixos-config. Unlike ~/worktrees this
        # includes each checkout's own .git.
        "~/git"
        # Worktrees for AI work (~/worktrees/<repo>/<branch>), created and
        # committed to from sessions started elsewhere. Their git data lives
        # in the main checkout's .git, which stays outside this list.
        "~/worktrees"
      ];
      network.allowedDomains = [
        "github.com"
        "*.github.com"
        "*.githubusercontent.com"
        "registry.npmjs.org"
        # Forgejo, see home/programs/forgejo-cli.nix.
        "git.tailb30ba6.ts.net"
      ];
      credentials.files = [
        {
          path = "~/.config/sops/age";
          mode = "deny";
        }
        # Proton Mail Bridge vault, TLS key and local mail cache.
        {
          path = "~/.config/protonmail";
          mode = "deny";
        }
        {
          path = "~/.local/share/protonmail";
          mode = "deny";
        }
      ];
    };

    hooks = {
      PreToolUse = [
        {
          matcher = "Bash";
          hooks = [ (command hooks.guard-git "claude-guard-git") ];
        }
      ];
      PostToolUse = [
        {
          matcher = "Edit|Write";
          hooks = [ (command hooks.format "claude-format") ];
        }
      ];
      Stop = [
        {
          hooks = [ ((command hooks.typecheck "claude-typecheck") // { timeout = 180; }) ];
        }
      ];
    };
  };
in
{
  config = lib.mkIf config.jaan.profiles.dev.enable {
    environment.etc."claude-code/managed-settings.json".text = builtins.toJSON settings;
  };
}
