# Third-party software

The [MIT license](LICENSE) applies to the project author's own work. Upstream projects retain their copyrights and licenses. The installer and source archive contain the integration code, dependency identifiers and hashes. They do not embed plugin archives, parser packages, the editor, compilers or a populated offline cache.

## Pinned inputs

[Source inventory](tools/installer/sources.json) records the repository, revision or release URL and SHA-256 for each input. The installer checks the active plugin revisions against [lazy-lock.json](lazy-lock.json). The disabled cmake-tools entry is excluded from provisioning. These license families come from the pinned upstream archives.

| License | Plugins |
| --- | --- |
| MIT | blink.cmp, Catppuccin, friendly-snippets, gitsigns.nvim, lualine.nvim, nvim-dap-ui, nvim-nio, nvim-web-devicons, oil.nvim, plenary.nvim, telescope-fzf-native.nvim, telescope.nvim |
| Apache-2.0 | lazy.nvim, nvim-treesitter, which-key.nvim |
| GPL v3 license text | nvim-dap, nvim-dap-virtual-text |

The Tree-sitter C, C++, CUDA, CMake, Lua, Python, Bash, JSON, YAML, TOML and Markdown grammar archives carry MIT notices. Markdown supplies two parsers. Queries come from nvim-treesitter. The pinned [Blink native library](https://github.com/Saghen/blink.cmp/releases/tag/v1.10.2) is fetched separately. The optional [Neovim 0.13.0 editor](https://github.com/neovim/neovim/blob/v0.13.0/LICENSE.txt) uses Apache-2.0 and the Vim license for applicable contributions. Its distribution and native libraries can include additional components with separate notices.

CMake, Ninja, GCC, LLVM, LLDB, perf and project dependencies such as GoogleTest and Google Benchmark are separate tools or libraries. The templates refer to project dependencies without embedding their source.

## Redistribution

If you package dependencies, an installed tree or an offline cache, review every upstream archive and linked component first. Retain copyright and permission notices for [MIT](https://opensource.org/license/mit) works. Follow [Apache-2.0](https://www.apache.org/licenses/LICENSE-2.0) requirements for license text, applicable NOTICE material, attribution and marking modified files. For [GPLv3](https://www.gnu.org/licenses/gpl-3.0.en.html) components preserve notices and license terms and meet corresponding source obligations where applicable. Consult each component's headers for version options and exceptions. This inventory does not grant permission to relicense those works.
