# teacup: switching dendrix over

How to move `mba` from mac-utils and Paneru to teacup: one module for both of teacup's halves, mapped from what dendrix sets today, then the switch, the way back, and retiring mac-utils. You apply it; nothing here has touched dendrix.

**Checked:** the module below was evaluated against this repo's nix-darwin module with dendrix's `vars/workspaces.nix` and `keybinds.super = ["ctrl" "cmd"]`, and its generated `config.toml` passed `config check` both combined (`teacup`) and with `split = true` (`tea-wm`, `tea-utils`, and `teacup` for clashes across the two). With `split = true`, a `wm.bindings.super-p` failed the build on `colour.hotkey`, as it should.

## What moves where

| dendrix today | teacup |
| --- | --- |
| `services.mac-utils.enable` (`modules/gui/mac-utils.nix`, a `darwin.default`) | `services.teacup.enable`, utilities on |
| `hotkeys.clipboard = "ctrl-shift-v"` | `clipboard.hotkey = "ctrl-shift-v"` (also the default) |
| `clipboard.search_mode = "fuzzy"` | the same |
| `caps_lock = { enabled = true; tap = "escape"; hold = super; }` | the same, with `hold = "super"`, which follows `keys.super` |
| `keybinds."${super}-enter"` … `-z` | `keybinds.super-enter` … `super-z`, the same commands |
| (new) | `keybinds.super-s`: an area to the clipboard; `super-shift-s`: the screenshot toolbar. With `super` = ctrl-cmd, the WM's `super-shift-3`/`4` (move-to-workspace) shadow macOS's ⌃⌘⇧3/4 clipboard screenshots. Both need Screen Recording for the app that runs keybinds (`Teacup.app`, or `TeaUtils.app` in the pair), which the colour picker needs anyway |
| mac-utils' defaults: colour picker on `ctrl-cmd-p`, hex; reverse scroll on; no suspend or cleaner hotkey | teacup's defaults are the same |
| `services.paneru` (`modules/de/macos/paneru.nix`, in `mba`'s `modules`) | `services.teacup.wm`: presets `["1/2"]`, `ctrl-1…9` / `ctrl-shift-1…9`, home rules from `self.workspaceApps`. Focus follows mouse, mouse follows focus (lazy), three-finger swipes, zero gaps, PiP floating and the `super` keys are teacup's defaults |
| `config.keybinds.super` (`options/darwin/keybinds.nix`) | `keys.super`, joined with `-` |

Not carried over: Paneru's `super-tab` / `super-shift-tab` (next display), which wait for teacup's multi-monitor step; mac-utils' second menubar icon for the last copy.

**T3 Code's home rule:** `vars/workspaces.nix` matches it as `com.github.Electron` with the title `^T3 Code( \(Beta\))?$`, which is what Paneru saw. Testing teacup found the installed T3 Code has its own bundle ID, `com.t3tools.t3code`, and titles its window with the thread name (`dev-config.toml` uses that). The module maps `workspaceApps` as it is, so that rule may never match. If T3 Code doesn't land on workspace 4, change the entry in `vars/workspaces.nix` to `{bundleId = "com.t3tools.t3code";}` (that changes AeroSpace's and Paneru's rules too), or override the rule here. Check with `teacup wm windows` which bundle ID it reports.

## 1. The flake input

In `flake.nix`, next to `mac-utils` (which stays until section 6):

```nix
teacup = {
  url = "git+ssh://forgejo@git.samtee.uk/Cuppa/teacup.git";
  inputs.nixpkgs.follows = "nixpkgs";
};
```

teacup isn't pushed yet; push it first (it's yours to do), or try it from the checkout with `url = "git+file:///Users/sam/Projects/teacup";`. Then `nix flake update teacup`.

## 2. The module

`modules/de/macos/teacup.nix`:

```nix
{
  inputs,
  self,
  ...
}: {
  flake.modules.darwin.teacup = {
    config,
    lib,
    ...
  }: let
    inherit (lib) concatLists concatStringsSep listToAttrs mapAttrs' mapAttrsToList nameValuePair optionalAttrs range toInt;
    # ctrl-1 = "workspace 1" … ctrl-shift-9 = "move-to-workspace 9", as in paneru.nix.
    workspaceKeys = prefix: command:
      range 1 9
      |> map (i: nameValuePair "${prefix}-${toString i}" "${command} ${toString i}")
      |> listToAttrs;
  in {
    imports = [inputs.teacup.darwinModules.default];
    services.teacup = {
      enable = true;
      # Both modules give the combined Teacup.app. `split = true` gives TeaWM.app and
      # TeaUtils.app instead: two processes and two Accessibility grants, and TeaUtils
      # runs the keybinds.
      # split = true;
      settings = {
        keys.super = concatStringsSep "-" config.keybinds.super;

        # From mac-utils.nix. `super-…` follows keys.super, as `${super}-…` did there.
        keybinds = mapAttrs' (key: nameValuePair "super-${key}") {
          enter = "open -a Ghostty";
          e = "open -a Finder";
          b = "open -a Helium";
          t = ''open -a "T3 Code (Beta)"'';
          z = "open -a Zed";
        }
        // {
          # New: super-shift-3/4 move windows, which shadows macOS's ⌃⌘⇧3/4.
          super-s = "screencapture -i -c"; # an area to the clipboard, as ⌃⌘⇧4
          super-shift-s = "open -a Screenshot"; # the screenshot toolbar, as ⌘⇧5
        };

        # From paneru.nix. Focus follows mouse, three-finger swipes, zero padding and the
        # super-h/j/k/l, shift, m, r, f, v, period and comma keys are teacup's defaults;
        # paneru's super-tab keys wait for multiple monitors (roadmap step 5).
        wm = {
          width_presets = ["1/2"];
          bindings = workspaceKeys "ctrl" "workspace" // workspaceKeys "ctrl-shift" "move-to-workspace";
          rules =
            self.workspaceApps
            |> mapAttrsToList (workspace:
              map ({
                bundleId,
                titleRegex ? null,
              }:
                {
                  bundle = bundleId;
                  workspace = toInt workspace;
                }
                // optionalAttrs (titleRegex != null) {title = titleRegex;}))
            |> concatLists;
        };

        # From mac-utils.nix: hotkeys.clipboard is clipboard.hotkey here.
        clipboard = {
          hotkey = "ctrl-shift-v";
          search_mode = "fuzzy";
        };
        caps_lock = {
          enabled = true;
          tap = "escape";
          hold = "super";
        };
        # mac-utils' defaults, which you never changed: colour.hotkey = "ctrl-cmd-p" (super-p),
        # colour.format = "hex", reverse mouse scroll on, no suspend or cleaner hotkey.
      };
    };
  };
}
```

Both modules on gives the combined `Teacup.app` (one process, one Accessibility grant). For the pair, uncomment `split = true`: `TeaWM.app` and `TeaUtils.app`, two grants, and a crash in one leaves the other running. The config is the same file either way; with the pair, `TeaUtils.app` runs the keybinds.

## 3. The host and mac-utils' module

- `hosts/mba.nix`: `modules = ["teacup" "xcode"];` (`paneru` out; teacup's WM won't run next to Paneru).
- `modules/gui/mac-utils.nix`: delete it. It's a `darwin.default`, so leaving it would run mac-utils next to teacup, and teacup's utilities stay off while mac-utils runs.

`darwin-rebuild build --flake .#mba` should now build. It runs `config check` on the generated file, so a typo or a clash fails here.

## 4. The switch

1. Stop the dev apps if they're running (Ctrl-C in their terminals): `Teacup.app` won't start next to `TeaWM Dev` or `TeaUtils Dev`.
2. Quit mac-utils, so its Caps Lock mapping comes off cleanly: `mac-utils quit`.
3. `sudo darwin-rebuild switch --flake .#mba`. Activation removes Paneru's and mac-utils' login agents, installs `~/Applications/Teacup.app` signed with your Apple Development identity, links `~/.config/teacup/config.toml` into the store and starts it. If Paneru is still running, teacup's WM starts within 5 s of it going (`pkill -x paneru` if it lingers).
4. **Grants**, in System Settings › Privacy & Security, for *Teacup* (it's never prompted for):
   - **Accessibility:** switch it on. The WM, the key bindings and Caps Lock start within 3 s, with no restart. With `split = true`, *TeaWM* and *TeaUtils* each need it, and the launcher keys work only once *TeaUtils* has it (it runs them).
   - **Screen & System Audio Recording:** add it with + and switch it on, for the colour picker. macOS may ask to quit and reopen it: `teacup quit; open -g ~/Applications/Teacup.app`.
5. Check:

   ```sh
   teacup status          # modules wm and utils, accessibility yes, no warning: lines
   teacup status | grep -E 'keybinds|caps lock|colour|gestures'
   teacup config check ~/.config/teacup/config.toml
   ```

   Then ⌃⌘↩ opens Ghostty, Caps Lock + `h` moves focus, ⌃⇧V opens the clipboard history, ⌃⌘P the colour picker, and a three-finger swipe switches column.
6. **Clipboard history** (optional, once): `teacup clip import-mac-utils` copies mac-utils' history in. It reads a copy of mac-utils' files and refuses while mac-utils runs.

## 5. Rolling back

teacup keeps running after its module is gone (activation only installs it), so quit it first:

1. `teacup quit`. Its Caps Lock mapping comes off and every window comes back on screen.
2. Revert the dendrix change (`git revert`, or put back `paneru` in `mba`'s modules and `modules/gui/mac-utils.nix`), then `sudo darwin-rebuild switch --flake .#mba`. Paneru and mac-utils start from their agents.
3. Optionally remove `~/Applications/Teacup.app`, `~/.local/bin/teacup` and `~/.config/teacup/`. The clipboard history in `~/.local/share/teacup/` is teacup's own; mac-utils' was never written to.

If you only want the utilities back on mac-utils for a while, starting mac-utils is enough: teacup's utilities stop within 5 s and leave its Caps Lock mapping alone, and the WM carries on.

## 6. Archiving mac-utils

After a week or so on teacup:

1. In dendrix, drop the `mac-utils` flake input and `nix flake lock`.
2. Remove what mac-utils left: `~/Applications/MacUtils.app`, `~/.config/mac-utils/`, and, once you've imported it or decided not to, `~/.local/share/mac-utils/`.
3. On Forgejo, archive `Cuppa/mac-utils` (its settings, *Danger Zone* › *Archive this repository*). teacup's README and design keep the history of what came from it.
