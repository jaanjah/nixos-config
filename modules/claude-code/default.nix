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
  command = drv: name: {
    type = "command";
    command = "${drv}/bin/${name}";
  };

  settings = {
    permissions = {
      # With the sandbox on these also apply to Bash, not just the Read tool.
      deny = [
        "Read(./.env)"
        "Read(./.env.*)"
        "Read(./secrets/**)"
        "Read(./**/*.pem)"
        "Read(./**/*.key)"
      ];
      ask = [
        # A retry outside the sandbox always prompts, even in auto mode.
        "Bash(dangerouslyDisableSandbox:true)"
        "Bash(git push *)"
        "Bash(fj release create *)"
        "Bash(fj release edit *)"
        "Bash(fj release delete *)"
        "Bash(fj release asset *)"
        "Bash(fj tag create *)"
        "Bash(fj tag delete *)"
        "Bash(fj pr merge *)"
        "Bash(fj repo delete *)"
      ];
    };

    sandbox = {
      enabled = true;
      autoAllowBashIfSandboxed = true;
      # Rootless Podman can't run inside the sandbox; it keeps today's access.
      # allowNestedUserNamespaces is deliberately not used: it lets sandboxed
      # code escape.
      excludedCommands = [ "podman *" ];
      filesystem.allowWrite = [
        "~/.cache/nix"
        "~/.npm"
        "~/.bun"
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
