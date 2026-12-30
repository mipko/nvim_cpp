# Neovim C++ IDE v1.2.0-rc.6

This prerelease targets **Linux x86-64 with glibc**. It brings preset editing, live configuration output and compiler details together in **F4**.

## Configure a project

- Press **Enter** on a preset or compiler to inspect the choices. **Ctrl+S** in Build Configuration runs Configure. **?** shows the selected configuration and the evidence behind the compiler label.
- Press **n** to create a preset or **m** to open the CMake Preset Manager. From the editor, use **Space j P** or `:CMakePresetManager`. Create, derive, duplicate or edit supported configure, build and test presets. Review removal before applying it. Package and workflow definitions are available for inspection.
- Personal presets go to `CMakeUserPresets.json`. Choose Shared explicitly to write `CMakePresets.json`. In the preset editor, **Ctrl+S** saves the definition. **Create & Activate** also configures the project. Review shared changes and check what your repository tracks before saving machine-specific values.
- Press **b** in F4 to select compatible build and test presets. Review whether the build uses preset targets or an explicit IDE target. Independent compiler overrides keep their own build trees. A launch still requires a successful build of the selected executable.

## Follow CMake and check the compiler

- **o** in F4 opens Configure Output. Use **[** and **]** for recent attempts, **/** to search and **y** to copy the command and retained output. Check the text for sensitive values before sharing. History is bounded and local to the session.
- **r** offers Reconfigure (Fresh) on eligible build trees. Confirm only if you can discard cache-only settings. CMake recreates its cache and configuration files and may repeat dependency downloads. The live output opens automatically.
- Compiler details distinguish the actual driver from the compatibility ID reported by CMake. Matching verified driver information can survive a restart. Cached labels do not authorize a build. Incomplete evidence may show just an executable name.

## Install or upgrade

The five files are unsigned. Verify their origin and place them in an empty directory. Use Bash, Python 3.9 or newer, TLS and a CA store. Review the [prerequisites and offline instructions](https://github.com/mipko/nvim_cpp/blob/v1.2.0-rc.6/docs/INSTALL.md).

```bash
file=nvim-cpp-ide-1.2.0-rc.6-linux-x86_64.run
sha256sum -c SHA256SUMS
bash "$file" --check
bash "$file" --info
bash "$file" --plan
```

For a new user-local installation, run `bash "$file" --no-sudo`. For an upgrade, close IDE sessions, back up your settings and use `bash "$file" --upgrade --plan` followed by `bash "$file" --upgrade --no-sudo`. Run `bash "$file" --doctor` to check the installation. Choose **Add to PATH** and open a new terminal, or use `"$HOME/.local/bin/nvim-cpp"`. With sessions closed, `bash "$file" --rollback --no-sudo` restores a retained IDE slot. Rollback leaves system packages in place.

For desktop copy, the user-local installer advises you about missing tools. From your desktop session, review `--install-system-deps --plan` and use `--install-system-deps` only if you approve the proposed system changes. Add `--upgrade` for a version upgrade. Wayland uses wl-clipboard and X11 uses xclip or an existing xsel. Headless, offline and no-sudo installs do not force a desktop package. Explicit IDE copies retain register 0 for pasting with `"0p`. Verify desktop access by pasting in another application.

CMake projects and toolchains can execute code. Configure only trusted inputs. Some preset fields require manual editing. Support depends on the installed CMake version, generator, toolchain, package sources and debugger. See the [preset guide](https://github.com/mipko/nvim_cpp/blob/v1.2.0-rc.6/docs/WORKSTATION.md#cmake-preset-manager).
