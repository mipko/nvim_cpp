"""Exercise the actual native runtime in an isolated project."""
import json
import os
import subprocess
import tempfile
from pathlib import Path
from deps import check, run, SYSTEM


def dap(adapter):
    msg = json.dumps(dict(seq=1,type="request",command="initialize",
                          arguments=dict(adapterID="lldb",pathFormat="path",linesStartAt1=True,columnsStartAt1=True))).encode()
    result = subprocess.run([adapter], input=f"Content-Length: {len(msg)}\r\n\r\n".encode()+msg,
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE,timeout=15)
    body = result.stdout.partition(b"\r\n\r\n")[2]
    check(body, "LLDB-DAP did not initialize. Check matching LLDB libraries")
    response, _ = json.JSONDecoder().raw_decode(body.decode())
    check(response.get("success"), "LLDB-DAP initialization failed")
    return {name:bool(response["body"].get(name)) for name in
            ("supportsSetVariable","supportsSetExpression","supportsReadMemoryRequest")}


def environment(root, paths, home):
    env = dict(LC_ALL="C.UTF-8",HOME=str(home),PATH=str(root/"bin")+":"+SYSTEM,
               NVIM_APPNAME="nvim-cpp-ide",NVIM_CPP_ROOT=str(root),
               NVIM_CPP_DAP=paths["lldb-dap"],NVIM_INSTALL_CHECK="verify",
               XDG_RUNTIME_DIR=str(home), TMPDIR=str(home))
    for kind in ("CONFIG","STATE","CACHE","DATA"):
        env["XDG_"+kind+"_HOME"] = str(home/kind)
    (home/"CONFIG").mkdir()
    (home/"CONFIG/nvim-cpp-ide").symlink_to(root/"config")
    return env


def smoke(root, paths, emit):
    with tempfile.TemporaryDirectory(prefix="cpp-check-") as tmp:
        home = Path(tmp)
        env = environment(root,paths,home)
        nv = root/"bin/nvim"
        output = run([nv,"--headless","-n","-i","NONE","-c",
                      'lua dofile(vim.fn.stdpath("config") .. "/tools/install-check.lua")',
                      "-c","qa!"],home,env)
        check("[OK] C++ buffer" in output and "Error detected" not in output, "Neovim startup failed "+output[-700:])
        emit("OK","Neovim, LSP, completion, FZF, DAP plugin and 12 parsers/queries")
        caps = dap(paths["lldb-dap"])
        emit("OK","LLDB-DAP initialized  "+", ".join(k+"="+str(v) for k,v in caps.items()))
        if not caps["supportsReadMemoryRequest"]:
            emit("!","Memory Inspector unavailable with this adapter")
        if not (caps["supportsSetVariable"] or caps["supportsSetExpression"]):
            emit("!","Watch assignment unavailable with this adapter")
        (home/"main.cpp").write_text('#include <iostream>\nint main(){std::cout<<"ide-probe";}\n')
        (home/"CMakeLists.txt").write_text("""cmake_minimum_required(VERSION 3.25)
project(probe LANGUAGES C CXX)
add_executable(check_ide main.cpp)
target_compile_features(check_ide PRIVATE cxx_std_20)
enable_testing()
add_test(NAME probe COMMAND check_ide)
set_tests_properties(probe PROPERTIES PASS_REGULAR_EXPRESSION ide-probe)
""")
        run([paths["cmake"],"-S",".","-B","build","-G","Ninja","-DCMAKE_CXX_COMPILER="+paths["clang++"]],home,env)
        run([paths["cmake"],"--build","build"],home,env)
        test = run([paths["ctest"],"--test-dir","build","--output-on-failure"],home,env)
        check("100% tests passed" in test,"CTest failed")
        run([paths["g++"],"-std=c++20","main.cpp","-o","gcc-test"],home,env)
        check("ide-probe" in run([home/"gcc-test"],home,env),"G++ runtime failed")
        emit("OK","Clang, GCC, Ninja and CTest built and ran fresh C++ programs")
        return caps
