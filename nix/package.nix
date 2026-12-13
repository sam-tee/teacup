# All three apps from one SwiftPM build, so the tests run once. nix/app.nix picks one out.
{
  lib,
  swiftPackages,
  swift,
  swiftpm,
  apple-sdk_27,
}:
swiftPackages.stdenv.mkDerivation {
  pname = "teacup-apps";
  version = "0.1.0";

  src = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      ../Package.swift
      ../Sources
      ../Tests
      ../Resources
      ../scripts/bundle.sh
      ../scripts/check-imports.sh
      # TeaWMTests checks the dev run's config (the user's real setup) stays valid.
      ../dev-config.toml
    ];
  };

  nativeBuildInputs = [swift swiftpm];
  buildInputs = [apple-sdk_27];

  # An import of a package target that isn't a declared dependency is an error, not a
  # warning, so TeaWM can't reach TeaUtils (or the reverse) by accident.
  swiftpmFlags = ["--explicit-target-dependency-import-check" "error"];

  # What SwiftPM can't check: system frameworks in TeaWMCore, SwiftUI anywhere.
  preBuild = ''
    bash scripts/check-imports.sh "$PWD"
  '';

  doCheck = true;

  installPhase = ''
    runHook preInstall
    bin="$(swiftpmBinPath)"
    bash scripts/bundle.sh "$bin/Teacup" "$out/Applications" Teacup party.samtee.Teacup "$version"
    bash scripts/bundle.sh "$bin/TeaWMApp" "$out/Applications" TeaWM party.samtee.TeaWM "$version"
    bash scripts/bundle.sh "$bin/TeaUtilsApp" "$out/Applications" TeaUtils party.samtee.TeaUtils "$version"
    mkdir -p "$out/bin"
    # Invoked by its CLI name, the binary acts as the CLI client.
    ln -s "$out/Applications/Teacup.app/Contents/MacOS/Teacup" "$out/bin/teacup"
    ln -s "$out/Applications/TeaWM.app/Contents/MacOS/TeaWM" "$out/bin/tea-wm"
    ln -s "$out/Applications/TeaUtils.app/Contents/MacOS/TeaUtils" "$out/bin/tea-utils"
    runHook postInstall
  '';

  meta = {
    description = "teacup: scrolling tiling window manager and menubar utilities (all three apps)";
    mainProgram = "teacup";
    platforms = ["aarch64-darwin"];
  };
}
