#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d /tmp/nvim-ide-tests.XXXXXXXX)
trap 'rm -rf -- "$tmp"' EXIT
export HOME="$tmp" XDG_STATE_HOME="$tmp/state" XDG_CONFIG_HOME="$tmp/config"
export XDG_CACHE_HOME="$tmp/cache" XDG_DATA_HOME="$tmp/data" TMPDIR="$tmp"
export XDG_RUNTIME_DIR="$tmp" NVIM_LOG_FILE="$tmp/nvim.log"
unset CMAKE_TOOLCHAIN_FILE CMAKE_PROJECT_INCLUDE CMAKE_PREFIX_PATH CMAKE_GENERATOR CC CXX
isolated_nvim() {
    env -i PATH=/usr/bin:/bin LC_ALL=C HOME="$HOME" TMPDIR="$TMPDIR" \
        XDG_RUNTIME_DIR="$XDG_RUNTIME_DIR" NVIM_LOG_FILE="$NVIM_LOG_FILE" \
        XDG_STATE_HOME="$XDG_STATE_HOME" XDG_CONFIG_HOME="$XDG_CONFIG_HOME" \
        XDG_CACHE_HOME="$XDG_CACHE_HOME" XDG_DATA_HOME="$XDG_DATA_HOME" nvim "$@"
}
# Test files use disjoint projects. Keep their observation inventories
# independent so earlier fixtures cannot exhaust the production record cap.
# Restarts and fault injections within a file still see the same history.
run() {
    local XDG_STATE_HOME="$tmp/state/${1##*/}"
    isolated_nvim --headless -u NONE -i NONE -n --noplugin -l "$1"
}
isolated_nvim --headless -u NONE -i NONE -n --noplugin -c 'lua local t={"init.lua","colors/cpp-terminal.lua"};for _,d in ipairs({"lsp","lua","tools"}) do vim.list_extend(t,vim.fn.glob(d.."/**/*.lua",false,true)) end;for _,f in ipairs(t) do local fn,e=loadfile(f);if not fn then print(e);vim.cmd("cquit 1") end end;print("Syntax OK",#t)' -c 'qa!'
status=0
run tools/test-ux.lua || status=1
run tools/test-universal.lua || status=1
run tools/test-terminal.lua || status=1
run tools/test-debug-inspection.lua || status=1
run tools/test-save-build.lua || status=1
run tools/test-insert.lua || status=1
run tools/test-managed-flow.lua || status=1
run tools/test-identity.lua || status=1
run tools/test-compilers.lua || status=1
run tools/test-f4.lua || status=1
run tools/test-configure.lua || status=1
run tools/test-polish.lua || status=1
run tools/test-persistence.lua || status=1
run tools/test-clipboard.lua || status=1
run tools/test-continuations.lua || status=1
run tools/test-boundaries.lua || status=1
run tools/test-p1.lua || status=1
run tools/test-project.lua || status=1
run tools/test-discovery.lua || status=1
run tools/test-snapshot.lua || status=1
run tools/test-change-detection.lua || status=1
run tools/test-reconciliation.lua || status=1
run tools/test-ownership.lua || status=1
run tools/test-synchronization.lua || status=1
run tools/test-adoption.lua || status=1
run tools/test-ownership-contexts.lua || status=1
run tools/test-validation-cost.lua || status=1
run tools/test-transaction-recovery.lua || status=1
run tools/test-command-security.lua || status=1
run tools/test-clone-consistency.lua || status=1
run tools/test-operation-coordination.lua || status=1
run tools/test-state-validation.lua || status=1
run tools/test-subprojects.lua || status=1
run tools/test-navigation.lua || status=1
run tools/test-project-switch.lua || status=1
run tools/test-tree.lua || status=1
run tools/test-external-add.lua || status=1
run tools/test-integration.lua || status=1
run tools/test-release.lua || status=1
run tools/test-status.lua || status=1
run tools/test-preset-manager.lua || status=1
run tools/test-open-files.lua || status=1
run tools/test-buffer-mode.lua || status=1
run tools/test-pane-focus.lua || status=1
exit "$status"
