# Neovim C++ IDE v1.2.0

This stable release for **Linux x86-64 with glibc** brings editing, CMake builds, CTest and LLDB debugging into one terminal workspace. Open an ordinary CMake project without conversion or create an IDE-managed project. Review ownership before changing project declarations.

## What changed since RC6

Use **Space j o** to select the directory containing `CMakeLists.txt`. The IDE keeps one active project. Selecting the same root keeps your workspace. Finish running jobs, debugging and reviews before switching. For a different root, confirm **Switch Project** or cancel. With unsaved changes, choose **Save All & Switch** or **Review Changes**. Use **j/k** to select a file and **s** or **d** to mark it for saving or discarding. Confirm with **Apply & Switch**. **Esc** goes back or cancels. Discard drops edits and keeps the file on disk. If a save fails, the current project stays open and earlier saves remain on disk.

- Click a document in the source header, including while typing. A dot (ASCII `*`) marks edits. Path hints distinguish duplicate names. Use the **… +N** overflow control or **F2** in Normal mode to open **Open Files**. You can also use `:NvimCppOpenFiles` or **Ctrl+Shift+F** where the terminal delivers it distinctly. Existing F2 mappings take priority.
- **Alt+Left/Right** cycles open files, including hidden entries. Each document remembers Normal or Insert mode for IDE navigation within the session. Closing the file or switching projects clears that memory.
- **Alt+Shift+Arrows** moves focus between neighboring panes. Return to the same unchanged source view to continue typing at the insertion point. Press **Esc** first to return in Normal mode. **Ctrl+Left/Right** keeps native Insert word motion. **Ctrl+Q** hides a focused panel or leaves the source view with edits preserved. **F1** shows context help. If your terminal or desktop captures modified arrows, use **Ctrl+W** then **h/j/k/l** in Normal mode.
- Click the version or run `:NvimCppAbout` to check the installed version, channel and commit or open the [GitHub project](https://github.com/mipko/nvim_cpp).

## Build and debug

Use **Space b t** to select a build target. **F7** builds, **F6** builds and runs, **F8** runs tests and **F5** starts or continues debugging. Resolve pending saves before building. A failed build blocks a new launch. Set breakpoints with **F9** and use **F10–F12** to step. Watch editing and memory inspection depend on adapter support.

## Configure a project

- Press **Enter** on a preset or compiler to inspect the choices. **Ctrl+S** in Build Configuration runs Configure. **?** shows the selected configuration and the evidence behind the compiler label.
- Press **n** to create a preset or **m** to open the CMake Preset Manager. From the editor, use **Space j P** or `:CMakePresetManager`. Create, derive, duplicate or edit supported configure, build and test presets. Review removal before applying it. Package and workflow definitions are available for inspection.
- Personal presets go to `CMakeUserPresets.json`. Choose Shared explicitly to write `CMakePresets.json`. In the preset editor, **Ctrl+S** saves the definition. **Create & Activate** also configures the project. Review shared changes and check what your repository tracks before saving machine-specific values.
- Press **b** in F4 to select compatible build and test presets. Review whether the build uses preset targets or an explicit IDE target. Independent compiler overrides keep their own build trees. A launch still requires a successful build of the selected executable.

## Follow CMake and check the compiler

- **o** in F4 opens Configure Output. Use **[** and **]** for recent attempts, **/** to search and **y** to copy the command and retained output. Check the text for sensitive values before sharing. History is bounded and local to the session.
- **r** offers Reconfigure (Fresh) on eligible build trees. Confirm only if you can discard cache-only settings. CMake recreates its cache and configuration files and may repeat dependency downloads. The live output opens automatically.
- Compiler details distinguish the actual driver from the compatibility ID reported by CMake. Matching verified driver information can survive a restart. Cached labels do not authorize a build. Incomplete evidence may show just an executable name.

## Install or upgrade

[Linux installer](https://github.com/mipko/nvim_cpp/releases/download/v1.2.0/nvim-cpp-ide-1.2.0-linux-x86_64.run) · [Source archive](https://github.com/mipko/nvim_cpp/releases/download/v1.2.0/nvim-cpp-ide-1.2.0.tar.gz) · [Manifest](https://github.com/mipko/nvim_cpp/releases/download/v1.2.0/manifest.json) · [Release notes](https://github.com/mipko/nvim_cpp/releases/download/v1.2.0/RELEASE_NOTES.md) · [SHA256SUMS](https://github.com/mipko/nvim_cpp/releases/download/v1.2.0/SHA256SUMS)

The five files are unsigned. SHA-256 checks detect changed bytes but do not authenticate the publisher. Verify their origin and place them in an empty directory. Use Bash, Python 3.9 or newer, TLS and a CA store. Review the [prerequisites and offline instructions](https://github.com/mipko/nvim_cpp/blob/v1.2.0/docs/INSTALL.md).

```bash
file=nvim-cpp-ide-1.2.0-linux-x86_64.run
sha256sum -c SHA256SUMS
bash "$file" --check
bash "$file" --info
bash "$file" --plan
```

For a new user-local installation, run `bash "$file" --no-sudo`. Choose **Add to PATH** and open a new terminal, or use `"$HOME/.local/bin/nvim-cpp"`.

To upgrade from RC6, close IDE sessions and back up your settings. Run `bash "$file" --upgrade --plan`, review the paths and dependencies, then run `bash "$file" --upgrade --no-sudo`. Settings and projects stay in place. The previous installation stays in a separate slot. Check `bash "$file" --status`, `bash "$file" --doctor` and `:NvimCppAbout`. To return to a retained RC6 slot, close the IDE and run `bash "$file" --rollback --version 1.2.0-rc.6 --no-sudo`. Rollback leaves system packages and PATH entries in place.

An environment change can require renewed compiler verification. Inspect the selected toolchain in F4 and configure again only after reviewing and trusting the project and its inputs.

For desktop copy, the user-local installer advises you about missing tools. From your desktop session, review `--install-system-deps --plan` and use `--install-system-deps` only if you approve the proposed system changes. Add `--upgrade` for a version upgrade. Wayland uses wl-clipboard and X11 uses xclip or an existing xsel. Headless, offline and no-sudo installs do not force a desktop package. Explicit IDE copies retain register 0 for pasting with `"0p`. Verify desktop access by pasting in another application.

CMake projects and toolchains can execute code. Configure only trusted inputs. Some preset fields require manual editing. Support depends on the installed CMake version, generator, toolchain, package sources and debugger. See the [preset guide](https://github.com/mipko/nvim_cpp/blob/v1.2.0/docs/WORKSTATION.md#cmake-preset-manager).
