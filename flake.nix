{
  description = "teacup: a scrolling tiling window manager and menubar utilities for macOS";

  # Unstable for a current Swift toolchain (6.x) and the macOS 27 SDK.
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = {
    self,
    nixpkgs,
  }: let
    # A macOS window manager: deliberately not the usual three systems (design 1).
    systems = ["aarch64-darwin"];
    forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});

    # The three apps (design 2.4): bundle name, CLI name and the suffix of their flake targets.
    appList = [
      {
        name = "Teacup";
        cli = "teacup";
        suffix = "";
      }
      {
        name = "TeaWM";
        cli = "tea-wm";
        suffix = "-wm";
      }
      {
        name = "TeaUtils";
        cli = "tea-utils";
        suffix = "-utils";
      }
    ];
  in {
    packages = forAllSystems (pkgs: let
      lib = pkgs.lib;
      all = pkgs.callPackage ./nix/package.nix {};
      app = a:
        pkgs.callPackage ./nix/app.nix {
          inherit (a) name cli;
          apps = all;
        };

      # Signing needs the login keychain, so it can't happen inside the nix build: these
      # wrappers run the scripts outside it. The whole scripts directory goes to the store so
      # the scripts can source common.sh next to them.
      script = kind: a:
        pkgs.writeShellApplication {
          name = "${a.cli}-${kind}";
          text = ''
            export TEACUP_APP=${app a}/Applications/${a.name}.app
            exec ${pkgs.bash}/bin/bash ${./scripts}/${kind}.sh "$@"
          '';
        };
    in
      {
        inherit all;
        default = app (builtins.head appList);
        # Throwaway test programs for roadmap step 1 (docs/spikes.md); not part of the apps.
        spikes = pkgs.callPackage ./spikes/package.nix {};
      }
      // lib.listToAttrs (lib.concatMap (a: [
          (lib.nameValuePair a.cli (app a))
          (lib.nameValuePair "install${a.suffix}" (script "install" a))
          (lib.nameValuePair "dev${a.suffix}" (script "dev" a))
        ])
        appList));

    apps = forAllSystems (pkgs: let
      lib = pkgs.lib;
      p = self.packages.${pkgs.stdenv.hostPlatform.system};
      run = pkg: bin: {
        type = "app";
        program = "${pkg}/bin/${bin}";
      };
    in
      {
        # `nix run . -- <command>` runs the teacup CLI, which talks to the running Teacup.app.
        default = run p.teacup "teacup";
      }
      // lib.listToAttrs (lib.concatMap (a: [
          # `nix run .#tea-wm -- status` and so on, for the split apps.
          (lib.nameValuePair a.cli (run p.${a.cli} a.cli))
          # Sign and install to ~/Applications, link the CLI, start it.
          (lib.nameValuePair "install${a.suffix}" (run p."install${a.suffix}" "${a.cli}-install"))
          # `nix run .#dev [-- CONFIG]`: signed "<App> Dev.app" against ./dev-config.toml.
          (lib.nameValuePair "dev${a.suffix}" (run p."dev${a.suffix}" "${a.cli}-dev"))
        ])
        appList));

    devShells = forAllSystems (pkgs: {
      default = pkgs.mkShell.override {stdenv = pkgs.swiftPackages.stdenv;} {
        packages = [
          pkgs.swift
          pkgs.swiftpm
          pkgs.apple-sdk_27
          pkgs.alejandra
          pkgs.shellcheck
        ];
      };
    });

    # `nix flake check` builds (and so tests) every app, and lints the scripts.
    checks = forAllSystems (pkgs: let
      p = self.packages.${pkgs.stdenv.hostPlatform.system};
    in {
      inherit (p) all teacup tea-wm tea-utils spikes;
      shellcheck = pkgs.runCommand "teacup-shellcheck" {nativeBuildInputs = [pkgs.shellcheck];} ''
        cd ${./.}
        shellcheck -x scripts/*.sh
        touch $out
      '';
    });

    # nix-darwin: `services.teacup = { enable = true; ... };`
    darwinModules = rec {
      teacup = import ./nix/darwin-module.nix {inherit self;};
      default = teacup;
    };

    formatter = forAllSystems (pkgs: pkgs.alejandra);
  };
}
