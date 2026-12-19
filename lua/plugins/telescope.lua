return {
    "nvim-telescope/telescope.nvim",

    version = "*",

    dependencies = {
        "nvim-lua/plenary.nvim",
        "nvim-tree/nvim-web-devicons",

        {
            "nvim-telescope/telescope-fzf-native.nvim",
            build = "make",
        },
    },

    config = function()
        local telescope = require("telescope")

        telescope.setup({
            defaults = {
                sorting_strategy = "ascending",
                layout_strategy = "horizontal",

                layout_config = {
                    width = 0.95,
                    height = 0.85,

                    horizontal = {
                        prompt_position = "top",
                        preview_width = 0.60,
                    },
                },

                file_ignore_patterns = {
                    "^build/",
                    "^%.git/",
                    "^%.cache/",
                    "%.o$",
                    "%.a$",
                    "%.so$",
                },

                path_display = {
                    "truncate",
                },
            },

            extensions = {
                fzf = {
                    fuzzy = true,
                    override_generic_sorter = true,
                    override_file_sorter = true,
                    case_mode = "smart_case",
                },
            },
        })

        telescope.load_extension("fzf")
    end,

    keys = {
        {
            "<leader>ff",
            "<cmd>Telescope find_files<cr>",
            desc = "Find files",
        },
        {
            "<leader>fg",
            "<cmd>Telescope live_grep<cr>",
            desc = "Search project",
        },
        {
            "<leader>fb",
            "<cmd>Telescope buffers<cr>",
            desc = "Open buffers",
        },
        {
            "<leader>fo",
            "<cmd>Telescope oldfiles<cr>",
            desc = "Recent files",
        },
        {
            "<leader>fs",
            "<cmd>Telescope lsp_document_symbols<cr>",
            desc = "Document symbols",
        },
        {
            "<leader>fw",
            "<cmd>Telescope lsp_dynamic_workspace_symbols<cr>",
            desc = "Workspace symbols",
        },
        {
            "<leader>fr",
            "<cmd>Telescope lsp_references<cr>",
            desc = "References",
        },
        {
            "<leader>fd",
            "<cmd>Telescope diagnostics<cr>",
            desc = "Diagnostics",
        },
        {
            "<leader>fh",
            "<cmd>Telescope help_tags<cr>",
            desc = "Help",
        },
        {
            "<leader>fk",
            "<cmd>Telescope keymaps<cr>",
            desc = "Keymaps",
        },
        {
            "<leader>fc",
            "<cmd>Telescope git_commits<cr>",
            desc = "Git commits",
        },
    },
}
