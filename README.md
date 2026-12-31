# Neovim C++ IDE — Terminal-Native C++ Engineering Environment

A C++ development environment built around Neovim, CMake, Clang/LLVM and LLDB-DAP. Edit a translation unit, follow a diagnostic, step into a call and inspect generated code in the same terminal. The launcher keeps the IDE separate from your regular Neovim setup.

**[v1.2.0](https://github.com/mipko/nvim_cpp/releases/tag/v1.2.0)** is the stable release for Linux x86-64 with glibc. Use the [tested environments](#tested-environments) to check your toolchain before installation.

![SignalLab in the installed IDE with Project Structure, clangd inlay hints and the active CMake preset](docs/screenshots/development.png)

[Installation](docs/INSTALL.md) · [Keyboard reference](docs/KEYBINDINGS.md) · [Project workflow](docs/WORKSTATION.md) · [Debugger guide](docs/DEBUGGER.md) · [Release notes](RELEASE_NOTES.md)

Use **Space j p** or **`:ProjectStatus`** to inspect project, configuration, target and build activity. See the [review controls](docs/WORKSTATION.md#project-status-and-managed-target-review) before applying a managed extension.

Open the [CMake Preset Manager](docs/WORKSTATION.md#cmake-preset-manager) with **Space j P**. In **F4** use **n** to create a preset, **b** for build and test choices, **o** for Configure Output and **r** to review a fresh configuration. Press **?** to inspect driver evidence and CMake identification.

## Documents and projects

Use **Space j o** to select the directory containing `CMakeLists.txt`. The IDE keeps one active project. Selecting the same root keeps your workspace. Finish running jobs, debugging and reviews before switching. For a different root, confirm **Switch Project** or cancel. With unsaved changes, choose **Save All & Switch** or **Review Changes**. Use **j/k** to select a file and **s** or **d** to mark it for saving or discarding. Confirm with **Apply & Switch**. **Esc** goes back or cancels. Discard drops edits and keeps the file on disk. If a save fails, the current project stays open and earlier saves remain on disk.

- Click a document in the source header, including while typing. A dot (ASCII `*`) marks edits. Path hints distinguish duplicate names. Use the **… +N** overflow control or **F2** in Normal mode to open **Open Files**. You can also use `:NvimCppOpenFiles` or **Ctrl+Shift+F** where the terminal delivers it distinctly. Existing F2 mappings take priority.
- **Alt+Left/Right** cycles open files, including hidden entries. Each document remembers Normal or Insert mode for IDE navigation within the session. Closing the file or switching projects clears that memory.
- **Alt+Shift+Arrows** moves focus between neighboring panes. Return to the same unchanged source view to continue typing at the insertion point. Press **Esc** first to return in Normal mode. **Ctrl+Left/Right** keeps native Insert word motion. **Ctrl+Q** hides a focused panel or leaves the source view with edits preserved. **F1** shows context help. If your terminal or desktop captures modified arrows, use **Ctrl+W** then **h/j/k/l** in Normal mode.
- Click the version or run `:NvimCppAbout` to check the installed version, channel and commit or open the [GitHub project](https://github.com/mipko/nvim_cpp).

## Quick start

[Linux installer](https://github.com/mipko/nvim_cpp/releases/download/v1.2.0/nvim-cpp-ide-1.2.0-linux-x86_64.run) · [Source archive](https://github.com/mipko/nvim_cpp/releases/download/v1.2.0/nvim-cpp-ide-1.2.0.tar.gz) · [Manifest](https://github.com/mipko/nvim_cpp/releases/download/v1.2.0/manifest.json) · [Release notes](https://github.com/mipko/nvim_cpp/releases/download/v1.2.0/RELEASE_NOTES.md) · [SHA256SUMS](https://github.com/mipko/nvim_cpp/releases/download/v1.2.0/SHA256SUMS)

Download all five files into an empty directory. Check their origin before running the installer. SHA-256 checks detect changed bytes. The release is unsigned.

```bash
sha256sum -c SHA256SUMS
file=nvim-cpp-ide-1.2.0-linux-x86_64.run
bash "$file" --check
bash "$file" --plan
bash "$file" --no-sudo
bash "$file" --doctor
"$HOME/.local/bin/nvim-cpp" /path/to/project
```

To upgrade from RC6, close IDE sessions and back up your settings. Run `bash "$file" --upgrade --plan`, review the paths and dependencies, then run `bash "$file" --upgrade --no-sudo`. Settings and projects stay in place. The previous installation stays in a separate slot. Check `bash "$file" --status`, `bash "$file" --doctor` and `:NvimCppAbout`. To return to a retained RC6 slot, close the IDE and run `bash "$file" --rollback --version 1.2.0-rc.6 --no-sudo`. Rollback leaves system packages and PATH entries in place.

An environment change can require renewed compiler verification. Inspect the selected toolchain in F4 and configure again only after reviewing and trusting the project and its inputs.

For desktop copy, run the installer from your graphical session. Review `--install-system-deps --plan` and use `--install-system-deps` to approve missing system tools, including wl-clipboard on Wayland or xclip on X11 (an existing xsel also works). The default user-only installation reports missing tools and keeps the internal register available. Headless, offline and no-sudo installations do not require graphical clipboard packages. See [desktop setup](docs/INSTALL.md#desktop-clipboard). If paste fails, run `--doctor` in that session and `:checkhealth vim.provider` in the IDE. Terminal OSC 52 needs terminal and provider support. A sent request does not guarantee desktop paste.

Choose **Add to PATH** for Fish, Bash or Zsh, then open a new terminal and run `nvim-cpp`. **Skip** keeps the full path shown above. See [PATH setup](docs/INSTALL.md#launch-from-any-directory) for automation.

Run as your regular user. Review the plan, install any missing system tools and repeat the check. The installer stages a separate application, verifies startup and compiler probes, then activates it. A directory opens its top-level CMake file. You can pass a source file instead.

| Requirement | Minimum for v1.2.0 |
| --- | --- |
| Host | Linux x86-64, glibc, Bash 4, coreutils, Python 3.9 with TLS, CA certificates, Git 2 |
| Editor | Compatible Neovim 0.12+ or installer-managed Neovim 0.13.0 |
| Build | CMake and CTest 3.25+, Ninja 1.10+, GCC and G++ 11+ |
| LLVM | Clang and Clang++, clangd, clang-format, clang-tidy, LLVM-MCA, LLDB and lldb-dap 18+ |
| Additional features | Project test and benchmark libraries, sanitizer runtimes and Linux perf as needed |

Online bootstrap downloads pinned inputs from GitHub. For an offline installation, first use `bash "$file" --prepare-cache --cache /absolute/cache --yes` on a connected machine. Transfer the complete cache, preinstall native tools and use `bash "$file" --offline --cache /absolute/cache --no-sudo`. CMake projects can have their own network dependencies.

<details>
<summary>Installer dependency check and proposed downloads</summary>

![User-local installer showing actual tool versions, downloads and installation prompt](docs/screenshots/installer.png)

</details>

## Add files to an existing project

Open an ordinary CMake project, focus Project Structure with **Space j v** and select a folder. Press **a** or **+**, choose **Source + Header** and type a base name. Press **Enter** to review both paths, then **Shift+Tab** and **Enter** on **Create Files**. Files-only creation needs no configuration or conversion. Project scripts can discover the new files on a later configure.

Use **Convert Project** in the same menu to review optional IDE integration. **Review CMake Targets** explains which targets can receive registrations. Existing CMake targets remain external unless you separately approve a supported change. See [tree operations](docs/WORKSTATION.md#tree-operations) for managed registration, directory creation and recoverable disk removal.

## From source to a running program

**F1** opens context help. In Source Code, **F1** and **F4–F12** work in Normal and Insert modes. Insert mode ends before the action runs.

Open a project you are prepared to execute. Choose ordinary CMake mode to leave its source layout alone. Press **F4** for Build Configuration. Choose a preset if available, review the compiler and build directory, then select **Configure**. For debugging, use a configuration with debug information. The IDE uses the CMake File API for configured targets. The preset determines how to compile, the build target determines what F7 builds and the launch selection identifies the executable.

| Keys | Action |
| --- | --- |
| **F4** · **Space b t** | Configure a preset and compiler · choose the build target (initially `all`) |
| **F7** · **F6** | Build the selected target · build and run the application |
| **F8** | Build default targets and run CTest |
| **F9** · **F5** | Toggle a breakpoint · build and debug, or continue when paused |
| **F10** · **F11** · **F12** | Step over, into or out |
| **Space b o** · **Space b q** | Toggle runtime output · inspect build diagnostics |
| **gd** · **K** · **Space r n** | Go to definition · hover documentation · rename with clangd |
| **Space f f** · **Space f g** | Find files · search text with ripgrep |

If there are unsaved project files, review the list before the incremental build. **Save All** writes them through normal editor hooks. **Don't ask again** remembers this preference across projects and sessions. **Space b s** restores the prompt. A failed save or build stops the launch.

![Unsaved Changes dialog with a modified source file and the persistent save option](docs/screenshots/unsaved.png)

The runtime pane shows program output, elapsed time and exit status. **Ctrl+Q** hides a focused auxiliary pane. A new debug session opens output automatically and respects manual hiding during that session.

![Runtime Output showing six samples, mean 42 and exit status zero](docs/screenshots/runtime.png)

## Debugger and Memory Inspector

Use debug symbols and disable optimization for predictable stepping. Pause before a value is consumed. **Space d w w** focuses Watches. Add an expression with **+**, expand with **o** or press **Enter** to edit a writable value. The IDE reads it back from the selected frame. Optimized values, ambiguous expressions or unsupported adapters can prevent an edit.

![LLDB stopped before output with average and threshold in Watches and Scopes](docs/screenshots/debugger.png)

Press **i** in Watches to inspect storage, or **Space d m a** to enter an address. The read-only Memory Inspector supports byte order, numeric formats and location history. **Space d l** shows registers and disassembly. The screenshot shows address entry before any memory is read.

![Memory Inspector and the Go to Memory Address dialog in a stopped session](docs/screenshots/memory.png)

## Project management

- **Space j o** opens or switches projects. In Project Structure, **Enter** expands folders or opens a file in the central editor. **Space j h** switches between header and source.
- **Space j n** creates a project with a compiler, language standard and optional GoogleTest, Google Benchmark and Git support. **Space j a** opens Add Project Item. **Space j i** imports files or directories. **Space j r** removes registrations and retains files.
- CMake remains authoritative. **Space j A** offers conversion to an IDE-managed view. **Space j s** compares external changes with the recorded baseline. Inspect the proposed action before restoring files. The IDE restricts automated edits to supported declarations. Use **Space j S** for reviewed subproject operations.

![New Project form with language standard, compiler, testing and Git options](docs/screenshots/project.png)

## Diagnostics, sanitizers and performance

Run clang-tidy on a file or project with **Space a t** or **Space a T**. Use **Space a f** to format and **Space a c** to check. With the matching Clang presets and runtimes available, **Space a a**, **Space a u** and **Space a s** configure, build and run ASan + UBSan, standalone UBSan and TSan respectively. **Space a d** returns to Clang Debug.

Select an optimized Clang configuration with a verified compilation database. **Space p a** shows assembly, **Space p i** emits LLVM IR and **Space p v** and **Space p o** show vectorization and optimization reports. Select instructions visually and use **Space p m** for LLVM-MCA. Run a configured Google Benchmark with **Space p b**. Use **Space p s** for perf stat or **Space p r** for record and report where kernel permissions allow.

## Linux consoles

The IDE adapts to RGB, indexed, ANSI and monochrome terminals. `:IdeTerminal` reports the detected mode. Use **Alt+Shift+Arrows** to move between panes or **Ctrl+W** followed by **h/j/k/l** when the console intercepts modified arrows. **Space b C** is an alternative to **Ctrl+Q**.

![LLDB Watches on the Ubuntu Linux kernel virtual console in a KVM guest](docs/screenshots/console.png)

Screens are captures of earlier installed builds using disposable projects. The console image comes from a Linux kernel virtual terminal in a VM. Physical console hardware was not tested.

## Tested environments

The table records an earlier installer validation campaign. It does not establish v1.2.0 acceptance on every distribution. Every row covered user-local installation, upgrade, startup, compiler and CTest smoke tests and LLDB-DAP initialization. The native host used a cold online install. Guest systems started with earlier cold installations and upgraded offline to the version under test. System tools were provisioned separately. The table distinguishes live debugging from adapter capability checks.

| Distribution | Environment | Clang | Live debug | DAP memory reads advertised |
| --- | --- | --- | --- | --- |
| CachyOS rolling | Native host | 23.1.7 | Yes | Yes |
| Manjaro rolling | Chroot in Debian VM | 23.1.7 | Unverified | Yes |
| Debian 13.8 | KVM | 19.1.7 | Unverified | No |
| Ubuntu 26.04.1 | KVM, kernel console | 21.1.8 | Yes | Yes |
| Linux Mint 22.3 | Chroot in Debian VM | 18.1.3 | Unverified | No |
| Fedora 44 | KVM | 22.1.8 | Unverified | Yes |
| openSUSE Leap 16.0 | KVM | 21.1.8 | Unverified | Yes |
| openSUSE Tumbleweed 20261216 | KVM | 23.1.7 | Unverified | Yes |

The earlier campaign covered 285 regression groups and 32 installer checks. The RC6 terminal checks used pseudoterminals, with no physical VT test. Privileged package provisioning was tested for planning and refusal only. Chroots do not establish boot or desktop integration. Memory Inspector is unavailable with the tested Debian and Mint adapters. LLDB Python support was incomplete on Leap. Host policy may restrict debugging or profiling. Other distributions, architectures and musl are outside this matrix.

## Maintenance

Close active sessions and use the same account and XDG directories. Run `bash "$file" --status` to inspect installed versions. With a newer installer use `--upgrade`. Use `--rollback` to validate and restore the preceding version, `--repair` to restage the current revision or `--uninstall` to remove the verified active installation. Projects, preferences, backup versions and system packages are retained. See [installation and recovery](docs/INSTALL.md).

## Contributing and license

Read [CONTRIBUTING.md](CONTRIBUTING.md) for the isolated test runner and review process, and [ARCHITECTURE.md](ARCHITECTURE.md) for module boundaries. Project code is available under the [MIT License](LICENSE), copyright 2026 Mirko Cetković (mipko). [Third-party dependencies](THIRD_PARTY.md) retain their own licenses.
