# Contributing

Start from the public main branch. Open an issue for changes that alter project files, key bindings or installer behavior. Describe the workflow and include the smallest disposable project that reproduces a problem. Give your distribution, architecture, terminal, Neovim version and relevant tool versions. Remove local paths, account details, secrets, debuggee data and private source from logs and images.

## Development and tests

Read the [architecture](ARCHITECTURE.md) first. Prefer a focused change and a regression test in the relevant `tools/test-*.lua` file. Keep CMake authoritative. Preserve ordinary projects, unsaved work and existing shortcuts. Review subprocess arguments, asynchronous failure paths, cancellation and project changes while work is pending.

Run from the checkout root on a Linux machine with the [prerequisites](docs/INSTALL.md).

```bash
bash tools/test-ide.sh
git diff --check
```

The runner uses isolated Neovim processes, temporary state and disposable projects. Some checks exercise the tracked installer snapshot, so use a committed checkout for release validation. Test interactive changes in a separate installation. Include actual steps, outcomes and any checks you could not run. For debugger changes check the program's observable behavior as well as the panel.

## Packaging

On clean main, `bash tools/make-release.sh --candidate` makes a development build with the short commit in the version. Maintainers use `bash tools/make-release.sh --rc` for the prerelease version defined in `tools/installer/package.py` before tagging. To rebuild the tagged release use `bash tools/make-release.sh v1.2.0-rc.6 /absolute/fresh/output`. Verify the generated manifest commit and hashes, then install the actual wrapper in a disposable account or isolated HOME. Keep artifacts outside version control.

With a prepared cache and two reviewed installers, `python3 -IB tools/test-installer.py NEW.run PRIOR.run CACHE` exercises cross-version activation, rollback and failure handling. Run `python3 -IB tools/test-installer-path.py NEW.run PRIOR.run CACHE` with Fish, Bash and Zsh installed for PATH01 through PATH10. Run `python3 -IB tools/test-installer-clipboard.py` for desktop dependency planning and transaction tests with a simulated package manager. Never run test installers against a personal configuration.

Submit a small pull request explaining the behavior, risks and test results. Include only material you have the right to contribute under the [project license](LICENSE). Identify third-party changes and preserve upstream notices.
