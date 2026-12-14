# No forgejo workflows

Forgejo Actions reads `.forgejo/workflows/` when it exists and only falls back to
`.github/workflows/` when it does not. This directory exists so that forgejo ignores the GitHub
workflows, which need macOS 26 runners that git.samtee.uk does not have. Those workflows run on
the GitHub mirror instead (see "Continuous integration" in docs/development.md).

Only `.yml` and `.yaml` files here are treated as workflows, so this file starts none.
