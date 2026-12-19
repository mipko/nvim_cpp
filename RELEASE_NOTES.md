# Neovim C++ IDE v1.2.0-rc.2

Release candidate for Linux x86-64 with glibc. The environment integrates CMake, clangd, LLVM, LLDB-DAP, CTest, project management and performance analysis. It includes a separate user-local launcher, a shared save and build workflow, verified Watch edits and automatic debug output.

## Changes since rc.1

The installer verifies the launcher and offers optional PATH setup for Fish, Bash and Zsh. Choose **Add to PATH** and open a new terminal. For automation use `--yes --add-to-path`. Existing users can run this installer with `--upgrade`. Shell conflicts leave the full path available.

## Try the candidate

Download all five release assets into one directory. Check provenance first. These files are unsigned.

```bash
sha256sum -c SHA256SUMS
file=nvim-cpp-ide-1.2.0-rc.2-linux-x86_64.run
bash "$file" --check
bash "$file" --plan
bash "$file" --no-sudo
bash "$file" --doctor
"$HOME/.local/bin/nvim-cpp" /path/to/project
```

Install missing native tools before proceeding. Online setup uses pinned GitHub downloads. For offline use prepare a complete cache on a connected host. Close IDE sessions before using `--upgrade`, `--rollback` or `--uninstall`. The matching source archive is the wrapper payload. The manifest records its Git revision and individual file hashes.

## Evidence and limits

The earlier rc.1 validation campaign recorded two runs of 285 groups with zero failures and 32 installer checks within the tested scope. The [compatibility matrix](https://github.com/mipko/nvim_cpp/blob/v1.2.0-rc.1/README.md#tested-environments) distinguishes native, virtual machine and chroot runs. Live debugger coverage included CachyOS and Ubuntu. An adapter handshake alone does not establish live debugging support.

- The tested Debian 13.8 and Linux Mint 22.3 adapters lack Memory Inspector support.
- On a Linux virtual console use Ctrl+W then h/j/k/l if modified arrows are unavailable. The console test used a VM.
- Privileged dependency installation has not been verified end to end. Debugging and perf depend on host policy.
- CMake projects and debug expressions can execute code. Review unfamiliar projects before running them.

Project code is MIT licensed. Dependencies retain their respective licenses. See LICENSE and THIRD_PARTY.md in the source archive.
