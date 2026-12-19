local api=vim.api
local C=require("core.debug.context")
local D=require("core.debug.dock")
local W=require("core.debug.watches")
local M=require("core.debug.memory")
local I={}

local function expression(visual)
    if vim.bo.filetype:match("^dapui_") then return W.expression() end
    if vim.bo.buftype~="" then return end
    if visual then
        local lines=vim.fn.getregion(vim.fn.getpos("v"),vim.fn.getpos("."),{type=vim.fn.mode()})
        vim.cmd("normal! \27")
        if #lines==1 then return vim.trim(lines[1]) end
        return
    end
    local col=vim.fn.col(".")
    local line=api.nvim_get_current_line()
    if not line:sub(col,col):match("[%w_]") then return end
    local word=vim.fn.expand("<cword>")
    if word:match("^[%a_][%w_]*$") then return word end
end
local function inspect(kind,visual) M.inspect(expression(visual),kind) end
local function right()
    if vim.o.columns>=100 then D.right("Scopes") W.show(false) end
end
local function hide()
    D.hide("Scopes")
    D.hide("Watches")
end
function I.toggle()
    if not C.available() then return end
    if D.win("Scopes") or D.win("Watches") then hide()
    else
        D.right("Scopes")
        W.show(false)
    end
end
function I.start(s)
    if s.config.type~="lldb-dap" then return end
    C.bind(s)
    C.source=require("core.workspace").source()
    right()
end
local function invalidate(ended)
    C.current=nil
    W.invalidate(ended)
    M.invalidate(ended)
end
function I.finish(s)
    if s~=C.session then return end
    C.session=nil
    invalidate(true)
    if C.here() then hide() D.hide("Memory") end
    C.tab,C.root=nil,nil
end
function I.setup(dap,ui,map)
    -- nvim-dap defaults to the most recent window, which can be a small
    -- scratch pane. Route stops to the originating central source instead.
    dap.defaults["lldb-dap"].switchbuf=function(buf,line,col)
        if not C.here() then return end
        local w=require("core.workspace").source() or C.source
        if not w or not api.nvim_win_is_valid(w) then return end
        local ok,err=pcall(function()
            if api.nvim_win_get_buf(w)~=buf then api.nvim_win_set_buf(w,buf) end
            api.nvim_win_set_cursor(w,{line,math.max(0,col-1)})
            api.nvim_win_call(w,function() vim.cmd("normal! zv") end)
        end)
        if not ok then C.notify("Cannot show stopped frame: "..tostring(err)) end
    end
    W.setup(ui,inspect)
    M.setup()
    local function paused(s,err,response,args)
        if s~=C.session or err or not s.current_frame or s.current_frame.id~=args.frameId then return end
        -- nvim-dap sets scopes on the exact frame object in its request
        -- callback. An old response can have the same numeric frame id.
        if not response or s.current_frame.scopes~=response.scopes then return end
        if C.current then invalidate(false) end
        local c=C.select(s)
        if c and C.live(c) then
            W.refresh(c)
            M.refresh()
        end
    end
    dap.listeners.after.scopes.cpp_inspect=paused
    local function running(s)
        if s==C.session then invalidate(false) end
    end
    dap.listeners.before.event_stopped.cpp_inspect=running
    dap.listeners.before.event_continued.cpp_inspect=running
    for _,cmd in ipairs({"continue","next","stepIn","stepOut","stepBack","reverseContinue"}) do
        dap.listeners.before[cmd].cpp_inspect=function(s)
            if not s.stopped_thread_id then running(s) end
        end
    end
    local group=api.nvim_create_augroup("CppInspection",{clear=true})
    api.nvim_create_autocmd("VimResized",{group=group,callback=function()
        vim.schedule(function()
            if C.session and not C.here() then return end
            local w=D.win("Memory")
            if w then
                if vim.o.columns<100 then hide() end
                api.nvim_win_set_height(w,math.min(api.nvim_win_get_height(w),math.floor(vim.o.lines*.47)))
            end
            D.balance()
            W.draw()
            M.draw()
        end)
    end})
    api.nvim_create_autocmd({"WinResized","ColorScheme"},{group=group,callback=function()
        vim.schedule(function()
            if C.session and not C.here() then return end
            if vim.o.columns<100 and D.win("Memory") and api.nvim_get_current_win()==D.win("Memory") then hide() end
            W.draw()
            M.draw()
        end)
    end})
    api.nvim_create_autocmd("TabLeave",{group=group,callback=function()
        if C.here() then invalidate(false)
        elseif not C.session then hide() D.hide("Memory") end
    end})
    api.nvim_create_autocmd("TabEnter",{group=group,callback=function()
        if C.here() and C.session then
            local c=C.select(C.session)
            if c then W.refresh(c) M.refresh() end
        end
    end})
    map("<leader>dww",function() W.show(true) end,"Focus Watches")
    map("<leader>dwa",function() W.form(expression() or "") end,"Add Watch")
    map("<leader>dwe",function() W.root("edit") end,"Edit selected expression")
    map("<leader>dwd",function() W.root("remove") end,"Remove selected watch")
    map("<leader>dmv",function() inspect("Storage") end,"Inspect variable storage")
    map("<leader>dmp",function() inspect("Pointee") end,"Inspect pointer target")
    map("<leader>dma",function() M.address() end,"Go to memory address")
    map("<leader>dmm",M.toggle,"Toggle Memory Inspector")
    map("<leader>dmf",M.format,"Choose memory format")
    map("<leader>dmr",M.refresh,"Refresh memory")
    map("<leader>dS",function()
        if not C.available() then return end
        local stack=false
        for _,w in ipairs(api.nvim_tabpage_list_wins(0)) do
            if vim.bo[api.nvim_win_get_buf(w)].filetype=="dapui_stacks" then stack=true end
        end
        if stack then ui.close({layout=1}) right()
        else hide() ui.open({layout=1}) end
        require("core.lowlevel").rebalance(false)
    end,"Stack and breakpoints")
    for key,kind in pairs({dwa="Watch",dmv="Storage",dmp="Pointee"}) do
        vim.keymap.set("x","<leader>"..key,function()
            if kind=="Watch" then W.form(expression(true) or "") else inspect(kind,true) end
        end,{desc="Inspect selection: "..kind})
    end
end
return I
