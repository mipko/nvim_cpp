vim.g.mapleader = " "
vim.g.maplocalleader = " "

-- Core configuration
require("core.terminal").setup()
require("core.options")
require("core.keymaps")
require("core.autocmds")

-- Oil can rewrite directory arguments during plugin initialization.
local project_arg=vim.env.NVIM_APPNAME=="nvim-cpp-ide" and vim.fn.argc()==1 and vim.fn.argv(0)

-- Plugin infrastructure
require("core.lazy")

-- LSP capabilities
vim.lsp.config("clangd", {
    capabilities = require("blink.cmp")
        .get_lsp_capabilities(),
})

-- Native LSP
vim.lsp.enable("clangd")

require("core.project.dialog").setup()

-- Native CMake integration
require("core.cmake").setup()

require("core.performance").setup()

require("core.project").setup()
require("core.workspace").setup()
require("core.project.metadata").setup()

-- Preserve argv and the standard Neovim CLI. Open a lone CMake directory
-- through the same BufEnter path as a CMakeLists.txt opened directly.
if project_arg then
    local directory=vim.uv.fs_realpath(project_arg)
    if directory and require("core.project.navigation_model").regular(directory.."/CMakeLists.txt") then
        vim.api.nvim_create_autocmd("VimEnter",{once=true,callback=vim.schedule_wrap(function()
            local path=vim.api.nvim_buf_get_name(0):gsub("^oil://","")
            if not vim.bo.modified and vim.uv.fs_realpath(path)==directory then
                vim.cmd("hide edit "..vim.fn.fnameescape(directory.."/CMakeLists.txt"))
            end
        end)})
    end
end
