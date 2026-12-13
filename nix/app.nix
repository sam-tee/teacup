# One app out of the shared build: its bundle and its CLI link.
{
  runCommand,
  apps,
  name,
  cli,
}:
runCommand "${cli}-${apps.version}" {
  inherit (apps) version;
  passthru.appName = name;
  meta =
    apps.meta
    // {
      description = "${name}.app from teacup";
      mainProgram = cli;
    };
} ''
  mkdir -p "$out/Applications" "$out/bin"
  # A copy, not a symlink: the install script copies the bundle with `cp -R`, which would copy
  # a top-level symlink as a symlink.
  cp -R "${apps}/Applications/${name}.app" "$out/Applications/"
  ln -s "$out/Applications/${name}.app/Contents/MacOS/${name}" "$out/bin/${cli}"
''
