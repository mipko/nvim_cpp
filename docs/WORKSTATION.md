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

## Tree operations

Focus Project Structure with **Space j v**. Select the root, a directory, a file for its parent directory or a target with a unique source directory. For a child project, open it with Enter first.

- **d** creates one ordinary folder. Spaces and Unicode are supported. Hidden, build and configuration names are reserved. Type a name, press Enter to finish editing, then use Tab or Shift+Tab to focus the desired button and Enter to confirm. Esc backs out of editing, then cancels.
- **a** or **+** opens Add Project Item. Use arrows or j/k and Enter. For ordinary CMake choose Source + Header, C++ Source File or C++ Header File. Enter a base name and press Enter to review the exact paths. Shift+Tab then Enter confirms Create Files. This does not configure the project. CMake can still discover new files through its own rules.
- **Convert Project** opens the ProjectAdopt review. Choose the preset or another supported configuration. Confirm only for trusted projects. CMake runs project commands. Conversion records IDE metadata and a private baseline. **Review CMake Targets** can open a known declaration. Where supported, review a new managed executable separately through ProjectExtend. Existing CMake declarations remain external.
- For managed files choose registration or files only with Up/Down after editing. Focus registration and press Enter to choose an eligible target. Check the target and paths before activating Create & Register. **/** searches and **K** shows the full target details. Existing File registers a source or header from the selected folder without copying it. A new nested project is independent. Use `:ProjectSubprojects` separately for integration.
- **Delete** opens a review. Removing a managed file detaches it from **all listed managed targets**. Removing a target keeps its files. Resolve dependent links or a last-source conflict first. External CMake registrations require a separate authorized workflow. Deleting an external input can break a build even when there is no recorded membership.
- To remove a disk item, select Delete from disk or Review impact. Inspect directory Details. Save & Review returns to a fresh review. The separate final confirmation starts on Cancel. Use Tab to reach the destructive button. Esc cancels. Reopen the operation if contents changed.

Linux disk removal moves the reviewed item to a new private directory under `stdpath("state")/cpp-transactions-v1`. Keep the location shown on completion or in `:messages`. There is no automatic purge. To restore, first check that the original path is vacant, then move the preserved item back without overwriting anything. Re-register managed files separately. For interrupted transactions inspect `:ProjectRecover` before making further changes. Never replace a conflicting file. The move requires the same filesystem, an owned regular single-link file or directory, and no links, hidden items or protected inputs. Review is bounded to 2,048 entries including the root of the selection, 32 levels and 32 MiB of file data. Managed physical removal requires a verified native configuration. A failed refresh after commitment requires verification with F4.

**F1** opens help for the active panel or dialog. Close it with F1, Esc, q or Ctrl+Q. Page Up and Page Down scroll. **?** also opens panel help. F4 retains its configuration details on **?**. Source **?** remains backward search. In a running terminal press **Ctrl-\ Ctrl-N** to leave job input before using help. In Source Code, F1 and F4–F12 work in Normal and Insert modes. They dismiss unaccepted completion suggestions and leave Insert before running. Cancelling a dialog returns you to Normal mode with your edits intact. F2, F3, dialog fields and command-line input keep their own bindings. Terminals and multiplexers must transmit distinct function, Delete and modified arrow keys. If necessary use the normal-mode key notation with `:execute "normal \<F1>"` or `:execute "normal \<Del>"` in the tree. Use standard Ctrl-W h/j/k/l for split navigation when modified arrows are unavailable. Ctrl-S and Ctrl-Q may be intercepted by terminal flow control.

## Working with projects

**Forms.** Use **Tab** or **Shift+Tab** between controls. Press **Enter** to edit, choose or browse, **←/→** for options and **Space** to toggle. Use **e** for direct path editing, **b** to browse, **Esc** to cancel editing and **Esc** again to close. Activate the final action or press **Ctrl+s**. Errors appear above the buttons.

**Create.** **Space j n** starts a C++ project. Select a parent and enter a project name. The child folder follows the name unless overridden. Clear **Create project directory** to use an empty folder directly. Verify the destination, compiler, language standard, testing, benchmark and Git settings. **Create Project** generates the selected files and configures the project.

**Browse.** Use **p** to edit the path, **Enter** to descend, **h** to go up, **.** to show hidden entries and **s** to select. Where creation is available, **n** suggests a name. Accepting it creates a real folder immediately, even if you later cancel the project. A folder created in the wizard becomes the destination directly.

**Edit.** **Space j a** opens Add Project Item. Managed projects also offer library and executable creation. **Space j r** removes selected registrations and keeps files on disk. Use **Space j i** to register them again. Select files or directory mode, browse to the folder, check the list with **Space**, filter with **/** and select a destination. Directory mode starts with all eligible files checked. Internal files stay in place. External files are copied. Nested CMake roots use subproject options. **Space j I** copies a whole project into a new or empty workspace.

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

## Project Status and managed target review

In Normal mode press **Space j p** or use **:ProjectStatus**. The mapping is added only when free. On terminals that forward mouse input, left-click a project name for its overview, the configuration for F4, the build target for Space b t or the current activity for Build Status. The compiler, buffer role and cursor position are informational. Compact labels affect display only. If the terminal is too small for a sheet, enlarge it and reopen the command.

Use j/k or the arrow keys to select, Tab to move focus, Enter to open and Esc to close. Use Configuration Details to read the full paths. Copy Path places the build directory in Neovim's unnamed register. Copy Root does the same for the source root. Build Status can reveal retained build output, diagnostics and runtime output separately. Unavailable actions explain why. A failed operation does not authorize launching a previous binary. Check **:messages** for history.

For compatible projects, **:ProjectExtend** offers a new managed executable. Inspect every proposed path with j/k and Enter. In Exact CMake Changes use [ and ] for files, j/k or Page Up and Page Down to scroll, and Tab then Enter for Full Contents on a modification. A doubled backslash represents a literal backslash and \xHH a byte. Esc returns to the summary. Use q to cancel the review.

Apply Changes or a opens a separate confirmation with Back selected. Move to Apply Changes and press Enter only after reviewing the CMake hook and trusting the project commands. Verification can execute project code. Only the current configuration is verified. Existing external registrations stay external. Successful verification still requires **:ProjectReviewDeclarations** before managed editing. If verification fails after commitment, inspect the reported changes and recovery evidence before continuing.
