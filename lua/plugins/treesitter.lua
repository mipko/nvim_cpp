return {
    "nvim-treesitter/nvim-treesitter",

    branch = "main",
    lazy = false,
    build = ":TSUpdate",

    config = function()
        local root = vim.env.NVIM_APPNAME == "nvim-cpp-ide" and vim.env.NVIM_CPP_ROOT
        require("nvim-treesitter").setup(root and { install_dir = root .. "/site" } or {})

        local group = vim.api.nvim_create_augroup(
            "TreesitterConfig",
            { clear = true }
        )

        vim.api.nvim_create_autocmd("FileType", {
            group = group,

            pattern = {
                "c",
                "cpp",
                "cuda",
                "cmake",
                "lua",
                "python",
                "bash",
                "json",
                "yaml",
                "toml",
                "markdown",
            },

            callback = function(event)
                local ok = pcall(
                    vim.treesitter.start,
                    event.buf
                )

                if ok then
                    vim.wo.foldmethod = "expr"
                    vim.wo.foldexpr =
                        "v:lua.vim.treesitter.foldexpr()"
                    vim.wo.foldlevel = 99
                end
            end,
        })
    end,
}
