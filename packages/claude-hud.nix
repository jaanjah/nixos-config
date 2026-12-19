# Claude HUD as a plain status line command. Only the files a render runs
# are installed: not the plugin manifest, the /hud skill or install.mjs,
# which writes statusLine into ~/.claude/settings.json. Two defaults are
# changed so it shows effort and the weekly limit without a settings file;
# ~/.claude/claude-hud.json still overrides any setting.
# Pinned to a release commit. To update: read the new files, scan them with
# SkillSpector, then change rev and hash.
{
  lib,
  stdenvNoCC,
  fetchFromGitHub,
  makeBinaryWrapper,
  nodejs_24,
}:
stdenvNoCC.mkDerivation {
  pname = "claude-hud";
  version = "0.15.0";

  src = fetchFromGitHub {
    owner = "jarrodwatts";
    repo = "claude-hud";
    rev = "b86e1c3e5255880578de4b7cc87dc383228c2a18";
    hash = "sha256-2jtEXVDtu581o3uEOM6uo28aM/qAqGPti3z9tHR5nzQ=";
  };

  nativeBuildInputs = [ makeBinaryWrapper ];

  dontConfigure = true;
  dontBuild = true;

  installPhase = ''
    runHook preInstall
    mkdir -p $out/share/claude-hud
    cp -r hud.mjs collector.mjs fence.mjs package.json LICENSE src $out/share/claude-hud/
    substituteInPlace $out/share/claude-hud/src/config.ts \
      --replace-fail 'showEffortLevel: false,' 'showEffortLevel: true,' \
      --replace-fail 'sevenDayThreshold: 80,' 'sevenDayThreshold: 0,'
    makeBinaryWrapper ${lib.getExe nodejs_24} $out/bin/claude-hud \
      --add-flags $out/share/claude-hud/hud.mjs
    runHook postInstall
  '';

  meta = {
    description = "Status line for Claude Code: model, context and rate limits";
    homepage = "https://github.com/jarrodwatts/claude-hud";
    license = lib.licenses.mit;
    mainProgram = "claude-hud";
  };
}
