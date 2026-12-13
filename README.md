# teacup

A macOS menubar app made of two independent feature sets:

- **tea-wm:** a scrolling tiling window manager, with niri-style columns on a horizontal strip and fixed numbered workspaces.
- **utilities:** the tools from mac-utils: clipboard history, Caps Lock tap-hold, reverse mouse scroll, colour picker, sleep suspend and keyboard cleaner.

**Status:** roadmap step 2, TeaKit. The apps build, install signed, read a live-reloading config, run `[keybinds]` shell commands from a shared event tap, and answer `status`, `reload` and `config check`. Neither module does anything yet. See [docs/design.md](docs/design.md) for what it will be and [docs/roadmap.md](docs/roadmap.md) for the order it's built in.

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
  settings = {                   # written to ~/.config/teacup/config.toml
    keys.super = "ctrl-cmd";     # default "ctrl-alt-cmd"
    keybinds.super-enter = "open -a Ghostty";
    # wm = { ... };              # module sections: free-form until the modules exist
  };
};
```

- **Which apps:** both modules on gives `Teacup.app`, and `split = true` gives the two separate apps. With one module off, you get that module's app.
- **Install:** activation runs the signed install for each chosen app, as `user`, in their login session. Apps no longer chosen are quit first.
- **CLI:** only the CLIs go on `PATH`.
- **Settings:** TeaKit's own keys are typed options with the app's defaults: `keys.super` (a string) and `keybinds` (attrs of strings). The modules' sections (`wm`, `clipboard`, `caps_lock` and so on) are free-form attrs until those modules are built.
- **Checked at build time:** the generated TOML is run through `<cli> config check` for each chosen app, so a bad combo, an unknown key or two bindings on the same keys fails `darwin-rebuild` rather than showing up later as a problem in the running app. `services.teacup.configFile` is the checked file.
- **Reloading:** the config is a symlink into the store. Each rebuild swaps the link and the running apps reload it.

## Config

One TOML file, `~/.config/teacup/config.toml`, shared by all three apps. `--config FILE` (before the command) uses another file. `teacup config default` prints the defaults.

```toml
[keys]
super = "ctrl-cmd"             # what `super` means in every binding

[keybinds]                     # shell commands
super-enter = "open -a Ghostty"
super-shift-b = 'open -na "Helium" --args --new-window'
```

- **Combos** are AeroSpace-style: modifiers (`ctrl`, `alt`/`opt`, `shift`, `cmd`, `super`) and a key, joined by `-`. Key names include `a`–`z`, `0`–`9`, `f1`–`f20`, `enter`, `esc`, `tab`, `space`, `backspace`, `left`/`right`/`up`/`down`, `minus`, `equal`, `comma`, `period`, `slash`, `backslash`, `semicolon`, `quote`, `backtick`, `leftSquareBracket`, `pageUp`, `home`, `keypad1` and so on. Keys are physical positions (ANSI layout), whatever the keyboard layout. A binding needs a modifier unless it's a function key.
- **`super`** is defined once, in `[keys]`, as any non-empty set of modifiers (default `ctrl-alt-cmd`). A combo can add others to it: `super-shift-1`.
- **Module ownership:** TeaKit owns `[keys]` and `[keybinds]`; every other section belongs to a module, which validates it. An app skips the sections of modules it doesn't contain, so `TeaWM.app` doesn't judge `[clipboard]`. A section nobody owns, or an unknown key in a known one, is a problem. Until the modules are built, their sections accept anything.
- **Problems** are: syntax errors, unknown sections and keys, wrong types, bad combos, and two bindings on the same keys (including `super-h` against `ctrl-cmd-h`, and across modules).
- **Live reload:** the app watches the file, its directory and, if it's a symlink, the target and the target's directory, so in-place edits, editors that save by renaming, and nix-darwin swapping the link are all seen. `reload` forces it.
- **A broken file keeps the last good config.** The problems are shown in `status`, in the menu, and as a notification, and nothing you had working stops working. Before any good config has been loaded (a first launch with a broken file), the valid parts are used with defaults for the rest, or plain defaults after a syntax error. A missing file is the defaults.

### `[keybinds]`

Each entry runs its command with `/bin/sh -c`, not waited for, in your home directory. It gets the app's environment, plus the usual nix and Homebrew directories on `PATH`, since apps started by launchd get a bare one. Its output, stdout and stderr, goes to the log under the `keybinds` category: `log stream --predicate 'category == "keybinds"'`. Holding the keys down runs it once. Keybinds live in TeaKit, so all three apps run them; clicking one in the menu's *Keybinds* submenu runs it too.

## Input

Each app has one session-level event tap, on its own thread, for key bindings, trackpad gestures and scrolling. Modules register with it.

- **Only teacup's own keys are swallowed.** A key event is held back only if its keyDown matches a registered binding, and then so is its keyUp (even if you let go of the modifiers first). Everything else passes through untouched. Spike 1 found that a swallowing tap stops events before Carbon hotkeys are matched, so anything more would break other apps' hotkeys, mac-utils' among them.
- **Matching** looks up the keycode and the ctrl, alt, shift and cmd flags. Caps lock, fn and numeric-pad flags are ignored, so arrow keys and caps lock don't stop a binding matching.
- **Actions** run on the main thread, never in the tap's callback.
- **Self-healing:** when macOS disables the tap (for a timeout or user input), it's re-enabled at once. A check every 15 s, and after wake, catches a tap that died silently. `status` shows the counters: events, swallowed, re-enables.
- **Gestures and scrolling** are handed to modules as plain samples (finger count, touch positions, scroll deltas and phases, modifiers). A module says up front which ones other apps shouldn't see. TeaKit also has a swipe recogniser for three-finger swipes; the window manager will use it in step 3.

## Warnings and notifications

Problems with the config, and warnings such as missing Accessibility, are shown in `status` and in the menu. Because the menu bar may be hidden, each new one is also posted **once per launch** as a notification. Permission to post is asked for the first time there's something to post, not at launch. If it's refused, `status` and the menu still have everything.

## Permissions

Each app needs **Accessibility** (System Settings › Privacy & Security › Accessibility). The window manager uses it to move windows; the utilities use it for event taps.

- **Separate grants:** each app gets its own grant, and so does each dev build.
- **Checking:** `status` reports whether it's granted, and the menu offers *Grant Accessibility…* until it is.
- **Never prompted for:** without it, the app doesn't ask. Its key bindings are off, `status` and the menu say so, and it checks every 3 s. Once you grant it, the event tap is installed, with no restart needed.

## CLI

```sh
teacup status [--json]        # app, modules, Accessibility, config, input tap, bindings, warnings
teacup reload                 # read the config again now; exits 1 if it has problems
teacup quit
teacup config check [FILE]    # validate a config; exits 1 and lists problems
teacup config path            # the config file in use
teacup config default         # the defaults as TOML
teacup help
```

`tea-wm` and `tea-utils` accept the same commands. Modules add their own (`wm …`, `clip …`; stubs for now). A command for a module the app doesn't contain fails and names the app that has it: `tea-utils wm` says to use `teacup` or `tea-wm`.

- **`config` needs no running app:** it runs in the CLI. nix uses `config check` at build time. Each CLI checks the sections of the modules its app contains.

- **One binary:** each app is a single binary. Launched as the app, it runs the menubar app. Called by its CLI name, or with any arguments, it's a thin client that sends argv to the running app over a Unix socket.
- **Socket:** `$XDG_STATE_HOME/<cli>/ctl.sock` (default `~/.local/state/<cli>/ctl.sock`). Relative `XDG_*` values are ignored, as the spec says.
- **`--config FILE`:** goes before the command, for the app and for `config check` and `config path`.
- **Logs:** `log stream --predicate 'subsystem == "party.samtee.TeaWM"'`. The subsystem is the bundle ID, so dev builds log under `….dev`. Categories: `config`, `input`, `ipc`, `keybinds` and `teakit`.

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
  - reach it with `XDG_STATE_HOME=$PWD/.cache nix run .#tea-wm -- status` from the repo root;
  - `dev-config.toml` sets `super = "ctrl-cmd"` and two test keybinds that mac-utils doesn't use: `super-shift-f12` appends the date to `.cache/keybind-fired` (keybinds get the app's `XDG_STATE_HOME`), and `super-shift-f11` writes to the log.
- **Refuses to start:**
  - if Paneru, AeroSpace or yabai is running and the app includes the window manager (`dev`, `dev-wm`);
  - if another teacup app, installed or dev, provides one of its modules.

  Running it again replaces the earlier dev instance of the same app.

### Layout

- `Sources/TeaKit`: the shared foundation. It has the app shell, menubar, control socket, CLI, module protocol, config, key combos, the input centre, keybinds, warnings and the no-double-running check. The parts that are pure logic (TOML, config validation, key combos, the binding table, the swipe recogniser) import only Foundation and are unit-tested.
- `Sources/TeaWMCore`: the pure layout model. It has no AppKit or Accessibility, and is unit-tested.
- `Sources/TeaWM`, `Sources/TeaUtils`: the two feature modules, stubs for now.
- `Sources/Teacup`, `Sources/TeaWMApp`, `Sources/TeaUtilsApp`: the three executables. Each only lists its modules.
- `spikes/`: throwaway test programs for roadmap step 1. See [docs/spikes.md](docs/spikes.md).

### Module boundaries

The boundaries in design 2.1 are enforced at build time.

- **SwiftPM:** the nix build passes `--explicit-target-dependency-import-check error`. Importing a target that isn't a declared dependency fails, such as `TeaWM` importing `TeaUtils`.
- **`scripts/check-imports.sh`:** catches what SwiftPM can't. It fails the build if `TeaWMCore` imports AppKit, ApplicationServices, Cocoa, Carbon or another teacup module, or if anything imports SwiftUI. It runs before every nix build.

The app icon is mac-utils' teacup. Its source is `Resources/AppIcon.icon`. `scripts/compile-icon.sh` uses Xcode's `actool` to rebuild `Resources/Assets.car` and `Resources/AppIcon.icns`. Commit all three, because the nix build can't run `actool`.
