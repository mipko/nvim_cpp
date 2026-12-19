"""Embedded in the .run before the archive. No imports from the payload."""
import hashlib
import io
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import tarfile
import tempfile
import zlib


def verify(data, size, digest, manifest_hash):
    if len(data) != size or hashlib.sha256(data).hexdigest() != digest:
        raise ValueError("Payload size or SHA-256 mismatch")
    decoder = zlib.decompressobj(31)
    raw = decoder.decompress(data, 32 << 20)
    if not decoder.eof or decoder.unused_data:
        raise ValueError("Oversized or malformed compressed payload")
    result = {}
    with tarfile.open(fileobj=io.BytesIO(raw), mode="r:") as archive:
        for entry in archive:
            name = entry.name
            if (not re.fullmatch(r"[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)*", name)
                    or any(p in (".", "..", ".git") for p in name.split("/"))
                    or entry.type not in (tarfile.REGTYPE, tarfile.AREGTYPE)
                    or entry.size < 0 or entry.size > 4 << 20 or entry.issparse()
                    or name in result or len(result) >= 512):
                raise ValueError("Unsafe archive member")
            result[name] = archive.extractfile(entry).read()
    manifest = result.pop("manifest.json", b"")
    if hashlib.sha256(manifest).hexdigest() != manifest_hash:
        raise ValueError("Unexpected manifest")
    meta = json.loads(manifest)
    if {k: hashlib.sha256(v).hexdigest() for k, v in result.items()} != meta["files"]:
        raise ValueError("Unexpected or changed file")
    result["manifest.json"] = manifest
    return result, meta


def write_tree(target, files):
    for name, value in files.items():
        dest = target / name
        dest.parent.mkdir(parents=True, exist_ok=True)
        with dest.open("xb") as out:
            out.write(value)
        if name.endswith(".sh"):
            dest.chmod(0o700)


def main():
    path, version, commit, size, digest, manifest_hash, *args = sys.argv[1:]
    if args == ["--version"]:
        print(version)
        return
    if args == ["--info"]:
        print(f"Neovim C++ IDE {version}\nCommit {commit}\nLinux x86_64 glibc\nPayload {size} bytes\nSHA-256 {digest}")
        return
    with open(path, "rb") as stream:
        header = stream.read(65536)
        marker = b"\n__IDE_PAYLOAD__\n"
        stream.seek(header.index(marker) + len(marker))
        files, meta = verify(stream.read(int(size)+1), int(size), digest, manifest_hash)
    if (meta["commit"], meta["version"]) != (commit, version):
        raise ValueError("Identity mismatch")
    if args == ["--check"]:
        print("[OK] Payload and manifest", version, commit)
        return
    if args in (["--help"], ["-h"]):
        print(files["tools/installer/help.txt"].decode())
        return
    if not os.geteuid():
        raise ValueError("Run the installer as an ordinary user")
    if args[:1] == ["--extract-only"]:
        if len(args) > 2 or (len(args) == 2 and args[1].startswith("-")):
            sys.exit(2)
        target = Path(args[1] if len(args) == 2 else "nvim-cpp-ide-"+version).absolute()
        if target.resolve() != target or not target.parent.is_dir():
            raise ValueError("Use a new directory under an existing canonical parent")
        target.mkdir(mode=0o700)
        write_tree(target, files)
        print("Extracted", target)
        return
    with tempfile.TemporaryDirectory(prefix="cpp-installer-") as tmp:
        write_tree(Path(tmp), files)
        try:
            caller = Path(f"/proc/{os.getppid()}/exe").readlink().name
        except OSError:
            caller = ""
        proc = subprocess.Popen(["/bin/bash", tmp+"/install.sh", *args],
                                env=dict(os.environ, _NVIM_CPP_CALLER=caller))
        try:
            code = proc.wait()
        except BaseException:
            proc.terminate()
            proc.wait()
            raise
        sys.exit(code if code >= 0 else 128-code)


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    try:
        main()
    except (OSError, ValueError, KeyError, tarfile.TarError, zlib.error) as error:
        print("Installation blocked -", error, file=sys.stderr)
        sys.exit(3)
    except KeyboardInterrupt:
        sys.exit(130)
