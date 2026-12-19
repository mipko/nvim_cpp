return {
    "folke/which-key.nvim",

    event = "VeryLazy",

    opts = {
        preset = "modern",
        delay = 400,
        icons = vim.g.cpp_ascii and {mappings=false,group="+",separator="->"} or nil,

        spec = {
            { "<leader>j", group = "Project Manager" },
            { "<leader>f", group = "Find" },
            { "<leader>c", group = "Code" },
            { "<leader>r", group = "Refactor" },
            { "<leader>i", group = "Inlay hints" },
            { "<leader>g", group = "Git" },
            { "<leader>b", group = "Build" },
            { "<leader>d", group = "Debug" },
            { "<leader>dw", group = "Watches" },
            { "<leader>dm", group = "Memory Inspector" },
            { "<leader>a", group = "Analysis & Sanitizers" },
            { "<leader>p", group = "Performance" }
        },
    },

    keys = {
        {
            "<leader>?",
            function()
                require("which-key").show({
                    global = false,
                })
            end,
            desc = "Buffer keymaps",
        },
    },
}
