"""Optional post-activation shell setup. Never run startup files before consent."""
import fcntl
import os
from pathlib import Path
import pwd
import secrets
import select
import shlex
import shutil
import subprocess
import sys
import termios
import tty
import unicodedata

from deps import check
from lifecycle import mkdir, regular, safe


SHELLS = ("fish", "bash", "zsh")
MARK = "# nvim-cpp launcher directory"
NAME = "nvim-cpp"


def detect(override):
    if override:
        return override
    # Both Bash entry scripts exec Python. The wrapper forwards its own caller.
    caller = os.environ.get("_NVIM_CPP_CALLER")
    if caller is None:
        try:
            caller = Path(f"/proc/{os.getppid()}/exe").readlink().name
        except OSError:
            caller = ""
    if caller in SHELLS and (sys.stdin.isatty() or not os.environ.get("SHELL")):
        return caller
    shell = os.environ.get("SHELL")
    if not shell:
        try:
            shell = pwd.getpwuid(os.getuid()).pw_shell
        except KeyError:
            shell = ""
    name = Path(shell).name
    return name if name and name.isprintable() else "unknown"


def quote(shell, path):
    if shell == "fish":
        return "'" + str(path).replace("\\", "\\\\").replace("'", "\\'") + "'"
    return shlex.quote(str(path))


def snippet(shell, folder):
    q = quote(shell, folder)
    if shell == "fish":
        return "fish_add_path --append --path " + q
    return ('case ":${PATH-}:" in *:' + q + ':*) ;; '
            '*) export PATH="${PATH:+$PATH:}"' + q + ' ;; esac')


def lookup(launch):
    """Compare the first executable, including empty and relative PATH elements."""
    entries = [Path(p) for p in os.get_exec_path()]
    included = any(p.resolve() == launch.parent for p in entries)
    for directory in entries:
        p = directory / NAME
        if p.is_file() and os.access(p, os.X_OK):
            check(p.samefile(launch), f"Conflict: {p.absolute()} already provides {NAME}.")
            return True
    check(not included, "Launcher directory is on PATH but lookup failed.")
    return False


# Ask the actual shell about aliases/functions and command order. Do not execute
# a command found under the launcher name. Ignore unrelated startup chatter.
PROBES = {
    "bash": """builtin printf '\\0%s\\0%s\\0%s\\0%s\\0' "$token" "$HOME" "$(builtin type -t nvim-cpp)" "$(builtin type -P nvim-cpp)" """,
    "zsh": """builtin printf '\\0%s\\0%s\\0%s\\0%s\\0' "$token" "${ZDOTDIR-$HOME}" "$(builtin whence -w nvim-cpp)" "$(builtin whence -p nvim-cpp)" """,
    "fish": """builtin printf '\\0%s\\0%s\\0%s\\0%s\\0' "$token" "$__fish_config_dir" "$(type -t nvim-cpp 2>/dev/null)" "$(command -s nvim-cpp)" """,
}


def probe(shell, login, launch):
    token = secrets.token_hex(12)
    command = PROBES[shell].replace("$token", token)
    env = dict(os.environ, HISTFILE="/dev/null", fish_history="")
    proc = subprocess.run([shutil.which(shell, path="/usr/local/bin:/usr/bin:/bin") or "/usr/bin/"+shell,
                           "-lic" if login else "-ic", command], env=env, cwd=os.environ["HOME"],
                          stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                          start_new_session=True, timeout=10)
    fields = proc.stdout.partition(b"\0"+token.encode()+b"\0")[2].split(b"\0", 3)
    check(proc.returncode == 0 and len(fields) == 4, "Cannot verify "+shell+" startup.")
    root, kind, path = map(os.fsdecode, fields[:3])
    if shell == "zsh":
        kind = kind.removeprefix("nvim-cpp: ")
    if kind in ("", "none") and not path:
        return Path(root), False
    check(kind == ("command" if shell == "zsh" else "file") and Path(path).is_absolute()
          and Path(path).samefile(launch), f"Conflict: {shell} resolves nvim-cpp to another command, alias or function.")
    return Path(root), True


def startup(shell, root, login):
    safe(root)
    if shell == "fish":
        return root/"conf.d/nvim-cpp-path.fish"
    if shell == "zsh":
        return root/".zshrc"
    check(root == Path(os.environ["HOME"]), "Bash changed HOME.")
    if login:
        for name in (".bash_profile", ".bash_login", ".profile"):
            if os.path.lexists(root/name):
                return root/name
        return root/".profile"
    return root/".bashrc"


def append_block(path, block, exclusive, changes):
    """Lock an existing inode or create exclusively. Keep it locked through verification."""
    mkdir(path.parent)
    safe(path, False)
    create = not os.path.lexists(path)
    check(create or (not exclusive and regular(path)), "Inspect existing startup file "+str(path))
    flags = os.O_RDWR | os.O_APPEND | os.O_NOFOLLOW | os.O_NONBLOCK
    fd = os.open(path, flags | (os.O_CREAT | os.O_EXCL if create else 0), 0o600)
    stream = os.fdopen(fd, "r+b", buffering=0)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        check(regular(path) and os.path.samestat(path.lstat(), os.fstat(fd))
              and path.stat().st_size <= 1 << 20, "Changed or oversized startup file "+str(path))
        before = stream.read()
        check(MARK.encode() not in before and b"\0" not in before,
              "Inspect incompatible or inactive PATH settings in "+str(path))
        data = (b"\n" if before and not before.endswith(b"\n") else b"") + block
        check(path.read_bytes() == before, "Concurrent edit in "+str(path))
    except BaseException:
        stream.close()
        raise
    changes.append((path, stream, create, before, before+data))
    check(stream.write(data) == len(data), "Incomplete append to "+str(path))
    os.fsync(fd)


def unchanged(path, stream, expected):
    return (regular(path) and os.path.samestat(path.lstat(), os.fstat(stream.fileno()))
            and path.stat().st_size == len(expected) and path.read_bytes() == expected)


def persist(layout, shell):
    launch = layout.launch
    modes = (False, True) if shell == "bash" else (False,)
    states = [probe(shell, login, launch) for login in modes]
    block = (MARK+"\n"+snippet(shell, launch.parent)+"\n").encode()
    changes = []
    try:
        for login, (root, found) in zip(modes, states):
            if found:
                continue
            if changes:
                # A Bash login profile often sources the newly updated .bashrc.
                root, found = probe(shell, login, launch)
                if found:
                    continue
            layout.check_activation(layout.active)
            if not lookup(launch):
                append_block(startup(shell, root, login), block, shell == "fish", changes)
        for login in modes:
            check(probe(shell, login, launch)[1], "A new "+shell+" session could not resolve nvim-cpp.")
        layout.check_activation(layout.active)
        check(all(unchanged(p, f, after) for p, f, _, _, after in changes), "Concurrent startup edit.")
        return bool(changes)
    except BaseException:
        unresolved = []
        for path, stream, created, before, after in reversed(changes):
            try:
                check(unchanged(path, stream, after), "Changed during verification")
                if created:
                    path.unlink()
                else:
                    stream.truncate(len(before))
                    os.fsync(stream.fileno())
            except (OSError, ValueError):
                unresolved.append(str(path))
        if unresolved:
            raise ValueError("Incomplete recovery. Inspect "+" and ".join(unresolved))
        raise
    finally:
        for _, stream, *_ in changes:
            stream.close()


def cells(line):
    return sum(0 if unicodedata.combining(c) else 2 if unicodedata.east_asian_width(c) in "WF" else 1
               for c in line)


def dialog(lines, interactive, color, ask=False):
    title = " Installation Complete "
    width = max(54, *map(cells, lines))
    cols, rows = shutil.get_terminal_size((80, 24))
    if not (interactive and color and sys.stdout.encoding.lower() == "utf-8"
            and width+7 <= cols and len(lines)+7 <= rows):
        print("\n"+title.strip(), *lines, sep="\n", flush=True)
        if interactive:
            try:
                return input("Add to PATH? [y/N] " if ask else "[ Done ] Enter ").strip().lower() in ("y", "yes")
            except EOFError:
                pass
        return False

    if ask:
        lines = [*lines, "Tab or arrows to select, Enter to confirm."]
    print("\n╭"+title.center(width+4, "─")+"╮")
    for line in ["", *lines, ""]:
        print("│  "+line+" "*(width-cells(line))+"  │")
    buttons = ["[ Skip ]", "[ Add to PATH ]"] if ask else ["[ Done ]"]
    focus = 0
    fd = sys.stdin.fileno()
    old = termios.tcgetattr(fd)
    try:
        tty.setcbreak(fd, termios.TCSANOW)
        while True:
            label = "    ".join(buttons).center(width)
            active = buttons[focus]
            print("│  "+label.replace(active, "\033[7m"+active+"\033[0m")+"  │")
            print("╰"+"─"*(width+4)+"╯", flush=True)
            key = os.read(fd, 1)
            if key in (b"", b"\x04", b"n", b"q"):
                return False
            if key in (b"\r", b"\n"):
                return focus == 1
            if key == b"\x1b":
                if not select.select([fd], [], [], .12)[0] or os.read(fd, 1) not in (b"[", b"O"):
                    return False
                if not select.select([fd], [], [], .12)[0]:
                    return False
                key = os.read(fd, 1)
                if ask and key in (b"C", b"D"):
                    focus = int(key == b"C")
            elif ask and key == b"\t":
                focus = 1-focus
            print("\033[2A", end="")
    finally:
        termios.tcsetattr(fd, termios.TCSANOW, old)


def complete(layout, args, terminal, color):
    shell = detect(args.shell)
    launch = layout.launch
    folder = launch.parent
    interactive = terminal and not (args.yes or args.non_interactive)
    header = ["[OK] IDE installed", "[OK] Launcher verified", "", "Launcher: "+str(launch),
              "Detected shell: "+shell.capitalize()]
    ok = True
    direct = False
    try:
        if lookup(launch):
            # No shell startup as a side effect of ordinary installation. Fish
            # initializes config.fish on first startup, even for a query.
            if args.add_to_path and shell in SHELLS and (
                    shell != "fish" or (Path(layout.env["CONFIG"])/"fish/config.fish").is_file()):
                check(probe(shell, False, launch)[1], "New shell startup hides the launcher.")
            lines = ["[OK] PATH resolves to this launcher.", "Start the IDE with nvim-cpp.",
                     "Check local overrides with: type -a nvim-cpp"]
        elif shell not in SHELLS:
            lines = ["[!] Unsupported shell. Add this directory to PATH:", str(folder)]
            direct = True
            ok = not args.add_to_path
        else:
            question = [*header, "", "[!] "+str(folder)+" is outside PATH.",
                        "Add it so you can run nvim-cpp from anywhere?",
                        "This runs shell startup files to verify the change."]
            if args.add_to_path or (interactive and dialog(question, True, color, True)):
                if not layout.guard:
                    layout.reserve()
                changed = persist(layout, shell)
                lines = ["[OK] PATH configuration saved" if changed else "[OK] PATH already configured",
                         "Open a new terminal and start the IDE:", "", "    nvim-cpp"]
            else:
                direct = True
                lines = ["PATH setup skipped. For this "+shell.capitalize()+" session, run:",
                         snippet(shell, folder), "Then run nvim-cpp. For persistent setup, rerun",
                         "the installer with --add-to-path."]
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as exc:
        ok = False
        lines = ["[!] PATH setup failed. IDE remains installed.", str(exc),
                 "Check type -a nvim-cpp and review your shell settings."]
    if direct or not ok:
        lines += ["Launch directly with:", quote(shell, launch)]
    dialog([*header, "", *lines, "", "Existing Neovim configuration preserved."], interactive, color)
    return ok
