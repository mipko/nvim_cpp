return {
    "stevearc/oil.nvim",

    dependencies = {
        "nvim-tree/nvim-web-devicons",
    },

    lazy = false,

    opts = {
        default_file_explorer = true,

        columns = {
            "icon",
            "permissions",
            "size",
        },

        view_options = {
            show_hidden = true,
        },

        delete_to_trash = true,

        skip_confirm_for_simple_edits = false,

        float = {
            padding = 2,
            max_width = 100,
            max_height = 40,
            border = "rounded",
        },
    },

    keys = {
        {
            "-",
            "<cmd>Oil<cr>",
            desc = "Open parent directory",
        },
        {
            "<leader>o",
            "<cmd>Oil --float<cr>",
            desc = "File explorer",
        },
    },
}
