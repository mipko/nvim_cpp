# Neovim C++ IDE v1.2.0-rc.5

Check a project's current configuration, switch targets and investigate a failed build from the status line. This prerelease also makes it easier to review proposed CMake edits before adding a managed executable.

## Project Status

Press **Space j p** in Normal mode, or run **`:ProjectStatus`**. The mapping is installed only when free. On terminals that forward mouse clicks, select a section of the status line directly.

- **Project** opens the project overview.
- **Configuration** opens Build Configuration, also available with **F4**.
- **Target** opens the build target selector, also available with **Space b t**.
- **Activity** opens Build Status. Inspect diagnostics, build output and runtime output separately.

Use Configuration Details for full paths when space is tight. The File Explorer header and status line now use the same panel name. Compact layouts retain essential verification warnings.

## Review a managed executable

In a supported project, run **`:ProjectExtend`**. Inspect each proposed path, the exact CMake changes and the full file contents. **Apply Changes** opens a separate confirmation with **Back** selected. Only proceed if you trust the project. Verification can execute project commands.

If a proposal expires, review it again. If the project itself needs verification, check the details and reconfigure before preparing a fresh proposal. The IDE rejects stale changes. Existing external registrations remain external. Managed editing still requires a separate declaration review with **`:ProjectReviewDeclarations`**.

You can still create source and header files without converting an external project. Use **a** or **+** in Project Structure. New build, run and debug requests retain the save checks. A failed build blocks launching the old executable.

## Install or upgrade

The artifacts are unsigned. Verify their origin before executing anything. Download all five assets into an empty directory. Use Bash 4+, Python 3.9+ with TLS and a CA store, coreutils and Git. The user-local install expects compatible CMake, CTest, Ninja, GCC, Clang, LLVM and LLDB tools. Run the plan and check the [prerequisites](https://github.com/mipko/nvim_cpp/blob/v1.2.0-rc.5/docs/INSTALL.md) for details. A normal online install downloads pinned components.

```bash
file=nvim-cpp-ide-1.2.0-rc.5-linux-x86_64.run
sha256sum -c SHA256SUMS
bash "$file" --check
bash "$file" --info
bash "$file" --plan
```

Close running IDE sessions. For a new installation run `bash "$file" --no-sudo`. To upgrade a managed installation, first run `bash "$file" --upgrade --plan`, then `bash "$file" --upgrade --no-sudo`. Use the same account, XDG locations and any custom launcher directory.

PATH setup is optional for Bash, Zsh and Fish. Open a new shell after opting in, or use `"$HOME/.local/bin/nvim-cpp" /path/to/project` with the default launcher location. Check the installation with `bash "$file" --doctor`. To return to a retained version, close sessions, back up your state, inspect `bash "$file" --status` and run `bash "$file" --rollback --no-sudo`. Rollback switches installed code and leaves projects and settings in place.

## Limits

This prerelease targets Linux x86-64 with glibc. Project settings, generators and available toolchains determine which configurations work. The IDE cannot rewrite arbitrary external CMake projects. Some terminals intercept modified keys or mouse input. RGB and indexed 16-color checks used pseudoterminals. Physical Linux virtual consoles were not tested.
