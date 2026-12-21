local group = vim.api.nvim_create_augroup(
    "CoreAutocmds",
    { clear = true }
)

-- Highlight yanked text
vim.api.nvim_create_autocmd("TextYankPost", {
    group = group,
    callback = function()
        vim.hl.hl_op({ timeout = 150 })
    end,
})

-- Diagnostics
vim.diagnostic.config({
    virtual_text = true,
    underline = true,
    signs = true,
    severity_sort = true,
    update_in_insert = false,
    float = {
        border = "rounded",
        source = true,
    },
})

-- LSP attachment
vim.api.nvim_create_autocmd("LspAttach", {
    group = group,

    callback = function(event)
        local client = vim.lsp.get_client_by_id(
            event.data.client_id
        )

        if not client then
            return
        end

        local function map(lhs, rhs, desc)
            vim.keymap.set("n", lhs, rhs, {
                buffer = event.buf,
                silent = true,
                desc = desc,
            })
        end

        map("gd", vim.lsp.buf.definition, "Definition")
        map("gD", vim.lsp.buf.declaration, "Declaration")
        map("gi", vim.lsp.buf.implementation, "Implementation")
        map("gr", vim.lsp.buf.references, "References")
        map("gy", vim.lsp.buf.type_definition, "Type definition")
        map("K", vim.lsp.buf.hover, "Documentation")

        map("<leader>rn", vim.lsp.buf.rename, "Rename")
        map("<leader>ca", vim.lsp.buf.code_action, "Code action")
--        map("<leader>ds", vim.lsp.buf.document_symbol, "Symbols")

        map("<leader>cf", function()
            vim.lsp.buf.format({ async = true })
        end, "Format")

        -- Native completion
--        if client:supports_method("textDocument/completion") then
--            vim.lsp.completion.enable(
--                true,
--                client.id,
--                event.buf,
--                { autotrigger = true }
--            )
--        end

        -- Inlay hints
        if client:supports_method("textDocument/inlayHint") then
            vim.lsp.inlay_hint.enable(
                true,
                { bufnr = event.buf }
            )

            map("<leader>ih", function()
                local filter = { bufnr = event.buf }
                vim.lsp.inlay_hint.enable(
                    not vim.lsp.inlay_hint.is_enabled(filter),
                    filter
                )
            end, "Toggle inlay hints")
        end
    end,
})

