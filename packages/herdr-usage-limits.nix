# Herdr mod that shows the Claude Code and Codex usage limits in a status
# bar. It asks the installed `claude` and `codex` every 5 minutes; they use
# their own sign-ins.
# Pinned to a commit, upstream has no releases. To update: read the new
# files, scan them with SkillSpector, then change rev and hash.
{
  lib,
  stdenvNoCC,
  fetchFromGitHub,
  nodejs,
  rsync,
  writeShellApplication,
}:
stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "herdr-usage-limits";
  version = "0-unstable-2026-12-18";

  src = fetchFromGitHub {
    owner = "nozikov";
    repo = "herdr-usage-limits";
    rev = "9d71b43017e1e081a3d1f0c56cffdf78f71b1464";
    hash = "sha256-SkkpiMKVm6lR56x5z1qO4ivyEMTKd77iVdsJezvSyts=";
  };

  dontConfigure = true;
  dontBuild = true;

  # Security invariant: only Claude and Codex are in the mod's two lists
  # (limits providers, session agents), so Antigravity, OpenCode, OpenCode Go
  # and Pi are never asked or listed. Their helpers, one of which reads
  # OpenCode's API key, are not installed either.
  installPhase = ''
    runHook preInstall
    cp -r mods/usage-limits $out
    rm -r $out/test $out/helpers
    install -Dm644 -t $out/helpers \
      mods/usage-limits/helpers/{claude-usage.sh,codex-limits.sh,session.sh,codex-session.py}
    install -Dm644 -t $out/helpers/awk \
      mods/usage-limits/helpers/awk/{json-field.awk,claude-session.awk}
    substituteInPlace $out/providers/index.js \
      --replace-fail '[claude, codex, agy, opencode, opencodeGo, pi]' '[claude, codex]'
    substituteInPlace $out/lib/session-agents.js \
      --replace-fail '  opencode: agent("opencode", { name: "OpenCode" }),' "" \
      --replace-fail '  pi: agent("pi", { name: "Pi" }),' "" \
      --replace-fail '  antigravity: agent("agy", { name: "Antigravity" }),' ""
    # Upstream ships "none" and has you edit a layout by hand. With a place,
    # Herdr docks the bar into the shown layout the first time it sees the mod.
    substituteInPlace $out/mod.json --replace-fail '"none"' '"bottom", "size": 28'
    touch $out/.nixos-config
    runHook postInstall
  '';

  doInstallCheck = true;
  nativeInstallCheckInputs = [ nodejs ];
  installCheckPhase = ''
    runHook preInstallCheck
    node --input-type=module -e '
      import assert from "node:assert/strict";
      import { existsSync } from "node:fs";
      const mod = process.argv[1];
      const { PROVIDERS } = await import(mod + "/providers/index.js");
      const { SESSION_AGENTS } = await import(mod + "/lib/session-agents.js");
      assert.deepEqual(PROVIDERS.map((p) => p.id), ["claude", "codex"]);
      assert.deepEqual(Object.keys(SESSION_AGENTS), ["claude-code", "codex"]);
      assert.ok(PROVIDERS.every((p) => existsSync(mod + "/" + p.helper)));
    ' $out
    runHook postInstallCheck
  '';

  # Mirrors the mod into Herdr's home. A copy, not a link: Herdr does not
  # load a mod's icons through a link that leaves its home, nor hot-reload a
  # linked mod. Only into a folder this made before (it holds .nixos-config)
  # or that does not exist yet, and never through a link, so a mod someone
  # put there by hand is not emptied. Files Herdr writes there are kept.
  passthru.install = writeShellApplication {
    name = "herdr-usage-limits-install";
    runtimeInputs = [ rsync ];
    text = ''
      mod=$HOME/.config/herdr-app/mods/usage-limits
      if [ -L "$mod" ] || { [ -e "$mod" ] && [ ! -e "$mod/.nixos-config" ]; }; then
        echo "herdr-usage-limits: $mod is not from nixos-config, left as it is." \
          "Remove it to have the mod installed." >&2
        exit 0
      fi
      rsync --recursive --checksum --mkpath --delete --chmod=u+w \
        --exclude=/jsconfig.json --exclude='/*.d.ts' \
        ${finalAttrs.finalPackage}/ "$mod/"
    '';
  };

  meta = {
    description = "Herdr mod: Claude Code and Codex usage limits in the status bar";
    homepage = "https://github.com/nozikov/herdr-usage-limits";
    license = lib.licenses.mit;
  };
})
