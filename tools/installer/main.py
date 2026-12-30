"""User-local install and lifecycle entry point."""
import argparse
import json
import os
from pathlib import Path
import secrets
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import textwrap

HERE = Path(__file__).resolve().parent
sys.path.insert(0,str(HERE))
import deps
from deps import check
from lifecycle import Layout, safe, mkdir, regular, write, atomic, inventory
import package
import shell_path
from smoke import smoke

HELP = (HERE/"help.txt").read_text()
TTY = sys.stdin.isatty() and sys.stdout.isatty()
COLOR = sys.stdout.isatty() and os.getenv("TERM","dumb") not in ("","dumb") and "NO_COLOR" not in os.environ
code = 1


def emit(mark, text):
    label = f"[{mark}]"
    if COLOR:
        c = {"OK":32,"!":33,"X":31}.get(mark,36)
        label = f"\033[{c}m{label}\033[0m"
    if TTY:
        width = max(36,shutil.get_terminal_size((80,24)).columns-6)
        text = "\n     ".join(textwrap.wrap(str(text),width,break_on_hyphens=False))
    print(label, text, flush=True)


def args():
    parser = argparse.ArgumentParser(add_help=False, allow_abbrev=False, usage=argparse.SUPPRESS)
    def error(message):
        print("Usage: bash installer.run --help\n"+message,file=sys.stderr)
        sys.exit(2)
    parser.error = error
    group = parser.add_mutually_exclusive_group()
    for name in ("upgrade","repair","rollback","recover","uninstall","prepare-cache","status","doctor","import-save-setting"):
        group.add_argument("--"+name,dest="action",action="store_const",const=name)
    parser.set_defaults(action="install")
    parser.add_argument("--version")
    parser.add_argument("--cache",type=Path)
    parser.add_argument("--bin-dir",type=Path)
    parser.add_argument("--shell",choices=("fish","bash","zsh"))
    parser.add_argument("--add-to-path",action="store_true")
    parser.add_argument("--dry-run","--plan",action="store_true")
    for name in ("yes","offline","no-sudo","install-system-deps","non-interactive"):
        parser.add_argument("--"+name,action="store_true")
    a = parser.parse_args()
    if a.add_to_path and a.action not in ("install","upgrade","repair"):
        error("--add-to-path requires install, upgrade or repair")
    if a.version and a.action!="rollback":
        error("--version VERSION requires --rollback")
    if a.install_system_deps and (a.no_sudo or a.offline or a.action not in ("install","upgrade","repair")):
        error("Incompatible system package options")
    if a.offline and a.action=="prepare-cache":
        error("Choose --offline or --prepare-cache")
    if a.action=="import-save-setting" and (a.yes or a.non_interactive):
        error("Import requires separate interactive consent")
    return a


def candidate():
    root = HERE.parents[1]
    if not (root/"manifest.json").is_file():
        return package.snapshot()
    raw = (root/"manifest.json").read_bytes()
    meta = json.loads(raw)
    check(meta["schema"]==1,"Unknown payload format")
    files = {}
    for name,digest in meta["files"].items():
        path = root/name
        check(path.resolve()==path and path.is_relative_to(root) and path.is_file(),"Invalid source path")
        files[name] = path.read_bytes()
        check(package.sha(files[name])==digest,"Modified payload "+name)
    files["manifest.json"] = raw
    return files, meta


def consent(a):
    if a.dry_run:
        emit("OK","No changes. Plan only.")
        return False
    if not a.yes:
        if not TTY or a.non_interactive:
            raise ValueError("Approval required. Review --plan then use --yes.")
        if input(f"  [ {a.action.title()} ]  [ Cancel ]    Proceed? [y/N] ").lower() not in ("y","yes"):
            raise ValueError("Cancelled. No changes.")
    return True


def wrap_tools(slot, paths, fallback):
    folder = slot/"bin"
    folder.mkdir()
    for name,path in paths.items():
        if name not in deps.MIN and name!="fd":
            continue
        check(Path(path).is_absolute() and os.access(path,os.X_OK),"Invalid executable "+name)
        cmd = shlex.quote(path)
        write(folder/name,('#!/bin/sh\nexec '+cmd+' "$@"\n').encode())
        (folder/name).chmod(0o700)
    if fallback:
        write(folder/"nvim",b'#!/bin/sh\nexec "$NVIM_CPP_ROOT/editor/bin/nvim" "$@"\n')
        (folder/"nvim").chmod(0o700)


def install(layout, files, meta, cache, paths, versions, entries, emit):
    key = secrets.token_hex(12)
    dest = layout.store/key
    with tempfile.TemporaryDirectory(dir=layout.store,prefix=".stage-") as tmp:
        slot = Path(tmp)
        for name,body in files.items():
            if name in ("LICENSE","THIRD_PARTY.md","init.lua","lazy-lock.json","manifest.json","tools/compiler_probe.py","tools/install-check.lua") or name.startswith(("lua/","lsp/","colors/")):
                path = slot/"config"/name
                path.parent.mkdir(parents=True,exist_ok=True)
                write(path,body)
        deps.provision(slot,cache,entries,paths,emit)
        wrap_tools(slot,paths,"nvim" in entries)
        if "nvim" in entries:
            versions["nvim"]=deps.version(slot/"editor/bin/nvim")
            check(versions["nvim"]=="0.13.0","Unexpected private Neovim")
        caps = smoke(slot,paths,emit)
        record = dict(commit=meta["commit"],version=meta["version"],epoch=meta["epoch"],
                      files=inventory(slot),sources=entries,paths=paths,versions=versions,dap=caps)
        layout.validate()
        check(not os.path.lexists(dest),"Slot collision")
        slot.rename(dest)
    layout.switch(key,record)
    emit("OK","Installation complete  "+meta["version"]+"  "+meta["commit"])


def migrate(layout,a):
    check(layout.active,"Install side by side first")
    relative = Path("cpp-preferences-v1/execution.json")
    src = layout.state.parent/"nvim"/relative
    dst = layout.state/relative
    safe(src,False)
    safe(dst.parent)
    check(regular(src) and src.stat().st_size<=1024 and not os.path.lexists(dst),"Use an existing save preference and an empty destination")
    data = src.read_bytes()
    value = json.loads(data)
    check(value["schema"]==1 and isinstance(value["auto_save_before_execution"],bool) and len(value)==2,"Unknown save preference")
    emit("!","Copy only "+str(src)+" to "+str(dst)+". Keep original and private backup.")
    if consent(a):
        layout.reserve()
        layout.verified(layout.active)
        mkdir(dst.parent)
        write(layout.store/("preference-"+secrets.token_hex(8)+".bak"),data)
        write(dst,data)
        emit("OK","Preference copied. Original unchanged.")


def finish(layout,a):
    layout.check_activation(layout.active)
    if not os.access(layout.launch, os.X_OK):
        emit("X","IDE installed but launcher is not executable: "+str(layout.launch))
        sys.exit(5)
    if not shell_path.complete(layout, a, TTY, COLOR):
        sys.exit(7)


def main():
    global code
    if sys.argv[1:] in (["--help"],["-h"]):
        print(HELP)
        return
    if sys.version_info < (3,9):
        sys.exit("Python 3.9+ required")
    code = 3
    if sys.argv[1:] in (["--check"],["--version"],["--info"]):
        _,meta = candidate()
        print(meta["version"],meta["commit"])
        return
    a = args()
    action = a.action
    code = 1
    check(os.geteuid()!=0,"Run under an ordinary account")
    layout = Layout(a.bin_dir)
    layout.load()
    if action=="recover" or layout.pending:
        check(layout.pending and action=="recover","Pending transaction requires --recover, or no transaction exists")
        emit("!","Restore last committed activation from "+str(layout.journal))
        if consent(a):
            layout.reserve()
            layout.recover()
            emit("OK","Restored committed activation")
        return
    if action=="import-save-setting":
        return migrate(layout,a)
    files,meta = candidate()
    info,arch,libc = deps.host()
    manager = deps.family(info)
    emit("OK","Neovim C++ IDE   "+meta["version"]+"   "+action)
    emit("i",f"{info.get('PRETTY_NAME')}  {arch}  {libc}  {manager or 'unsupported/unverified distro, user-only'}")
    emit("i","Existing configuration protected. Ordinary nvim stays unchanged.")
    emit("i","User-local  "+str(layout.link))
    emit("i","Versions    "+str(layout.store))
    emit("i","Launcher    "+str(layout.launch))
    emit("i","Preferences "+str(layout.state))
    active = layout.active
    slots = layout.records["slots"]
    history = layout.records["history"]
    previous = None
    changed = []
    if active:
        current = slots[active]
        changed = layout.diff(active)
        emit("i","Active      "+current["version"]+"  "+str(layout.store/active))
        for item in changed[:12]:
            emit("!","Local change  "+item)
        for slot in history:
            emit("i","Backup      "+slots[slot]["version"]+"  "+str(layout.store/slot))
            if not previous and (not a.version or slots[slot]["version"]==a.version):
                previous = slot
    if action in ("status","doctor"):
        paths, versions, missing, older = deps.probe(emit)
        deps.clipboard(manager, emit)
        check(active,"No managed installation")
        layout.verified(active)
        for name,path in current["paths"].items():
            if name in deps.MIN:
                check(os.access(path,os.X_OK),"Unavailable "+path)
        emit("OK","Inventory and launch paths verified. Installed tool versions "+json.dumps(current["versions"]))
        if action=="doctor":
            smoke(layout.store/active,current["paths"],emit)
            layout.verified(active)
        return
    if action in ("rollback","uninstall"):
        check(active,"No managed installation")
        layout.verified(active)
        if action=="rollback":
            check(previous,"No matching previous version")
            layout.verified(previous)
            emit("i","Restore "+slots[previous]["version"]+" after startup verification")
        else:
            emit("!","Remove only the active slot, launcher and link. Keep backups, settings, projects and OS packages.")
        if consent(a):
            layout.reserve()
            layout.verified(active)
            if action=="rollback":
                layout.verified(previous)
                smoke(layout.store/previous,slots[previous]["paths"],emit)
            layout.switch(previous if action=="rollback" else None)
            emit("OK",action+" complete")
        return
    if action!="prepare-cache":
        if action in ("upgrade","repair"):
            check(active,"No managed installation")
        if active:
            same = current["commit"]==meta["commit"] and current["version"]==meta["version"]
            if same and action!="repair":
                layout.verified(active)
                deps.clipboard(manager, emit)
                emit("OK","Already installed. Verified active version.")
                if not a.dry_run:
                    finish(layout,a)
                return
            check((action=="repair" and same) or (action=="upgrade" and not same and meta["epoch"]>=current["epoch"]),
                  "Use --upgrade for a newer candidate, --rollback for older versions, or --repair with the same revision.")
            emit("!","Prior slot retained in full including any edits. Settings and projects stay in place.")
    paths, versions, missing, older = deps.probe(emit)
    fallback = "nvim" not in paths or action=="prepare-cache"
    if fallback:
        emit("i","Private Neovim 0.13.0 Linux x86_64 from verified release archive")
        missing = [n for n in missing if n!="nvim"]
        older = [n for n in older if n!="nvim"]
    cache = a.cache or layout.cache
    safe(cache)
    entries = deps.sources(fallback)
    need = deps.pending(cache,entries)
    emit("i","Cache       "+str(cache))
    emit("i","Verified inputs "+str(len(entries)-len(need))+"/"+str(len(entries)))
    if need:
        emit("!" if a.offline else "..",("Missing offline inputs  " if a.offline else "HTTPS GitHub downloads  ")+", ".join(need))
        if not a.offline and not deps.certificates().get_ca_certs():
            missing.append("certs")
    if action=="prepare-cache":
        missing,older = [n for n in missing if n=="certs"],[]
    clip = deps.clipboard(manager, emit) if action in ("install","upgrade") else None
    # Clipboard alone must never block a user-only install. Only include it
    # in a native transaction explicitly requested by the user.
    requested = missing + ([clip] if clip and a.install_system_deps else [])
    native = deps.packages(manager,requested,a.yes) if requested else []
    blocked = []
    if a.offline and need:
        blocked.append("Prepare this cache on a connected host with --prepare-cache")
    if older:
        blocked.append("Upgrade incompatible tools manually: "+", ".join(older))
    if requested:
        if native:
            emit("!","Native providers  "+shlex.join(native))
            if manager=="pacman":
                emit("!","Use only on a fully updated system. Cancel if a full update is due. No database sync or partial upgrade.")
        if missing and (not native or not a.install_system_deps):
            blocked.append("Install missing tools first: "+", ".join(missing))
        elif native and (not shutil.which(native[0],path=deps.SYSTEM) or not shutil.which("sudo",path=deps.SYSTEM)):
            message = "Package manager or sudo unavailable. Install dependencies manually."
            if missing:
                blocked.append(message)
            else:
                emit("!",message)
                native = []
    ancestor = layout.data
    while not ancestor.exists():
        ancestor=ancestor.parent
    free = shutil.disk_usage(ancestor).free
    emit("i",f"Data filesystem free {free//(1<<20)} MiB")
    if free < 256<<20:
        blocked.append("Allow 256 MiB free for staging")
    emit("i","System changes  "+("explicit package installation" if a.install_system_deps and native else "none"))
    if action!="prepare-cache":
        emit("i","Build native components, verify C++ and Neovim, then activate")
        if a.add_to_path:
            emit("i","PATH setup and startup checks requested for "+shell_path.detect(a.shell))
    if blocked:
        for line in blocked:
            emit("!",line)
        if not a.dry_run:
            code=4
            raise ValueError("Prerequisites not satisfied. No activation.")
    if not consent(a):
        return
    if action!="prepare-cache":
        layout.reserve()
    if native and a.install_system_deps:
        code=4
        emit("!","System packages cannot be rolled back by this installer.")
        cmd = ["/usr/bin/sudo"]+(["-n"] if a.yes else [])+["/usr/bin/"+native[0],*native[1:]]
        try:
            subprocess.run(cmd,check=True)
        except (OSError, subprocess.CalledProcessError):
            if clip:
                emit("!", "Package transaction failed. Clipboard tools unverified. "
                          "Keep using IDE register 0 or retry without --install-system-deps.")
            raise
        if clip:
            check(not deps.clipboard(manager, emit),
                  "Clipboard tools still missing on PATH. No activation. Retry without --install-system-deps.")
        paths, versions, missing, older = deps.probe(emit)
        check(not (set(missing+older)-{"nvim"}),"Native package plan incomplete. Check providers manually.")
        fallback = "nvim" not in paths
        entries = deps.sources(fallback)
        need = deps.pending(cache,entries)
    code=5
    if need:
        mkdir(cache)
        deps.fetch(cache,entries,need,emit)
    check(not deps.pending(cache,entries),"Incomplete cache")
    if action=="prepare-cache":
        emit("OK","All pinned files verified")
        return
    install(layout,files,meta,cache,paths,versions,entries,emit)
    try:
        atomic(layout.store/"last-install.json",dict(schema=1,commit=meta["commit"],action=action,verified=True))
    except OSError:
        emit("!","Could not write summary. See receipts.json")
    finish(layout,a)


if __name__=="__main__":
    signal.signal(signal.SIGTERM,lambda *_:sys.exit(143))
    try:
        main()
    except BlockingIOError:
        emit("X","Another installer is active.")
        sys.exit(6)
    except (EOFError,KeyboardInterrupt):
        sys.exit(130)
    except (OSError,ValueError,KeyError,TypeError,RuntimeError,subprocess.SubprocessError) as error:
        emit("X","Installation blocked - "+str(error))
        sys.exit(code)
