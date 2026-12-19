"""Run against actual reviewed wrappers and pinned offline inputs in temporary homes."""
import errno
import fcntl
import os
from pathlib import Path
import pty
import select
import struct
import subprocess as sp
import sys
import tempfile
import termios
import time


def keyboard(cmd, env, keys):
    master, slave = pty.openpty()
    try:
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 30, 132, 0, 0))
        proc = sp.Popen(cmd, stdin=slave, stdout=slave, stderr=slave, cwd=env["HOME"],
                        env=dict(env, TERM="xterm-256color"))
        os.close(slave)
        data = b""
        deadline = time.monotonic()+300
        try:
            for prompt, reply in keys:
                while prompt not in data:
                    assert time.monotonic() < deadline, data[-1000:]
                    if select.select([master], [], [], 1)[0]:
                        data += os.read(master, 4096)
                os.write(master, reply)
            assert proc.wait(timeout=20) == 0, data[-1000:]
        except OSError as exc:
            if exc.errno == errno.EIO:
                raise AssertionError(data[-1000:]) from exc
            raise
        finally:
            if proc.poll() is None:
                proc.terminate()
                proc.wait(timeout=30)
        return data.decode()
    finally:
        os.close(master)


def exercise(base, run, prior, cache):
    opts = ["--offline", "--cache", cache, "--no-sudo"]
    done = (b"[ Done ]", b"\r")
    for number, shell in enumerate(("fish", "bash", "zsh"), 1):
        home = base/(shell+" home Ž")
        home.mkdir()
        env = dict(HOME=str(home), PATH="/usr/bin:/bin", SHELL="/usr/bin/"+shell,
                   TERM="dumb", LANG="C.UTF-8")
        for name in ("CONFIG","DATA","CACHE","STATE"):
            env["XDG_"+name+"_HOME"] = str(home/(name+" ü"))
        config = Path(env["XDG_CONFIG_HOME"])
        zdot = config/"zsh home"
        env["ZDOTDIR"] = str(zdot)
        rc = dict(fish=config/"fish/config.fish", bash=home/".bashrc", zsh=zdot/".zshrc")[shell]
        rc.parent.mkdir(parents=True, exist_ok=True)
        original = b"# unrelated setting\n"+(b"set -gx PRESERVED yes" if shell=="fish" else b"export PRESERVED=yes")
        rc.write_bytes(original)
        login = home/".bash_login"
        login.write_bytes(b"export PRESERVED=yes\n")
        profile = home/".profile"
        profile.write_bytes(b"# lower priority\n")
        launch = home/".local/bin/nvim-cpp"
        custom = []
        if shell == "zsh":
            launch = home/"tool's $dir [界]"/"nvim-cpp"
            custom = ["--bin-dir", launch.parent]

        def settings():
            paths = [rc, login, profile, home/".bash_profile", config/"fish/conf.d/nvim-cpp-path.fish"]
            return {p:(p.stat().st_mtime_ns,p.read_bytes()) for p in paths if p.exists()}

        def call(*flags, exe=run, status=0, override=None, keys=None):
            # Integrity checks inspect only the archive, before layout parsing.
            destination = [] if flags == ("--check",) else custom
            cmd = ["bash",exe,*destination,*flags]
            if keys:
                return keyboard(cmd, env, keys)
            r = sp.run(cmd, cwd=home, env={**env, **(override or {})}, stdin=sp.DEVNULL,
                       stdout=sp.PIPE, stderr=sp.STDOUT, timeout=300)
            assert r.returncode==status and b"\033[" not in r.stdout, (r.returncode,r.stdout[-1200:])
            return r.stdout.decode()

        def verify(shell):
            for mode in (("-ic","-lic") if shell=="bash" else ("-ic",)):
                script = ('command -s nvim-cpp; string join : $PATH; echo "$PRESERVED"' if shell=="fish"
                          else 'command -v nvim-cpp; echo "$PATH"; echo "$PRESERVED"')
                r = sp.run([shell,mode,script], cwd=home, env=env, stdin=sp.DEVNULL,
                           stdout=sp.PIPE, stderr=sp.PIPE, timeout=15, check=True)
                found, path, sentinel = r.stdout.decode().splitlines()[-3:]
                assert found==str(launch) and path.split(":").count(str(launch.parent))==1, r.stdout
                assert sentinel=="yes"

        before = settings()
        call("--dry-run","--add-to-path","--yes")
        call("--check")
        assert before==settings() and not launch.exists()
        if shell=="fish":
            out = call(*opts, keys=[(b"Proceed?", b"y\r"), (b"[ Add to PATH ]", b"\r"), done])
            assert "PATH setup skipped" in out and str(launch) in out and "fish_add_path" in out
            assert settings()==before and not (config/"fish/fish_variables").exists()
            print("PASS PATH05 keyboard Skip, byte and timestamp preservation", flush=True)
            out = call(keys=[(b"[ Add to PATH ]", b"\x1b[C\r"), done])
        elif shell=="bash":
            out = call(*opts, "--yes", "--non-interactive")
            assert "PATH setup skipped" in out and settings()==before
            shadow = home/"other/nvim-cpp"
            shadow.parent.mkdir()
            shadow.write_text("#!/bin/sh\nexit 22\n")
            shadow.chmod(0o700)
            assert "Conflict" in call("--add-to-path","--yes",status=7,
                                      override={"PATH":str(shadow.parent)+":"+env["PATH"]})
            assert settings()==before
            for rule in (b"alias nvim-cpp=false", b"function nvim-cpp { false; }"):
                rc.write_bytes(original+b"\n"+rule+b"\n")
                snap = settings()
                assert "Conflict" in call("--add-to-path","--yes",status=7)
                assert settings()==snap
            rc.write_bytes(original)
            login.write_bytes(b"return 0\n")
            assert "PATH setup failed" in call("--yes","--add-to-path",status=7)
            assert rc.read_bytes()==original and login.read_bytes()==b"return 0\n"
            login.write_bytes(b"export PRESERVED=yes\n")
            out = call("--add-to-path","--non-interactive","--yes")
            assert b"nvim-cpp launcher" in login.read_bytes() and not (home/".bash_profile").exists()
        else:
            out = call(*opts,"--non-interactive","--yes","--add-to-path")
            assert not (home/".zshrc").exists()
        assert os.access(launch,os.X_OK) and "Launcher verified" in out and "PATH configuration saved" in out, out
        assert "Detected shell: "+shell.capitalize() in out and rc.read_bytes().startswith(original)
        assert profile.read_bytes()==b"# lower priority\n"
        verify(shell)
        snapshot = settings()
        assert "already configured" in call("--yes","--add-to-path")
        assert snapshot==settings()
        out = call("--yes","--add-to-path",override={"PATH":str(launch.parent)+":"+env["PATH"]})
        assert "PATH resolves" in out and settings()==snapshot
        call("--dry-run","--add-to-path","--yes")
        call("--check")
        assert settings()==snapshot
        verify(shell)
        print(f"PASS PATH0{number} {shell} installation and fresh lookup",flush=True)
        call("--uninstall","--yes")
        assert settings()==snapshot and launch.parent.is_dir() and not launch.exists()
    print("PASS PATH04 new sessions including Bash login")
    print("PASS PATH06 repeated consent, single entry")
    print("PASS PATH07 already accessible, zero edits")
    print("PASS PATH08 custom HOME, XDG, ZDOTDIR and quoted launcher")
    print("PASS PATH09 dry-run and check before and after activation",flush=True)

    # Upgrade an actual earlier release, then reverse the active version.
    home = base/"upgrade"
    config = home/".config"
    home.mkdir()
    custom = []
    env = dict(HOME=str(home), PATH="/usr/bin:/bin", SHELL="/bin/bash", LANG="C.UTF-8", TERM="dumb")
    rc, login, profile = home/".bashrc", home/".bash_profile", home/".profile"
    launch = home/".local/bin/nvim-cpp"
    rc.write_bytes(b"export PRESERVED=yes\n")
    login.write_bytes(b'. "$HOME/.bashrc"\n')
    call(*opts,"--yes",exe=prior)
    old = (home/".config/nvim-cpp-ide").resolve()
    call(*opts,"--upgrade","--yes","--add-to-path")
    assert old!=(home/".config/nvim-cpp-ide").resolve()
    assert rc.read_bytes().startswith(b"export PRESERVED=yes\n") and login.read_bytes()==b'. "$HOME/.bashrc"\n'
    verify("bash")
    saved = settings()
    call("--rollback","--yes")
    assert (home/".config/nvim-cpp-ide").resolve()==old and settings()==saved
    verify("bash")
    call("--uninstall","--yes")
    assert settings()==saved and not launch.exists() and launch.parent.is_dir()
    print("PASS PATH10 upgrade, rollback and uninstall preserve settings and shared directory")


if __name__=="__main__":
    if len(sys.argv)!=4 or not __debug__:
        sys.exit("Use python3 -IB tools/test-installer-path.py NEW.run PRIOR.run CACHE")
    with tempfile.TemporaryDirectory() as tmp:
        exercise(Path(tmp), *(Path(arg).resolve(strict=True) for arg in sys.argv[1:]))
