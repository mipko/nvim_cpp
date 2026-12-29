return {
    "nvim-lualine/lualine.nvim",

    dependencies = {
        "nvim-tree/nvim-web-devicons",
    },

    opts = {
        options = {
            theme = require("core.terminal").statusline(),
            globalstatus = true,
            icons_enabled = not vim.g.cpp_ascii,

            component_separators = {
                left = vim.g.cpp_ascii and "|" or "│",
                right = vim.g.cpp_ascii and "|" or "│",
            },

            section_separators = {
                left = "",
                right = "",
            },
        },

        sections = require("core.statusline").sections(),
    },
}
