# teacup

A macOS menubar app made of two independent feature sets:

- **tea-wm:** a scrolling tiling window manager, with niri-style columns on a horizontal strip and fixed numbered workspaces.
- **utilities:** the tools from mac-utils: clipboard history, Caps Lock tap-hold, reverse mouse scroll, colour picker, sleep suspend and keyboard cleaner.

**Status:** roadmap step 1, the skeleton. The apps build, install signed, show a menubar item and answer `status` and `quit`. Neither module does anything yet. See [docs/design.md](docs/design.md) for what it will be and [docs/roadmap.md](docs/roadmap.md) for the order it's built in.

## The three apps

One repo builds three apps. Each is a thin executable that wires up a different set of modules.

| App | Modules | CLI | Bundle ID |
| --- | --- | --- | --- |
| `Teacup.app` | window manager + utilities | `teacup` | `party.samtee.Teacup` |
| `TeaWM.app` | window manager | `tea-wm` | `party.samtee.TeaWM` |
| `TeaUtils.app` | utilities | `tea-utils` | `party.samtee.TeaUtils` |

- **Side by side:** `TeaWM.app` and `TeaUtils.app` can run together, each with its own control socket and Accessibility grant.
- **No double running:** an app refuses to start if another running teacup app already provides one of its modules. So `Teacup.app` won't start next to either split app, and two copies of the same module never run at once. Dev builds count too.
  - **How it checks:** at launch it asks LaunchServices (`NSRunningApplication`) for every known teacup bundle ID, installed and `.dev`, and compares their modules with its own.
  - **Why not a lock:** a check by ID needs no shared lock file or socket between the apps, so a stale one can't block a start.
  - **When it refuses:** it logs the reason and exits. Started from a terminal, it prints the reason; otherwise it shows an alert, because an app started at login has nowhere else to say why it isn't there.

## Install

```sh
nix run .#install          # Teacup.app
nix run .#install-wm       # TeaWM.app
nix run .#install-utils    # TeaUtils.app
```

Each one builds the app with nix, then:

1. signs it with your first *Apple Development* identity (override with `TEACUP_SIGN_IDENTITY`);
2. installs it to `~/Applications/<App>.app`;
3. links the CLI to `~/.local/bin/<cli>` (`TEACUP_BIN_DIR` overrides it; set it to `""` to skip);
4. starts the app, unless another teacup app already provides the same module.

Signing with a stable identity at a fixed path lets macOS keep the Accessibility grant across rebuilds. That's why signing happens outside the nix build: the build can't reach the keychain.

`nix run . -- status` runs the `teacup` CLI straight from the nix store; `nix run .#tea-wm -- status` and `nix run .#tea-utils -- status` do the same for the split apps. The CLI never starts the app.

### nix-darwin

So far this is only an outline: settings are written out as-is, without types or checks.

```nix
# flake inputs
teacup.url = "git+ssh://forgejo@git.samtee.uk/Cuppa/teacup.git";

# darwin configuration
imports = [inputs.teacup.darwinModules.default];
services.teacup = {
  enable = true;
  # wm.enable = true;
  # utils.enable = true;
  # split = false;               # true: TeaWM.app + TeaUtils.app instead of Teacup.app
  # user = "sam";                # default: system.primaryUser
  # signingIdentity = "Apple Development: …";
  # launchAtLogin = true;
  settings = {};                 # written to ~/.config/teacup/config.toml
};
```

- **Which apps:** both modules on gives `Teacup.app`, and `split = true` gives the two separate apps. With one module off, you get that module's app.
- **Install:** activation runs the signed install for each chosen app, as `user`, in their login session. Apps no longer chosen are quit first.
- **CLI:** only the CLIs go on `PATH`.

## Permissions

Each app needs **Accessibility** (System Settings › Privacy & Security › Accessibility). The window manager uses it to move windows; the utilities use it for event taps.

- **Separate grants:** each app gets its own grant, and so does each dev build.
- **Checking:** `status` reports whether it's granted, and the menu offers *Grant Accessibility…* until it is.
- **Nothing to grant yet:** the modules are stubs, so the skeleton doesn't use the grant.

## CLI

```sh
teacup status    # app, bundle ID, modules, Accessibility yes/no, socket
teacup quit
teacup help
```

`tea-wm` and `tea-utils` accept the same commands. A command for a module the app doesn't contain fails and names the app that has it: `tea-utils wm` says to use `teacup` or `tea-wm`.

- **One binary:** each app is a single binary. Launched as the app, it runs the menubar app. Called by its CLI name, or with any arguments, it's a thin client that sends argv to the running app over a Unix socket.
- **Socket:** `$XDG_STATE_HOME/<cli>/ctl.sock` (default `~/.local/state/<cli>/ctl.sock`). Relative `XDG_*` values are ignored, as the spec says.
- **`--config FILE`:** goes before the command. It's accepted but not read yet; the config file, `~/.config/teacup/config.toml`, arrives in roadmap step 2.
- **Logs:** `log stream --predicate 'subsystem == "party.samtee.TeaWM"'`. The subsystem is the bundle ID, so dev builds log under `….dev`.

## Development

```sh
nix develop -c swift build                     # debug build
nix develop -c swift test --disable-xctest     # unit tests (Swift Testing)
nix build .#all                                # all three apps (runs the tests) in ./result
nix flake check                                # builds and tests everything, lints scripts
nix fmt .                                      # format nix files
nix run .#dev                                  # signed dev run of Teacup.app
nix run .#dev-wm                               # ... of TeaWM.app
nix run .#dev-utils                            # ... of TeaUtils.app
```

`nix run .#dev[-wm|-utils] [-- CONFIG]` is the signed dev run. It signs the chosen app with the same identity as `install`, and installs it as `~/Applications/<App> Dev.app`, with bundle ID `<id>.dev` and display name `<App> Dev`.

- **Grant:** its Accessibility grant is separate from the installed copy's and survives rebuilds.
- **Running:** it launches the app through LaunchServices and waits; the app's output comes back to the terminal. Launching through LaunchServices matters: a binary started straight from a shell is charged to the terminal app, and would use the terminal's grant instead of its own. Ctrl-C quits it.
- **Config and state:**
  - it passes `--config dev-config.toml` (or CONFIG);
  - its socket and state live in the checkout's gitignored `.cache/`;
  - reach it with `XDG_STATE_HOME=$PWD/.cache nix run .#tea-wm -- status` from the repo root.
- **Refuses to start:**
  - if Paneru, AeroSpace or yabai is running and the app includes the window manager (`dev`, `dev-wm`);
  - if another teacup app, installed or dev, provides one of its modules.

  Running it again replaces the earlier dev instance of the same app.

### Layout

- `Sources/TeaKit`: the shared foundation. It has the app shell, menubar, control socket, CLI, module protocol and the no-double-running check.
- `Sources/TeaWMCore`: the pure layout model. It has no AppKit or Accessibility, and is unit-tested.
- `Sources/TeaWM`, `Sources/TeaUtils`: the two feature modules, stubs for now.
- `Sources/Teacup`, `Sources/TeaWMApp`, `Sources/TeaUtilsApp`: the three executables. Each only lists its modules.
- `spikes/`: throwaway test programs for roadmap step 1. See [docs/spikes.md](docs/spikes.md).

### Module boundaries

The boundaries in design 2.1 are enforced at build time.

- **SwiftPM:** the nix build passes `--explicit-target-dependency-import-check error`. Importing a target that isn't a declared dependency fails, such as `TeaWM` importing `TeaUtils`.
- **`scripts/check-imports.sh`:** catches what SwiftPM can't. It fails the build if `TeaWMCore` imports AppKit, ApplicationServices, Cocoa, Carbon or another teacup module, or if anything imports SwiftUI. It runs before every nix build.

The app icon is mac-utils' teacup. Its source is `Resources/AppIcon.icon`. `scripts/compile-icon.sh` uses Xcode's `actool` to rebuild `Resources/Assets.car` and `Resources/AppIcon.icns`. Commit all three, because the nix build can't run `actool`.
