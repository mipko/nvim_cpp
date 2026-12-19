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

        sections = {
            lualine_a = {
                "mode",
            },

            lualine_b = {
                "branch",
                "diff",
                "diagnostics",
            },

            lualine_c = {
                {
                    "filename",
                    path = 1,
                    cond=function() return vim.bo.buftype=="" end,
                },
            },

            lualine_x = {
                -- Active CMake preset and target
                {
                    function()
                        return require("core.cmake").cached_status()
                    end,

                    icon = "CMake",
                    color = { fg = require("core.terminal").color("green") },
                },


                -- Active language servers
                {
                    function()
                        local clients = vim.lsp.get_clients({
                            bufnr = 0,
                        })

                        local names = {}

                        for _, client in ipairs(clients) do
                            names[#names + 1] = client.name
                        end

                        return table.concat(names, ", ")
                    end,

                    icon = "LSP", cond=function() return vim.o.columns>=105 end,
                },

                {"encoding",cond=function() return vim.o.columns>=120 end},
                {"filetype",cond=function() return vim.o.columns>=98 end},
            },

            lualine_y = {
                "progress",
            },

            lualine_z = {
                "location",
            },
        },
    },
}
