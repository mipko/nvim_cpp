-- Move between existing windows only. No document selection or job action.
local M={}
local api=vim.api
local session=require("core.project.session")
local files=require("core.files")
local directions={Left="h",Right="l",Up="k",Down="j"}
local function key(name) return "<M-S-"..name..">" end

local function eligible(w)
    if not api.nvim_win_is_valid(w) or api.nvim_win_get_tabpage(w)~=api.nvim_get_current_tabpage()
        or api.nvim_win_get_config(w).relative~="" or vim.wo[w].previewwindow
        or vim.w[w].cpp_editor_parent or vim.w[w].project_review or vim.w[w].cpp_dialog then return false end
    local b=api.nvim_win_get_buf(w)
    return vim.bo[b].buftype~="prompt" and session.includes(b)
end
local function editable(w)
    local b=api.nvim_win_get_buf(w)
    return require("core.filebar").regular(w) and vim.bo[b].modifiable and not vim.bo[b].readonly
        and files.valid(files.by[b])
end
local function neighbor(dir)
    local here=api.nvim_get_current_win()
    if not eligible(here) or vim.fn.getcmdwintype()~="" then return end
    local dest=vim.fn.win_getid(vim.fn.winnr(dir))
    if dest~=0 and dest~=here and eligible(dest) and require("core.file_actions").clear_view() then return dest end
end

-- Separate splits can show the same file at different insertion points.
-- Consume a return on any entry, but only a directional action may resume it.
local returns={}
local pending,serial=nil,0
local function move(t)
    local dest=t.dest
    local memo=returns[dest]
    api.nvim_set_current_win(dest)
    if api.nvim_get_current_win()~=dest or session.active~=t.epoch or api.nvim_get_current_buf()~=t.target
        or not eligible(dest) or not require("core.file_actions").clear_view() then return end
    if t.source and api.nvim_win_is_valid(t.win) and api.nvim_win_get_buf(t.win)==t.buf
        and files.valid(t.source) and api.nvim_buf_get_changedtick(t.buf)==t.tick then
        returns[t.win]=t
        t.source.insert={epoch=t.epoch,win=t.win,tick=t.tick,view=t.view}
    end
    if memo and memo.source.buf==t.target and memo.tick==api.nvim_buf_get_changedtick(t.target)
        and editable(dest) and vim.deep_equal(memo.cursor,api.nvim_win_get_cursor(dest)) then
        require("core.file_actions").resume(memo)
    end
end

-- Complete InsertLeave/TermLeave before changing focus. Hooks can change
-- either window, the layout, document or project during that transition.
local function current(t)
    return t.win==api.nvim_get_current_win() and t.buf==api.nvim_get_current_buf()
        and t.epoch==session.active and t.tab==api.nvim_get_current_tabpage()
        and t.dest==neighbor(t.dir) and api.nvim_win_get_buf(t.dest)==t.target
end
function M.finish(id)
    local t=pending
    if not t or id~=t.id then return end
    pending=nil
    if not current(t) then return end
    if t.source then
        if vim.fn.mode(1)~="n" or not editable(t.win) or not files.valid(t.source)
            or t.tick~=api.nvim_buf_get_changedtick(t.buf) then return end
        t.cursor=api.nvim_win_get_cursor(0)
    elseif vim.fn.mode(1)~="nt" then return end
    move(t)
end
local function leave(t)
    local keys=("<C-\\><C-n><Cmd>lua require('core.pane_focus').finish(%d)<CR>"):format(t.id)
    api.nvim_feedkeys(vim.keycode(keys),"in",false)
end

-- Native completion has already inserted provisional text. Capture the
-- insertion point and changedtick only after Ctrl-E puts the typed text back.
function M.cancelled(id)
    local t=pending
    if not t or id~=t.id then return end
    if vim.fn.mode()~="i" or not current(t) or not files.valid(t.source) or not editable(t.win) then
        pending=nil
        return
    end
    t.tick,t.view=api.nvim_buf_get_changedtick(t.buf),vim.fn.winsaveview()
    leave(t)
end

local function navigate(dir)
    local mode=vim.fn.mode(1)
    local insert=mode:sub(1,1)=="i"
    if not insert and mode~="t" and mode~="nt" and mode~="n" then return end
    local dest=neighbor(dir)
    if not dest then return end
    local w,b=api.nvim_get_current_win(),api.nvim_get_current_buf()
    local t={win=w,buf=b,tab=api.nvim_get_current_tabpage(),epoch=session.active,
        dir=dir,dest=dest,target=api.nvim_win_get_buf(dest)}
    if insert then
        if not files.by[b] then files.flush() end
        if not editable(w) then return end
        t.source,t.tick,t.view=files.by[b],api.nvim_buf_get_changedtick(b),vim.fn.winsaveview()
    elseif mode~="t" then return move(t) end
    serial=serial+1
    t.id,pending=serial,t
    if insert and vim.fn.pumvisible()==1 then
        local keys=("<C-e><Cmd>lua require('core.pane_focus').cancelled(%d)<CR>"):format(serial)
        api.nvim_feedkeys(vim.keycode(keys),"in",false)
    else leave(t) end
end

local bindings={}
for name,dir in pairs(directions) do
    bindings[name]=function() navigate(dir) end
end
function M.bound(name,mode)
    local w=api.nvim_get_current_win()
    return eligible(w) and (mode~="i" or editable(w))
        and vim.fn.maparg(key(name),mode,false,true).callback==bindings[name]
end
-- Inline fields use Escape to cancel. Unmapped Meta keys can otherwise
-- decompose into Escape + Shift+Arrow and dismiss the field.
local function insert_maps(shield)
    for name in pairs(bindings) do
        local lhs=key(name)
        if not next(vim.fn.maparg(lhs,"i",false,true)) then
            vim.keymap.set("i",lhs,shield and "<Nop>" or bindings[name],
                {buffer=0,silent=true,desc=not shield and "Workspace "..name or nil})
        end
    end
end
function M.shield_field() insert_maps(true) end
function M.attach() insert_maps(false) end
function M.setup(group)
    for _,mode in ipairs({"n","t"}) do
        local taken={}
        for _,map in ipairs(api.nvim_get_keymap(mode)) do taken[map.lhs]=true end
        for name,cb in pairs(bindings) do
            local lhs=key(name)
            if not taken[lhs] then vim.keymap.set(mode,lhs,cb,{silent=true,desc="Workspace "..name}) end
        end
    end
    api.nvim_create_autocmd({"WinEnter","BufWinEnter","WinClosed","TabLeave","SessionLoadPost"},{
        group=group,callback=function(e)
            pending=nil
            if e.event=="WinClosed" then returns[tonumber(e.match)]=nil
            elseif e.event=="TabLeave" or e.event=="SessionLoadPost" or api.nvim_win_get_config(0).relative~="" then
                returns={}
            else returns[api.nvim_get_current_win()]=nil end
        end})
end
return M
