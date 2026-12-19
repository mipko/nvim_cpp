"""Export only the reviewed tracked distribution surface."""
import gzip
import hashlib
import io
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tarfile
import tempfile

ROOT = Path(__file__).resolve().parents[2]
RC = "1.2.0-rc.1"
SCREENS = ["docs/screenshots/"+n+".png" for n in (
    "development", "debugger", "memory", "runtime", "project", "unsaved", "console", "installer")]
FILES = [".gitignore", "LICENSE", "THIRD_PARTY.md", "ARCHITECTURE.md", "CHANGELOG.md", "CONTRIBUTING.md",
         "docs/KEYBINDINGS.md", *SCREENS, "init.lua", "lazy-lock.json", "install.sh", "README.md", "RELEASE_NOTES.md",
         "docs/INSTALL.md", "docs/WORKSTATION.md", "docs/DEBUGGER.md",
         "tools/install-check.lua", "tools/compiler_probe.py", "tools/make-release.sh",
         "tools", "lsp", "colors", "lua"]


def git(*args):
    return subprocess.check_output(["git", "-C", ROOT, *args])


def sha(b):
    return hashlib.sha256(b).hexdigest()


def snapshot(tag="--candidate"):
    ref = "HEAD" if tag in ("--candidate", "--rc") else "refs/tags/"+tag+"^{commit}"
    commit = git("rev-parse", "--verify", ref).decode().strip()
    version = RC+"+"+commit[:12] if tag == "--candidate" else RC if tag == "--rc" else tag[1:]
    files = {}
    for row in git("ls-tree", "-rz", commit, "--", *FILES).split(b"\0")[:-1]:
        info, name = row.decode().split("\t", 1)
        mode, kind, oid = info.split()
        text_file = re.fullmatch(r"[\w./-]+\.(?:lua|py|md|txt|json|sh)", name, re.ASCII)
        if (mode not in ("100644", "100755") or kind != "blob"
                or not (text_file or name in SCREENS or name in ("LICENSE", ".gitignore"))):
            raise ValueError("Unexpected tracked file "+name)
        body = git("cat-file", "blob", oid)
        if name in SCREENS:
            if not body.startswith(b"\x89PNG\r\n\x1a\n"):
                raise ValueError("Expected PNG "+name)
            files[name] = body
            continue
        body.decode("utf-8")
        if re.search(rb"/home/[a-zA-Z0-9_-]+/|-----BEGIN [A-Z ]*PRIVATE KEY|gh[pousr]_[A-Za-z0-9]{30}", body):
            raise ValueError("Review potential private data in "+name)
        files[name] = body
    if any(n not in files for n in FILES if "." in n or n == "LICENSE") or "tools/installer/main.py" not in files:
        raise ValueError("Incomplete distribution revision")
    meta = dict(schema=1, version=version, commit=commit, arch="linux-x86_64",
                epoch=int(git("show", "-s", "--format=%ct", commit)),
                files={k:sha(v) for k,v in files.items()})
    files["manifest.json"] = json.dumps(meta, sort_keys=True, indent=2).encode()+b"\n"
    return files, meta


def build(tag, dest):
    if git("status", "--porcelain", "--untracked-files=no"):
        raise ValueError("Commit tracked changes before packaging")
    if git("ls-files", "-o", "--exclude-standard", "--", *FILES):
        raise ValueError("Untracked distribution files")
    if tag in ("--candidate", "--rc") and git("symbolic-ref", "--short", "HEAD").strip() != b"main":
        raise ValueError("Candidate requires main")
    files, meta = snapshot(tag)
    stream = io.BytesIO()
    with tarfile.open(fileobj=stream, mode="w", format=tarfile.USTAR_FORMAT) as tar:
        for name, body in sorted(files.items()):
            info = tarfile.TarInfo(name)
            info.size = len(body)
            info.mode = 0o700 if name.endswith(".sh") else 0o600
            tar.addfile(info, io.BytesIO(body))
    payload = gzip.compress(stream.getvalue(), mtime=0)
    version = meta["version"]
    base = "nvim-cpp-ide-"+version
    run = base+"-linux-x86_64.run"
    header = f"""#!/usr/bin/env bash
set -eu
umask 077
command -v python3 >/dev/null || {{ echo 'Python 3.9+ required' >&2; exit 4; }}
exec python3 -IB /dev/fd/3 "$0" {version} {meta['commit']} {len(payload)} {sha(payload)} {sha(files['manifest.json'])} "$@" 3<<'PYBOOT'
"""
    script = header.encode()+files["tools/installer/bootstrap.py"]+b"\nPYBOOT\nexit 3\n__IDE_PAYLOAD__\n"
    outputs = {run:script+payload, base+".tar.gz":payload, "manifest.json":files["manifest.json"],
               "RELEASE_NOTES.md":files["RELEASE_NOTES.md"]}
    outputs["SHA256SUMS"] = "".join(f"{sha(b)}  {n}\n" for n,b in outputs.items()).encode()
    out = Path(dest or ROOT/"dist"/version).absolute()
    if out.resolve() != out:
        raise ValueError("Noncanonical output")
    out.mkdir(parents=True, exist_ok=True)
    if any(os.path.lexists(out/n) for n in outputs):
        raise ValueError("Choose a fresh output directory")
    with tempfile.TemporaryDirectory(dir=out) as tmp:
        for name, data in outputs.items():
            (Path(tmp)/name).write_bytes(data)
        (Path(tmp)/run).chmod(0o700)
        subprocess.run(["bash", run, "--check"], cwd=tmp, check=True)
        subprocess.run(["sha256sum", "-c", "SHA256SUMS"], cwd=tmp, check=True)
        for name in outputs:
            os.link(Path(tmp)/name, out/name)
    print(out/run)


if __name__ == "__main__":
    try:
        build(sys.argv[1], sys.argv[2] if len(sys.argv)>2 else None)
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(str(exc))
