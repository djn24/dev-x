# dev-x

Scripts etc. to set up developer environments to my personal preferences.

Public purely to ease access from anywhere; unlikely to be of interest to anyone
else, but if you find something here you like, you're welcome to copy it!

## Quick Start

Run the fast base setup (Neovim, plugins, core formatters, `vim`/`vi`/`vidiff`
aliases, and `git` editor configuration):

```bash
curl -fsSL https://raw.githubusercontent.com/djn24/dev-x/main/install.sh | bash
```

Pass one or more language profiles to install the corresponding language
servers, formatters, and Tree-sitter parsers:

```bash
curl -fsSL https://raw.githubusercontent.com/djn24/dev-x/main/install.sh | bash -s -- python ts
curl -fsSL https://raw.githubusercontent.com/djn24/dev-x/main/install.sh | bash -s -- go cpp
curl -fsSL https://raw.githubusercontent.com/djn24/dev-x/main/install.sh | bash -s -- auto
curl -fsSL https://raw.githubusercontent.com/djn24/dev-x/main/install.sh | bash -s -- all
```

After installation, load the updated `PATH` and aliases in your current shell:

```bash
source ~/.bashrc
```

## What Gets Installed

Everything installs into user-space under `~/.local` (no root access required
except optionally `sudo apt-get` for missing C/C++ packages):

| Profile                       | Tools & Plugins                                                                                                                                                      | Tree-sitter Parsers                                        | Runtime Expected                                                      |
| :---------------------------- | :------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :--------------------------------------------------------- | :-------------------------------------------------------------------- |
| **Base** (default)            | Latest stable `nvim`, `stylua`, `prettier` (if `npm` present), Lazy.nvim plugins, `~/.bash_aliases`, `~/.bashrc` `PATH` hook, `~/.gemini/GEMINI.md`, `git config --global core.editor nvim` | Bundled (`lua`, `markdown`, `markdown_inline`, `vim`, `c`) | `curl`, `tar`, `git` (`npm` optional)                                 |
| **`python`** (`py`)           | `pyright`, `black`, `isort`                                                                                                                                          | `python`                                                   | `python3` (+ `npm` for `pyright`)                                     |
| **`ts`** (`js`, `typescript`) | `typescript`, `typescript-language-server`                                                                                                                           | `typescript`, `javascript`, `tsx`                          | `npm`                                                                 |
| **`go`** (`golang`)           | `gopls`                                                                                                                                                              | `go`, `gomod`, `gowork`                                    | `go`                                                                  |
| **`cpp`** (`c`, `c++`)        | `clangd`, `clang-format`, `lldb-dap`, `nvim-dap` plugins                                                                                                             | `cpp`, `cmake`                                             | Optional `sudo apt-get` (falls back to prebuilt `clangd` on `x86_64`) |

- **No compilers installed**: If a requested language's runtime is absent, its
  tool is skipped with a warning rather than failing the setup.
- **Zero Neovim startup errors**: [`config/nvim/init.lua`](config/nvim/init.lua)
  guards every LSP and `conform.nvim` formatter with `vim.fn.executable`, so
  opening or saving files for unconfigured languages never produces errors.
- **No Nerd Font required by default**: Neovim uses plain ASCII icons across
  `nvim-tree`, `which-key`, `blink.cmp`, and `nvim-dap-ui` so terminals without
  Nerd Fonts render cleanly with no missing-glyph boxes. Pass `--nerd-font` (or
  set `DEV_X_NERD_FONT=1` in your shell) when using a Nerd Font terminal.
- **Additive and idempotent**: Re-running the installer with another language
  keeps previously enabled profiles in `~/.config/nvim/dev_x_langs.lua` and
  skips already-installed tools unless `--update` is passed.

## Options

| Flag                        | Description                                                                                      |
| :-------------------------- | :----------------------------------------------------------------------------------------------- |
| `python`, `ts`, `go`, `cpp` | Enable one or more language profiles.                                                            |
| `auto`                      | Auto-detect installed runtimes on `PATH` and enable matching profiles.                           |
| `all`                       | Enable all language profiles.                                                                    |
| `--nerd-font`               | Enable Nerd Font icons in Neovim (off by default).                                               |
| `--no-nerd-font`            | Disable Nerd Font icons and use plain ASCII icons (default).                                     |
| `--update`                  | Re-download/upgrade already-installed binaries and sync Neovim plugins.                          |
| `--no-dotfiles`             | Skip `~/.bash_aliases`, `~/.bashrc` wiring, `~/.gemini/GEMINI.md`, and `git` editor configuration. |
| `--ref <branch\|tag>`       | Git ref to fetch configs from when piped via `curl` (default: `main`).                           |
| `-h`, `--help`              | Show usage information.                                                                          |

## Repository Layout

- `install.sh` — Curl-to-bash and local installer entrypoint.
- `config/nvim/init.lua` — Error-resilient Neovim configuration (`cyberdream`,
  `which-key`, `nvim-tree`, `conform`, `blink.cmp`, `nvim-treesitter`,
  `gitsigns`, and conditional `nvim-dap`).
- `config/bash_aliases` — Aliases `vim`, `vi`, and `vidiff` to `nvim`.
- `config/gemini/GEMINI.md` — Global Antigravity/Gemini rules installed to
  `~/.gemini/GEMINI.md`.
