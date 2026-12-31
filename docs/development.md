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

## Continuous integration

The repository lives on [git.samtee.uk](https://git.samtee.uk/Cuppa/teacup), and a forgejo push mirror copies every branch and tag to GitHub, where the workflows in `.github/workflows/` run. Nothing is pushed back. Forgejo runs none of them: it only reads `.github/workflows/` when `.forgejo/workflows/` is missing, and that directory holds just a README.

`ci.yml` runs on every push to `main` and on pull requests opened on GitHub. On an Apple silicon runner (`macos-26`; nixpkgs' Swift toolchain needs macOS 26 or later to build on) it installs nix and runs `nix build .#all` (all three apps and every test) and `nix flake check` (each package, the spikes and shellcheck on the scripts). The Swift toolchain and the macOS SDK come ready-built from cache.nixos.org, so only teacup itself is compiled. A new push cancels the run it replaces.

## Releasing

To cut a release:

1. Set the version in `nix/package.nix` (`version = "0.2.0";`). It's the only place it lives: the build writes it into each app's `Info.plist`, and the apps and the CLI read it from there. Commit it.
2. Tag that commit and push both to forgejo:

   ```sh
   git tag v0.2.0
   git push origin main v0.2.0
   ```

3. The mirror carries the tag to GitHub: on push if the mirror is set to sync when commits are pushed, otherwise at its next interval, or at once with *Synchronize now* in the forgejo repository's mirror settings.
4. On GitHub, `release.yml` checks that the tag matches the package version (and fails, saying so, if it doesn't), builds the apps and runs the tests, signs them as well as the secrets allow, and publishes a release with `Teacup-<version>.zip`, `TeaWM-<version>.zip`, `TeaUtils-<version>.zip` and `SHA256SUMS`. The notes say how the apps were signed, how to install them, and list the commits since the last tag.

Some details:

- GitHub starts no workflows for a push of more than three tags at once, so push release tags one at a time. If a tag didn't trigger a release, run it by hand: Actions › Release › *Run workflow*, with the tag.
- Running it again for a tag that already has a release replaces that release's zips and notes.
- A tag with a hyphen, such as `v0.2.0-rc.1`, makes a pre-release.
- The signing level is shown as a warning on the run's page whenever it's less than notarised.

`scripts/release.sh` does the signing and packaging, and runs locally too. With no signing variables set it makes an ad-hoc release and touches no keychain:

```sh
nix build .#all
bash scripts/release.sh -o /tmp/teacup-release -n /tmp/teacup-notes.md 0.1.0 result
```

### Signing secrets

Add these on GitHub, in the repository's Settings › Secrets and variables › Actions. Which ones exist decides the signing level.

| Secret | What it is | How to get it |
| --- | --- | --- |
| `MACOS_CERTIFICATE_P12` | A signing certificate and its private key, as base64 | In Keychain Access, under *login › My Certificates*, find the certificate (it should have a key under it). Choose File › Export Items…, save it as `cert.p12` with a password, then `base64 -i cert.p12 \| pbcopy` and paste. Delete `cert.p12` afterwards. |
| `MACOS_CERTIFICATE_PASSWORD` | The password you gave the `.p12` | |
| `NOTARY_KEY_P8` | An App Store Connect API key, for notarisation (preferred) | In [App Store Connect](https://appstoreconnect.apple.com), Users and Access › Integrations › App Store Connect API › Team Keys, generate a key with the **Developer** role and download `AuthKey_<ID>.p8` (you can only download it once). Paste the file as it is, or `base64 -i AuthKey_<ID>.p8 \| pbcopy`. |
| `NOTARY_KEY_ID` | The key's ID | The *Key ID* column of that list. |
| `NOTARY_ISSUER_ID` | Your issuer ID | Shown above the list of keys. |
| `APPLE_ID` | Instead of the API key: your Apple ID's email | |
| `APPLE_TEAM_ID` | Your 10-character team ID | developer.apple.com › Account › Membership details. |
| `APPLE_APP_PASSWORD` | An app-specific password for that Apple ID | account.apple.com › Sign-In and Security › App-Specific Passwords. |

The certificate is imported into a temporary keychain made for the job, which is deleted at the end whether or not the job succeeded.

| Secrets set | Signing level | What users see |
| --- | --- | --- |
| A *Developer ID Application* certificate and password, plus the three `NOTARY_*` secrets (or the three Apple ID ones) | **Developer ID, notarised and stapled** | The app opens normally. Accessibility carries over on update. |
| A certificate and password, with no notary secrets | **Signed, not notarised** (a warning on the run) | macOS blocks the first launch until it's approved with *Open Anyway*. Accessibility carries over on update. |
| A certificate that isn't *Developer ID Application* (such as your free *Apple Development* one), with or without notary secrets | **Signed, not notarised** (a warning; notarisation needs a Developer ID) | As above. |
| No certificate | **Ad-hoc** (a warning; any notary secrets are ignored) | Blocked until approved, and Accessibility must be re-granted after every update. |

If both the API key and the Apple ID secrets are set, the API key is used. Setting only some of a group (say `NOTARY_KEY_ID` without `NOTARY_KEY_P8`) fails the release rather than quietly dropping a level.

A *Developer ID Application* certificate needs the paid Apple Developer Program: create it in Xcode › Settings › Accounts › *Manage Certificates… › + › Developer ID Application* (only the account holder can), and export it as above. The free *Apple Development* certificate also works, at the middle level. A Developer ID certificate lasts five years and an Apple Development one a year. Releases carry a secure timestamp, so they stay valid after the certificate expires, but replace the secret before the next release. A new certificate may change the signature, in which case users re-grant Accessibility once.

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
| `scripts/` | Bundling, signing and installing, the dev run, release packaging (`release.sh`), the import check and the icon build. |
| `.github/workflows/` | CI and releases, run on the GitHub mirror. See [Releasing](#releasing). |
| `.forgejo/workflows/` | Deliberately empty of workflows, so forgejo skips `.github/workflows/`. |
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
