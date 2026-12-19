# Herdr's Codex coordinator: a cheap Codex session that takes tasks and starts
# Claude or Codex workers for them through `hc` (herdr-core). Herdr and both
# CLIs come from the dev profile. Each role's model and effort follow the
# "Model routing" table in ai-brain's AGENTS.md; change both together.
{ lib, pkgs, ... }:
let
  # Settings go in as -c flags, not a `-p` profile file: Codex saves UI
  # decisions such as folder trust into the active profile, and a profile
  # from the Nix store is read-only. Without one they land in config.toml,
  # /model included: a model picked in a role becomes plain codex's default.
  # shortcut: Codex 0.177 marks -c deprecated; switch if an update drops it.
  # --no-daemon: a shared Codex daemon would give every session the first
  # terminal's identity and run its commands outside hc.
  # Repos such as homelab-infra keep their rules in CLAUDE.md only, which
  # Codex skips unless told; AGENTS.md still wins where a folder has both.
  codexRole =
    name: settings:
    pkgs.writeShellApplication {
      name = "codex-${name}";
      runtimeInputs = [ pkgs.codex ];
      # The instructions quote `hc` commands; they are text, not expansions.
      excludeShellChecks = [ "SC2016" ];
      text = ''
        exec codex --no-daemon ${
          lib.escapeShellArgs (
            lib.concatLists (
              lib.mapAttrsToList (key: value: [
                "-c"
                "${key}=${builtins.toJSON value}"
              ]) ({ project_doc_fallback_filenames = [ "CLAUDE.md" ]; } // settings)
            )
          )
        } "$@"
      '';
    };

  review = {
    model = "gpt-6.3-astra";
    model_reasoning_effort = "high";
  };

  # A worker role for `hc run <name> "<task>"`: hc starts `command` with sh
  # and sends the instructions and the task as the first message. The fish
  # alias that pins Claude's model does not apply there, so each command
  # names its own.
  template =
    name:
    {
      description,
      command,
      instructions,
    }:
    {
      name = "herdr-core/templates/${name}.md";
      value.text = ''
        ---
        name: ${name}
        description: ${description}
        command: ${command}
        ---
        ${builtins.readFile instructions}'';
    };

  claudeWorker = task: model: effort: {
    description = "${task} (${model}, ${effort})";
    command = "claude --model ${model} --effort ${effort}";
    instructions = ./worker.md;
  };
in
{
  home.packages = [
    (codexRole "coordinator" {
      model = "gpt-6.3-astra";
      model_reasoning_effort = "low";
      developer_instructions = builtins.readFile ./coordinator.md;
    })
    (codexRole "review" review)
    # The usage-limits mod finds the session of a Codex terminal with it.
    pkgs.lsof
  ];

  xdg.configFile =
    lib.listToAttrs [
      (template "claude-haiku" (
        claudeWorker "Classify a task, search, summarize, mechanical edits" "claude-haiku-5-5" "low"
      ))
      (template "claude-sonnet" (
        claudeWorker "Routine edits, PR text, small refactors" "claude-sonnet-5-5" "high"
      ))
      (template "claude-fable" (
        claudeWorker "Design, hard debugging, planning, long investigations, blast radius"
          "claude-fable-5-2"
          "xhigh"
      ))
      (template "codex-review" {
        description = "Review of a diff a Claude model wrote (${review.model}, ${review.model_reasoning_effort})";
        command = "codex-review";
        instructions = ./reviewer.md;
      })
    ]
    // {
      # Adds the coordinator to the agents in Herdr's "+" menu. Herdr only
      # reads this file; keys.json and settings.json are its own to rewrite
      # and stay unmanaged.
      "herdr-app/programs.json".text = builtins.toJSON {
        programs.coordinator = {
          name = "Coordinator";
          icon = "icons/codex.svg";
          run = [ "codex-coordinator" ];
        };
      };
    };

  # The usage-limits status bar. Herdr docks it into the shown layout the first
  # time it sees the mod; the layouts stay unmanaged.
  # shortcut: dropping this leaves the folder behind, remove it by hand.
  home.activation.herdrUsageLimits = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    run ${lib.getExe (pkgs.callPackage ../../../packages/herdr-usage-limits.nix { }).install}
  '';
}
