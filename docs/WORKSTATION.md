# Workstation guide for Linux

## First session

Open a source or header under a CMake project or use **Space j o**. The pinned explorer follows that tab. Inspection may list presets. Configure, build and launch require an explicit action and can execute project code. Choose **Open as ordinary CMake project** to work without creating IDE metadata. **Space j A** reopens conversion. Review the configuration and press **Convert Project** to create the verified view and a private baseline.

1. **F4** opens Build Configuration. Use **Tab** or **Shift+Tab** to move between fields. With multiple presets, press **Enter** on the preset field and choose one to return to the form. A single preset is identified automatically. With no preset, review the local build settings. Use the arrow keys to select a compiler. Check the proposed build directory, then activate **Configure**. **Esc** cancels the form. **?** shows details. Use **:CMakeBuildDirectory** for advanced directory selection, **:CMakeConfigure** for a fresh graph and **:CMakeConfiguration** to switch multi-config graphs.
2. **F7** builds `all` by default. **Space b t** changes only the build target. **F6** builds and runs an executable. **F5** debugs it. Choose a launch executable only for genuine ambiguity. **Space b l** clears a launch preference.
3. Check the exit status above the output. **Space b o** returns to the reusable output panel. **F8** builds and runs CTest. On failure see **Space b q** for the command output.
4. **Space j o** opens another project. Switch between tabs with **gt** or **gT**. Finish active work before changing projects.

## Choosing a compiler and target

**Project default** keeps the project’s compiler selection. Choose it for presets that pin compiler paths or a toolchain. For an independent configuration, select a detected pair or specify absolute paths under **Custom compiler / toolchain**. CMake evaluates the configure preset. A compiler override uses a separate build tree. For a matching native project, the IDE can select an existing compatible preset. Direct builds and tests in a separate tree can omit associated build or test preset settings. Read the warning before continuing.

Use **Space b t** to inspect target types and source directories. A subdirectory can contain several targets. A library is a build target only. Select an executable to use it for run and debug. After changing CMake declarations, reconfigure to refresh the target list.

If a managed edit requires verification, review **Details** before choosing **Configure & Retry**. An unresolved change can still require **ProjectSync**. Back up private state before downgrading. Earlier versions cannot read records stored in the new overflow directories.

## Save before execution

**F7** builds the selected target. **F6** and a new **F5** build the resolved application and its dependencies. **F8** builds the default project targets and runs CTest. Each request invokes an incremental build, even with no edits. **F5** at a breakpoint continues without saving or rebuilding. **Space d D** or `:DebugRestart` starts a fresh session. Canceling the save leaves the current session alive.

- **Save All** writes the listed files through normal Neovim write hooks. The list includes hidden buffers, relevant headers and CMake inputs. Name an unnamed source with `:saveas` before retrying. Close or resolve conflicting aliases manually.
- Use **Tab** or **Shift+Tab** to focus the list, checkbox or buttons. **↑/↓** and **PageUp/PageDown** move through long lists. Use **←/→** for a long path. **Space** toggles the checkbox and **Enter** activates the focused button. **Esc** or **Ctrl+Q** cancels without saving.
- **Don't ask again** takes effect after all listed saves succeed. It covers future projects and restarts. **Space b s** or `:SaveBeforeExecution` opens the current setting. Clear the checkbox and choose **Apply** to restore prompts. The preference lives in the private Neovim state directory under `cpp-preferences-v1/execution.json`. The older Lua flag for saving sources in standalone commands does not control this setting.
- If a save fails, **View File** opens the affected buffer. Earlier successful saves remain on disk. Review any changes made by save hooks or another editor. If the settings file cannot be updated, saves still count and you can retry the preference separately.
- Build output streams into the bottom panel. **View Build Errors** or **Space b q** opens quickfix. Press **Enter** on a diagnostic to jump to its location. **Ctrl+Q** hides the auxiliary pane. A failed save, configure or build stops the request. A change detected while building cancels the pending launch. Make the correction and repeat the command.
- While a build or a live session owns the workspace, conflicting operations are rejected. `:ProjectCancelOperation` cancels a pending CMake process and prevents its continuation. Wait for completion before retrying. An explicit debugger restart waits for the old session to close before building.


See the [keyboard reference](KEYBINDINGS.md) for all command groups.

## Terminal and focus

Color detection runs at startup. **:IdeTerminal** reports the endpoint, terminfo count, active color mode and glyph policy. Indexed modes use terminal foregrounds and backgrounds. Eight-color consoles use base colors and supported bold text. **TERM=linux** never enables RGB. The IDE leaves your terminal palette and environment alone. Over SSH and tmux the advertised inner terminal limits automatic selection. A terminal that does not advertise its full capability may receive fewer colors.

Set `vim.g.cpp_color_mode` before `core.terminal.setup()` to select `"rgb"`, `"256"`, `"16"`, `"8"` or `"mono"`. Linux caps the selection at its reported ANSI depth. Set `vim.g.cpp_ascii = true` or launch with `NVIM_CPP_ASCII=1` for simpler symbols. To reload use `:colorscheme cpp-terminal` in indexed mode or `:colorscheme catppuccin-mocha` in RGB mode. The palette and active pane decorations are reapplied on colorscheme changes.

Use **Ctrl+arrows** from normal or terminal input mode. The active pane uses its title and available shared split edges. **Ctrl+Q** keeps the left tree pinned, hides an auxiliary pane without terminating its job or debugger, and preserves unsaved source buffers. Focus returns to the editor. **Ctrl+w h/j/k/l** and **Space b C** or **:PanelClose** are keyboard alternatives. A popup owns its controls until accepted or canceled. Some terminals or multiplexers intercept these sequences. Check your key bindings first. If software flow control consumes Ctrl+Q, optionally run `stty -ixon` in that terminal before starting Neovim and restore it with `stty ixon` afterward if it was enabled. The IDE never changes shell or tmux settings.

Use Enter on a Quickfix entry to jump. Use `:cnext`, `:cprevious` and `:cclose` as needed. Use `:ProjectCancelOperation` for supported pending engine work. Cancellation cannot undo a committed transaction or guarantee termination of descendants.

## Working with projects

**Forms.** Use **Tab** or **Shift+Tab** between controls. Press **Enter** to edit, choose or browse, **←/→** for options and **Space** to toggle. Use **e** for direct path editing, **b** to browse, **Esc** to cancel editing and **Esc** again to close. Activate the final action or press **Ctrl+s**. Errors appear above the buttons.

**Create.** **Space j n** starts a C++ project. Select a parent and enter a project name. The child folder follows the name unless overridden. Clear **Create project directory** to use an empty folder directly. Verify the destination, compiler, language standard, testing, benchmark and Git settings. **Create Project** generates the selected files and configures the project.

**Browse.** Use **p** to edit the path, **Enter** to descend, **h** to go up, **.** to show hidden entries and **s** to select. Where creation is available, **n** suggests a name. Accepting it creates a real folder immediately, even if you later cancel the project. A folder created in the wizard becomes the destination directly.

**Edit.** **Space j a** adds libraries, executables or files. **Space j r** removes selected registrations and keeps files on disk. Use **Space j i** to register them again. Select files or directory mode, browse to the folder, check the list with **Space**, filter with **/** and select a destination. Directory mode starts with all eligible files checked. Internal files stay in place. External files are copied. Nested CMake roots use subproject options. **Space j I** copies a whole project into a new or empty workspace.

**Inspect.** **Space j v** focuses the explorer beside your code. Use **Enter** to open files or toggle branches, **l/h** to expand or collapse, **d** to show dependencies, **/** to filter, **x** to clear, **r** to refresh and **q** to return to code. A child opens its standalone root. **Space j h** uses clangd and then bounded project matching. If several candidates remain, choose by relative path and target.

**External edits.** F4 updates the active working graph. **Space j s** compares against the approved configuration. Use **Tab** to reach details, then **Enter**. Updating preserves current CMake files. Restoring overwrites the reviewed top-level CMake files only after a backup and explicit confirmation. **Esc** returns or cancels. Save conflicting edits and reopen the review if inputs changed. An old manifest with no verified baseline can be updated but has no restore source. A changed include, dynamic input or missing evidence can require validation. Compile database availability depends on the project and generator. Multi-config databases may contain multiple command lines for a file. Check the actual build for configuration-specific flags.

**Extend or compose.** **:ProjectExtend** can add a new managed executable in the supported subset or recover an exact generated scope from a complete candidate. **Space j S** copies an independent child or registers an existing nested project under explicit review. Only the supported managed executable to simple static library PRIVATE connection is available. Configure both projects separately first. Choose the mode, source, optional link and destination in one form. Build after the probe. Existing declaration conflicts can require **:ProjectReviewDeclarations**. Detachment keeps child files. See the [project overview](../README.md#project-management).

**Recover.** Finish other writers, keep backups and run `:ProjectRecover [absolute-directory]` at the parent. Compare current paths, digests and commit stage. Close with q or Esc. If safe, **a** applies the displayed recovery. Preserve unfamiliar files and unresolved private evidence for manual comparison. A committed edit with failed refresh needs reconfiguration and review. Never remove a reservation based on age.

## Diagnose and measure

Use Debug for stepping. **Space d l** toggles the bottom registers and disassembly panes. **Space d u** toggles the right debugger column independently. **Space d w w** focuses Watches. **Space d q** opens the REPL. In Watches, use **o** to expand, **Enter** for Edit Value and **i** for read-only memory inspection. See the [debugger guide](DEBUGGER.md) for the full key list. Break before a function call, press F11 and check parameters and stack. Stop the process before inspecting registers. Use the stopped LLDB REPL for supported commands such as `memory read -c 8 &values`. Optimized code may omit variables or reorder lines.

The three sanitizer shortcuts request configure, build and run. Check observed flags in the run header and read the actual diagnostic. UBSan may recover by default. Leak detection depends on the runtime and process tracing environment. Do not change kernel policy to force a result.

Use Clang for LLVM output. In assembly select a short instruction sequence with V before Space p m. LLVM-MCA models execution. Measure hardware separately with an optimized unsanitized executable and a host permitting perf. Keep the profiled executable for symbol resolution. Response files, wrappers, compiler extensions outside the allowlist, ambiguous artifacts and unsupported preset layouts can stop an operation. Use direct single-config Ninja presets with `build/<preset>`. Reconfigure if compile commands change. Preserve unrelated root databases manually before opting into the IDE symlink.

## Installation and recovery

See [Install alongside Neovim](INSTALL.md). Use the separate nvim-cpp launcher. A managed installation keeps its plugin and parser data in the activated version slot. Close running sessions before upgrades, repairs or rollback. Use --doctor to verify the active version. Ordinary Neovim and its preferences remain separate.
