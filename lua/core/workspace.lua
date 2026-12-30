-- The tree is the outermost split. All other roles live in the remaining
-- rectangle. Keep native splits so terminals, quickfix and DAP keep their APIs.
local M={}
local api=vim.api
local function valid(w)
    return w and api.nvim_win_is_valid(w) and api.nvim_win_get_tabpage(w)==api.nvim_get_current_tabpage()
        and api.nvim_win_get_config(w).relative==""
end
local function dock() return vim.t.cpp_dock end
local function role(w)
    local b=api.nvim_win_get_buf(w)
    local ft=vim.bo[b].filetype
    if ft=="cpp_project" then return "tree" end
    if ft:match("^dapui_") then return "inspector" end
    if ft=="dap-repl" then return "console" end
    if vim.bo[b].buftype=="" then return "source" end
    return "output"
end
function M.source()
    local w=vim.t.cpp_center
    if valid(w) and role(w)=="source" then return w end
    for _,win in ipairs(api.nvim_tabpage_list_wins(0)) do
        if valid(win) and role(win)=="source" then return win end
    end
end
function M.ensure_source()
    local w=M.source()
    if w then return w end
    assert(valid(dock()),"Central editor unavailable")
    local width=api.nvim_win_get_width(dock())
    local b=api.nvim_create_buf(true,false)
    w=api.nvim_open_win(b,false,{split="right",win=dock()})
    api.nvim_win_set_width(dock(),math.min(width,36))
    vim.t.cpp_center=w
    M.anchor()
    return w
end
function M.focus()
    local w=M.source()
    if w then api.nvim_set_current_win(w) end
end
local function paint()
    local active=api.nvim_get_current_win()
    active=vim.w[active].cpp_editor_parent or active
    for _,w in ipairs(api.nvim_tabpage_list_wins(0)) do
        if vim.w[w].cpp_dialog or vim.w[w].project_review then
            local o=vim.wo[w]
            local group=vim.w[w].cpp_amber and "IdeWarn" or w==active and "IdeTitle" or "IdeQuiet"
            local hi=o.winhighlight:gsub("FloatBorder:[^,]+","FloatBorder:"..group):gsub("FloatTitle:[^,]+","FloatTitle:"..group)
            if hi~=o.winhighlight then o.winhighlight=hi end
        elseif valid(w) and valid(dock()) then
            local o=vim.wo[w]
            local r=role(w)
            if w==dock() then o.cursorline=w==active end
            if o.winbar=="" then
                if r=="source" or vim.bo[api.nvim_win_get_buf(w)].filetype=="oil" then
                    o.winbar="%#IdeTitle#  %t %m%= %{v:lua.require'core.statusline'.header()}  "
                elseif r=="console" then o.winbar="%#IdeTitle#  REPL"
                elseif r=="inspector" then o.winbar="%#IdeTitle#  %Y"
                elseif vim.bo[api.nvim_win_get_buf(w)].buftype=="quickfix" then o.winbar="%#IdeTitle#  Quickfix" end
            end
            local group=w==active and "IdeEdge" or "IdeQuiet"
            local bar=o.winbar:gsub("%%#IdeTitle#","%%#"..group.."#"):gsub("%%#IdeEdge#","%%#"..group.."#"):gsub("%%#IdeQuiet#","%%#"..group.."#")
            if vim.g.cpp_ascii then
                bar=bar:gsub("^%%#"..group.."#[> ]?","%%#"..group.."#"..(w==active and ">" or " "))
            end
            if bar~=o.winbar then o.winbar=bar end
            local parts={}
            for part in o.winhighlight:gmatch("[^,]+") do
                if not part:match("^WinSeparator:") then parts[#parts+1]=part end
            end
            parts[#parts+1]="WinSeparator:"..group
            local hi=table.concat(parts,",")
            if hi~=o.winhighlight then o.winhighlight=hi end
        end
    end
end
M.paint=paint
local function anchor()
    local tree=dock()
    if not valid(tree) then return end
    local layout=vim.fn.winlayout()
    if layout[1]~="row" or layout[2][1][2]~=tree then
        local width=api.nvim_win_get_width(tree)
        api.nvim_win_call(tree,function() vim.cmd("noautocmd wincmd H") end)
        api.nvim_win_set_width(tree,width)
    end
    paint()
end
M.anchor=anchor
function M.pin(root)
    local source=api.nvim_get_current_win()
    if role(source)~="source" or not valid(source) then return end
    vim.t.cpp_center=source
    local tree=require("core.project.structure")
    tree.open()
    if vim.bo.filetype=="cpp_project" then
        vim.t.cpp_dock=api.nvim_get_current_win()
        vim.t.cpp_dock_root=root
        api.nvim_set_current_win(source)
        anchor()
    end
end
function M.bottom(height,group)
    if valid(dock()) then
        M.focus()
        if group~="debug" then
            for _,w in ipairs(api.nvim_tabpage_list_wins(0)) do
                if valid(w) and vim.w[w].cpp_output then api.nvim_win_hide(w) end
            end
        end
        height=math.min(height,math.max(4,math.floor(vim.o.lines*0.29)))
        vim.cmd("belowright "..height.."split")
        if group~="debug" then vim.w.cpp_output=true end
    else vim.cmd("botright "..height.."split") end
end
local function navigate(dir)
    if api.nvim_win_get_config(0).relative~="" then return end
    vim.cmd("wincmd "..dir)
end
function M.close()
    local w=api.nvim_get_current_win()
    if not valid(w) then return end
    local r=role(w)
    if r=="tree" then return require("core.project.dialog").notify("Project Structure is pinned") end
    if r=="source" then
        for _,other in ipairs(api.nvim_tabpage_list_wins(0)) do
            if other~=w and valid(other) and role(other)=="source" then
                api.nvim_win_hide(w)
                return api.nvim_set_current_win(other)
            end
        end
        if vim.api.nvim_buf_get_name(0)=="" and not vim.bo.modified then return end
        vim.cmd("hide enew")
        require("core.project.dialog").notify("Open a file from Project Structure")
        return
    end
    if not M.source() then return end
    api.nvim_win_hide(w)
    M.focus()
end

function M.setup()
    require("core.context").setup()
    local group=api.nvim_create_augroup("CppWorkspace",{clear=true})
    local function on(events,cb) api.nvim_create_autocmd(events,{group=group,callback=cb}) end
    on("ColorScheme",function() vim.schedule(paint) end)
    on({"WinNew","WinClosed","VimResized","TabEnter"},function() vim.schedule(anchor) end)
    local routing=false
    on({"WinEnter","BufWinEnter"},function()
        if routing then return end
        if not valid(dock()) then return vim.schedule(paint) end
        local w=api.nvim_get_current_win()
        if valid(w) then
            local r,b=role(w),api.nvim_get_current_buf()
            local aux=vim.w[w].cpp_aux
            if r=="source" and aux and api.nvim_buf_is_valid(aux) and valid(vim.t.cpp_center)
                and vim.t.cpp_center~=w then
                routing=true
                local ok,why=pcall(function()
                    api.nvim_win_set_buf(w,aux)
                    M.focus()
                    api.nvim_win_set_buf(0,b)
                end)
                routing=false
                if not ok then require("core.project.dialog").notify(why) end
            elseif r=="source" then vim.t.cpp_center=w
            else vim.w[w].cpp_aux=b end
        end
        vim.schedule(paint)
    end)
    for key,dir in pairs({Left="h",Right="l",Up="k",Down="j",q="close"}) do
        local lhs="<C-"..key..">"
        local action=dir=="close" and M.close or function() navigate(dir) end
        vim.keymap.set("n",lhs,action,{silent=true,desc="Workspace "..key})
        vim.keymap.set("t",lhs,"<C-\\><C-n>"..lhs,{remap=true,silent=true})
    end
    api.nvim_create_user_command("PanelClose",M.close,{force=true})
    vim.keymap.set("n","<leader>bC",M.close,{desc="Hide focused panel"})
end
return M
