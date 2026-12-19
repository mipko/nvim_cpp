"""Version slots, an atomic activation link and private inventory."""
import fcntl
import json
import os
from pathlib import Path
import re
import secrets
import shlex
import stat
import tempfile

from deps import check, hashfile

APP = "nvim-cpp-ide"


def safe(path, directory=True):
    check(path.is_absolute() and str(path).isprintable() and not any(c in str(path) for c in ":,") and path.resolve()==path,
          f"Use an absolute canonical path without links, colon or comma: {path}")
    for p in [path, *path.parents]:
        if not os.path.lexists(p):
            continue
        st = p.lstat()
        check(st.st_uid in (0,os.getuid()) and (not st.st_mode & 0o022 or st.st_mode & stat.S_ISVTX)
              and (p==path and not directory or stat.S_ISDIR(st.st_mode)), "Unsafe destination "+str(p))


def mkdir(path):
    safe(path)
    path.mkdir(parents=True, exist_ok=True, mode=0o700)
    safe(path)
    check(path.stat().st_uid==os.getuid(), "Not user owned "+str(path))


def write(path, data):
    with path.open("xb") as stream:
        stream.write(data)
        stream.flush()
        os.fsync(stream.fileno())


def atomic(path, data):
    with tempfile.TemporaryDirectory(dir=path.parent) as work:
        tmp = Path(work)/"record"
        write(tmp,json.dumps(data,sort_keys=True).encode())
        os.replace(tmp,path)


def regular(path):
    st = path.lstat()
    return stat.S_ISREG(st.st_mode) and st.st_uid==os.getuid() and st.st_nlink==1


def inventory(root):
    safe(root)
    result = {}
    for base, dirs, files in os.walk(root, onerror=lambda e: (_ for _ in ()).throw(e)):
        for name in dirs+files:
            path = Path(base)/name
            st = path.lstat()
            folder = name in dirs
            check(st.st_uid==os.getuid() and (stat.S_ISDIR(st.st_mode) if folder else regular(path)),
                  "Unexpected link or owner "+str(path))
            result[str(path.relative_to(root))] = [stat.S_IMODE(st.st_mode), None if folder else hashfile(path)]
    return result


class Layout:
    def __init__(self, bin_dir=None):
        home = Path(os.environ["HOME"])
        safe(home)
        self.env = {k:os.environ.get("XDG_"+k+"_HOME") or str(home/v) for k,v in
                    dict(CONFIG=".config",DATA=".local/share",STATE=".local/state",CACHE=".cache").items()}
        self.link = Path(self.env["CONFIG"])/APP
        self.default_bin = home/".local/bin"
        self.launch = (bin_dir or self.default_bin)/"nvim-cpp"
        self.data = Path(self.env["DATA"])/APP
        self.state = Path(self.env["STATE"])/APP
        self.cache = Path(self.env["CACHE"])/APP/"sources-v1"
        self.store = self.data/"installer-v1"
        self.db = self.store/"receipts.json"
        self.journal = self.store/"pending.json"
        self.guard = None
        self.validate()

    def validate(self):
        for path in (self.launch.parent,self.link.parent,self.store,self.cache,self.state):
            safe(path)
        check(not any(self.launch.is_relative_to(root) for root in (self.link,self.store,self.state,self.cache)),
              "Keep the launcher outside managed directories")
        check(self.link not in (self.data,self.state,self.cache.parent), "Use separate XDG configuration and data roots")
        if self.guard:
            st = self.store.stat()
            check((st.st_dev,st.st_ino)==self.guard,"Installer directory changed during operation")

    def launcher(self):
        lines = ["#!/bin/bash","set -eu","export NVIM_APPNAME="+APP]
        for k,v in self.env.items():
            lines.append("export XDG_"+k+"_HOME="+shlex.quote(v))
        return ("\n".join(lines)+'''
unset VIM VIMRUNTIME VIMINIT EXINIT NVIM_INSTALL_CHECK
config=$(readlink -e -- "$XDG_CONFIG_HOME/nvim-cpp-ide") || exit 4
export NVIM_CPP_ROOT="$(dirname -- "$config")"
export NVIM_CPP_DAP="$NVIM_CPP_ROOT/bin/lldb-dap"
export PATH="$NVIM_CPP_ROOT/bin:$PATH"
exec "$NVIM_CPP_ROOT/bin/nvim" "$@"
''').encode()

    def load(self):
        self.validate()
        if os.path.lexists(self.db):
            check(regular(self.db) and self.db.stat().st_size < 32<<20,"Unsafe receipt")
            db = json.loads(self.db.read_bytes())
            check(db["schema"]==1 and db["xdg"]==self.env and db["home"]==os.environ["HOME"],
                  "Unknown receipt or changed XDG layout")
        else:
            check(not self.store.exists() or not any(self.store.iterdir()), "Unrecognized installer directory")
            db = dict(schema=1,xdg=self.env,home=os.environ["HOME"],slots={},history=[],active=None)
        if db["active"] or self.journal.exists():
            check(db.get("bin",str(self.default_bin))==str(self.launch.parent),
                  "Launcher directory changed. Repeat the original --bin-dir.")
        db["bin"] = str(self.launch.parent)
        self.records = db
        self.active = db["active"]
        for key in db["slots"]:
            check(re.fullmatch(r"[0-9a-f]{24}",key),"Invalid slot")
        if self.active:
            check(self.active in db["slots"],"Missing active receipt")
        check(not self.journal.is_symlink(),"Unsafe journal")
        self.pending = self.journal.exists()
        if not self.pending:
            self.check_activation(self.active)

    def check_activation(self, slot):
        self.validate()
        if slot:
            check(self.link.is_symlink() and os.readlink(self.link)==str(self.store/slot/"config"),
                  "Configuration link differs from the managed receipt")
            check(self.launch.exists() and regular(self.launch) and self.launch.read_bytes()==self.launcher()
                  and stat.S_IMODE(self.launch.stat().st_mode)==0o700,"Launcher missing or changed. Preserve it before recovery.")
        else:
            for p in (self.link,self.launch):
                check(not os.path.lexists(p), "Existing configuration protected: "+str(p))

    def reserve(self):
        mkdir(self.store)
        self.lock = os.open(self.store,os.O_DIRECTORY|os.O_NOFOLLOW)
        fcntl.flock(self.lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        st = os.fstat(self.lock)
        self.guard = (st.st_dev,st.st_ino)
        before = self.records
        self.load()
        check(self.records==before,"Installation changed since plan. Retry.")
        if not self.db.exists():
            atomic(self.db,self.records)
        mkdir(self.state)
        mkdir(self.link.parent)
        mkdir(self.launch.parent)

    def diff(self, slot):
        actual = inventory(self.store/slot)
        expected = self.records["slots"][slot]["files"]
        return sorted(k for k in set(actual)|set(expected) if actual.get(k)!=expected.get(k))

    def verified(self, slot):
        changes = self.diff(slot)
        check(not changes,"Modified files at "+str(self.store/slot)+": "+", ".join(changes[:8])+". Use --repair to retain a backup.")

    def switch(self, slot, record=None):
        old = self.active
        self.check_activation(old)
        if record:
            self.records["slots"][slot] = record
            atomic(self.db,self.records)
        if slot:
            self.verified(slot)
        atomic(self.journal,dict(old=old,new=slot))
        try:
            if not old:
                write(self.launch,self.launcher())
                self.launch.chmod(0o700)
                self.link.symlink_to(self.store/slot/"config")
            elif slot:
                with tempfile.TemporaryDirectory(dir=self.link.parent) as tmp:
                    link = Path(tmp)/"current"
                    link.symlink_to(self.store/slot/"config")
                    self.check_activation(old)
                    os.replace(link,self.link)
            else:
                self.check_activation(old)
                self.link.unlink()
                self.launch.unlink()
            self.check_activation(slot)
            self.records["active"] = slot
            history = [v for v in self.records["history"] if v!=slot and v!=old]
            if old and slot:
                history.insert(0,old)
            self.records["history"] = history
            atomic(self.db,self.records)
        finally:
            self.recover()
        if old and not slot:
            self.remove_owned(old)

    def recover(self):
        self.validate()
        check(regular(self.journal), "Unsafe pending transaction")
        txn = json.loads(self.journal.read_bytes())
        db = json.loads(self.db.read_bytes())
        want = db["active"]
        allowed = [txn["old"],txn["new"]]
        check(want in allowed and all(v is None or v in db["slots"] for v in allowed),"Invalid pending transaction")
        if os.path.lexists(self.link):
            check(self.link.is_symlink() and os.readlink(self.link) in
                  [str(self.store/v/"config") for v in allowed if v],"Unexpected configuration. Inspect "+str(self.journal))
        if os.path.lexists(self.launch):
            check(regular(self.launch) and self.launch.read_bytes()==self.launcher(),"Unexpected launcher. Inspect "+str(self.journal))
        if want:
            if not self.launch.exists():
                write(self.launch,self.launcher())
                self.launch.chmod(0o700)
            dest = self.store/want/"config"
            if not self.link.is_symlink() or os.readlink(self.link)!=str(dest):
                with tempfile.TemporaryDirectory(dir=self.link.parent) as tmp:
                    link = Path(tmp)/"restore"
                    link.symlink_to(dest)
                    os.replace(link,self.link)
        else:
            self.link.unlink(missing_ok=True)
            self.launch.unlink(missing_ok=True)
        self.check_activation(want)
        self.journal.unlink()
        self.load()

    def remove_owned(self, old):
        self.verified(old)
        root = self.store/old
        for rel,(mode,digest) in sorted(self.records["slots"][old]["files"].items(),reverse=True):
            path = root/rel
            safe(path.parent)
            if digest is None:
                path.rmdir()
            else:
                check(regular(path) and hashfile(path)==digest,"Changed during uninstall "+rel)
                path.unlink()
        root.rmdir()
        del self.records["slots"][old]
        atomic(self.db,self.records)
