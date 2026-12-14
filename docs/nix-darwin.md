# nix-darwin module

If you manage your Mac with [nix-darwin](https://github.com/nix-darwin/nix-darwin), teacup's module installs the app, starts it at login, puts its CLI on your `PATH` and writes your config, checked at build time. This is the recommended way to run teacup day to day.

## What it does

On every `darwin-rebuild switch`, the module:

1. **picks the app** from the parts you enable (see [Which app](#which-app));
2. **installs it** to `~/Applications`, signed with your Apple Development identity, and starts it. A rebuild that doesn't change the app leaves it running;
3. **adds a login agent** so it starts when you log in;
4. **puts the CLI on your `PATH`** (`teacup`, `tea-wm` or `tea-utils`);
5. **writes `~/.config/teacup/config.toml`** from `services.teacup.settings`, as a link into the nix store. The running app sees the new link and reloads it. A hand-written config already there is moved aside to `config.toml.bak`, once.

The config is checked with `config check` while building, so a typo, an unknown key or two bindings on the same keys fail `darwin-rebuild` instead of turning up as a problem in the running app.

## Requirements

- nix-darwin with `system.primaryUser` set (or set `services.teacup.user`).
- An *Apple Development* signing identity in that user's login keychain, or another identity named in `signingIdentity`. See [Getting started › Requirements](getting-started.md#requirements).

## Setting it up

Add teacup to your flake's inputs:

```nix
inputs.teacup = {
  url = "git+https://git.samtee.uk/Cuppa/teacup.git";
  inputs.nixpkgs.follows = "nixpkgs";
};
```

Then import the module and enable it in your darwin configuration:

```nix
{inputs, ...}: {
  imports = [inputs.teacup.darwinModules.default];

  services.teacup = {
    enable = true;
    settings = {
      keys.super = "ctrl-cmd";
      keybinds = {
        super-enter = "open -a Terminal";
        super-b = ''open -a "Safari"'';
      };
      wm = {
        width_presets = ["1/2" "1"];
        bindings.ctrl-1 = "workspace 1";
        rules = [
          {
            bundle = "com.apple.Terminal";
            workspace = 3;
          }
        ];
      };
      clipboard.search_mode = "fuzzy";
      caps_lock.enabled = true;
    };
  };

  # The macOS settings teacup's window manager needs (see Getting started).
  system.defaults = {
    spaces.spans-displays = false; # "Displays have separate Spaces" on (the macOS default)
    WindowManager.EnableTilingByEdgeDrag = false;
    trackpad = {
      TrackpadThreeFingerHorizSwipeGesture = 0;
      TrackpadThreeFingerVertSwipeGesture = 0;
    };
  };
}
```

Apply it with `sudo darwin-rebuild switch --flake .`, then grant the permissions as in [Getting started › Permissions](getting-started.md#permissions). macOS never asks for them itself. Check everything with:

```sh
teacup status
```

Later changes go the same way: edit `settings`, rebuild, and the running app picks up the new config.

## Which app

| `wm.enable` | `utils.enable` | `split` | Installs |
| --- | --- | --- | --- |
| `true` | `true` | `false` | Teacup.app (the default) |
| `true` | `true` | `true` | TeaWM.app and TeaUtils.app |
| `true` | `false` | | TeaWM.app |
| `false` | `true` | | TeaUtils.app |

The split pair runs as two processes, so a crash in one leaves the other running, at the cost of two Accessibility grants. When you change which apps you want, the ones no longer wanted are quit first.

## Options

All under `services.teacup`.

| Option | Default | Meaning |
| --- | --- | --- |
| `enable` | `false` | Install and run teacup. |
| `wm.enable` | `true` | Include the window manager. |
| `utils.enable` | `true` | Include the utilities. |
| `split` | `false` | With both on, install TeaWM.app and TeaUtils.app instead of Teacup.app. |
| `user` | `system.primaryUser` | The user whose `~/Applications`, config and login session it's set up for. |
| `signingIdentity` | `null` | The codesign identity to sign with. `null` picks the first *Apple Development* identity. |
| `launchAtLogin` | `true` | Start the app(s) when you log in. |
| `settings` | `{}` | The config, as nix. See below. |
| `configFile` | (read-only) | The checked `config.toml` generated from `settings`. |

## settings

`settings` mirrors the TOML config: each section is an attribute set, with the same names and the same defaults. The [configuration reference](configuration.md) describes every key. Every section is typed, so a wrong type fails evaluation.

A few things work slightly differently in nix:

- **Combos with a `-` are plain attribute names:** `keybinds.super-enter = "…";`.
- **Double quotes in a command:** use `''…''` strings, as in `super-b = ''open -a "Safari"'';`.
- **`wm.rules`** is a list of attribute sets. Fields you leave out stay out of the TOML.
- **`wm.pins`** takes workspace numbers as strings: `wm.pins."2" = "external";`.
- **Unknown keys fail the build:** in a typed section when nix evaluates it, and anywhere else (an unknown section, say) at `config check`.
- **With `split = true`,** the config is also checked by `teacup config check`, which sees both apps' sections, so a utility hotkey on a key the window manager uses fails the build too.

## Caps Lock and `remapCapsLockToEscape`

nix-darwin's `system.keyboard.remapCapsLockToEscape` can stay on. While teacup's Caps Lock tap-hold is on, teacup's mapping replaces it, and puts it back when it comes off (when you switch it off or quit). If activation re-applies the Escape mapping, teacup puts its own back within 15 seconds.

## Removing it

teacup keeps running after you remove the module, so quit it first:

1. `teacup quit`. Every window comes back on screen, and any Caps Lock mapping teacup replaced comes back.
2. Remove `services.teacup` (or set `enable = false`) and rebuild.
3. Optionally delete `~/Applications/Teacup.app` (or the split apps), `~/.config/teacup/`, the clipboard history in `~/.local/share/teacup/`, and the state in `~/.local/state/teacup/` (or `tea-wm`, `tea-utils`).
