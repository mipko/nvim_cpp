# Architecture

## Startup and workspace

`init.lua` sets terminal capabilities before loading options, mappings, autocmds and plugins. `lua/core/terminal.lua` supplies semantic highlights and glyph choices. `core.workspace` tracks the central source editor and auxiliary windows per tab. A pinned project tree opens files by model identity. The statusline consumes cached state. Native forms share `core.project.dialog` and related surface and browser code. The managed launcher selects a separate Neovim application and versioned data directory.

## CMake and project state

`core.cmake` coordinates explicit configure, build and launch operations. It owns process execution and query setup. `core.project.discovery` reads the File API, validates references and binds results to source and build roots and configuration. Preset, build target and launch preference have different meanings. A library can be built but cannot be launched. Stale evidence must be refreshed before dependent work continues.

Ordinary projects can build without `.project.json`. The project model and metadata support managed operations. The active graph, saved comparison baseline and private observation history have distinct roles. One missing target in an evaluated configuration does not establish deletion. Synchronization compares reviewed inputs against current evidence. External CMake control flow stays external.

Managed edits use bounded, representable declarations. Transactions check input bytes, conflicting buffers and filesystem identity before writing. The journal supports explicit recovery after interruptions. A committed edit can be followed by an unsuccessful configure. Logical removal keeps source files. Parent and child project identities remain distinct during composition.

## Project Structure and context help

The tree binds buffer-local actions through core.context. Help inspects these entries and existing mappings without running discovery. The shared sheet uses project.dialog and surface for inline editing, scrolling and focus restoration. The tree captures an exact row and workspace before invoking project.items, import, remove or the nested creation transaction. The same contextual picker serves ProjectAdd and Space j a. The advanced managed form remains available through More managed options.

Physical creation and registration are independent. tree_files shares the source templates, reserves the project journal, and exclusively creates names through the pinned Linux parent. A pair becomes visible one file at a time. On failure only a matching receipt and original bytes allow rollback. A concurrent edit or uncertain commit requires inspection. No configure follows a files-only operation. An external glob may observe new paths later.

tree_targets checks the current selection, observation and whole managed fragment before offering registration. The managed transaction remains the authority at apply time. File API backtraces support navigation to verified local declarations. The Add conversion screens use the ProjectAdopt engine and baseline journal. Schema 2 does not grant mutation rights. A compatible extension requires its own ProjectExtend preview and a separate declaration review.

Disk removal has a separate review and confirmation. tree_impact verifies bounded inventory, buffers, Git tracking and recovery before moving one reviewed object. tree_files pins the parents for Linux no-replace operations. A managed transfer runs after the normal probe and before journal commitment. The journal records displacement before the move. Recovery never replays a move from saved paths. Preserve unresolved evidence and distinguish commitment from refresh. The older removal API continues to prohibit physical deletion.

## Execution and inspection

`core.save` collects relevant changes before building. A successful save can persist a user preference in the state directory. Build, run, new debug and test requests share this gate. A failed operation ends its continuation. An existing paused debug session continues directly. Build output, quickfix diagnostics and runtime output are separate surfaces.

LLDB-DAP sessions use nvim-dap. The modules in `lua/core/debug` bind watches, edits and memory reads to the stopped session and frame. Edits require fresh readback. Memory inspection is read-only. `core.lowlevel` provides registers and disassembly. `core.performance` and the compiler probe restrict analysis to supported commands and verified compilation data.

## Install and release

`tools/make-release.sh` exports Git blobs through `tools/installer/package.py`. The gzip source archive is also the wrapper payload. A generated manifest binds every exported source path to a digest and records the revision. `bootstrap.py` checks the compressed data, bounded regular-file archive and manifest before extraction. This integrity check does not authenticate the enclosing shell script.

The installer checks dependencies, verifies pinned downloads, builds native components and runs smoke tests in a staged slot before activation. Backup slots and receipts support rollback. The configuration link can be switched atomically. The link, launcher and receipt are separate writes with recovery for interrupted transitions. See [installation](docs/INSTALL.md) for operational limits.

## Launcher discovery

After activation or a verified same-version install, `tools/installer/shell_path.py` compares PATH lookup with the managed executable. A separate opt-in allows shell startup probes and guarded user-level edits under the installer lock. The launcher directory is bound to the receipt. Legacy receipts use the default directory. Shell changes have their own verification and failure result outside the activation journal. Maintenance retains the shared directory. See [installation](docs/INSTALL.md#launch-from-any-directory).
