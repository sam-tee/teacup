# Development

teacup is Swift 6 and AppKit, built with SwiftPM inside a nix dev shell. Everything here runs from the root of a checkout:

```sh
git clone https://git.samtee.uk/Cuppa/teacup.git
cd teacup
```

## Building and testing

```sh
nix develop -c swift build                     # debug build
nix develop -c swift test --disable-xctest     # unit tests (Swift Testing)
nix build .#all                                # all three apps, tests included, in ./result
nix flake check                                # builds and tests everything, lints the scripts
nix fmt .                                      # format the nix files
```

## Running a development build

macOS ties Accessibility to an app's signature and path, so an unsigned build straight from the store would need granting again after every rebuild. The dev runs sign the app and install it beside your normal one:

```sh
nix run .#dev                  # Teacup Dev.app
nix run .#dev-wm               # TeaWM Dev.app
nix run .#dev-utils            # TeaUtils Dev.app
nix run .#dev -- my.toml       # with another config file
```

Each one:

- signs the app with the same identity as `nix run .#install`, and installs it as `~/Applications/<App> Dev.app` with the bundle ID `party.samtee.<App>.dev`;
- launches it through LaunchServices and waits, with its output in your terminal. Ctrl-C quits it. (Launching through LaunchServices matters: a binary started from a shell would use your terminal's Accessibility grant instead of its own.)
- reads `dev-config.toml` instead of `~/.config/teacup/config.toml`, so trying settings never touches your installed copy;
- keeps its socket, state and clipboard history in the checkout's gitignored `.cache/`.

A dev app has its own Accessibility grant, which survives rebuilds. It follows the same rules as an installed app: it won't start next to another teacup app (installed or dev) that provides the same feature, and its window manager waits while another window manager runs. Running it again replaces the earlier dev instance.

To talk to a dev app, point the CLI at `.cache`:

```sh
XDG_STATE_HOME=$PWD/.cache nix run .#tea-wm -- status
```

### dev-config.toml

The dev apps' config. It sets `super = "ctrl-cmd"`, two test keybinds (`super-shift-f12` appends the date to `.cache/keybind-fired`; `super-shift-f11` writes to the log), and a full set of window manager and utility settings to try. The tests check that it stays valid for every app, so the build fails if it doesn't. Check it by hand with `nix run .#teacup -- config check dev-config.toml`.

## Installing your build

`nix run .#install` (or `.#install-wm`, `.#install-utils`) builds, signs and installs the app from your checkout, links the CLI into `~/.local/bin` and starts it. Set `TEACUP_SIGN_IDENTITY` to sign with something other than your first *Apple Development* identity.

`nix run . -- status` runs the `teacup` CLI straight from the build, as do `nix run .#tea-wm -- …` and `nix run .#tea-utils -- …`.

## Repository layout

| Path | What's there |
| --- | --- |
| `Sources/TeaKit` | The shared foundation: the app shell, menu bar, control socket, CLI, config, key combos, the input centre (event taps), keybinds and warnings. |
| `Sources/TeaWMCore` | The window manager's layout model: workspaces, columns, focus, rules. Pure Swift with no AppKit, fully unit-tested. |
| `Sources/TeaWM` | The window manager's macOS layer: Accessibility (`AX/`, one worker thread per app), gestures, the swipe preview and the settings checks. |
| `Sources/TeaUtilsCore` | The utilities' pure logic: tap-hold, key mappings, scroll detection, clipboard search and pruning, colour formats. |
| `Sources/TeaUtils` | The utilities' macOS layer: Caps Lock, reverse scroll, the cleaner, clipboard history, the colour picker, sleep suspend. |
| `Sources/Teacup`, `Sources/TeaWMApp`, `Sources/TeaUtilsApp` | The three apps. Each only lists the modules it contains. |
| `Tests/` | Unit tests for each module, and `TeacupTests` for the config as Teacup.app reads it, with both modules at once. |
| `nix/` | The package (`package.nix`), the app bundles (`app.nix`) and the [nix-darwin module](nix-darwin.md) (`darwin-module.nix`). |
| `scripts/` | Bundling, signing and installing, the dev run, the import check and the icon build. |
| `Resources/` | `Info.plist` and the app icon. |
| `spikes/` | Small throwaway programs used to check macOS behaviour before building on it. Not part of the apps. |

## Module boundaries

The modules may only depend on each other in one direction: TeaKit at the bottom, TeaWM and TeaUtils on top of it and never on each other, and the two `Core` modules free of AppKit. The build enforces this:

- **SwiftPM** is run with `--explicit-target-dependency-import-check error`, so importing a target that isn't a declared dependency fails.
- **`scripts/check-imports.sh`** runs before every nix build and fails it if `TeaWMCore` or `TeaUtilsCore` imports AppKit, ApplicationServices, Cocoa, Carbon (or, for `TeaUtilsCore`, IOKit) or another teacup module, or if anything imports SwiftUI.

## The app icon

The source is `Resources/AppIcon.icon`. `scripts/compile-icon.sh` uses Xcode's `actool` to rebuild `Resources/Assets.car` and `Resources/AppIcon.icns`. Commit all three, because the nix build can't run `actool`.

## Design notes and hand-testing

The design notes, the roadmap and the hand-testing checklists for the macOS layer are kept outside the repository.
