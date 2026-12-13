# The spike programs as one binary, `spike`. Built by `nix flake check` only so they keep
# compiling until they're deleted.
{
  lib,
  swiftPackages,
  swift,
  swiftpm,
  apple-sdk_27,
}:
swiftPackages.stdenv.mkDerivation {
  pname = "teacup-spikes";
  version = "0";

  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [./Package.swift ./Sources];
  };

  nativeBuildInputs = [swift swiftpm];
  buildInputs = [apple-sdk_27];

  installPhase = ''
    runHook preInstall
    install -Dm755 "$(swiftpmBinPath)/spike" "$out/bin/spike"
    runHook postInstall
  '';

  meta = {
    description = "teacup step 1 spike programs";
    mainProgram = "spike";
    platforms = ["aarch64-darwin"];
  };
}
