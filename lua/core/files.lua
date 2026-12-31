-- Session file inventory. Never called from a statusline expression.
local api=vim.api
local M={list={},by={},revision=0}
local queue,marked={},{}
local scheduled,layout=false,false
local session=require("core.project.session")
local function document(b,all)
    if not api.nvim_buf_is_valid(b) then return end
    local o=vim.bo[b]
    if not session.includes(b) or o.buftype~="" or not (o.buflisted or all) or vim.b[b].cpp_panel or vim.b[b].cpp_help_title then return end
    local ft=o.filetype
    if ft=="oil" or ft=="help" or ft=="qf" or ft=="dap-repl" or ft:match("^dapui_")
        or ft:match("^cpp_") or ft:match("^Telescope") then return end
    local name=api.nvim_buf_get_name(b)
    if name=="" and not o.modified then return end
    if name:match("^%a[%w+.-]*://") and not name:match("^file://") then return end
    return name,o.modified
end
M.document=document
function M.valid(item)
    return item and item.name==document(item.buf) and M.by[item.buf]==item
end

local function describe(b,name,dirty)
    local path=name:match("^file://") and vim.uri_to_fname(name) or name
    local dir,file=path:match("^(.*)/(.-)$")
    local label=vim.fn.strtrans(file or ("[Untitled "..b.."]"))
    return {buf=b,name=name,dirty=dirty,file=label,width=vim.fn.strdisplaywidth(label),
        folder=vim.fn.strtrans(dir and dir.."/" or ""),path=vim.fn.strtrans(path~="" and path or label),
        search=vim.fn.tolower(path~="" and path or label)}
end

-- Count suffixes within each basename group, not across all pairs of files.
local function index()
    local list,groups={},{}
    for _,item in ipairs(M.list) do
        if M.by[item.buf]==item then
            list[#list+1]=item
            item.index,item.suffix=#list,nil
            local group=groups[item.file] or {}
            groups[item.file]=group
            group[#group+1]=item
        end
    end
    M.list=list
    for _,group in pairs(groups) do
        if #group>1 then
            local counts={}
            local function visit(item,count)
                local path=item.folder:sub(1,-2)
                local suffix=""
                while path~="" do
                    local rest,part=path:match("^(.*)/([^/]*)$")
                    suffix=(part or path)..(suffix=="" and "" or "/"..suffix)
                    if count then counts[suffix]=(counts[suffix] or 0)+1
                    elseif counts[suffix]==1 then return suffix end
                    path=rest or ""
                end
                return "#"..item.buf
            end
            for _,item in ipairs(group) do visit(item,true) end
            for _,item in ipairs(group) do item.suffix=visit(item) end
        end
    end
end

local function mark(b)
    if not marked[b] then queue[#queue+1]=b marked[b]=true end
end
local function scan()
    for _,b in ipairs(api.nvim_list_bufs()) do mark(b) end
    for b in pairs(M.by) do mark(b) end
end
function M.reset()
    for _,item in ipairs(M.list) do
        if item.insert and item.insert.epoch~=session.active then item.insert=nil end
    end
    scan()
    M.revision=M.revision+1
    M.invalidate()
end
function M.flush()
    if session.staging then return end
    local structural,changed=false,false
    for _,b in ipairs(queue) do
        local old=M.by[b]
        local name,dirty=document(b)
        if name~=(old and old.name) then
            local item=name and describe(b,name,dirty)
            if item and old then item.insert=old.insert end -- same bufnr, renamed
            M.by[b]=item
            if item then M.list[old and old.index or #M.list+1]=item end
            structural=true
        elseif old and dirty~=old.dirty then old.dirty=dirty changed=true end
    end
    queue,marked={},{}
    if structural then index() end
    if structural or changed then M.revision=M.revision+1 end
    if layout or structural or changed then
        layout=false
        require("core.filebar").refresh(M)
        if M.changed then M.changed() end
    end
end
function M.invalidate(b)
    if b then mark(b) else layout=true end
    if not scheduled then
        scheduled=true
        vim.schedule(function() scheduled=false M.flush() end)
    end
end
function M.cycle(direction,arrow)
    local s=session.active
    M.flush()
    local current=M.by[api.nvim_get_current_buf()]
    if not arrow and (s and not s.tabs[api.nvim_get_current_tabpage()] or not s and not current) then
        return vim.cmd(direction==1 and "bnext" or "bprevious")
    end
    local n=#M.list
    if n==0 or session.staging or session.ticket or arrow and not current then return end
    local i=current and current.index or (direction==1 and 0 or 1)
    require("core.file_actions").open(M.list[1+(i-1+direction*(arrow and 1 or vim.v.count1))%n])
end
function M.show(kind)
    require("core.open_files").show(kind)
end
function M.setup()
    local group=api.nvim_create_augroup("CppOpenFiles",{clear=true})
    local function on(events,handler,pattern)
        api.nvim_create_autocmd(events,{group=group,callback=handler,pattern=pattern})
    end
    on({"BufAdd","BufReadPost","BufFilePost","BufWritePost","BufDelete","BufWipeout","FileType"},
        function(e) if M.by[e.buf] or api.nvim_buf_is_valid(e.buf) and vim.bo[e.buf].buflisted then M.invalidate(e.buf) end end)
    on("OptionSet",function() M.invalidate(api.nvim_get_current_buf()) M.invalidate() end,{"buflisted","buftype"})
    -- Neovim defers this event and sets <abuf> to zero, with the affected buffer current.
    on("OptionSet",function()
        if vim.bo.buflisted and vim.bo.buftype=="" then M.invalidate(api.nvim_get_current_buf()) end
    end,"modified")
    on({"BufEnter","BufWinEnter","WinEnter","WinClosed","WinResized","VimResized","ColorScheme","TabEnter"},function(e)
        if e.event=="BufEnter" or e.event=="BufWinEnter" then M.invalidate(e.buf) end
        M.invalidate()
    end)
    -- A native mouse focus change can carry Insert into a read-only
    -- pane. Capture the insertion point while the source is still current.
    local leaving
    on("WinLeave",function(e)
        leaving=nil
        if M.by[e.buf] and vim.fn.mode()=="i" and require("core.filebar").regular(api.nvim_get_current_win()) then
            leaving={item=M.by[e.buf],win=api.nvim_get_current_win(),epoch=session.active,
                view=vim.fn.winsaveview(),tick=api.nvim_buf_get_changedtick(e.buf)}
        end
    end)
    on("WinEnter",function()
        local t=leaving
        leaving=nil
        if not t or vim.fn.mode()~="i" or api.nvim_win_get_config(0).relative~="" or vim.bo.modifiable
            or vim.bo.buftype=="" or vim.bo.buftype=="terminal" or vim.bo.buftype=="prompt" then return end
        if t.epoch==session.active and not session.staging and M.valid(t.item) then
            local item=t.item
            t.item=nil
            item.insert=t
        end
        vim.cmd.stopinsert()
    end)
    -- A manual exit must also take effect if the next visit uses native :edit.
    on("InsertLeave",function(e)
        local item=M.by[e.buf]
        if item and vim.fn.mode(1)=="n" then item.insert=nil end
    end)
    on("SessionLoadPost",function()
        for _,item in ipairs(M.list) do item.insert=nil end
        scan()
        M.invalidate()
    end)
    for _,kind in ipairs({"OpenFiles","About"}) do
        local cmd="NvimCpp"..kind
        if vim.fn.exists(":"..cmd)==0 then api.nvim_create_user_command(cmd,function() M.show(kind) end,{}) end
    end
    local function bind(key)
        if next(vim.fn.maparg(key,"n",false,true)) then return false end
        vim.keymap.set("n",key,"<cmd>NvimCppOpenFiles<CR>",{silent=true,desc="Open Files"})
        return true
    end
    if not bind("<F2>") and vim.fn.maparg("<F2>","n"):lower()~="<cmd>nvimcppopenfiles<cr>" then
        local alt=bind("<F14>") and "F14" or ":NvimCppOpenFiles"
        require("core.project.dialog").notify("F2 already mapped. Use "..alt.." for Open Files.")
    end
    if vim.keycode("<C-S-f>")~=vim.keycode("<C-f>") then bind("<C-S-f>") end
    scan()
    M.invalidate()
end
return M
