local api=vim.api
local workspace=require("core.workspace")
local surface=require("core.project.surface")
local M={buffers={}}
function M.win(name)
    local b=M.buffers[name]
    if b then
        for _,w in ipairs(api.nvim_tabpage_list_wins(0)) do
            if api.nvim_win_get_buf(w)==b and api.nvim_win_get_config(w).relative=="" then return w end
        end
    end
end
function M.hide(name)
    local w=M.win(name)
    if w then
        local focused=api.nvim_get_current_win()==w
        api.nvim_win_hide(w)
        if focused then workspace.focus() end
    end
end
function M.buffer(name)
    local b=M.buffers[name]
    if b and api.nvim_buf_is_valid(b) then return b end
    b=api.nvim_create_buf(false,true)
    M.buffers[name]=b
    api.nvim_buf_set_name(b,"LLDB://"..name)
    local bo=vim.bo[b]
    bo.bufhidden="hide"
    bo.modifiable=false
    bo.filetype="dapui_"..name:lower()
    return b
end
function M.bind(name,keys,fn,label)
    for _,key in ipairs(keys) do
        vim.keymap.set("n",key,fn,{buffer=M.buffer(name),silent=true,desc=label})
    end
end
function M.style(w,title)
    surface.style(w)
    local o=vim.wo[w]
    o.number=false
    o.relativenumber=false
    o.signcolumn="no"
    o.foldcolumn="0"
    o.colorcolumn=""
    o.winbar="%#IdeTitle#  "..title:upper()
    o.fillchars="eob: "
    workspace.paint()
end
function M.balance()
    local scopes,watch=M.win("Scopes"),M.win("Watches")
    local w=scopes or watch
    if not w then return end
    api.nvim_win_set_width(w,math.min(42,math.max(28,math.floor(vim.o.columns*.29))))
    if scopes and watch then
        local total=api.nvim_win_get_height(scopes)+api.nvim_win_get_height(watch)
        api.nvim_win_set_height(scopes,math.max(3,math.floor(total*.40)))
    end
end
function M.right(name,focus)
    local origin=api.nvim_get_current_win()
    local w=M.win(name)
    if not w then
        local side=M.win(name=="Scopes" and "Watches" or "Scopes")
        if side then
            api.nvim_set_current_win(side)
            vim.cmd(name=="Scopes" and "aboveleft split" or "belowright split")
        else
            workspace.focus()
            vim.cmd("belowright vertical "..math.min(42,math.max(28,math.floor(vim.o.columns*.29))).."split")
        end
        w=api.nvim_get_current_win()
        api.nvim_win_set_buf(w,M.buffer(name))
        M.style(w,name)
        M.balance()
        vim.wo[w].winfixwidth=true
    end
    api.nvim_set_current_win(focus and w or origin)
    return w
end
function M.clear_bottom(keep)
    if keep~="low" then require("core.lowlevel").close() end
    if keep~="Memory" then M.hide("Memory") end
    for _,w in ipairs(api.nvim_tabpage_list_wins(0)) do
        if vim.bo[api.nvim_win_get_buf(w)].filetype=="dap-repl" or vim.w[w].cpp_output then
            api.nvim_win_hide(w)
        end
    end
end
function M.bottom(h)
    workspace.focus()
    vim.cmd("botright "..h.."split")
    workspace.anchor()
    M.balance()
end
function M.console()
    local repl=require("dap").repl
    local active=vim.bo.filetype=="dap-repl"
    M.clear_bottom()
    if active then return workspace.focus() end
    workspace.focus()
    repl.open({},"botright "..math.floor(vim.o.lines*.28).."split")
    workspace.anchor()
    M.balance()
end
return M
