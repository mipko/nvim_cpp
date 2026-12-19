return {
    "lewis6991/gitsigns.nvim",

    opts = {
        signcolumn = true,
        numhl = false,
        linehl = false,
        current_line_blame = false,

        signs = {
            add          = { text = "│" },
            change       = { text = "│" },
            delete       = { text = "_" },
            topdelete    = { text = "‾" },
            changedelete = { text = "~" },
            untracked    = { text = "┆" },
        },

        on_attach = function(bufnr)
            local gs = require("gitsigns")

            local function map(lhs, rhs, desc)
                vim.keymap.set("n", lhs, rhs, {
                    buffer = bufnr,
                    silent = true,
                    desc = desc,
                })
            end

            map("]c", function()
                if vim.wo.diff then
                    vim.cmd.normal({ "]c", bang = true })
                else
                    gs.nav_hunk("next")
                end
            end, "Next Git change")

            map("[c", function()
                if vim.wo.diff then
                    vim.cmd.normal({ "[c", bang = true })
                else
                    gs.nav_hunk("prev")
                end
            end, "Previous Git change")

            map("<leader>gs", gs.stage_hunk,
                "Stage hunk")

            map("<leader>gr", gs.reset_hunk,
                "Reset hunk")

            map("<leader>gp", gs.preview_hunk,
                "Preview hunk")

            map("<leader>gb", function()
                gs.blame_line({ full = true })
            end, "Blame line")

            map("<leader>gd", gs.diffthis,
                "Diff")

            map("<leader>gt",
                gs.toggle_current_line_blame,
                "Toggle line blame")
        end,
    },
}
