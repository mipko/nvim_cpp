# Install alongside Neovim on Linux

This stable release targets Linux x86-64 with glibc. Use Bash and Python 3.9 or newer with TLS and a CA store. Keep the original installer for maintenance. Verify the provenance of the wrapper **before** executing it. Compare SHA256SUMS with an independently trusted copy. Neither that file nor the embedded checksum authenticates a modified wrapper. This release is unsigned. See [third-party notices](../THIRD_PARTY.md) before redistributing dependencies.

Download the [five stable files](https://github.com/mipko/nvim_cpp/releases/tag/v1.2.0). From the download directory in Bash, as an ordinary user, run

```bash
sha256sum -c SHA256SUMS
file=nvim-cpp-ide-1.2.0-linux-x86_64.run
bash "$file" --info
bash "$file" --check
bash "$file" --plan
bash "$file" --no-sudo
"$HOME/.local/bin/nvim-cpp" /path/to/project
```

Use a directory containing just one release. The full launcher path also works in fish. No shell edits, global alternatives, perf settings or Git checkout changes are required. A single CMake directory opens its CMakeLists.txt. Files and Neovim options pass through to the editor. Run `bash "$file" --extract-only review` for verified source extraction into a new directory. The matching source tarball contains that same tree. From verified extracted source use `bash install.sh --plan`, then `bash install.sh`. A development checkout installs the tracked HEAD snapshot. See [reproducible packaging](../CONTRIBUTING.md#packaging) for building from Git. The archive includes the tests and license files. It excludes Git history and workstation state.

## Upgrade from RC6

To upgrade from RC6, close IDE sessions and back up your settings. Run `bash "$file" --upgrade --plan`, review the paths and dependencies, then run `bash "$file" --upgrade --no-sudo`. Settings and projects stay in place. The previous installation stays in a separate slot. Check `bash "$file" --status`, `bash "$file" --doctor` and `:NvimCppAbout`. To return to a retained RC6 slot, close the IDE and run `bash "$file" --rollback --version 1.2.0-rc.6 --no-sudo`. Rollback leaves system packages and PATH entries in place.

An environment change can require renewed compiler verification. Inspect the selected toolchain in F4 and configure again only after reviewing and trusting the project and its inputs.

## Launch from any directory

The installer checks the executable at `$HOME/.local/bin/nvim-cpp` and the first matching command on PATH. To use a different launcher directory, pass `--bin-dir "/absolute/path with spaces"` and repeat it for maintenance. Keep the same HOME and XDG paths. An already accessible launcher needs no PATH edits.

Choose **Add to PATH** with Tab or the arrow keys and Enter. **Skip** is the default. In plain text, answer `y` to opt in. After a successful check, open a new terminal and run `nvim-cpp`. The installer cannot update its parent shell. If you skip, use the printed full path or copy the one-session command. You can run the same installer again to opt in.

For unattended setup, use `bash "$file" --non-interactive --yes --add-to-path`. The PATH option grants separate consent to run your shell startup files and persist the directory if needed. Review those files first, since they can run commands. `--yes` alone skips this step. Preview and integrity checks never run it. The installer uses the calling shell on a terminal when recognized, then SHELL or the account login shell. Use `--shell fish`, `--shell bash` or `--shell zsh` to override detection.

- Fish uses `fish_add_path --append --path` in a dedicated `conf.d/nvim-cpp-path.fish` under the Fish configuration directory. Each new session applies it, including when universal variables are disabled.
- Bash checks interactive and login sessions. It appends a guarded export to `~/.bashrc` if needed. If login still needs it, the first existing file among `~/.bash_profile`, `~/.bash_login` and `~/.profile` gets the same guard. With no profile, it creates `~/.profile`.
- Zsh uses the interactive `.zshrc` under ZDOTDIR or HOME. All three shells retain existing command precedence.

Startup checks look for conflicting executables, aliases and functions before adding the directory and verify command resolution in fresh sessions afterward. A child process cannot inspect private aliases in the current terminal. Check `type -a nvim-cpp` there. Resolve conflicts manually or run the full launcher path. Unsupported shells require manual setup.

A PATH error leaves the installed IDE available. Inspect any reported startup file before retrying. The installer refuses linked or unsafe edit targets. It reverses failed appends only when the exact edited file still matches. Shell startup side effects, concurrent edits and interruptions can require manual review. Rollback and uninstall leave shared PATH settings and the directory intact.

## Consent and dependencies

Online setup requires HTTPS access to GitHub, its release asset hosts and codeload.github.com for pinned dependencies. The optional elevated system-package path has not been tested end to end. The default user-local path requires preinstalled system tools.

The plan reports paths, available versions, required tools, download names and proposed package commands. A plan exits successfully even when it lists missing prerequisites. No permanent changes occur. Default installation requires approval on a terminal. Enter or N cancels. In a job use `--non-interactive --yes`. Without approval changes fail. Use NO_COLOR or TERM=dumb for plain text. Redirected output is plain.

Default mode never invokes sudo. Install missing prerequisites manually or inspect `--install-system-deps --plan` and repeat with `--install-system-deps` for explicit permission to use sudo for the listed native packages. In automation only the combination with `--yes` permits noninteractive elevation. Review repository policy and transaction dependencies first. Use a fully updated Arch-family system. If an update is needed, cancel and complete a normal full update separately. No repository refresh, system upgrade or new signing key is requested. An unsupported provider, incompatible installed version, absent manager or failed package transaction requires manual resolution. OS changes cannot be undone by rollback. Do not run the IDE installer as root.

The support floors below are release policy, not a claim that every older tool fails. Prefer the current compatible releases supplied by your distribution. Check the actual executable with `--version` and the active slot with `--doctor`.

| Capability | Minimum or required test | Recommended and evidence |
|---|---|---|
| Bash, coreutils, Python, Git | Bash 4, readlink -e, dirname, Python 3.9 with ssl, tarfile, gzip and hashlib, Git 2 | Current distro packages and CA certificates. Python handles downloads, extraction and hashing. Use sha256sum for external checks. |
| Neovim | 0.12 with LuaJIT, native LSP, :lsp and successful startup | 0.13.0, [official Linux builds](https://github.com/neovim/neovim/releases/tag/v0.13.0), [Tree-sitter requirements](https://github.com/nvim-treesitter/nvim-treesitter/tree/main#requirements) |
| CMake and CTest, Ninja | 3.25 for [preset schema 6](https://cmake.org/cmake/help/v3.25/manual/cmake-presets.7.html), Ninja 1.10 | 3.30+ for [C++26 features](https://cmake.org/cmake/help/latest/prop_tgt/CXX_STANDARD.html), Ninja 1.11+. Check each project's own minimum. |
| Clang C/C++, clangd, clang-format, clang-tidy, llvm-mca, LLDB | 18 series or newer, matching headers, linker and libraries, [lldb-dap](https://lldb.llvm.org/use/lldbdap.html) initialize handshake | Matched 21+ suite. Check setVariable or setExpression and readMemory separately. Adapter capability and ptrace availability vary. |
| GCC and G++ | 11+, working standard library and C++20 smoke | 13+. Use the standard supported by the selected compiler. |
| Plugins and syntax | 17 active locked plugins, Blink [1.10.2 native library](https://github.com/Saghen/blink.cmp/releases/tag/v1.10.2), native Telescope FZF, 12 parser and highlight query checks | Pinned source revisions in tools/installer/sources.json. Parser C sources build directly. No separate parser generator or make required for this installation. |

### Provider guide

Install the distro's Bash, Python 3, coreutils and CA certificates first. All rows use cmake (including CTest), clang, lldb, llvm and GCC. The mapping is in tools/installer/providers.json. The installer can use a versioned lldb-dap matching LLDB when the generic executable is absent. A compatible installed Neovim is preferred. Otherwise the installer verifies a private upstream Linux x86-64 Neovim. For older LLVM install a supported coherent toolchain through your distribution before retrying. No guessed LLVM binary is downloaded.

| Environment under evaluation | Native providers and additional names |
|---|---|
| CachyOS and Manjaro rolling, Arch mapping | pacman, git gcc ninja clang llvm lldb |
| Debian 13, Ubuntu 26.04, Mint 22.3 on noble | apt-get, git g++ ninja-build clang clangd clang-format clang-tidy llvm lldb |
| Fedora 44 | dnf, git-core gcc-c++ ninja-build clang clang-tools-extra llvm lldb |
| openSUSE Leap 16.0 and Tumbleweed | zypper, git-core gcc-c++ ninja clang clang-tools llvm lldb |

These are test targets. See the [tested environments](../README.md#tested-environments) for actual coverage. Arch proper, Ubuntu 24.04, other Mint releases and Fedora 45 have no independent coverage here. Unknown distributions use preinstalled dependencies only. Musl, ARM, WSL and other operating systems are outside this release. Optional tools include LLVM utilities (opt, llc, llvm-objdump, llvm-symbolizer), compiler-rt sanitizers, GoogleTest, Google Benchmark, pkg-config, make, ripgrep, fd or fdfind, fzf, Tree-sitter CLI, perf and Nerd Fonts. Check project-specific CMake dependencies and library linkage separately. The OS can restrict perf and debugging. An executable on PATH is no guarantee of access.

### Desktop clipboard

Run the installer from the local desktop where you will use the IDE. For a new installation, review the native package plan and proceed only if you approve it. For an upgrade, add `--upgrade` to both commands.

```bash
bash "$file" --install-system-deps --plan
bash "$file" --install-system-deps
```

The installer checks executable names on PATH without running clipboard tools or reading your selection. With WAYLAND_DISPLAY it looks for both wl-copy and wl-paste from **wl-clipboard**, or an existing waycopy and waypaste pair. With DISPLAY it also accepts xsel or xclip. When both displays are advertised, an existing usable toolset for either display satisfies the dependency check. If none is found, the plan selects **wl-clipboard** for Wayland or **xclip** for X11 alone. The apt, pacman, dnf and zypper mappings use these package names. Availability depends on your enabled repositories.

Desktop tools join the approved native transaction for a new install or version upgrade. Default user-only, `--no-sudo` and offline installs only give advice about a missing helper. `--yes` alone never authorizes host packages. If a requested package transaction fails, check the error before retrying. The installer keeps the previous activation. You can install the missing tools manually or retry without system package installation when the required tools are present. Rollback never removes system packages.

Headless, SSH, CI and text-console installs skip graphical packages. If you switch to a desktop later, run `bash "$file" --doctor` there and use the suggested manual package command. On unrecognized distributions use your own package manager. A desktop session type alone does not establish display access. Ensure the IDE can reach the same display and run `:checkhealth vim.provider`. Confirm by copying harmless text with **y** in Configure Output and pasting in another application. Inside Neovim use `"0p` for the internal copy. Terminal OSC 52 remains dependent on terminal and provider settings.

## Offline use

On a connected supported host run `bash "$file" --prepare-cache --cache /absolute/cache --yes`. Copy the cache intact to the offline host. Use `bash "$file" --offline --cache /absolute/cache --no-sudo --yes`. Native tools are still required. The default cache is under XDG_CACHE_HOME/nvim-cpp-ide/sources-v1. Each blob uses its SHA-256 as the filename. Missing or corrupted inputs block installation. Preserve a bad cache separately and prepare a fresh one. Offline mode covers installation, not subsequent user-initiated CMake downloads.

## Maintenance

Close active IDE sessions first. Use the same HOME and XDG environment. Keep an independent backup of your preferences and projects. Use absolute user-controlled paths with no symlink components, colons, commas or control characters. Spaces and Unicode are supported.

| Command option | Effect |
|---|---|
| --status | Inspect active version, backups, paths, versions and hashes. |
| --doctor | Also verify startup, native plugins, DAP initialization and both compiler probes in temporary directories. |
| --upgrade | Install a newer release. Entire prior version including local edits remains in its own slot. Review the listed changes and manually port desired edits. |
| --repair | Restage the same revision. Keep prior slot. Modified launchers, links and unknown receipts require manual inspection. |
| --rollback | Verify and smoke-test the previous slot. Add --version VERSION for a particular backup. Edited backups cannot activate without verification. |
| --recover | After interruption, restore the activation recorded in the committed receipt when the pending journal and paths match. Preserve unexpected files for manual review. |
| --import-save-setting | Separately confirm copying only the schema-1 save preference from ordinary nvim into an empty destination. Original and a private backup remain. |
| --uninstall | Verify and remove only the active inventoried files, activation link and launcher. Preserve settings, backups, cache, projects, packages and ordinary nvim. |

The launcher fixes NVIM_APPNAME=nvim-cpp-ide and the installation's XDG roots for its process. XDG_CONFIG_HOME/nvim-cpp-ide points into XDG_DATA_HOME/nvim-cpp-ide/installer-v1. This store holds private version directories, receipts.json, last-install.json and pending.json during switches. Mutable preferences live under XDG_STATE_HOME/nvim-cpp-ide. To reverse preference import, close the IDE and move only the imported cpp-preferences-v1/execution.json to private storage. Avoid merging unrelated journals.

Activation uses a directory lock and an atomic link replacement for upgrades. The launcher, receipt and link are separate writes. A crash can leave staging files or a retained slot. Inspect the reported paths and preserve the store before recovery. Never delete arbitrary XDG directories. System package transactions, power loss and simultaneous changes by the same account cannot be made atomic by this installer.

Exit codes are 0 for success or preview, 1 for conflicts or refusal, 2 for usage, 3 for payload or extraction failure, 4 for prerequisites, 5 for staging, download or smoke failure, 6 for a busy lock, 7 for a PATH conflict or failed setup after installation and 130 or 143 for interruption.
