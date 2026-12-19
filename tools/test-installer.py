"""Isolated cross-version checks. Use a reviewed candidate, earlier run and prepared cache."""
import fcntl
import hashlib
import io
import json
import os
from pathlib import Path
import shutil
import subprocess as sp
import sys
import tarfile
import tempfile
import time
from unittest.mock import patch

sys.path.insert(0,str(Path(__file__).resolve().parent/"installer"))
import bootstrap
import deps


def digest(b):
    return hashlib.sha256(b).hexdigest()


def check_archive():
    for name,kind in (("../escape",b"0"),("/root",b"0"),("link",b"2"),("hard",b"1"),
                      ("fifo",b"6"),("device",b"3"),("dir/../traversal",b"0")):
        out = io.BytesIO()
        with tarfile.open(fileobj=out,mode="w:gz") as tf:
            h = tarfile.TarInfo(name)
            h.type = kind
            tf.addfile(h)
        data = out.getvalue()
        try:
            bootstrap.verify(data,len(data),digest(data),"")
        except ValueError as e:
            assert "Unsafe archive member" in str(e)
        else:
            raise AssertionError(name)
    assert not deps.family(dict(ID="unknown",ID_LIKE="arch"))
    assert not deps.packages(None,["cmake"],True)
    for manager in ("pacman","apt","dnf","zypper"):
        plan = deps.packages(manager,["ctest","cmake","clang++"],True)
        assert plan.count("cmake")==1 and "-Sy" not in plan
    for target, value in (("platform.machine","aarch64"),("os.confstr","musl")):
        with patch(target,return_value=value):
            try:
                deps.host()
            except ValueError as e:
                assert "x86_64 glibc" in str(e)
            else:
                raise AssertionError(target)
    print("PASS archive types, host gates and package mapping",flush=True)


def exercise(base,run,prior,cache):
    home = base/"C++ test ü"
    home.mkdir()
    env = dict(HOME=str(home),PATH="/usr/bin:/bin",TERM="dumb",NO_COLOR="1",LANG="C.UTF-8")
    for k in ("CONFIG","STATE","DATA","CACHE"):
        env["XDG_"+k+"_HOME"]=str(home/(k+" path"))
    link = home/"CONFIG path/nvim-cpp-ide"
    store = home/"DATA path/nvim-cpp-ide/installer-v1"
    launch = home/".local/bin/nvim-cpp"
    prefs = home/"STATE path/nvim-cpp-ide/cpp-preferences-v1/execution.json"
    sentinels = [home/"CONFIG path/nvim/init.lua",home/"DATA path/nvim/mark",home/"project/main.cpp"]
    for p in sentinels:
        p.parent.mkdir(parents=True)
        p.write_text("vim.g.ordinary=42\n")
    def command(args,rc=0,extra=None):
        r = sp.run(args,env={**env,**(extra or {})},cwd=home,stdin=sp.DEVNULL,
                   stdout=sp.PIPE,stderr=sp.STDOUT,timeout=240)
        text = r.stdout.decode(errors="replace")
        print(Path(args[0]).name,*args[2:4],r.returncode,text.splitlines()[-1:][0][:144] if text else "",flush=True)
        assert r.returncode==rc and "\x1b[" not in text,text[-1200:]
        return text
    def call(*opts,exe=run,**kwargs):
        return command(["bash",exe,*opts],**kwargs)
    def live():
        body='lua assert(vim.env.NVIM_APPNAME=="nvim-cpp-ide" and require("core.save")); print("installed-OK")'
        assert "installed-OK" in command([launch,"--headless","-n","-i","NONE","-c",body,"-c","qa!"])
    def snapshot():
        return {str(p):digest(p.read_bytes()) if p.is_file() else "-" for p in home.rglob("*")}
    start = snapshot()
    for flag in ("--help","--info","--version","--check","--plan","--dry-run"):
        call(flag)
    call("--non-interactive",rc=1)
    call("--no-sudo","--install-system-deps","--yes",rc=2)
    call("--offline","--install-system-deps","--yes",rc=2)
    call("--unrecognized",rc=2)
    call("--offline","--yes",rc=4)
    call("--install-system-deps",rc=1)
    assert snapshot()==start
    data = run.read_bytes()
    for altered in (data[:-5],data[:-1]+bytes([data[-1]^1])):
        bad = base/"bad.run"
        bad.write_bytes(altered)
        call("--check",exe=bad,rc=3)
    dest = base/"extract"
    call("--extract-only",dest)
    call("--extract-only",dest,rc=3)
    manifest = json.loads((dest/"manifest.json").read_bytes())
    assert (dest/"manifest.json").read_bytes()==(run.parent/"manifest.json").read_bytes()
    assert all(digest((dest/k).read_bytes())==v for k,v in manifest["files"].items())
    assert next(run.parent.glob("*.tar.gz")).read_bytes()==data.split(b"\n__IDE_PAYLOAD__\n",1)[1]
    wrong=base/"wrong"
    wrong.mkdir()
    (wrong/deps.sources(False)["lazy.nvim"]["sha256"]).write_bytes(b"damaged")
    call("--cache",wrong,"--offline","--yes",rc=1)
    link.symlink_to(sentinels[0].parent)
    call("--yes",rc=1)
    link.unlink()
    assert snapshot()==start
    opts=["--offline","--cache",cache,"--no-sudo","--yes"]
    store.mkdir(parents=True)
    fd=os.open(store,os.O_DIRECTORY)
    fcntl.flock(fd,fcntl.LOCK_EX)
    call(*opts,rc=6)
    os.close(fd)
    proc=sp.Popen(["bash",run,*opts],cwd=home,env=env,stdout=sp.PIPE,stderr=sp.STDOUT,text=True)
    try:
        for line in proc.stdout:
            if "Compiling parser" in line:
                break
        else:
            raise AssertionError("staging not reached")
    finally:
        proc.terminate()
        proc.wait(timeout=90)
    assert not list(store.glob(".stage-*")) and not link.exists() and not launch.exists()
    print("PASS no activation after SIGTERM",proc.returncode,flush=True)
    call(*opts,exe=prior)
    live()
    old = link.resolve()
    prefs.parent.mkdir(parents=True,exist_ok=True)
    pref = '{"schema":1,"auto_save_before_execution":true}'
    prefs.write_text(pref)
    broken=base/"broken"
    broken.mkdir()
    fake=broken/"nvim"
    fake.write_text('#!/bin/sh\nif [ "$1" = --version ]; then echo "NVIM v0.13.0"; else exit 17; fi\n')
    fake.chmod(0o700)
    assert "exited 17" in call("--upgrade",*opts,extra={"PATH":str(broken)+":"+env["PATH"]},rc=5)
    assert link.resolve()==old
    live()
    call("--upgrade",*opts)
    new=link.resolve()
    assert new!=old and prefs.read_text()==pref
    live()
    assert "Already installed" in call(*opts)
    assert link.resolve()==new
    call("--doctor")
    call("--rollback","--yes")
    assert link.resolve()==old and prefs.read_text()==pref
    live()
    # Simulate interruption between atomic link switch and receipt commit.
    pending=store/"pending.json"
    pending.write_text(json.dumps(dict(old=old.parent.name,new=new.parent.name)))
    link.unlink()
    link.symlink_to(new)
    call("--status",rc=1)
    call("--recover","--yes")
    assert link.resolve()==old and not pending.exists()
    local=old/"init.lua"
    local.write_bytes(local.read_bytes()+b"\n-- local edit\n")
    saved=local.read_bytes()
    call("--uninstall","--yes",rc=1)
    assert "Local change" in call("--upgrade",*opts)
    assert local.read_bytes()==saved
    live()
    call("--repair",*opts)
    live()
    call("--uninstall","--yes")
    assert not os.path.lexists(link) and not launch.exists() and local.read_bytes()==saved
    assert prefs.read_text()==pref and all(p.read_text()=="vim.g.ordinary=42\n" for p in sentinels)
    assert "42" in command(["nvim","--headless","-n","-i","NONE","-c","lua print(vim.g.ordinary)","-c","qa!"])
    print("PASS lifecycle and sentinels")


if __name__=="__main__":
    if len(sys.argv)!=4 or not __debug__:
        sys.exit("Use python3 -IB tools/test-installer.py NEW.run PRIOR.run CACHE")
    check_archive()
    with tempfile.TemporaryDirectory() as d:
        exercise(Path(d),*(Path(p).resolve(strict=True) for p in sys.argv[1:]))
