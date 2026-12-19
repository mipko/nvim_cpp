#!/usr/bin/env bash
# Build a self-extracting installer for a tagged version or untagged candidate.
set -euo pipefail
umask 077

usage() { printf 'Usage: %s vMAJOR.MINOR.PATCH[-rc.N]|--candidate|--rc [output-directory]\n' "${0##*/}"; }
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
if [[ ${1:-} == --help || ${1:-} == -h ]]; then usage; exit 0; fi
[[ $# -ge 1 && $# -le 2 ]] || { usage >&2; exit 2; }
tag=$1
if [[ $tag != --candidate && $tag != --rc ]]; then
    [[ $tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-rc\.[0-9]+)?$ ]] || fail 'Expected a version tag, --rc or --candidate.'
fi
root=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
exec python3 -IB "$root/tools/installer/package.py" "$@"
