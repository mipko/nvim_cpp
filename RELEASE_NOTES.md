# Neovim C++ IDE v1.2.0-rc.3

This Linux x86-64 prerelease focuses on compiler selection for existing CMake projects and recovery for IDE-managed projects. It requires glibc.

## Changes since rc.2

- **F4 opens Build Configuration.** Choose a preset, inspect the detected compiler paths and review the build directory. Selecting a preset returns to the form. Activate **Configure** to apply it. Tab and the arrow keys work in both the graphical terminal and 16-color layouts.
- **Try another compiler in a separate build tree.** Choose GCC, Clang, a custom compiler pair or a toolchain file. CMake evaluates inherited configure presets. The IDE verifies the configured compiler and uses the active compilation database for clangd. Compatible managed projects can reuse their existing native presets. Ordinary CMake projects can also be configured without presets.
- **Find targets in nested projects.** Press **Space b t** to see the current selection, target type, source location and launch eligibility. Select an executable for run and debug. Libraries remain available for building.
- **Recover managed edits after build directory replacement.** The IDE checks project identity and saved verification data before resuming an edit. Review unresolved declaration changes through ProjectSync. Larger project inventories can use bounded additional storage without deleting previous records.

## Existing workflows verified with this candidate

F7 builds, F6 builds and runs, and F5 starts debugging or continues a paused session. The shared save prompt covers pending project edits. A failed build keeps diagnostics available and prevents launching the previous binary. LLDB-DAP supports Watch edits with readback and memory inspection where the adapter and program allow them. The installer retains optional Bash, Zsh and Fish PATH integration.

## Install or upgrade

Download the five release assets into one directory. Verify their origin first. These files are unsigned. Close IDE sessions before changing an installation.

```bash
sha256sum -c SHA256SUMS
file=nvim-cpp-ide-1.2.0-rc.3-linux-x86_64.run
bash "$file" --check
bash "$file" --plan
```

For a fresh installation run `bash "$file" --no-sudo`. To upgrade an existing installation run `bash "$file" --upgrade --no-sudo`. Install missing system tools separately. Run `bash "$file" --doctor` and launch with `"$HOME/.local/bin/nvim-cpp" /path/to/project`. Open a new shell after opting into PATH setup.

## Compatibility notes

- Only configure projects and toolchains you trust. Use **Project default** for pinned compilers and toolchains. Independent direct builds and tests can omit associated build or test preset options. Check the warning before continuing.
- Generator support, compilation databases, debug information and dependencies vary by project. Project warning policies still apply. On a tested Exiv2 revision, Clang 23 rejected extra format arguments under the upstream linux-debug preset in both native CMake and the IDE.
- Private verification storage remains bounded. Back up private state before downgrading. Older versions cannot see records in the new overflow directories.
- Terminal key delivery varies. If Ctrl+S is intercepted, use Tab and Enter on **Configure**. The 16-color layout was tested in a simulated terminal.
