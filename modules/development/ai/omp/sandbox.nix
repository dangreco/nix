{ inputs, ... }:
{
  # `omp` runs the upstream binary (my.omp.binary) inside an agent-sandbox.nix
  # bubblewrap jail; `omp-host` (./default.nix) runs it unsandboxed. The host-side
  # front (_sandbox/front.sh) applies the launch-directory rules and prepares a
  # private run dir per launch; the host helper (_hostd) runs a few allowlisted
  # commands the jail can't, after confirmation on the host. See README "Sandbox".
  flake.modules.homeManager.base =
    {
      config,
      lib,
      osConfig,
      pkgs,
      ...
    }:
    let
      cfg = config.my.omp.sandbox;
      b = cfg.bridges;
      active = config.my.omp.enable && osConfig.my.omp.enable;
      inherit (inputs.agent-sandbox.lib.${pkgs.stdenv.hostPlatform.system}) mkSandbox;
      nixLd = osConfig.programs.nix-ld.enable;

      # omp configuration the agent could use to change later (host) sessions:
      # read-only inside the jail. Missing ones are created empty on the host first
      # (an empty file is the same as none for each of these), so the jail can't
      # create them either.
      agentFiles = {
        "config.yml" = "empty";
        "models.yml" = "empty";
        "mcp.json" = "json";
        "lsp.json" = "json";
        ".env" = "empty";
        "config.local.yml" = "empty";
        "models.local.yml" = "empty";
        "routing.local.yml" = "empty";
        "AGENTS.md" = "empty";
        "RULES.md" = "empty";
        "SYSTEM.md" = "empty";
        "APPEND_SYSTEM.md" = "empty";
        "PERSONALITY.md" = "empty";
      };
      # Protected only when present: an empty file would change behaviour (an empty
      # system prompt template, title prompt or watchdog section), so these are never
      # created and the jail can create them while they don't exist.
      optionalAgentFiles = {
        OMP_JAIL_P_KEYBINDINGS = "keybindings.yml";
        OMP_JAIL_P_SECRETS = "secrets.yml";
        OMP_JAIL_P_SYSTEM_TEMPLATE = "SYSTEM_TEMPLATE.md";
        OMP_JAIL_P_TITLE_SYSTEM = "TITLE_SYSTEM.md";
        OMP_JAIL_P_WATCHDOG = "WATCHDOG.md";
      };
      agentDirs = [
        "extensions"
        "hooks"
        "rules"
        "skills"
        "managed-skills"
        "agents"
        "commands"
        "prompts"
        "tools"
        "model-instructions"
        "themes"
      ];
      # Other host files bound only when they exist.
      optionalFiles = {
        OMP_JAIL_P_INSTALL_ID = ".omp/install-id";
        OMP_JAIL_P_GIT_CONFIG = ".config/git/config";
        OMP_JAIL_P_GIT_CONFIG_LOCAL = ".config/git/config.local";
      }
      // lib.mapAttrs (_: f: ".omp/agent/${f}") optionalAgentFiles;

      # Read-write state, relative to $HOME (created on the host if missing). Not
      # ~/.omp/run: unbound, the jail's omp daemon and its services live on the
      # jail's private home and end with it.
      rwHomeDirs = [
        ".omp/agent"
        ".omp/cache"
        ".omp/logs"
        ".omp/natives"
        ".omp/webcache"
        ".omp/browser-profiles"
        ".omp/puppeteer"
        ".omp/reports"
        ".omp/debug"
        ".omp/ssh-control"
        ".omp/update"
        ".omp/wt"
        ".cache/nix"
        ".cache/uv"
        ".cache/pip"
        ".cache/prek"
        ".cache/pre-commit"
        ".config/nix"
        ".local/share/nix"
        ".npm"
        ".bun/install/cache"
        ".cargo/registry"
        "go/pkg/mod"
      ];
      roHomeDirs = [
        ".config/direnv"
        ".local/share/direnv"
      ]
      ++ map (d: ".omp/agent/${d}") agentDirs;
      # Declared paths must exist at launch: extra directories under $HOME are
      # created on the host first.
      extraHomeDirs = map (lib.removePrefix "$HOME/") (
        lib.filter (lib.hasPrefix "$HOME/") (cfg.extraRwDirs ++ cfg.extraRoDirs)
      );

      etc = osConfig.environment.etc;
      etcFiles = map (n: "/etc/${n}") (
        lib.filter (n: etc ? ${n} && etc.${n}.enable) [
          "nix/nix.conf"
          "nix/registry.json"
          "ssh/ssh_config"
          "ssh/ssh_known_hosts"
          "gitconfig"
          "localtime"
          "xdg/worktrunk/config.toml"
        ]
      );

      forwardVars = [
        "TERM"
        "COLORTERM"
        "TERM_PROGRAM"
        "TERM_PROGRAM_VERSION"
        "TERMINFO_DIRS"
        "KITTY_WINDOW_ID"
        "VTE_VERSION"
        "WEZTERM_PANE"
        "GHOSTTY_RESOURCES_DIR"
        "LANG"
        "LC_ALL"
        "EDITOR"
        "USER"
        "LOGNAME"
      ]
      ++ lib.optionals nixLd [
        "NIX_LD"
        "NIX_LD_LIBRARY_PATH"
      ]
      ++ lib.optionals b.herdr [
        "HERDR_ENV"
        "HERDR_PANE_ID"
      ];

      bridgeNames =
        lib.optional b.herdr "herdr"
        ++ lib.optional b.onepassword "onepassword"
        ++ lib.optional b.gh "gh"
        ++ lib.optional b.ssh "ssh"
        ++ lib.optional b.notifications "notifications"
        ++ lib.optional b.hostHelper "hosthelper"
        ++ lib.optional (cfg.gitCredentialsFile != null) "gitcredentials";

      bridgeEnv =
        lib.optionalAttrs b.herdr { HERDR_SOCKET_PATH = "$OMP_JAIL_HERDR_SOCKET"; }
        // lib.optionalAttrs b.onepassword { SSH_AUTH_SOCK = "$OMP_JAIL_1PASSWORD_SOCKET"; }
        // lib.optionalAttrs b.gh { GH_CONFIG_DIR = "$OMP_JAIL_GH_CONFIG"; }
        // lib.optionalAttrs b.notifications { DBUS_SESSION_BUS_ADDRESS = "$OMP_JAIL_DBUS_ADDRESS"; }
        // lib.optionalAttrs b.hostHelper { OMP_HOSTD_SOCKET = "$OMP_JAIL_HOSTD_SOCKET"; }
        # Index 0 restates agent-sandbox's own user.useConfigOnly; 1 adds the
        # credentials file at its resolved (bound) path.
        // lib.optionalAttrs (cfg.gitCredentialsFile != null) {
          GIT_CONFIG_COUNT = "2";
          GIT_CONFIG_KEY_0 = "user.useConfigOnly";
          GIT_CONFIG_VALUE_0 = "true";
          GIT_CONFIG_KEY_1 = "include.path";
          GIT_CONFIG_VALUE_1 = "$OMP_JAIL_GIT_CREDENTIALS";
        };

      # Settings only for jailed processes: the binary and config.yml are read-only.
      overlay = pkgs.writeText "omp-jail-settings.yml" (
        builtins.toJSON {
          update.auto = false;
          modelRoleStorage = "session";
        }
      );

      # Executables are the system's own (root-owned) paths: never a PATH lookup,
      # since the user's PATH may hold workspace directories the jail can write.
      sysBin = "/run/current-system/sw/bin";
      policy = pkgs.writeText "omp-hostd-policy.json" (
        builtins.toJSON {
          run0 = "${sysBin}/run0";
          templates = [
            {
              name = "nixos-rebuild-root";
              root = true;
              exe = "${sysBin}/nixos-rebuild";
              argv = [
                { lit = "nixos-rebuild"; }
                {
                  oneOf = [
                    "switch"
                    "boot"
                    "test"
                  ];
                }
                { lit = "--flake"; }
                { flakeRef = true; }
              ];
              rest = false;
            }
            {
              name = "nixos-rebuild-build";
              root = false;
              exe = "${sysBin}/nixos-rebuild";
              argv = [
                { lit = "nixos-rebuild"; }
                { lit = "build"; }
                { lit = "--flake"; }
                { flakeRef = true; }
              ];
              rest = false;
            }
            {
              name = "flatpak-run";
              root = false;
              exe = "${sysBin}/flatpak";
              argv = [
                { lit = "flatpak"; }
                { lit = "run"; }
                { oneOf = cfg.hostHelper.flatpakApps; }
              ];
              rest = true;
            }
          ];
        }
      );

      # A fixed PATH (system paths only) for the helper and what it runs; the
      # launching shell's PATH may hold workspace directories.
      hostd = pkgs.writeShellApplication {
        name = "omp-hostd";
        text = ''
          export PATH=${
            lib.makeBinPath [
              pkgs.bun
              pkgs.zenity
            ]
          }:/run/wrappers/bin:${sysBin}
          exec bun ${./_hostd}/hostd.mjs --policy ${policy} "$@"
        '';
      };

      # ~/.ssh/config is a store symlink, owned by root, which the jail's user
      # namespace shows as `nobody`, so ssh refuses it; the front copies it into the
      # run dir and this `ssh`, first on the jail's PATH, reads the copy.
      sshWrapper = pkgs.writeShellScriptBin "ssh" ''
        exec ${osConfig.programs.ssh.package}/bin/ssh -F "$OMP_JAIL_RUN/ssh_config" "$@"
      '';

      hostRun = pkgs.writeShellApplication {
        name = "host-run";
        runtimeInputs = [ pkgs.bun ];
        text = ''
          exec bun ${./_hostd}/host-run.mjs "$@"
        '';
      };

      # Entry inside the jail: drops forwarded variables that came through empty
      # and bridge variables that point at a placeholder, then runs the target.
      # Not GIT_CONFIG_*: unsetting one value of the set makes git refuse to run,
      # while including the empty placeholder file is harmless.
      clearable = forwardVars ++ lib.filter (v: !lib.hasPrefix "GIT_CONFIG_" v) (lib.attrNames bridgeEnv);
      mkEntry =
        name: target:
        pkgs.writeShellScriptBin name ''
          for v in ${toString clearable}; do
            case "''${!v-}" in
              "" | "$OMP_JAIL_RUN/none" | "unix:path=$OMP_JAIL_RUN/none" | "$OMP_JAIL_RUN/empty") unset "$v" ;;
            esac
          done
          exec ${target} "$@"
        '';

      mkJail =
        outName: entry:
        mkSandbox {
          pkg = entry;
          binName = entry.meta.mainProgram;
          inherit outName;
          allowedPackages =
            lib.optional b.ssh sshWrapper
            ++ osConfig.environment.systemPackages
            ++ cfg.extraAllowedPackages
            ++ [
              hostRun
              pkgs.libnotify
              pkgs.glib.bin
            ];
          allowNix = true;
          allowUnixSockets = true;
          allowHeadlessBrowsers = [ "chromium" ];
          inherit (cfg) allowedHostPorts publishedPorts;
          rwDirs = map (d: "$HOME/${d}") rwHomeDirs ++ cfg.extraRwDirs;
          roDirs =
            map (d: "$HOME/${d}") roHomeDirs
            ++ [ "$OMP_JAIL_RUN" ]
            ++ lib.optional b.ssh "$OMP_JAIL_SSH_DIR"
            ++ lib.optional b.gh "$OMP_JAIL_GH_CONFIG"
            ++ cfg.extraRoDirs;
          roFiles =
            map (f: "$HOME/.omp/agent/${f}") (lib.attrNames agentFiles)
            ++ map (v: "\$${v}") (lib.attrNames optionalFiles)
            ++ [
              "$HOME/.local/share/omp/bin/omp"
              # Plants the /run/current-system symlink (into the store, all of which
              # is visible), so NIX_LD*, op-ssh-sign and other system paths resolve.
              "/run/current-system/nixos-version"
            ]
            ++ lib.optional nixLd "/lib64/ld-linux-x86-64.so.2"
            ++ etcFiles
            ++ lib.optional b.herdr "$OMP_JAIL_HERDR_SOCKET"
            ++ lib.optional b.onepassword "$OMP_JAIL_1PASSWORD_SOCKET"
            ++ lib.optional (cfg.gitCredentialsFile != null) "$OMP_JAIL_GIT_CREDENTIALS"
            ++ cfg.extraRoFiles;
          # The whole store is visible (allowNix), so the store-symlink scan finds
          # nothing it needs to bind; skip the big trees.
          symlinkScanExcludes = [
            "node_modules"
            ".git"
            ".direnv"
            ".venv"
            "target"
          ]
          ++ map (d: "$HOME/${d}") rwHomeDirs;
          env = {
            PI_CONFIG_FILES = "${overlay}";
            OMP_JAIL_RUN = "$OMP_JAIL_RUN";
          }
          // lib.genAttrs forwardVars (v: "\$${v}")
          // bridgeEnv
          // cfg.extraEnv;
        };

      ompEntry = mkEntry "omp" (lib.escapeShellArg config.my.omp.binary);
      shellEntry = mkEntry "bash" "${pkgs.bashInteractive}/bin/bash";

      mkFront =
        name: jail:
        pkgs.writeShellApplication {
          inherit name;
          runtimeInputs = with pkgs; [
            coreutils
            git
            util-linux
          ];
          text = ''
            export OMP_FRONT_NAME=${name}
            export OMP_FRONT_JAIL=${lib.getExe jail}
            export OMP_FRONT_REAL=${lib.escapeShellArg config.my.omp.binary}
            export OMP_FRONT_HOME_DIRS=${
              lib.escapeShellArg (lib.concatLines (rwHomeDirs ++ roHomeDirs ++ extraHomeDirs))
            }
            export OMP_FRONT_HOME_FILES=${
              lib.escapeShellArg (
                lib.concatLines (lib.mapAttrsToList (f: kind: ".omp/agent/${f}\t${kind}") agentFiles)
              )
            }
            export OMP_FRONT_OPTIONAL_FILES=${
              lib.escapeShellArg (lib.concatLines (lib.mapAttrsToList (v: f: "${v}\t${f}") optionalFiles))
            }
            export OMP_FRONT_BRIDGES=${lib.escapeShellArg (toString bridgeNames)}
            export OMP_FRONT_HOSTD=${lib.getExe hostd}
            export OMP_FRONT_DBUS_PROXY=${lib.getExe pkgs.xdg-dbus-proxy}
            export OMP_FRONT_GIT_CREDENTIALS=${lib.escapeShellArg (toString cfg.gitCredentialsFile)}
            export OMP_FRONT_FORWARD_VARS=${lib.escapeShellArg (toString forwardVars)}
            exec ${pkgs.bash}/bin/bash ${./_sandbox/front.sh} "$@"
          '';
        };

      front = mkFront "omp" (mkJail "omp-jail" ompEntry);
      shell = mkFront "omp-jail-shell" (mkJail "omp-jail-shell" shellEntry);

      # With the sandbox off, `omp` is the binary itself.
      plain = pkgs.writeShellScriptBin "omp" ''
        exec ${lib.escapeShellArg config.my.omp.binary} "$@"
      '';

      bridge =
        description:
        lib.mkOption {
          type = lib.types.bool;
          default = true;
          inherit description;
        };
    in
    {
      options.my.omp.sandbox = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = ''
            Run `omp` inside an agent-sandbox.nix bubblewrap jail (`omp-host` stays
            unsandboxed). Applies with my.omp.enable and the host's my.omp.enable.
            Off: `omp` runs the binary directly.
          '';
        };

        extraRwDirs = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "Extra read-write directories (\"$HOME/...\" expands at launch; each must exist).";
        };
        extraRoDirs = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "Extra read-only directories (each must exist at launch).";
        };
        extraRoFiles = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "Extra read-only files (each must exist at launch).";
        };
        extraAllowedPackages = lib.mkOption {
          type = lib.types.listOf lib.types.package;
          default = [ ];
          description = "Packages on the jail's PATH besides the host's system packages.";
        };
        extraEnv = lib.mkOption {
          type = lib.types.attrsOf lib.types.str;
          default = { };
          description = ''
            Extra environment for the jail; values are shell expressions evaluated on
            the host at launch, and an unset variable they reference is fatal.
          '';
        };
        publishedPorts = lib.mkOption {
          type = lib.types.listOf lib.types.port;
          default = [
            3000
            4173
            5173
            33247
          ];
          description = "Ports forwarded from host 127.0.0.1 into the jail (dev servers opened in the host browser).";
        };
        allowedHostPorts = lib.mkOption {
          type = lib.types.nullOr (lib.types.listOf lib.types.port);
          default = null;
          description = ''
            Host-local TCP ports the jail can reach; null allows all. Accepted hole:
            every local service is reachable, including the FreeCAD MCP bridge on
            127.0.0.1:39280 (runs Python in the host FreeCAD process) and
            podman-published containers.
          '';
        };

        bridges = {
          herdr = bridge ''
            Bind the herdr socket ($HERDR_SOCKET_PATH) and forward HERDR_ENV/HERDR_PANE_ID,
            for herdr's agent-state integration. Accepted hole: the agent can drive herdr
            (open panes, so run commands on the host).
          '';
          onepassword = bridge ''
            Bind 1Password's SSH agent socket (SSH_AUTH_SOCK): commit signing and SSH.
            Accepted hole: any SSH key 1Password exposes can be used, each use gated by
            1Password's own prompt.
          '';
          gh = bridge ''
            Bind the gh config directory (GH_CONFIG_DIR, or ~/.config/gh) read-only.
            Accepted hole: its GitHub token is readable in the jail.
          '';
          ssh = bridge ''
            Bind ~/.ssh read-only. Accepted hole: private keys in it are readable in the
            jail (move them into 1Password and delete the files).
          '';
          hostHelper = bridge ''
            Start a host helper per launch: `host-run` in the jail asks it to run an
            allowlisted command on the host (nixos-rebuild of a workspace flake, flatpak
            run of hostHelper.flatpakApps), each confirmed in a host dialog, root ones
            also by polkit. Accepted hole: those commands run on the host, a switch runs
            agent-written configuration as root.
          '';
          notifications = bridge ''
            Desktop notifications through xdg-dbus-proxy, filtered to
            org.freedesktop.Notifications (never the raw session bus).
          '';
        };

        gitCredentialsFile = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = ''
            Git config file with push credentials, bound read-only at its resolved path
            and included through GIT_CONFIG_*. Accepted hole: readable in the jail.
          '';
        };

        hostHelper.flatpakApps = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [
            "com.orcaslicer.OrcaSlicer"
            "com.prusa3d.PrusaSlicer"
            "org.freecad.FreeCAD"
          ];
          description = "Flatpak app IDs `host-run flatpak run <id> [args...]` may start.";
        };

        package = lib.mkOption {
          type = lib.types.package;
          readOnly = true;
          default = front;
          description = "The sandboxed `omp` launcher.";
        };
        shell = lib.mkOption {
          type = lib.types.package;
          readOnly = true;
          default = shell;
          description = "`omp-jail-shell [args]`: bash in the same jail, for debugging and probes.";
        };
      };

      config = lib.mkIf active (
        lib.mkMerge [
          (lib.mkIf cfg.enable {
            home.packages = [
              front
              shell
            ];
            home.persistence."/persist".directories = [ ".local/state/agent-sandbox" ];
          })
          (lib.mkIf (!cfg.enable) { home.packages = [ plain ]; })
        ]
      );
    };
}
