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

## Preset management

The preset catalog retains origin and raw fields separately from CMake availability and the File API graph. The manager and single-form editor build transient drafts. preset_plan binds the operation context, reviewed inputs, build identities, roles and dependencies to a single destination. preset_json patches spans. preset_store uses the shared project journal and same-directory atomic publication, then checks CMake list output in the original context. Other processes may observe provisional bytes. An uncertain rollback retains evidence. Saving grants no configure, adoption or synchronization authority.

preset_recipes stores optional build and test selections in root-bound preferences, keyed by configure preset and configuration. Execution checks definitions and selected targets. Independent compiler trees never run a preset bound to another binary directory. New choices feed the existing save, configure, build, test and launch paths.

The preset sheets use project.sheet, dialog.edit and the native browser. Child drafts apply by value. An operation binds a copy of the proposal and save intent to a one-use ticket. Preview does not commit. A successful explicit activation rechecks the saved graph before passing the pending choices to the normal CMake coordinator. Matching companions default to the IDE target override so the launch pipeline builds the verified executable explicitly. The effective build scope is computed independently from the IDE target and run choice. No compiler discovery runs on a statusline redraw.

## Compiler presentation and configure history

The selected File API graph binds each compiled file to a language. An unambiguous target can supply a header's language. Otherwise the project summary is used. core.project.compiler_identity publishes a memory snapshot for that generation. The invocation path, resolved executable, launcher, self-report, and CMake ID/version are distinct evidence. The snapshot has no effect on build policy. A driver filename is the fallback. A conflicting banner is a reported backend only. The optional query uses a fixed --version argument, root working directory, closed stdin, C locale and system PATH. Eligibility requires a configured system discovery match or an unchanged explicit selection for this activation. A draft alone conveys no permission. Changes are checked on verified configuration and explicit Refresh, never on redraw. At most two queries run concurrently with a 1500 ms timeout and a 16 KiB combined output limit. Bounded session entries include failures.

core.cmake owns dispatch, graph verification and execution exclusion. core.configure_output consumes the two real pipes and keeps the last five attempts per source, preset, tree and configuration subject to a 1 MiB transcript cap and an 8 MiB session budget. Session history can be evicted. Ordering between pipes is approximate. Secret filtering is heuristic. Diagnostic navigation remains in quickfix. Build-tool regeneration belongs to build output.

core.project.fresh checks the actual CMake executable and its File API version, physical scope, selected inputs and tree evidence before confirmation and again on dispatch. Unknown direct arguments, overlapping scopes and stale or unsafe trees require normal configuration or a separate tree. No cache is copied into the command. Only CMake implements the reset. There is no rollback of CMake side effects. A successful exit still needs the usual graph and observation checks before launch.

### Driver evidence after restart and explicit copy

Successful self-reports use driver_store in the private preference directory, in a separate schema-1 file. Up to 64 latest project/build/configuration/language records fit within 128 KiB. A successful validation replaces that scope. Reads do not extend retention. A directory flock serializes cooperating writers around checked read, merge and observation_io.replace. A miss or invalid file conveys no authority. Restore reads the selected File API graph only on a potential hit, compares source and build identities, workspace input and preset digests, evaluated cache values and known environment, toolchain, launcher and executable stamps. This is prior presentation evidence. Neither stat nor an unkeyed digest authenticates local files or proves a wrapper's hidden backend. No grant is saved. Explicit F4 Refresh can authorize the displayed preset executables for one query after configuration. The historical attempt keeps its original snapshot.

core.clipboard handles only explicit IDE copy actions. It writes register 0, then asks the selected provider to copy, without a readback. Command helpers use asynchronous stdin with a timeout. Avoid detection paths that read X11 selections. Custom callbacks run in-process and must cooperate, as with native Neovim providers. Configure Output copies the displayed command and the retained transcript, excluding the footer.

## Project and document navigation

The switch coordinator rechecks the selected root, current workspace, busy operations and document changes before transition. A review grants no permission to configure. The document list and mode memory belong to the session. The file bar reads the installed manifest for About. Directional pane focus resumes typing only when the original source view still matches.
