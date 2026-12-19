local managed = vim.env.NVIM_APPNAME == "nvim-cpp-ide" and vim.env.NVIM_CPP_ROOT or nil
local root = (managed or vim.fn.stdpath("data")) .. "/lazy"
local lazypath = root .. "/lazy.nvim"

if not vim.uv.fs_stat(lazypath) then
    if managed then error("Missing managed plugins. Run the installer with --repair.") end
    local output = vim.fn.system({
        "git",
        "clone",
        "--filter=blob:none",
        "--branch=stable",
        "https://github.com/folke/lazy.nvim.git",
        lazypath,
    })

    if vim.v.shell_error ~= 0 then
        error("Lazy installation failed:\n" .. output)
    end
end

vim.opt.rtp:prepend(lazypath)

require("lazy").setup({
    root = root,
    install = { missing = not managed },
    spec = {
        { import = "plugins" },
    },

    defaults = {
        lazy = false,
    },

    checker = {
        enabled = false,
    },

    rocks = {
        enabled = false,
    },

    change_detection = {
        enabled = true,
        notify = false,
    },

    performance = {
        cache = {
            enabled = true,
        },
    },
})
