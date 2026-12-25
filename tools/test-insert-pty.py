"""Run against a disposable offline candidate installation (argument HOME)."""
import fcntl
import os
from pathlib import Path
import pty
import select
import struct
import sys
import tempfile
import termios

home = Path(sys.argv[1]).resolve(strict=True)
launcher = home / ".local/bin/nvim-cpp"
if home == Path.home().resolve() or not launcher.is_file():
    sys.exit("Provide a disposable installed HOME, never the current user's home")
test = Path(__file__).resolve().with_suffix(".lua")
with tempfile.TemporaryDirectory(dir=home, prefix="insert-") as folder:
    root = Path(folder)
    (root / "CMakeLists.txt").write_text("""cmake_minimum_required(VERSION 3.25)
project(InsertKeys LANGUAGES CXX)
add_executable(demo main.cpp)
enable_testing()
add_test(NAME output COMMAND demo)
""")
    (root / "CMakePresets.json").write_text(
        '{"version":6,"configurePresets":[{"name":"work","generator":"Ninja",'
        '"binaryDir":"${sourceDir}/out","cacheVariables":{"CMAKE_BUILD_TYPE":"Debug"}}]}'
    )
    (root / "main.cpp").write_text("""#include <iostream>
#include <fstream>
int copy_value(int input) {
    int copy = input;
    return copy;
}

int main() {
    const int value = 10;
    int output = copy_value(value);
    std::ofstream("ran", std::ios::app) << output << std::endl;
    std::cout << output << std::endl;
    return 0;
}
""")
    pid, fd = pty.fork()
    if pid == 0:
        os.chdir(home)
        fcntl.ioctl(1, termios.TIOCSWINSZ, struct.pack("HHHH", 46, 148, 0, 0))
        env = dict(HOME=str(home), PATH="/usr/bin:/bin", LANG="C.UTF-8", TMPDIR=folder,
                   TERM="xterm-256color", COLORTERM="truecolor", INSERT_FIXTURE=folder,
                   INSERT_SCRIPT=str(test))
        os.execve("/usr/bin/timeout", ["timeout", "150", str(launcher), "-n", "-i", "NONE",
                  "-c", "lua dofile(vim.env.INSERT_SCRIPT)"], env)
    request = root / "keys"
    while True:
        if select.select([fd], [], [], .02)[0]:
            try:
                if not os.read(fd, 65536):
                    break
            except OSError:
                break
        if request.exists():
            data = request.read_bytes()
            request.unlink()
            os.write(fd, data)
    status = os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1])
    log = root / "trace"
    if log.exists():
        print(log.read_text(), end="")
    if status or not log.exists() or not log.read_text().endswith("PASS\n"):
        sys.exit(f"Installed keyboard test failed, launcher exit {status}")
