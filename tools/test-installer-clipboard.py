"""Installer-only checks. No host package calls, desktop connections or downloads."""
from contextlib import redirect_stdout, ExitStack
import io
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent / "installer"))
import deps
import main

WAY = dict(WAYLAND_DISPLAY="fixture", XDG_SESSION_TYPE="wayland")
X11 = dict(DISPLAY=":fixture")
APPROVE = ["--install-system-deps", "--yes", "--non-interactive"]


def matrix(base):
    # Simulate package installation at the process boundary. Exercise the real
    # CLI parser, resolver, lock, stage, activation, receipts and rollback.
    tools = base / "tools"
    tools.mkdir()
    home = base / "user"
    home.mkdir()
    link = home / ".config/nvim-cpp-ide"
    prefs = home / ".local/state/nvim-cpp-ide/settings"
    calls = []
    held = []
    layout_class = main.Layout
    rev = 1
    failure = None
    required = []

    def layout(*args):
        obj = layout_class(*args)
        held.append(obj)
        return obj

    def tool(name):
        p = tools / name
        p.write_text("#!/bin/sh\nexit 55\n")
        p.chmod(0o700)

    def execute(cmd, check):
        assert check and cmd[:3] == ["/usr/bin/sudo", "-n", "/usr/bin/pacman"]
        calls.append(cmd)
        if failure == "interrupt":
            raise KeyboardInterrupt
        if failure == "error":
            raise subprocess.CalledProcessError(7, cmd)
        if failure == "partial":
            return
        if "wl-clipboard" in cmd:
            tool("wl-copy")
            tool("wl-paste")
        if "xclip" in cmd:
            tool("xclip")
        required.clear()

    def invoke(env, *args, error=None, manager="pacman"):
        meta = dict(commit=str(rev), version="test-"+str(rev), epoch=rev)
        out = io.StringIO()
        with ExitStack() as stack:
            stack.enter_context(patch.dict(os.environ, dict(env, HOME=str(home), PATH=str(tools)), clear=True))
            stack.enter_context(patch.object(sys, "argv", ["install", *args]))
            stack.enter_context(patch.object(main, "TTY", False))
            stack.enter_context(patch.object(main, "COLOR", False))
            stack.enter_context(patch.object(main, "Layout", layout))
            stack.enter_context(patch.object(main, "candidate", return_value=({"init.lua": b"-- fixture"}, meta)))
            stack.enter_context(patch.object(main, "smoke", return_value={}))
            stack.enter_context(patch.object(deps, "SYSTEM", str(tools)))
            stack.enter_context(patch.object(deps, "host", return_value=({}, "x86_64", "glibc")))
            stack.enter_context(patch.object(deps, "family", return_value=manager))
            stack.enter_context(patch.object(deps, "probe", side_effect=lambda _: ({}, {}, required[:], [])))
            stack.enter_context(patch.object(deps, "sources", return_value={}))
            stack.enter_context(patch.object(deps, "provision"))
            stack.enter_context(patch.object(deps, "fetch", side_effect=AssertionError("download")))
            stack.enter_context(patch.object(subprocess, "run", side_effect=execute))
            stack.enter_context(patch.object(subprocess, "Popen", side_effect=AssertionError("unexpected process")))
            try:
                with redirect_stdout(out):
                    main.main()
            except (ValueError, KeyboardInterrupt, subprocess.CalledProcessError, SystemExit) as exc:
                if error is None or not isinstance(exc, error):
                    raise
                if isinstance(exc, SystemExit):
                    assert exc.code == 2
            else:
                assert error is None, out.getvalue()
            finally:
                for obj in held:
                    if obj.guard:
                        os.close(obj.lock)
                held.clear()
        return out.getvalue()

    tool("pacman")
    tool("sudo")
    for flag in ("--plan", "--dry-run"):
        msg = invoke(WAY, flag, *APPROVE)
        assert "pacman -S --needed --noconfirm wl-clipboard" in msg and "Plan only" in msg
    invoke(WAY, "--install-system-deps", "--non-interactive", error=ValueError)
    assert not calls and not list(home.iterdir())
    print("PASS INST-CLIP07 preview and consent without writes or processes")

    for env in ({}, {"XDG_SESSION_TYPE": "wayland"}, {"CI": "true"}, {"SSH_TTY": "yes"},
                dict(WAY, CI="1"), dict(X11, SSH_CONNECTION="fixture"), dict(X11, XDG_SESSION_TYPE="tty")):
        msg = invoke(env, "--plan", *APPROVE)
        assert "No local desktop check" in msg and "Native providers" not in msg
    assert not calls
    print("PASS INST-CLIP05 no desktop, CI, SSH and TTY")

    expected = {"apt": ["apt-get", "install", "--no-upgrade", "--no-remove", "--no-install-recommends", "-y"],
                "dnf": ["dnf", "install", "-y"], "pacman": ["pacman", "-S", "--needed", "--noconfirm"],
                "zypper": ["zypper", "--non-interactive", "install", "--no-recommends"]}
    assert set(expected) == set(deps.MAP["providers"])
    for distro, (manager, *releases) in deps.MAP["platforms"].items():
        for version in releases:
            info = dict(ID=distro, VERSION_ID=version, UBUNTU_CODENAME="noble" if version.startswith("22") else "resolute")
            with patch.object(Path, "exists", return_value=False):
                assert deps.family(info) == manager
            for env, key, package in ((WAY, "wl-copy", "wl-clipboard"), (X11, "xclip", "xclip")):
                assert deps.packages(manager, [key], True) == expected[manager] + [package]
                plan = invoke(env, "--plan", *APPROVE, manager=manager)
                argv = " ".join(expected[manager] + [package])
                assert "Native providers  " + argv in plan
                print(distro, version, argv)
    msg = invoke(WAY, "--plan", *APPROVE, manager=None)
    assert "Manual install: wl-clipboard" in msg and "Native providers" not in msg and not calls
    print("PASS INST-CLIP06 all resolver maps and unknown manager")

    both = dict(WAY, **X11)
    msg = invoke(both, "--plan", *APPROVE)
    assert "wl-clipboard" in msg and "xclip" not in msg
    tool("xsel")
    assert "tools found: xsel" in invoke(both, "--plan", *APPROVE)
    assert "Native providers" not in invoke(X11, "--plan", *APPROVE)
    (tools / "xsel").unlink()
    for name in ("waycopy", "waypaste"):
        tool(name)
    assert "tools found: waycopy, waypaste" in invoke(WAY, "--plan", *APPROVE)
    for name in ("waycopy", "waypaste"):
        (tools / name).unlink()
    print("PASS INST-CLIP04 Wayland priority, existing XWayland tool retained")

    for flags in (["--offline"], ["--no-sudo"], ["--offline", "--no-sudo"]):
        invoke(WAY, *flags, *APPROVE, error=SystemExit)
        msg = invoke(WAY, *flags, "--yes", "--plan")
        assert "Manual install: pacman -S --needed wl-clipboard" in msg and "System changes  none" in msg
    (tools / "sudo").unlink()
    assert "Package manager or sudo unavailable" in invoke(WAY, "--plan", *APPROVE)
    tool("sudo")
    assert "System changes  none" in invoke(WAY, "--plan", "--yes")
    assert not calls and not list(home.iterdir())
    print("PASS INST-CLIP08 offline and user-only plans, incompatible combinations refused")

    tool("wl-copy")  # partial installation does not satisfy the pair
    required.append("ninja")
    invoke(WAY, "--no-sudo", "--yes", error=ValueError)
    assert not calls and not link.exists()
    msg = invoke(WAY, *APPROVE)
    assert calls == [["/usr/bin/sudo", "-n", "/usr/bin/pacman", "-S", "--needed",
                      "--noconfirm", "ninja", "wl-clipboard"]]
    assert "tools found: wl-copy, wl-paste" in msg and link.is_symlink()
    print("PASS INST-CLIP01 one approved transaction with required tool and missing Wayland pair")
    first = link.resolve()
    prefs.write_text("preserve")
    assert "Already installed" in invoke(WAY, *APPROVE)
    assert "tools found" in invoke(WAY, "--doctor")
    assert "Native providers" not in invoke(WAY, "--upgrade", "--plan", *APPROVE)
    assert len(calls) == 1 and link.resolve() == first
    print("PASS INST-CLIP02 tools detected without invocation or reinstall")

    rev += 1
    for failure, exception in (("error", subprocess.CalledProcessError), ("interrupt", KeyboardInterrupt),
                               ("partial", ValueError)):
        msg = invoke(X11, "--upgrade", *APPROVE, error=exception)
        assert "Installation complete" not in msg and "tools found" not in msg
        assert link.resolve() == first and prefs.read_text() == "preserve"
        assert "Inventory and launch paths verified" in invoke(X11, "--status")
    failure = None
    assert len(calls) == 4
    print("PASS INST-CLIP09 failure, interruption and missing postcondition preserve activation")
    invoke(X11, "--upgrade", *APPROVE)
    assert calls[-1][-1] == "xclip" and "xsel" not in calls[-1] and "wl-clipboard" not in calls[-1]
    assert "tools found: xclip" in invoke(X11, *APPROVE)
    assert len(calls) == 5 and link.resolve() != first
    print("PASS INST-CLIP03 one X11 helper, no duplicate install")
    rev += 1
    invoke(WAY, "--upgrade", *APPROVE)
    assert len(calls) == 5 and prefs.read_text() == "preserve"
    invoke(WAY, "--rollback", "--yes")
    assert len(calls) == 5 and all((tools / name).exists() for name in ("wl-copy", "wl-paste", "xclip"))
    print("PASS INST-CLIP10 install, repeat, upgrade and rollback retain state and system tools")


if __name__ == "__main__":
    if not __debug__:
        sys.exit("Run without optimization")
    with tempfile.TemporaryDirectory() as root:
        matrix(Path(root))
