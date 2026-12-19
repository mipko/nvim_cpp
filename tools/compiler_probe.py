#!/usr/bin/env python3
"""Translate the supported subset of an untrusted database to explicit argv."""
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import stat
import sys

LIMIT = 8 * 1024 * 1024
ENV = {"PATH": "/usr/bin:/bin", "LC_ALL": "C"}
TOOLS = {"clang", "clang++", "gcc", "g++", "c++", "cc"}
SIMPLE = re.compile(
    r"-(?:O[0-3sgz]|Ofast|g[0-3]?|DNDEBUG|pthread|fPIC|fPIE|fno-(?:omit-frame-pointer|"
    r"optimize-sibling-calls|exceptions|rtti|sanitize-recover=all)|"
    r"fsanitize=(?:address,undefined|thread|undefined|address)|"
    r"std=(?:gnu|c)(?:\+\+)?[a-z0-9]+|W(?:all|extra|error|shadow|pedantic|conversion|no-unused-parameter)|"
    r"march=(?:native|x86-64)|m(?:avx2?|sse2)|pedantic)"
)


def check(ok, message):
    if not ok:
        raise ValueError(message)


def unique(items):
    obj = dict(items)
    check(len(obj) == len(items), "duplicate key")
    return obj


def signature(s):
    return s.st_dev, s.st_ino, s.st_size, s.st_mtime_ns, s.st_ctime_ns


def regular(path):
    s = path.lstat()
    check(stat.S_ISREG(s.st_mode) and s.st_nlink == 1 and path.resolve() == path,
          "unsafe regular file")
    return signature(s)


def database(path, digest):
    expected = regular(path)
    check(expected[2] <= LIMIT, "database size limit")
    fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
    with os.fdopen(fd, "rb") as db:
        check(signature(os.fstat(fd)) == expected, "changed database")
        data = db.read(LIMIT + 1)
        check(len(data) == expected[2] and signature(os.fstat(fd)) == expected, "changed database")
    check(hashlib.sha256(data).hexdigest() == digest, "database changed before launch")
    entries = json.loads(data, object_pairs_hook=unique)
    check(type(entries) is list and 0 < len(entries) <= 20000, "invalid database shape")
    return expected, entries


def inside(root, cwd, name):
    check(type(name) is str and 0 < len(name) <= 4096 and name.isprintable(), "invalid path")
    path = Path(os.path.normpath(cwd / name))
    check(path.is_relative_to(root), "outside project")
    check(path.resolve() == path, "unsafe link")
    return path


def compile_args(entry, root, cwd, source):
    if "arguments" in entry:
        args = entry["arguments"]
    else:
        cmd = entry.get("command")
        check(type(cmd) is str and len(cmd) <= 65536 and cmd.isprintable(), "invalid command")
        args = shlex.split(cmd, posix=True)
    check(type(args) is list and 1 < len(args) <= 2048 and all(
        type(a) is str and 0 < len(a) <= 8192 and a.isprintable()
        for a in args), "invalid arguments or response file")
    # CMake emits @<object>.modmap even for non-module translation units.
    # Never expand or forward a response file. A missing map (before build)
    # contributes no flags. A populated map needs real module support.
    responses = [a for a in args if a.startswith("@")]
    if responses:
        check(len(responses) == 1 and args.count("-o") == 1 and args.index("-o") + 1 < len(args),
              "unsupported response file")
        obj = args[args.index("-o") + 1]
        check(not obj.startswith("/") and ".." not in Path(obj).parts and "CMakeFiles" in Path(obj).parts and ".dir/" in obj and obj.endswith(".o")
              and responses[0] == "@" + obj + ".modmap", "unsupported response file")
        module_map = inside(cwd, cwd, obj + ".modmap")
        try:
            check(regular(module_map)[2] == 0, "nonempty C++ module response file")
        except FileNotFoundError:
            pass
        args = [a for a in args if a != responses[0]]
    driver = Path(args[0]).name
    check(driver in TOOLS and args[0] in (driver, "/usr/bin/" + driver), "unsupported compiler")
    compiler = "/usr/bin/" + driver
    clang = driver.startswith("clang")
    flags = []
    src = compile_only = output = False
    it = iter(args[1:])
    for a in it:
        if a == "-c" and not compile_only:
            compile_only = True
        elif a == "-o" and not output:
            path = inside(cwd, cwd, next(it, ""))
            check(path.suffix in (".o", ".obj"), "unsupported output")
            output = True
        elif a == "-isystem" or a.startswith("-I"):
            inc = next(it, "") if a in ("-I", "-isystem") else a[2:]
            path = inside(root, cwd, inc)
            check(path.is_dir(), "invalid include directory")
            flags.extend(["-isystem" if a == "-isystem" else "-I", str(path)])
        elif SIMPLE.fullmatch(a) or re.fullmatch(r"-D[A-Za-z_]\w*(?:=[\w.+:/ -]+)?", a):
            flags.append(a)
        elif not a.startswith("-") and not src and inside(root, cwd, a) == source:
            src = True
        else:
            raise ValueError("unsupported compiler option or source")
    check(src and compile_only, "missing compile source")
    return compiler, clang, flags


def main():
    mode, source, db, project, digest = sys.argv[1:]
    root, path = Path(project), Path(db)
    check(root.is_absolute() and root.resolve() == root and root != Path("/"), "invalid root")
    cwd = path.parent
    check(path.name == "compile_commands.json" and cwd.parent == root / "build"
          and re.fullmatch(r"[\w+-]+", cwd.name) and cwd.resolve() == cwd, "invalid build path")
    directory = signature(cwd.stat())[:2]
    expected, entries = database(path, digest)
    target = None if mode == "tidy-all" else inside(root, root, source)
    commands = []
    seen = {}
    effective = {}
    for entry in entries:
        check(type(entry) is dict and entry.get("directory") == str(cwd), "unexpected working directory")
        # Synthetic standard library module builds are not project sources.
        if (isinstance(entry.get("file"), str)
                and re.fullmatch(r"/usr/include/c\+\+/[0-9]+/bits/std(?:\.compat)?\.cc", entry["file"])
                and isinstance(entry.get("output"), str)
                and entry["output"].startswith(str(cwd / "CMakeFiles/@cmake_cxx_std@synth_"))
                and entry["output"].endswith(".bmi")):
            continue
        file = inside(root, cwd, entry.get("file"))
        if target and file != target:
            continue
        args = compile_args(entry, root, cwd, file)
        if file in seen:
            check(effective[file] == args and seen[file] == regular(file), "ambiguous source")
            continue
        seen[file] = regular(file)
        effective[file] = args
        compiler, clang, flags = args
        if mode in ("tidy", "tidy-all"):
            check(clang, "clang-tidy requires a Clang command")
            command = ["/usr/bin/clang-tidy", "--config={Checks: 'clang-analyzer-*,bugprone-*'}", str(file), "--", *flags]
        else:
            command = [compiler, *(["--no-default-config"] if clang else []), *flags,
                       str(file), "-fdiagnostics-color=never", "-S", "-o", "-"]
            if mode == "asm":
                command.extend(["-masm=intel", "-g0"])
            elif clang and mode == "ir":
                command.append("-emit-llvm")
            elif clang and mode in ("vector", "optimization"):
                passes = "(loop-vectorize|slp-vectorizer)" if mode == "vector" else ".*"
                command[-1] = "/dev/null"
                command.extend([p + passes for p in ("-Rpass=", "-Rpass-missed=", "-Rpass-analysis=")])
            else:
                raise ValueError("unsupported mode or compiler")
        commands.append(command)
    check(commands and len(commands) <= 2048, "missing source or command limit")
    os.chdir(cwd)
    for file, command in zip(seen, commands):
        check(signature(Path(".").stat())[:2] == directory == signature(cwd.stat())[:2]
              and regular(path) == expected and regular(file) == seen[file], "changed input")
        if mode != "tidy-all":
            os.execve(command[0], command, ENV)
        status = os.spawnve(os.P_WAIT, command[0], command, ENV)
        check(status == 0, "clang-tidy failed")


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(f"Compiler probe: {exc}", file=sys.stderr)
        sys.exit(1)
