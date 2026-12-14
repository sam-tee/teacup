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
    };
  };

  # The utilities built so far (roadmap step 6, first batch). Key names and defaults are
  # mac-utils', except `hold`, which defaults to `super` (mac-utils' `ctrl-cmd-opt` is the
  # built-in `super`).
  capsLockType = types.submodule {
    options = {
      enabled = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Tap-hold Caps Lock: maps Caps Lock to F18 on every keyboard while the app runs and
          turns it into `tap` or `hold`. Needs Accessibility. Caps Lock itself stops toggling.
          Stays off while mac-utils runs.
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
    };
  };

  # Fails the rebuild on anything the app would report as a problem (a bad combo, an unknown
  # key, two bindings on the same keys), as mac-utils' module does. Each chosen app checks
  # it, since each reads the sections of the modules it contains. The CLI needs no running
  # app for this.
  # Optional settings default to null, meaning "leave it out and use the app's default";
  # TOML has no null, so they go before the file is written. lib.filterAttrsRecursive doesn't
  # look inside lists, and [[wm.rules]] is a list.
  stripNulls = v:
    if builtins.isAttrs v
    then lib.mapAttrs (_: stripNulls) (lib.filterAttrs (_: x: x != null) v)
    else if builtins.isList v
    then map stripNulls v
    else v;

  checkedConfig =
    pkgs.runCommand "teacup-config.toml" {
      raw = toml.generate "teacup-config-unchecked.toml" (stripNulls cfg.settings);
    } ''
      ${lib.concatMapStrings (a: ''
          ${a.package}/bin/${a.cli} config check "$raw"
        '')
        selected}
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
      description = "Run the utilities (TeaUtils): Caps Lock tap-hold, reverse mouse scroll, the keyboard cleaner, and later clipboard history and the rest.";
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
          caps_lock = {
            enabled = true;
            hold = "super";
          };
        }
      '';
      description = ''
        Written as TOML to `~/.config/teacup/config.toml` (a symlink into the store), shared by
        all three apps, which reload it on every rebuild. Option names match the TOML keys.
        TeaKit's sections, `wm`, `caps_lock`, `scroll` and `cleaner` are typed; the
        utilities still to come (`clipboard`, `colour`, `suspend`) are free-form until they're
        built. Either way the generated file is checked with `config check` at build time, so
        a bad combo or an invalid regular expression fails the rebuild.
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
          keybinds = mkOption {
            type = types.attrsOf types.str;
            default = {};
            example = {
              super-enter = "open -a Ghostty";
              super-e = "open -na Ghostty --args -e yazi";
            };
            description = ''
              Key combos that run a shell command (`/bin/sh -c`, not waited for; the output goes
              to the log). Names are AeroSpace-style combos such as `super-enter`, `ctrl-cmd-h`
              or `super-shift-1`. Every app runs them, so set them for one app only if you run
              the split pair with different configs.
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
