# Forge Emacs

Forge OS's Emacs: Vim keys, language servers, lint, word prediction, a real
file manager, git, a terminal and the local model, ready on first start and
working offline. Run `forge-emacs` ("Forge Emacs" in the launcher), or
`forge-emacs -nw` in a terminal. It never reads `~/.emacs.d` or
`~/.config/emacs`, so your own Emacs setup is untouched.

## What is in it

| Area | How |
|---|---|
| Keys | Evil + evil-collection everywhere; **Space** menu with which-key, laid out like Forge Code's |
| Code | Eglot (built in) with Arch's language servers; tree-sitter modes with grammars compiled into the package |
| Lint | Flymake: language-server problems plus **ruff** (Python) and **sqlfluff** (SQL), under the code and at the line's end |
| Format | Apheleia on save: ruff, rustfmt, clang-format, shfmt, stylua, dart format, sqlfluff |
| Word prediction | Corfu popups from the server, open buffers, file paths and a dictionary (Cape); grey inline guess (completion-preview, Tab takes it) |
| Finding | Vertico, Orderless (words in any order), Marginalia, Consult (search with preview), Embark (actions on anything, `C-.`) |
| Files | Dirvish: side tree (`SPC e`), full manager with previews (`SPC d`), icons, git status; deletes go to the trash |
| Git | Magit; changes marked in the margin (diff-hl) |
| Terminal | eat (pure Elisp: colours, mouse, full-screen programs) |
| Spelling | jinx (enchant), in prose and commit messages; `SPC T s` for code |
| Local model | gptel on Ollama: chat, rewrite, explain, explain a lint problem, commit messages; optional inline code suggestions (Minuet) with a code model |
| Look | The Forge theme, built from `~/.config/forge/theme.json` and repainted live when it changes; the same colours as Forge Code and Forge Terminal |

### Languages

| Language | Server | Lint | Format |
|---|---|---|---|
| Rust | rust-analyzer (clippy on save) | server | rustfmt |
| C / C++ | clangd | server | clang-format |
| Python | basedpyright (or pyright) | ruff | ruff |
| Shell | bash-language-server | shellcheck (through the server) | shfmt |
| Lua | lua-language-server | server | stylua |
| Dart / Flutter | the SDK's `dart language-server` | server | dart format |
| SQL | none; sql-mode with live connections | sqlfluff | sqlfluff |
| JSON, YAML, TOML, Markdown, CMake, Dockerfile | if installed | | |

A server starts only when its program is installed; `SPC h h` lists what is
there and the `pacman` line for the rest.

## Keys

Space opens the menu (`M-SPC` in insert state). Escape backs out.

| Keys | Does |
|---|---|
| `SPC SPC` / `SPC f f` / `SPC f r` / `SPC ,` | project files / files / recent / buffers |
| `SPC /` / `SPC s s` | search the project / this file (`C-c C-e` edits all hits) |
| `SPC e` / `SPC E` / `SPC d` | file tree / this file in the manager / full manager |
| `SPC l …` | code: `a` action, `r` rename, `f` format, `d` problems, `i` inlay hints |
| `]d` `[d` / `]h` `[h` | next/previous problem / git hunk |
| `gd` `K` `gc` `s` | definition, docs, comment, jump (two letters) |
| `SPC g g` | Magit |
| `SPC t t` | terminal at the bottom |
| `SPC x p` / `SPC x x` | connect to Postgres / run the statement at point |
| `SPC a a` / `a r` / `a e` / `a d` / `a c` | chat / rewrite / explain / explain problem / commit message |
| `SPC a p` | inline AI code suggestions on/off (`M-a` accepts) |
| `SPC T …` | toggles: transparency, numbers, wrap, spelling, inline prediction |
| `SPC h t` / `SPC h h` | tutorial / health check |

## The local model

Everything runs through Ollama on this machine (the same one Forge Mind
uses); nothing leaves it. Models are read from Ollama, so a newly pulled one
appears in `SPC a M`. `qwen3:4b` runs with thinking off for quick answers.
Inline suggestions need a fill-in-the-middle code model:
`ollama pull qwen2.5-coder:1.5b`, then `SPC a p`.

## Your settings

`~/.config/forge/emacs/user.el` loads last. For example:

```elisp
(apheleia-global-mode -1)                        ; no formatting on save
(setq forge-sql-dialect "sqlite")
(setq sql-connection-alist
      '((app (sql-product 'postgres) (sql-server "localhost") (sql-database "app"))))
(set-face-attribute 'default nil :height 130)
```

State (history, recent files, the native-compiled cache) lives in
`~/.local/share/forge-emacs` and `~/.cache/forge-emacs`.

## How it is built

`deps.lock` pins every package (32) and tree-sitter grammar (14) to a
commit; the grammar commits are the ones Emacs 31's own modes ask for. The
PKGBUILD reads it for its sources, and `tools/build.sh` byte-compiles the
packages, writes their autoloads, compiles the grammars and jinx's C module.
No package.el, no network at runtime.

| Script | Does |
|---|---|
| `tools/dev.sh [--rebuild] [args]` | fetch + build into `emacs/` (gitignored) and run from the checkout |
| `tools/test.sh` | palette vectors, then the config against the real tools |
| `tools/bump.sh` | move the packages to their newest commits (then rebuild and test) |

`lisp/` holds one module per area: `forge-packages` (load path),
`forge-core` (defaults), `forge-palette` + `forge-theme` (colours),
`forge-ui` (mode line, which-key), `forge-evil`, `forge-keys` (the Space
menu), `forge-completion`, `forge-lsp` (servers, lint, format, spelling),
`forge-lang`, `forge-files`, `forge-git`, `forge-term`, `forge-ai`,
`forge-dashboard`, `forge-tutorial` (and the health check).

The palette is the same code as Forge Code's `palette.lua`, Forge
Terminal's `theme.c` and `forge-theme-sync`; `tests/forge-palette-test.el`
checks it against `apps/forge-terminal/tests/palette-vectors.json`.
