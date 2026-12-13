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

  # Fails the rebuild on anything the app would report as a problem (a bad combo, an unknown
  # key, two bindings on the same keys), as mac-utils' module does. Each chosen app checks
  # it, since each reads the sections of the modules it contains. The CLI needs no running
  # app for this.
  checkedConfig =
    pkgs.runCommand "teacup-config.toml" {
      raw = toml.generate "teacup-config-unchecked.toml" cfg.settings;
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
      description = "Run the utilities (TeaUtils): clipboard history, Caps Lock tap-hold and the rest.";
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
          wm.width_presets = ["1/2"];
        }
      '';
      description = ''
        Written as TOML to `~/.config/teacup/config.toml` (a symlink into the store), shared by
        all three apps, which reload it on every rebuild. Option names match the TOML keys.
        TeaKit's sections are typed; the modules' sections (`wm`, `clipboard`, `caps_lock`
        and so on) are free-form until the modules are built. Either way the generated file
        is checked with `config check` at build time, so a bad combo fails the rebuild.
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
