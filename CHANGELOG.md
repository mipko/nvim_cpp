# Changelog

## v1.2.0 — stable

- Switch projects with explicit review of unsaved files. The previous workspace closes after a successful switch.
- Open Files and the clickable document bar show modified files, duplicate names and overflow. About reports the installed build.
- Cycle documents with Alt+Left/Right and move between panes with Alt+Shift+Arrows. Resume Insert in an unchanged source view. Ctrl+Left/Right remains available for word motion.

## v1.2.0-rc.6

- Manage personal and shared CMake presets and select build and test recipes in F4.
- Inspect the configured driver separately from CMake identification and retain matching evidence across restarts.
- Follow live configure output, browse recent attempts and confirm fresh configuration on eligible trees.
- Copy retained output with an internal fallback and review missing desktop tools in the installer dependency plan.

## v1.2.0-rc.5

- Open Project Status by keyboard or click individual sections of the status line.
- Show build activity, compact project details and consistent File Explorer labels.
- Inspect proposed managed executable changes by file before confirming.
- Distinguish expired reviews from configurations that need verification.

## v1.2.0-rc.4

- Create individual C++ sources, headers and pairs without converting an external CMake project.
- Review optional conversion and target registration from Add Project Item.
- Add contextual tree actions, directory creation, recoverable disk removal and panel help.
- Use assigned IDE function keys from Insert mode in Source Code.
- Keep core dialog controls accessible in compact terminals and indexed color.

## v1.2.0-rc.3

- Choose a preset, compiler or toolchain and review the build directory in F4.
- Verify compiler-specific build trees and use the selected compilation database for clangd.
- Show source locations and launch eligibility in the build target selector.
- Revalidate pending managed edits after identity changes and extend private verification storage without removing existing records.

## v1.2.0-rc.2

- Verify launcher lookup and offer optional PATH setup for Fish, Bash and Zsh.
- Support custom launcher directories, detect conflicts and verify new shell sessions.

## v1.2.0-rc.1 — first public release candidate

- Edit and navigate CMake projects with clangd, completion, a pinned project explorer and separate project tabs.
- Configure presets or build directories and select build and launch targets independently.
- Save relevant files before build, run, debug or CTest with a persistent opt-in preference.
- Inspect paused LLDB frames, edit writable Watches with readback and browse memory on supported adapters.
- Use Clang sanitizers, clang-tidy, LLVM analysis, Google Benchmark and perf from the editor.
- Install alongside regular Neovim on Linux x86-64 with pinned dependencies, offline cache support, rollback and recovery.

The candidate includes fixes for Watch assignments, debug program output and opening tree entries in the central source pane. See the [release notes](RELEASE_NOTES.md) for limitations.
