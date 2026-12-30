"""Local probes, explicit native provider plans and pinned inputs."""
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shlex
import shutil
import ssl
import subprocess
import tarfile
import tempfile
import urllib.request

HERE = Path(__file__).parent
MAP = json.loads((HERE/"providers.json").read_bytes())
LOCK = json.loads((HERE/"sources.json").read_bytes())
MIN = {"nvim":(0,12), "cmake":(3,25), "ctest":(3,25), "ninja":(1,10),
       "clang":(18,), "clang++":(18,), "clangd":(18,), "clang-format":(18,),
       "clang-tidy":(18,), "llvm-mca":(18,), "lldb":(18,), "lldb-dap":(),
       "gcc":(11,), "g++":(11,), "git":(2,)}
EXTRA = "llvm-symbolizer llvm-objdump llvm-readobj opt llc make pkg-config rg fd fzf tree-sitter perf".split()
SYSTEM = "/usr/bin:/bin"


def check(ok, message):
    if not ok:
        raise ValueError(message)


def hashfile(path):
    h = hashlib.sha256()
    with path.open("rb") as f:
        for buf in iter(lambda:f.read(131072), b""):
            h.update(buf)
    return h.hexdigest()


def release():
    vals = {}
    path = next((p for p in map(Path, ("/etc/os-release","/usr/lib/os-release")) if p.is_file()),None)
    if not path:
        return vals
    for line in path.read_text().splitlines():
        key, _, value = line.partition("=")
        if key in ("ID","ID_LIKE","VERSION_ID","BUILD_ID","UBUNTU_CODENAME","PRETTY_NAME"):
            vals[key] = " ".join(shlex.split(value))
    return vals


def family(info):
    name, ver = info.get("ID"), info.get("VERSION_ID", "rolling")
    mapping = MAP["platforms"].get(name)
    if not mapping or (ver not in mapping[1:] and "rolling" not in mapping):
        return None
    if name == "linuxmint" and info.get("UBUNTU_CODENAME") != ("noble" if ver.startswith("22") else "resolute"):
        return None
    if name == "fedora" and Path("/run/ostree-booted").exists():
        return None
    return mapping[0]


def host():
    info = release()
    arch = platform.machine()
    try:
        libc = os.confstr("CS_GNU_LIBC_VERSION") or ""
    except (ValueError, OSError):
        libc = ""
    check(platform.system()=="Linux" and arch=="x86_64" and libc.startswith("glibc ")
          and "microsoft" not in platform.release().lower(), "Requires native Linux x86_64 glibc")
    return info, arch, libc


def packages(manager, missing, auto):
    if not manager:
        return []
    providers = MAP["providers"][manager]
    command = {"apt":["apt-get","install","--no-upgrade","--no-remove","--no-install-recommends"],
               "dnf":["dnf","install"], "pacman":["pacman","-S","--needed"],
               "zypper":["zypper","install","--no-recommends"]}[manager][:]
    if auto:
        if manager == "zypper":
            command.insert(1,"--non-interactive")
        else:
            command.append("--noconfirm" if manager=="pacman" else "-y")
    return command + sorted({providers.get(k,"cmake" if k=="ctest" else k) for k in missing})


def clipboard(manager, emit):
    """Inspect only the caller's PATH. Never run helpers or access a selection."""
    env = os.environ
    wayland = bool(env.get("WAYLAND_DISPLAY"))
    x11 = bool(env.get("DISPLAY"))
    remote = any(env.get(k) for k in ("SSH_CONNECTION", "SSH_CLIENT", "SSH_TTY"))
    ci = env.get("CI", "").lower() not in ("", "0", "false", "no")
    if remote or ci or env.get("XDG_SESSION_TYPE") == "tty" or not (wayland or x11):
        emit("i", "No local desktop check. For desktop clipboard use wl-clipboard on Wayland "
                  "or xclip on X11. Run --doctor in that session.")
        return None

    # A Wayland session can also expose DISPLAY through XWayland.
    choices = []
    if wayland:
        choices.extend([("wl-copy", "wl-paste"), ("waycopy", "waypaste")])
    if x11:
        choices.extend([("xsel",), ("xclip",)])
    for tools in choices:
        if all(os.path.isabs(shutil.which(name) or "") for name in tools):
            emit("OK", "Clipboard tools found: "+", ".join(tools)+". Transfer not tested.")
            return None

    tool = "wl-copy" if wayland else "xclip"
    display = "Wayland" if wayland else "X11"
    command = packages(manager, [tool], False)
    hint = shlex.join(command) if command else ("wl-clipboard" if wayland else "xclip")
    emit("!", f"{display} clipboard tools missing. IDE register 0 remains available. "
              f"Manual install: {hint}")
    return tool


def version(path):
    try:
        out = subprocess.run([path,"--version"], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, timeout=6, env={"LC_ALL":"C","PATH":SYSTEM})
        match = re.search(rb"(\d+\.\d+(?:\.\d+)?)", out.stdout)
        if out.returncode == 0 and match:
            return match[1].decode()
    except (OSError, subprocess.TimeoutExpired):
        pass
    return ""


def probe(emit):
    paths, versions, missing, older = {}, {}, [], []
    for name, minimum in MIN.items():
        path = shutil.which(name, path=SYSTEM if name not in ("nvim","cmake","ctest","ninja","git") else None)
        if name == "lldb-dap" and not path:
            path = shutil.which("lldb-dap-"+versions.get("lldb","").split(".")[0], path=SYSTEM)
        if path and not Path(path).is_absolute():
            path = None
        v = version(path) if path else ""
        if path and name=="lldb-dap" and not v:
            v = "probe DAP"
        good = v and (not minimum or tuple(map(int,v.split("."))) >= minimum)
        if good:
            paths[name] = path
            versions[name] = v
        elif path:
            older.append(name)
        else:
            missing.append(name)
        emit("OK" if good else "!", f"{name:<13} {v or 'missing':<12} {path or ''}")
    for name in EXTRA:
        p = shutil.which(name) or (name=="fd" and shutil.which("fdfind"))
        if p and Path(p).is_absolute():
            paths[name] = p
    emit("i","Optional absent: "+(", ".join(n for n in EXTRA if n not in paths) or "none"))
    return paths, versions, missing, older


def sources(fallback):
    expected = json.loads((HERE.parents[1]/"lazy-lock.json").read_bytes())
    check({k:v["commit"] for k,v in expected.items() if k!="cmake-tools.nvim"} ==
          {k:v["commit"] for k,v in LOCK["plugins"].items()}, "Plugin lock mismatch")
    return {name:entry for items in LOCK.values() for name,entry in items.items()
            if name!="nvim" or fallback}


def pending(cache, entries):
    need = []
    for name, item in entries.items():
        path = cache/item["sha256"]
        if os.path.lexists(path):
            check(not path.is_symlink() and path.is_file() and path.stat().st_size <= 32 << 20
                  and hashfile(path)==item["sha256"], "Corrupt cache for "+name+" at "+str(path))
        else:
            need.append(name)
    return need


class HTTPS(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        check(newurl.startswith("https://"), "Refused insecure redirect")
        return super().redirect_request(req,fp,code,msg,headers,newurl)


def certificates():
    context = ssl.create_default_context()
    system = Path("/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem")
    if not context.get_ca_certs() and system.is_file():
        context.load_verify_locations(cafile=str(system))
    return context


def fetch(cache, entries, names, emit):
    opener = urllib.request.build_opener(HTTPS(),urllib.request.HTTPSHandler(context=certificates()))
    for name in names:
        obj = entries[name]
        path = cache/obj["sha256"]
        if path.exists():
            continue
        emit("..","Downloading "+name)
        for attempt in range(2):
            try:
                with opener.open(obj["url"],timeout=35) as source:
                    data = source.read((32 << 20)+1)
                break
            except (OSError, ValueError) as exc:
                if attempt or isinstance(getattr(exc,"reason",exc),ssl.SSLError):
                    raise ValueError("HTTPS failed for "+name+" ("+type(exc).__name__+"). Check CA certificates and connectivity.") from None
        check(hashlib.sha256(data).hexdigest()==obj["sha256"], "SHA-256 mismatch for "+name)
        with tempfile.NamedTemporaryFile(dir=cache) as tmp:
            tmp.write(data)
            tmp.flush()
            os.link(tmp.name,path)


def unpack(path, dest):
    total = 0
    with tarfile.open(path,"r:gz") as archive:
        for entry in archive:
            parts = Path(entry.name).parts
            check(parts and not entry.name.startswith("/") and ".." not in parts and ".git" not in parts
                  and (entry.isdir() or entry.isfile()) and not entry.issparse(), "Unsafe dependency archive")
            if entry.isdir():
                continue
            total += entry.size
            check(len(parts)>1 and 0 <= total <= 160 << 20, "Invalid dependency size")
            out = dest.joinpath(*parts[1:])
            out.parent.mkdir(parents=True, exist_ok=True)
            with out.open("xb") as f:
                shutil.copyfileobj(archive.extractfile(entry), f)
            if entry.mode & 0o111:
                out.chmod(0o700)


def run(args, cwd, env=None, timeout=90):
    result = subprocess.run(args,cwd=cwd,env=env or {"PATH":SYSTEM,"LC_ALL":"C","HOME":str(cwd)},
                            stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,timeout=timeout)
    text = result.stdout.decode(errors="replace")
    check(result.returncode==0, f"{args[0]} exited {result.returncode}: {text[-900:]}")
    return text


def provision(out, cache, entries, paths, emit):
    def blob(name):
        sha = entries[name]["sha256"]
        p = cache/sha
        check(not p.is_symlink() and hashfile(p)==sha, "Changed cache for "+name)
        return p
    if "nvim" in entries:
        unpack(blob("nvim"),out/"editor")
    for name in LOCK["plugins"]:
        unpack(blob(name),out/"lazy"/name)
    lib = out/"lazy/blink.cmp/target/release/libblink_cmp_fuzzy.so"
    lib.parent.mkdir(parents=True)
    shutil.copyfile(blob("blink"),lib)
    fzf = out/"lazy/telescope-fzf-native.nvim"
    (fzf/"build").mkdir()
    run([paths["gcc"],"-O3","-fPIC","-shared","src/fzf.c","-o","build/libfzf.so"],fzf)
    emit("OK","Locked plugins, Blink and native FZF built or staged")
    (out/"site/parser").mkdir(parents=True)
    for name, item in LOCK["parsers"].items():
        emit("..","Compiling parser "+name)
        with tempfile.TemporaryDirectory() as tmp:
            unpack(blob(name),Path(tmp))
            src = Path(tmp)/item["subdir"]/"src"
            files = ["parser.c"]+[n for n in ("scanner.c","scanner.cc") if (src/n).exists()]
            run([paths["clang"],"-fPIC","-shared","-O0","-I.",*files,"-o",out/"site/parser"/(name+".so")],src)
    shutil.copytree(out/"lazy/nvim-treesitter/runtime/queries",out/"site/queries")
