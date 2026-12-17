# nix-darwin module: picks the app(s) from the enabled modules, installs them signed on
# activation, and writes the config, typed for TeaKit's sections and checked at build time.
{self}: {
  config,
  lib,
  pkgs,
  ...
}: let
  inherit (lib) mkEnableOption mkIf mkOption literalExpression optional optionalAttrs types;

  cfg = config.services.teacup;
  toml = pkgs.formats.toml {};
  home = let
    declared = config.users.users.${cfg.user}.home or null;
  in
    if declared != null
    then declared
    else "/Users/${cfg.user}";

  packages = self.packages.${pkgs.stdenv.hostPlatform.system};

  # Which app(s) to install (design 2.4): both modules give the combined Teacup.app unless
  # `split` asks for the two separate apps.
  teacup = {
    name = "Teacup";
    cli = "teacup";
    package = packages.teacup;
  };
  teaWM = {
    name = "TeaWM";
    cli = "tea-wm";
    package = packages.tea-wm;
  };
  teaUtils = {
    name = "TeaUtils";
    cli = "tea-utils";
    package = packages.tea-utils;
  };
  allApps = [teacup teaWM teaUtils];
  selected =
    if cfg.wm.enable && cfg.utils.enable && !cfg.split
    then [teacup]
    else optional cfg.wm.enable teaWM ++ optional cfg.utils.enable teaUtils;
  unselected = lib.filter (a: !(lib.elem a.name (map (s: s.name) selected))) allApps;

  appPath = a: "${home}/Applications/${a.name}.app";

  # Only the CLIs go on PATH: putting the packages in systemPackages would also link their
  # unsigned apps into /Applications/Nix Apps, which lack the permission grants.
  cli = a:
    pkgs.runCommand "${a.cli}-cli-${a.package.version}" {meta.mainProgram = a.cli;} ''
      mkdir -p $out/bin
      ln -s ${a.package}/Applications/${a.name}.app/Contents/MacOS/${a.name} $out/bin/${a.cli}
    '';

  # `[[wm.rules]]` entries (design 3.6). Every condition set must match; later rules override
  # earlier ones field by field.
  ruleType = types.submodule {
    options = let
      opt = type: description:
        mkOption {
          type = types.nullOr type;
          default = null;
          inherit description;
        };
    in {
      bundle = opt types.str "Exact bundle ID, e.g. `com.mitchellh.ghostty`.";
      title = opt types.str "Regular expression searched for anywhere in the window title.";
      subrole = opt types.str "AX subrole, e.g. `AXDialog`. Unset matches standard windows only; naming one is the only way to manage a non-standard window.";
      layout = opt (types.enum ["tile" "float"]) "Tile or float the window, overriding the automatic choice.";
      sticky = opt types.bool "Show the window on every workspace (it floats).";
      workspace = opt (types.ints.between 1 9) "Home workspace, applied once per window.";
      native_fullscreen = opt (types.enum ["placeholder" "ignore"]) "Keep an empty column while the window is in native fullscreen, or let it leave the strip.";
    };
  };

  # A display in `[wm.pins]`: one of the aliases, or a display UUID.
  displayType =
    types.either (types.enum ["main" "built-in" "external"]) (types.strMatching
      "[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}");

  wmType = types.submodule {
    options = {
      enabled = mkOption {
        type = types.bool;
        default = true;
        description = "Manage windows. Off, the app runs without touching them.";
      };
      new_column_width = mkOption {
        type = types.str;
        default = "auto";
        example = "1/2";
        description = ''
          `"auto"`: one column is full width, two are half each, later ones open at half. A
          fraction (`"1/2"`, `"0.5"`) gives every new column that width and resizes nothing.
        '';
      };
      width_presets = mkOption {
        type = types.listOf types.str;
        default = ["1/3" "1/2" "2/3"];
        example = ["1/2"];
        description = "Widths `super-r` steps through, as fractions of the screen.";
      };
      gaps = mkOption {
        type = types.number;
        default = 0;
        description = "Points between columns and between stacked windows.";
      };
      outer_padding = mkOption {
        type = types.number;
        default = 0;
        description = "Points around the strip.";
      };
      focus_follows_mouse = mkOption {
        type = types.bool;
        default = true;
        description = "Focus the window under the pointer once it has rested there for `hover_delay`.";
      };
      hover_delay = mkOption {
        type = types.number;
        default = 0.12;
        description = "Seconds the pointer rests over a window before hover focuses it.";
      };
      mouse_follows_focus = mkOption {
        type = types.enum ["off" "lazy" "always"];
        default = "lazy";
        description = "Move the pointer to a window focused by key or swipe: never, only if it's outside, or always.";
      };
      follow_moved_window = mkOption {
        type = types.bool;
        default = true;
        description = "`move-to-workspace` takes you along.";
      };
      picture_in_picture_rule = mkOption {
        type = types.bool;
        default = true;
        description = "The built-in rule that floats picture-in-picture windows on every workspace.";
      };
      bitwarden_passkey_rule = mkOption {
        type = types.bool;
        default = true;
        description = "The built-in rule that floats Bitwarden passkey windows opened by the browser extension.";
      };
      parking_sliver = mkOption {
        type = types.nullOr types.number;
        default = null;
        description = "Points of a parked or off-screen window left on screen (app default 1; macOS needs at least 1).";
      };
      close_activation_window = mkOption {
        type = types.nullOr types.number;
        default = null;
        description = "Seconds after a window closes in which an app activation counts as macOS's doing (app default 0.3).";
      };
      quit_activation_window = mkOption {
        type = types.nullOr types.number;
        default = null;
        description = "The same, when the close left the workspace empty and no key was pressed or click made since, as when an app is slow to quit (app default 1.5; 0 turns it off).";
      };
      swipe = {
        fingers = mkOption {
          type = types.ints.between 3 5;
          default = 3;
          description = "Fingers for the workspace and focus swipes.";
        };
        direction = mkOption {
          type = types.enum ["natural" "reversed"];
          default = "natural";
          description = "`natural`: fingers moving left focus the column to the right. `reversed` flips left and right.";
        };
        skip_empty = mkOption {
          type = types.bool;
          default = true;
          description = "`workspace-next` and `workspace-prev` skip empty workspaces.";
        };
        wrap = mkOption {
          type = types.bool;
          default = false;
          description = "`workspace-next` after 9 goes to 1, and back.";
        };
        preview = mkOption {
          type = types.bool;
          default = true;
          description = "While a swipe is under way, show where it will land in a small overlay on the focused display: the strip as a mini-map for sideways swipes, the workspaces for up and down. Drawn from the layout alone, so it needs no Screen Recording.";
        };
      };
      bindings = mkOption {
        type = types.attrsOf types.str;
        default = {};
        example = {
          ctrl-1 = "workspace 1";
          ctrl-shift-1 = "move-to-workspace 1";
          super-m = "none";
        };
        description = ''
          Key combos and WM commands (`focus left`, `workspace 3`, `toggle-float`…; see
          `tea-wm wm help`). An entry replaces the default binding on the same keys, and
          `"none"` removes one.
        '';
      };
      rules = mkOption {
        type = types.listOf ruleType;
        default = [];
        example = literalExpression ''
          [
            { bundle = "com.mitchellh.ghostty"; layout = "tile"; workspace = 3; }
            { bundle = "com.github.Electron"; title = "^T3 Code( \\(Beta\\))?$"; workspace = 4; }
          ]
        '';
        description = "Window rules, applied in order when a window first appears.";
      };
      # `[wm.pins]` (design 4.6): workspace number = display.
      pins = mkOption {
        type = types.submodule {
          options = lib.genAttrs (map toString (lib.range 1 9)) (n:
            mkOption {
              type = types.nullOr displayType;
              default = null;
              description = "The display workspace ${n} always shows on.";
            });
        };
        default = {};
        example = {
          "2" = "external";
          "5" = "37D8832A-2D66-02CA-B9F7-8F30A301B230";
        };
        description = ''
          Workspaces pinned to a display. A display is `"main"` (the one with the menu bar),
          `"built-in"`, `"external"` (the first display that isn't built in) or a display UUID
          as `tea-wm wm displays` prints it. A pinned workspace whose display isn't connected
          waits on the main display until it is.
        '';
      };
    };
  };

  # The utilities (roadmap step 6). Each utility's hotkey is `<name>.hotkey`, in its own
  # section; Caps Lock's `hold` defaults to `super` (built in as `ctrl-cmd-opt`).
  hotkeyOption = default: what:
    mkOption {
      type = types.str;
      inherit default;
      example = "super-shift-k";
      description = ''
        ${what} A TeaKit key binding, so it can't share keys with `keybinds`, another hotkey
        or the window manager's bindings (the build-time check says so). `""` for none.
      '';
    };

  clipboardType = types.submodule {
    options = {
      enabled = mkOption {
        type = types.bool;
        default = true;
        description = ''
          Clipboard history: record copies in `$XDG_DATA_HOME/teacup/clipboard/history.sqlite`
          (by default under `~/.local/share`; owner-only) and take the hotkey. Off, nothing is
          recorded.
        '';
      };
      hotkey = mkOption {
        type = types.str;
        default = "ctrl-shift-v";
        example = "super-v";
        description = ''
          Opens (or closes) the history popup. A TeaKit key binding, so it can't share keys
          with `keybinds` or the window manager's bindings. `""` for none.
        '';
      };
      history_size = mkOption {
        type = types.ints.between 1 100000;
        default = 200;
        description = "Unpinned items kept; the oldest go first. Pinned items don't count.";
      };
      poll_interval = mkOption {
        type = types.numbers.between 0.05 10;
        default = 0.5;
        description = "Seconds between clipboard checks.";
      };
      store_images = mkOption {
        type = types.bool;
        default = true;
        description = "Record copied images.";
      };
      store_files = mkOption {
        type = types.bool;
        default = true;
        description = "Record copied files (as file URLs).";
      };
      max_item_mb = mkOption {
        type = types.numbers.between 0.01 1024;
        default = 20;
        description = "Representations of a copy larger than this many MB are skipped.";
      };
      search_mode = mkOption {
        type = types.enum ["exact" "fuzzy" "regexp"];
        default = "exact";
        description = ''
          How the popup matches what you type: every word as a substring (`exact`), as an
          fzf-style subsequence ranked by match quality (`fuzzy`), or as a regular expression
          (`regexp`; a half-typed pattern falls back to exact).
        '';
      };
      ignore_apps = mkOption {
        type = types.listOf types.str;
        default = [];
        example = ["com.1password.1password"];
        description = "Bundle IDs of apps whose copies are never recorded.";
      };
      ignore_regex = mkOption {
        type = types.listOf types.str;
        default = [];
        example = ["^\\d{6}$"];
        description = "Text matching any of these regular expressions is never recorded. An invalid one fails the rebuild.";
      };
      ignore_types = mkOption {
        type = types.listOf types.str;
        default = [
          "com.agilebits.onepassword"
          "com.typeit4me.clipping"
          "de.petermaurer.TransientPasteboardType"
          "Pasteboard generator type"
          "net.antelle.keeweb"
        ];
        description = ''
          Pasteboard types that mark a copy as private (password managers and the like). The
          nspasteboard.org Transient, Concealed and AutoGenerated types are always ignored too.
        '';
      };
    };
  };

  capsLockType = types.submodule {
    options = {
      enabled = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Tap-hold Caps Lock: maps Caps Lock to F18 on every keyboard while the app runs and
          turns it into `tap` or `hold`. Needs Accessibility. Caps Lock itself stops toggling.
          Don't let another tool manage the same mapping.
        '';
      };
      tap = mkOption {
        type = types.str;
        default = "escape";
        example = "ctrl-space";
        description = "Key sent when Caps Lock is tapped, optionally with modifiers.";
      };
      hold = mkOption {
        type = types.str;
        default = "super";
        example = "ctrl-alt-cmd";
        description = "Modifiers held while Caps Lock is held: `super` (as `keys.super` defines it), or any of ctrl, alt (opt), shift and cmd joined by `-`.";
      };
      timeout_ms = mkOption {
        type = types.ints.between 10 5000;
        default = 200;
        description = ''
          Holding Caps Lock longer than this counts as a hold. Pressing another key first
          counts as a hold straight away.
        '';
      };
    };
  };

  scrollType = types.submodule {
    options.reverse_mouse = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Mouse wheels scroll the opposite way to macOS's Natural scrolling setting; trackpads and
        the Magic Mouse are left alone. The menu's switch overrides it until the app quits.
      '';
    };
  };

  cleanerType = types.submodule {
    options = {
      timeout = mkOption {
        type = types.ints.between 5 600;
        default = 60;
        description = "Seconds until the keyboard cleaner unlocks on its own.";
      };
      exit_hold = mkOption {
        type = types.numbers.between 0.5 30;
        default = 2;
        description = "Seconds to hold both ⌘ keys to unlock the keyboard cleaner.";
      };
      hotkey = hotkeyOption "" "Starts the keyboard cleaner.";
    };
  };

  colourType = types.submodule {
    options = {
      format = mkOption {
        type = types.enum ["hex" "rgb" "hsl" "json"];
        default = "hex";
        description = "What `colour` prints and copies without `--format`. The menu and the hotkey always copy hex.";
      };
      hotkey =
        hotkeyOption "ctrl-cmd-p" ''
          Opens (or closes) the colour picker (`super-p` when `keys.super` is `ctrl-cmd`). Needs Screen Recording, which is never
          asked for: add the app in System Settings › Privacy & Security › Screen & System
          Audio Recording.
        ''
        // {example = "super-shift-c";};
    };
  };

  suspendType = types.submodule {
    options = {
      prevent_display_sleep = mkOption {
        type = types.bool;
        default = true;
        description = "While sleep suspend is on, keep the display awake too, not only the Mac.";
      };
      hotkey = hotkeyOption "" "Switches sleep suspend on or off. It's off at every start.";
    };
  };

  # Fails the rebuild on anything the app would report as a problem (a bad combo, an unknown
  # key, two bindings on the same keys), so a broken config never reaches the app. Each
  # chosen app checks it, since each reads the sections of the modules it contains. The CLI
  # needs no running app for this.
  # Optional settings default to null, meaning "leave it out and use the app's default";
  # TOML has no null, so they go before the file is written. lib.filterAttrsRecursive doesn't
  # look inside lists, and [[wm.rules]] is a list.
  stripNulls = v:
    if builtins.isAttrs v
    then lib.mapAttrs (_: stripNulls) (lib.filterAttrs (_: x: x != null) v)
    else if builtins.isList v
    then map stripNulls v
    else v;

  # With the split pair, neither app sees the other's keys, so Teacup's CLI, which reads
  # both modules' sections, checks the file as well: a hotkey on a key the WM binds fails too.
  checkers = selected ++ optional (cfg.wm.enable && cfg.utils.enable && cfg.split) teacup;
  checkedConfig =
    pkgs.runCommand "teacup-config.toml" {
      raw = toml.generate "teacup-config-unchecked.toml" (stripNulls cfg.settings);
    } ''
      ${lib.concatMapStrings (a: ''
          ${a.package}/bin/${a.cli} config check "$raw"
        '')
        checkers}
      cp "$raw" $out
    '';
in {
  options.services.teacup = {
    enable = mkEnableOption "teacup, a scrolling tiling window manager and menubar utilities";

    wm.enable = mkOption {
      type = types.bool;
      default = true;
      description = "Run the window manager (TeaWM).";
    };

    utils.enable = mkOption {
      type = types.bool;
      default = true;
      description = "Run the utilities (TeaUtils): clipboard history, Caps Lock tap-hold, reverse mouse scroll, the keyboard cleaner, the colour picker and sleep suspend.";
    };

    split = mkOption {
      type = types.bool;
      default = false;
      description = ''
        With both modules on, install TeaWM.app and TeaUtils.app instead of the combined
        Teacup.app. Two processes, so a crash in one doesn't take the other down, at the cost
        of two Accessibility grants.
      '';
    };

    user = mkOption {
      type = types.nullOr types.str;
      default = config.system.primaryUser;
      defaultText = literalExpression "config.system.primaryUser";
      description = "User whose ~/Applications, config and login session teacup is set up for.";
    };

    signingIdentity = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "Apple Development: you@example.com (ABCDE12345)";
      description = ''
        codesign identity in the user's login keychain. `null` picks the first
        "Apple Development" identity. A stable identity keeps the Accessibility grant across
        rebuilds.
      '';
    };

    launchAtLogin = mkOption {
      type = types.bool;
      default = true;
      description = "Start the app(s) when the user logs in (launchd user agents).";
    };

    configFile = mkOption {
      type = types.path;
      readOnly = true;
      default = checkedConfig;
      defaultText = literalExpression "generated from settings and checked with `config check`";
      description = "The validated config.toml generated from `settings`.";
    };

    settings = mkOption {
      default = {};
      example = literalExpression ''
        {
          keys.super = "ctrl-cmd";
          keybinds.super-enter = "open -a Ghostty";
          wm = {
            width_presets = ["1/2"];
            bindings.ctrl-1 = "workspace 1";
            rules = [{bundle = "com.mitchellh.ghostty"; layout = "tile"; workspace = 3;}];
          };
          keybinds.super-t = '''open -a "T3 Code (Beta)"''';
          clipboard.search_mode = "fuzzy";
          caps_lock = {
            enabled = true;
            hold = "super";
          };
          colour.format = "hex";
        }
      '';
      description = ''
        Written as TOML to `~/.config/teacup/config.toml` (a symlink into the store), shared by
        all three apps, which reload it on every rebuild. Option names match the TOML keys.
        Every section is typed: TeaKit's (`keys`, `keybinds`), `wm`, and the utilities'
        (`clipboard`, `caps_lock`, `scroll`, `cleaner`, `colour`, `suspend`). The generated
        file is checked with `config check` at build time (with the split pair, by Teacup's
        CLI as well, which sees both modules' keys), so a bad combo, two bindings on the same
        keys or an invalid regular expression fails the rebuild.
      '';
      type = types.submodule {
        freeformType = toml.type;
        options = {
          keys.super = mkOption {
            type = types.str;
            default = "ctrl-alt-cmd";
            example = "ctrl-cmd";
            description = ''
              The modifiers `super` stands for in every key binding: any of ctrl, alt (or opt),
              shift and cmd, joined by `-`. Set once here even when TeaWM.app and TeaUtils.app
              run side by side.
            '';
          };
          wm = mkOption {
            type = wmType;
            default = {};
            description = "The window manager (`[wm]`, `[wm.swipe]`, `[wm.bindings]`, `[[wm.rules]]`).";
          };
          clipboard = mkOption {
            type = clipboardType;
            default = {};
            description = "Clipboard history (`[clipboard]`).";
          };
          caps_lock = mkOption {
            type = capsLockType;
            default = {};
            description = "Caps Lock tap-hold (`[caps_lock]`).";
          };
          scroll = mkOption {
            type = scrollType;
            default = {};
            description = "Reverse mouse scroll (`[scroll]`).";
          };
          cleaner = mkOption {
            type = cleanerType;
            default = {};
            description = "The keyboard cleaner (`[cleaner]`).";
          };
          colour = mkOption {
            type = colourType;
            default = {};
            description = "The colour picker (`[colour]`).";
          };
          suspend = mkOption {
            type = suspendType;
            default = {};
            description = "Sleep suspend (`[suspend]`).";
          };
          keybinds = mkOption {
            type = types.attrsOf types.str;
            default = {};
            example = {
              super-enter = "open -a Ghostty";
              super-t = ''open -a "T3 Code (Beta)"'';
            };
            description = ''
              Key combos that run a shell command (`/bin/sh -c`, not waited for; the output goes
              to the log). Names are AeroSpace-style combos such as `super-enter`, `ctrl-cmd-h`
              or `super-shift-1`. Teacup.app runs them, and so does TeaUtils.app; TeaWM.app
              runs them only while no TeaUtils.app is running, so the split pair runs each
              once.
            '';
          };
        };
      };
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.user != null;
        message = "services.teacup.user must be set (or system.primaryUser).";
      }
      {
        assertion = cfg.wm.enable || cfg.utils.enable;
        message = "services.teacup: enable at least one of wm.enable and utils.enable.";
      }
    ];

    environment.systemPackages = map cli selected;

    launchd.user.agents = lib.listToAttrs (map (a:
      lib.nameValuePair a.cli {
        serviceConfig = {
          ProgramArguments = ["/usr/bin/open" "-g" (appPath a)];
          RunAtLoad = true;
          ProcessType = "Interactive";
        };
      }) (lib.optionals cfg.launchAtLogin selected));

    # Signing needs the user's login keychain, so it can't happen in the nix build; run the
    # installer as the user, inside their GUI session so codesign and `open` work. Apps no
    # longer selected (say, after switching `split`) are quit first, or the no-double-running
    # rule would stop the new ones starting.
    system.activationScripts.postActivation.text = let
      user = lib.escapeShellArg cfg.user;
      asUser = "/bin/launchctl asuser \"$uid\" /usr/bin/sudo --user=${user} --set-home";
      install = a: let
        env =
          {
            TEACUP_APP = "${a.package}/Applications/${a.name}.app";
            TEACUP_CONFIG = "${cfg.configFile}";
            TEACUP_BIN_DIR = "";
            TEACUP_IF_CHANGED = "1";
          }
          // optionalAttrs (cfg.signingIdentity != null) {TEACUP_SIGN_IDENTITY = cfg.signingIdentity;};
        envArgs = lib.concatStringsSep " " (lib.mapAttrsToList (k: v: "${k}=${lib.escapeShellArg v}") env);
      in ''
        ${asUser} /usr/bin/env ${envArgs} ${pkgs.bash}/bin/bash ${../scripts}/install.sh \
          || echo "warning: ${a.name} install failed; run it again with darwin-rebuild once the problem is fixed" >&2
      '';
      quit = a: let
        bin = "${appPath a}/Contents/MacOS/${a.name}";
      in ''
        if [ -x ${lib.escapeShellArg bin} ]; then
          ${asUser} ${lib.escapeShellArg bin} quit >/dev/null 2>&1 || true
          for _ in $(seq 1 50); do
            /usr/bin/pgrep -f ${lib.escapeShellArg "^${bin}( |$)"} >/dev/null || break
            sleep 0.1
          done
        fi
      '';
    in ''
      echo "setting up teacup (${lib.concatMapStringsSep ", " (a: a.name) selected}) for ${cfg.user}..." >&2
      uid=$(/usr/bin/id -u ${user})
      ${lib.concatMapStrings quit unselected}
      ${lib.concatMapStrings install selected}
    '';
  };
}
