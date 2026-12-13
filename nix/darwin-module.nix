# nix-darwin module, outline (roadmap step 1). Typed settings, a build-time `config check`
# and the rest arrive with the config in step 2.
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

  configFile = toml.generate "teacup-config.toml" cfg.settings;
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

    settings = mkOption {
      inherit (toml) type;
      default = {};
      example = literalExpression ''
        {
          keys.super = "ctrl-cmd";
          wm.width_presets = ["1/2"];
        }
      '';
      description = ''
        Written as TOML to `~/.config/teacup/config.toml` (a symlink into the store), shared by
        all three apps. Free-form for now: typed options with the apps' defaults, checked at
        build time, come with the config parser in roadmap step 2.
      '';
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
            TEACUP_CONFIG = "${configFile}";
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
