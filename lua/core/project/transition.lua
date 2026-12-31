-- Reversible part: park A's windows while the regular B entry, CMake
-- selection and tree are checked. No user input or asynchronous work here.
local M={}
local api=vim.api
local E=require("core.execution")
local S=require("core.project.session")
local V=require("core.project.navigation_model")
local files=require("core.files")
local function windows(t)
    local views,panels={},{}
    for _,w in ipairs(api.nvim_list_wins()) do
        local tab=api.nvim_win_get_tabpage(w)
        local b=api.nvim_win_get_buf(w)
        if t.source.tabs[tab] then
            local ft=vim.bo[b].filetype
            local panel=ft=="cpp_project" or ft=="cpp_build" or ft=="cpp_runtime"
            if t.by[b] or panel or vim.w[w].cpp_output or vim.b[b].cpp_panel
                or ft:match("^dapui_") or ft=="dap-repl" or ft=="help" or ft=="qf" or ft=="oil"
                or vim.bo[b].buftype=="" and api.nvim_buf_get_name(b)=="" and not vim.bo[b].modified then
                assert(not vim.wo[w].winfixbuf and api.nvim_win_get_config(w).relative=="",
                    "Close the preview or unlock the window before switching.")
                views[w]=b
                if panel then panels[b]=true end
            end
        elseif t.by[b] then error("A document is also in a separate native window. Close that view first.",0) end
    end
    for tab in pairs(t.source.tabs) do
        if api.nvim_tabpage_is_valid(tab) then
            local b=vim.t[tab].cpp_build_output
            if b then panels[b]=true end
        end
    end
    return views,panels
end
local function validate(t,unchanged)
    assert(E.identity(t.source.root)==t.source.identity,"Current project replaced.")
    for _,x in ipairs(t.docs) do
        assert(unchanged(x) and (not x.dirty or x.discard),"Open files changed during switch.")
    end
    for _,b in ipairs(api.nvim_list_bufs()) do
        if not t.source.outside[b] and not t.by[b] and b~=t.entry then
            assert(not files.document(b,true),"A new document appeared during switch.")
        end
    end
end

local function stage(t)
    local v=t.target
    vim.cmd("hide tabnew")
    t.tab=api.nvim_get_current_tabpage()
    assert(not t.source.tabs[t.tab],"Tab change interrupted.")
    S.begin(v.root,v.identity,t.source)
    if t.created and not t.initial then vim.t.cpp_creating=v.root end
    vim.cmd("tcd "..vim.fn.fnameescape(v.root))
    local file=t.initial and t.initial(v.root) or v.root..(t.created and "/main.cpp" or "/CMakeLists.txt")
    local existing=vim.fn.bufnr(file)
    t.entryPath=file
    if existing>0 then
        assert(not t.source.outside[existing] and not vim.bo[existing].modified,
            "The entry file is in use. Finish editing it first.")
        S.active.outside[existing]=nil
    end
    require("core.project.navigation").edit(file,V.regular(file))
    t.entry=api.nvim_get_current_buf()
    S.active.outside[t.entry]=nil
    assert(V.root()==v.root and E.root()==v.root and vim.fn.getcwd()==v.root,"Project directory changed.")
    local ctx=V.context(v.root,true)
    assert(ctx.root==v.root,"Cannot activate the selected project.")
    V.summary(v,ctx)
    if require("core.project.metadata").enabled then
        require("core.workspace").pin(v.root)
        assert(vim.t.cpp_dock_root==v.root,"Cannot open Project Structure.")
    end
end

-- A user BufUnload hook can still edit the document after the last
-- pre-delete check. Capture that text before Neovim frees the buffer.
local function close_documents(t,unchanged,verify)
    local changed
    local hook=api.nvim_create_autocmd("BufUnload",{callback=function(e)
        local x=t.by[e.buf]
        if x and api.nvim_buf_is_loaded(e.buf) and (api.nvim_buf_get_changedtick(e.buf)~=x.tick
            or api.nvim_buf_get_name(e.buf)~=x.name or vim.bo[e.buf].modified~=x.dirty) then
            x.recovery=api.nvim_buf_get_lines(e.buf,0,-1,false)
            changed=x.file
        end
    end})
    local ok,err=pcall(function()
        for _,dirty in ipairs({false,true}) do
            for _,x in ipairs(t.docs) do
                if x.buf~=t.entry and x.dirty==dirty then
                    assert(unchanged(x),"Document changed during close.")
                    if dirty then x.recovery=api.nvim_buf_get_lines(x.buf,0,-1,false) end
                    api.nvim_buf_delete(x.buf,{force=dirty and x.discard})
                    if changed then error("Document edited during close: "..changed,0) end
                    assert(not api.nvim_buf_is_valid(x.buf),"Document could not be closed.")
                end
            end
            verify()
        end
    end)
    api.nvim_del_autocmd(hook)
    if not ok then error(err,0) end
end

local function retire(t,views,panels,unchanged,verify)
    validate(t,unchanged)
    verify()
    local output=package.loaded["core.configure_output"]
    if output and output.detach then output.detach(t.source.root) end
    for w,b in pairs(views) do
        if api.nvim_win_is_valid(w) then
            assert(api.nvim_win_get_buf(w)==b,"View changed during switch.")
            api.nvim_win_hide(w)
        end
    end
    for tab in pairs(t.source.tabs) do
        if api.nvim_tabpage_is_valid(tab) then
            vim.t[tab].cpp_open_root=nil
            vim.t[tab].cpp_dock_root=nil
            vim.t[tab].cpp_dock=nil
            vim.t[tab].cpp_pending=nil
        end
    end
    for b in pairs(panels) do
        if api.nvim_buf_is_valid(b) and not vim.bo[b].modified then api.nvim_buf_delete(b,{}) end
    end
    validate(t,unchanged)
    verify()
    assert(t.tab==api.nvim_get_current_tabpage() and E.root()==t.target.root,"Activation interrupted.")
    -- Process clean buffers first. Only the exact reviewed revision may be
    -- forced. No file is unlinked. Keep a recovery copy for failing user hooks.
    close_documents(t,unchanged,verify)
    assert(t.tab==api.nvim_get_current_tabpage() and E.root()==t.target.root,"Workspace changed.")
end

local function recover(t)
    local s=t.source
    S.active=s
    if t.tab and api.nvim_tabpage_is_valid(t.tab) then
        if #api.nvim_list_tabpages()==1 then
            vim.cmd("hide tabnew")
            S.attach(s,api.nvim_get_current_tabpage())
        end
        for _,w in ipairs(api.nvim_tabpage_list_wins(t.tab)) do
            local b=api.nvim_win_get_buf(w)
            if not t.by[b] and vim.bo[b].modified then s.outside[b]=true end
            if not t.by[b] and not vim.bo[b].modified then
                local ft=vim.bo[b].filetype
                if ft=="cpp_project" or t.entry==b or api.nvim_buf_get_name(b)==t.entryPath then pcall(api.nvim_buf_delete,b,{}) end
            end
        end
        if api.nvim_tabpage_is_valid(t.tab) then
            for _,w in ipairs(api.nvim_tabpage_list_wins(t.tab)) do api.nvim_win_hide(w) end
        end
    end
    if api.nvim_win_is_valid(t.win) then api.nvim_set_current_win(t.win)
    elseif not s.tabs[api.nvim_get_current_tabpage()] then vim.cmd("hide tabnew") end
    S.attach(s,api.nvim_get_current_tabpage())
    if vim.fn.getcwd()~=t.cwd then vim.cmd("tcd "..vim.fn.fnameescape(t.cwd)) end
    local source
    for _,x in ipairs(t.docs) do
        local b=x.buf
        if not api.nvim_buf_is_valid(b) or x.recovery and not api.nvim_buf_is_loaded(b) then
            b=x.name~="" and vim.fn.bufadd(x.name) or api.nvim_create_buf(true,false)
            vim.bo[b].buflisted=x.listed
            if x.recovery then
                vim.fn.bufload(b)
                api.nvim_buf_set_lines(b,0,-1,false,x.recovery)
                vim.bo[b].modified=true
            end
        end
        if x.buf==t.buf then source=b end
    end
    if source and api.nvim_get_current_buf()~=source then api.nvim_win_set_buf(0,source) end
    if require("core.project.metadata").enabled and not vim.t.cpp_dock then require("core.workspace").pin(s.root) end
end

function M.run(t,unchanged,verify)
    local views,panels=windows(t)
    S.staging=true
    local ok,err=pcall(function()
        stage(t)
        retire(t,views,panels,unchanged,verify)
        require("core.cmake").detach_workspace(t.source.root)
        local perf=package.loaded["core.performance"]
        if perf and perf.detach then perf.detach(t.source.tabs) end
        require("core.project.ownership").invalidate()
    end)
    if not ok then
        local restored,why=pcall(recover,t)
        if not restored then err=tostring(err).." Recovery incomplete: "..tostring(why) end
    end
    S.staging=nil
    files.reset()
    if not ok then error(err,0) end
    if require("core.project.metadata").enabled then
        local refreshed,why=pcall(require("core.project.integration").enter,t.target.root)
        if not refreshed then
            return require("core.project.navigation").warn("Opened "..t.target.name..". Refresh failed: "..tostring(why))
        end
    end
    require("core.project.dialog").notify("Opened "..t.target.name)
end
return M
