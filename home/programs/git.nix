{ lib, pkgs, ... }:
let
  forgejo = "https://git.tailb30ba6.ts.net";

  # Answers `get` with the Forgejo token stored in KWallet for whichever
  # username git asks about (service=forgejo user=<login>).
  forgejoCredential = pkgs.writeShellScript "git-credential-forgejo" ''
    [ "$1" = get ] || exit 0
    user=
    while IFS='=' read -r key value; do
      [ "$key" = username ] && user=$value
    done
    [ -n "$user" ] || exit 0
    token=$(${pkgs.libsecret}/bin/secret-tool lookup service forgejo user "$user") || exit 0
    printf 'password=%s\n' "$token"
  '';

  gitSync = import ./git-sync { inherit pkgs; };
  agentHooks = import ./agent-git-hooks { inherit pkgs; };
in
{
  # TODO: Setup ssh config for different ssh keys for different project
  programs.git = {
    enable = true;
    settings = {
      alias = {
        st = "status";
        lg = "log --color --graph --pretty=format:'%Cred%h%Creset -%C(yellow)%d%Creset %s %Cgreen(%cr) %C(bold blue)<%an>%Creset' --abbrev-commit";
        please = "push --force-with-lease";
        rm-merged = "!git br | awk '$2 == \"[gone]\" { print $1 }' | xargs -r git branch -D";
        # Also removes worktrees of merged branches; see ./git-sync.
        sync = "!${gitSync}/bin/git-sync";
        br = "!git branch --format '%(refname:short) %(upstream:track)'";
      };
      commit = {
        gpgsign = true;
      };
      core = {
        editor = "vim";
      };
      credential.${forgejo} = {
        username = "jaan";
        helper = "${forgejoCredential}";
      };
      gpg = {
        format = "ssh";
        # Needed to *verify* locally; without it `%G?` returns N despite signing.
        ssh = {
          allowedSignersFile = "~/.config/git/allowed_signers";
        };
      };
      push = {
        autoSetupRemote = true;
      };
      user = {
        name = "Jaan Jahilo";
        email = "jaanjahilo@outlook.com";
        signingKey = "~/.ssh/id_ed25519.pub";
      };
      lfs = {
        enable = true;
      };
    };
  };

  # The agents' global configs (GIT_CONFIG_GLOBAL): everything above, but
  # Forgejo pushes go as the agent's own user, and the agent hooks stamp each
  # commit with its model and effort. Commits stay authored as you, but are
  # signed with a key of the agents' own: your key in ~/.ssh is hidden from
  # Claude Code's sandbox, so signing with it forced every commit outside the
  # sandbox. The agent key has no passphrase and signs commits only; never
  # give it push or login rights. Sandboxed code can read it, so a signature
  # from it proves less than one from your key: allowed_signers accepts it for
  # git only, and registering it on GitHub or Forgejo (which makes agent
  # commits show as verified there) is a choice to make knowingly. Create it
  # once per machine and add the public key to allowed_signers below:
  #   ssh-keygen -t ed25519 -N "" -f ~/.config/git/agent-signing/id_ed25519
  #
  # Claude Code: GIT_CONFIG_GLOBAL and FJ_USER in ~/.claude/settings.json.
  xdg.configFile."git/claude.gitconfig".text = ''
    [include]
      path = ~/.config/git/config
    [core]
      hooksPath = ${agentHooks}
    [credential "${forgejo}"]
      username = agent-claude
    [user]
      signingKey = ~/.config/git/agent-signing/id_ed25519
  '';

  # Codex: set both in ~/.codex/config.toml, which Codex rewrites itself, so
  # it isn't managed here:
  #   [shell_environment_policy.set]
  #   GIT_CONFIG_GLOBAL = "/home/jaan/.config/git/codex.gitconfig"
  #   FJ_USER = "agent-codex"
  #   GIT_CONFIG_COUNT = "1"
  #   GIT_CONFIG_KEY_0 = "core.hooksPath"
  #   GIT_CONFIG_VALUE_0 = "/home/jaan/.config/git/agent-hooks"
  # The last three keep the agent hooks in repos that set core.hooksPath
  # themselves; Claude Code gets them from modules/claude-code.
  xdg.configFile."git/codex.gitconfig".text = ''
    [include]
      path = ~/.config/git/config
    [core]
      hooksPath = ${agentHooks}
    [credential "${forgejo}"]
      username = agent-codex
    [user]
      signingKey = ~/.config/git/agent-signing/id_ed25519
  '';

  # A stable path to the agent hooks, for configs outside Nix (Codex).
  xdg.configFile."git/agent-hooks".source = agentHooks;

  # The hooks' PREK_HOME inside Claude Code's sandbox. The sandbox can grant
  # write access (modules/claude-code) only to a path that already exists, and
  # ~/.cache stays read-only there, so it is created here.
  home.activation.prekAgentHome = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    run mkdir -p -m 700 "$HOME/.cache/prek-agent"
  '';

  # Target of gpg.ssh.allowedSignersFile above.
  xdg.configFile."git/allowed_signers".text = ''
    jaanjahilo@outlook.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEebQ1uTuMl7PBX16i+zjVjGA+7dpUdVYkseY+YcPFk2 jaan-nixos-new
    jaanjahilo@outlook.com namespaces="git" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIALcyzZPF2mRnCzwBllZDtKWFjqU08XVJ4Syg0AXjsxQ agent-signing@draakon
  '';
}
