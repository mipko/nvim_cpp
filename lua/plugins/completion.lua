return {
    "saghen/blink.cmp",

    version = "1.*",
    lazy = false,

    dependencies = {
        "rafamadriz/friendly-snippets",
    },

    opts = {
        keymap = {
            preset = "default",
        },

        appearance = {
            nerd_font_variant = "mono",
        },

        completion = {
            documentation = {
                auto_show = true,
                auto_show_delay_ms = 200,

                window = {
                    border = vim.g.cpp_ascii and {"+","-","+","|","+","-","+","|"} or "rounded",
                },
            },

            menu = {
                draw = vim.g.cpp_ascii and {columns={{"label","label_description",gap=1},{"kind"}}} or nil,
                border = vim.g.cpp_ascii and {"+","-","+","|","+","-","+","|"} or "rounded",
            },

            ghost_text = {
                enabled = true,
            },

            list = {
                selection = {
                    preselect = false,
                    auto_insert = false,
                },
            },
        },

        signature = {
            enabled = true,

            window = {
                border = vim.g.cpp_ascii and {"+","-","+","|","+","-","+","|"} or "rounded",
            },
        },

        sources = {
            default = {
                "lsp",
                "path",
                "snippets",
                "buffer",
            },
        },

        fuzzy = {
            implementation = "prefer_rust",
            prebuilt_binaries = { download = vim.env.NVIM_APPNAME ~= "nvim-cpp-ide" },
        },
    },
}
