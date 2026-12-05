{ pkgs, ... }:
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

  # Claude Code's global config (GIT_CONFIG_GLOBAL in ~/.claude/settings.json):
  # everything above, but Forgejo pushes go as agent-claude. Commits stay
  # authored and signed as you.
  xdg.configFile."git/claude.gitconfig".text = ''
    [include]
      path = ~/.config/git/config
    [credential "${forgejo}"]
      username = agent-claude
  '';

  # Target of gpg.ssh.allowedSignersFile above.
  xdg.configFile."git/allowed_signers".text = ''
    jaanjahilo@outlook.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEebQ1uTuMl7PBX16i+zjVjGA+7dpUdVYkseY+YcPFk2 jaan-nixos-new
  '';
}
