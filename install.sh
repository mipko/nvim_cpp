#!/usr/bin/env bash
set -euo pipefail
umask 077
root=$(cd -- "$(dirname -- "$0")" && pwd -P)
command -v python3 >/dev/null || { echo 'Python 3.9+ required' >&2; exit 4; }
exec python3 -IB "$root/tools/installer/main.py" "$@"
