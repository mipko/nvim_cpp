# Neovim C++ IDE v1.2.0-rc.4

This Linux x86-64 glibc pre-release lets you add C++ files to an ordinary CMake project without converting it or editing its build declarations.

## Add files from Project Structure

1. Open your project as ordinary CMake. Press **Space j v** and select a folder, or select a file to use its parent folder.
2. Press **a** or **+**. Choose **Source + Header**, **C++ Source File** or **C++ Header File**.
3. Type a base name and press **Enter** to check the paths. In files-only mode, press **Shift+Tab**, then **Enter** on **Create Files**.

The tree reveals the files and the central editor opens the new source or header. Existing files block creation. The IDE leaves CMake and target registrations alone in files-only mode. Project rules such as a glob may discover new files later.

- **d** creates a directory. **D** toggles dependency edges.
- **Delete** opens a review. Removing a registration keeps the file. Deleting from disk requires a separate confirmation and moves eligible items to private recovery storage on the same filesystem. Keep the reported recovery path.
- **F1** opens help for the current view. **?** also opens panel help and keeps its backward-search meaning in source buffers.

## Choose how to integrate CMake

**Convert Project** in the Add menu lets you review the configuration and build output before enabling IDE metadata and a synchronization baseline. Compatible projects can use a preset, local settings without presets, or an existing CMake build tree. Configure only projects you trust. CMake can execute project commands.

After conversion, return to Add or use **Review CMake Targets** to inspect registration control and open a verified declaration when available. Conversion alone leaves external targets under CMake control. For a verified managed target, choose files only or explicitly create and register files. Where supported, adding a new managed executable has a separate preview and approval workflow. The IDE cannot safely rewrite arbitrary CMake declarations.

## Keyboard, builds and debugging

**F1** and **F4–F12** now work from Insert mode in Source Code. They dismiss an unaccepted completion, preserve your typed text and leave Insert before running the action. Cancelling returns to Normal mode. Running terminal jobs keep their input.

- **F4** selects the configuration and compiler. **Space b t** selects the build target.
- **F7** builds, **F6** builds and runs, **F5** starts debugging or continues a paused process, and **F8** runs tests. New launches retain the existing save checks and require a successful build. A failed build never launches the old executable.
- **F9** toggles a breakpoint. **F10**, **F11** and **F12** step over, into and out.
- Use **Ctrl+arrows** to move between panes and **Ctrl+Q** to close a closable pane. The tree stays on the left. Compact dialogs support keyboard navigation and indexed colors with ASCII fallback.

## Install or upgrade

The artifacts are unsigned. Verify their origin before executing anything. Download all five assets into an empty directory. Use Bash 4+, Python 3.9+ with TLS and a CA store, coreutils and Git. The user-local install expects compatible CMake, CTest, Ninja, GCC, Clang, LLVM and LLDB tools. Run the plan and check the [prerequisites](https://github.com/mipko/nvim_cpp/blob/v1.2.0-rc.4/docs/INSTALL.md) for details. A normal online install downloads pinned components.

```bash
file=nvim-cpp-ide-1.2.0-rc.4-linux-x86_64.run
sha256sum -c SHA256SUMS
bash "$file" --check
bash "$file" --info
bash "$file" --plan
```

Close running IDE sessions. For a new installation run `bash "$file" --no-sudo`. To upgrade a managed installation, first run `bash "$file" --upgrade --plan`, then `bash "$file" --upgrade --no-sudo`. Use the same account, XDG locations and any custom launcher directory.

PATH setup is optional for Bash, Zsh and Fish. Open a new shell after opting in, or use `"$HOME/.local/bin/nvim-cpp" /path/to/project` with the default launcher location. Check the installation with `bash "$file" --doctor`. To return to a retained version, close sessions, back up your state, inspect `bash "$file" --status` and run `bash "$file" --rollback --no-sudo`. Rollback switches installed code and leaves projects and settings in place.

## Limits

Project options, compilers, generators and toolchains determine which configurations work. Some terminals intercept modified keys. RGB and indexed 16-color checks used pseudoterminals. A physical Linux virtual console was not tested for this release. The advanced extension preview is technical, a previous configure message can remain behind a result dialog, and very long paths can crowd the status line.
