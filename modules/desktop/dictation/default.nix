{ inputs, ... }:
let
  handyFor =
    pkgs:
    inputs.handy.packages.${pkgs.stdenv.hostPlatform.system}.handy.overrideAttrs (old: {
      # bun2nix's hook replaces patchPhase and ignores `patches`, so apply the
      # patch by hand, before cargoSetupHook validates Cargo.lock.
      prePatch = (old.prePatch or "") + ''
        patch -p1 < ${./_handy/status-bus.patch}
      '';
      cargoDeps = pkgs.rustPlatform.importCargoLock {
        lockFile = ./_handy/Cargo.lock;
        allowBuiltinFetchGit = true;
      };
      # Since 26.11, cargoSetupHook makes libsqlite3-sys link the system SQLite
      # (LIBSQLITE3_SYS_USE_PKG_CONFIG=1) instead of rusqlite's bundled copy.
      buildInputs = old.buildInputs ++ [ pkgs.sqlite ];
    });
  modelFile = "parakeet-unified-en-0.6b-Q8_0.gguf";
  modelId = "handy-computer/parakeet-unified-en-0.6b-gguf/${modelFile}";
in
{
  # Handy dictation: hold/toggle right Ctrl to dictate into the focused window, with
  # a top bar capsule showing its state. The host provides ydotool and input access
  # (my.dictation.enable); each user who opts in
  # (home-manager.users.<name>.my.dictation.enable) gets the Handy service, model
  # and GNOME extension.
  #
  # Security trade-off. The groups given to opted-in users grant, to EVERY process
  # of that user:
  #  - input: reading all keyboard input (a keylogger).
  #  - uinput and ydotool: injecting arbitrary keyboard and mouse input, including
  #    into root terminals and password prompts. This is the capability the
  #    RemoteDesktop portal normally gates behind a prompt.
  # handy-keys' blocking grab swallows Right Ctrl system-wide, so it no longer works
  # as Ctrl in apps, and Escape is swallowed while recording.
  #
  # The bus State holds the last outcome (done/error/cancelled) until the next take.
  # Groups apply from the next login: the service waits (ConditionGroup) until the
  # session has them, instead of falling back to paths that raise the portal prompt.
  flake.modules.nixos.base =
    { config, lib, ... }:
    let
      users = lib.attrNames (lib.filterAttrs (_: hm: hm.my.dictation.enable) config.home-manager.users);
    in
    {
      options.my.dictation.enable = lib.mkEnableOption "Handy dictation prerequisites (ydotool, input group)";

      config = lib.mkIf config.my.dictation.enable {
        programs.ydotool.enable = true;
        # handy-keys needs a writable /dev/uinput.
        hardware.uinput.enable = true;

        users.users = lib.genAttrs users (_: {
          extraGroups = [
            "input"
            "uinput"
            config.programs.ydotool.group
          ];
        });
      };
    };

  flake.modules.homeManager.base =
    {
      config,
      lib,
      osConfig,
      pkgs,
      ...
    }:
    let
      cfg = config.my.dictation;
      handy = handyFor pkgs;
      capsule = pkgs.callPackage ./_capsule/package.nix { };

      sync = pkgs.writeShellApplication {
        name = "handy-settings-sync";
        runtimeInputs = [
          pkgs.jq
          pkgs.coreutils
        ];
        runtimeEnv.HANDY_SETTINGS_JQ = "${./_settings.jq}";
        text = builtins.readFile ./_settings-sync.sh;
      };

      # The shortcut binding itself is set by _settings.jq.
      pinnedJson = pkgs.writeText "handy-pinned.json" (
        builtins.toJSON {
          keyboard_implementation = "handy_keys";
          shortcut_activation = "hold_or_toggle";
          typing_tool = "ydotool";
          overlay_style = "none";
          selected_model = modelId;
          auto_submit = false;
          autostart_enabled = false;
          start_hidden = true;
          show_tray_icon = false;
          update_checks_enabled = false;
          always_on_microphone = false;
          onboarding_completed = true;
        }
      );
    in
    {
      options.my.dictation.enable = lib.mkEnableOption "Handy dictation";

      config = lib.mkIf (cfg.enable && osConfig.my.dictation.enable) {
        systemd.user.services.handy = {
          Unit = {
            Description = "Handy speech-to-text";
            After = [ "graphical-session.target" ];
            PartOf = [ "graphical-session.target" ];
            ConditionGroup = [
              "input"
              "uinput"
              osConfig.programs.ydotool.group
            ];
          };
          Service = {
            ExecStartPre = "${sync}/bin/handy-settings-sync ${pinnedJson}";
            ExecStart = "${handy}/bin/handy --start-hidden --no-tray";
            Restart = "on-failure";
            RestartSec = 5;
            # Deliberately minimal PATH. It must include `which`: Handy detects
            # ydotool and wl-copy by running it. Features that are off today would
            # also need wpctl/pactl (mute while recording), sh (hooks) and xdg-open.
            Environment = [
              "YDOTOOL_SOCKET=${osConfig.environment.variables.YDOTOOL_SOCKET}"
              "PATH=${
                lib.makeBinPath [
                  pkgs.wl-clipboard
                  pkgs.ydotool
                  pkgs.which
                ]
              }"
            ];
          };
          Install.WantedBy = [ "graphical-session.target" ];
        };

        home.file.".local/share/com.pais.handy/models/${modelFile}".source = pkgs.fetchurl {
          url = "https://huggingface.co/handy-computer/parakeet-unified-en-0.6b-gguf/resolve/7e948f21b7bdbac698d3318db9d350f1096f3b6c/${modelFile}";
          sha256 = "4b50b6dd862bf6e346929aaf4f5eaacec003bfa3f56462d6c874b41ef2f38795";
        };

        home.persistence."/persist".directories = [ ".local/share/com.pais.handy" ];

        programs.gnome-shell.extensions = lib.mkIf config.programs.gnome-shell.enable [
          { package = capsule; }
        ];
        dconf.settings."org/gnome/shell/extensions/dictation-capsule" =
          lib.mkIf config.programs.gnome-shell.enable
            {
              # Leftmost item on the right side of the top bar.
              follow-system-menu = false;
              position = 0;
            };
      };
    };

  perSystem =
    { pkgs, ... }:
    {
      packages.handy = handyFor pkgs;
    };
}
