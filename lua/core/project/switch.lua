-- Single-use decisions. No writes or process starts during inspection.
local M={}
local api,uv=vim.api,vim.uv
local S=require("core.project.session")
local E=require("core.execution")
local V=require("core.project.navigation_model")
local IO=require("core.project.observation_io")
local files=require("core.files")
local actions=require("core.file_actions")
local function ui() return require("core.project.switch_dialog") end
local function warn(message) require("core.project.navigation").warn(message) end
local function reason(e) return tostring(e):gsub("^.-%.lua:%d+: ",""):match("[^\n]+") end
local function stamp(path)
    if path=="" then return end
    local st,err,code=uv.fs_lstat(path)
    if st then return IO.stamp(st) end
    assert(code=="ENOENT",err)
end
local function target(t)
    local v=t.target
    if t.create then
        assert(require("core.project.transactions").check_destination(v.root)==v.root,"New project location changed.")
        return {parent=E.identity(vim.fs.dirname(v.root)),directory=E.identity(v.root)}
    end
    local actual=V.describe(v.root)
    assert(actual.identity==v.identity and actual.entry==v.entry,"Selected project replaced.")
    local snapshot={kind=actual.kind,identity=actual.identity}
    for _,name in ipairs({"CMakeLists.txt","CMakePresets.json","CMakeUserPresets.json",".project.json",
        "cmake/targets.cmake","cmake/ide-review-required","cmake/ide-extension.cmake"}) do
        snapshot[name]=stamp(v.root.."/"..name)
    end
    return snapshot
end

function M.guard()
    assert(require("core.cmake").navigation_ready())
    for _,b in ipairs(api.nvim_list_bufs()) do
        if vim.bo[b].buftype=="terminal" then
            local job=vim.b[b].terminal_job_id
            if job and vim.fn.jobwait({job},0)[1]==-1 then error("A terminal job is active.",0) end
        end
    end
end

local function origin(t)
    assert(S.ticket==t and S.active==t.source and api.nvim_get_current_win()==t.win
        and api.nvim_get_current_buf()==t.buf and vim.fn.getcwd()==t.cwd
        and E.identity(t.source.root)==t.source.identity,"Project context changed. Select the project again.")
end
local function check(t)
    origin(t)
    require("core.project.navigation").ready()
    M.guard()
    assert(vim.deep_equal(t.proof,target(t)),"Selected project changed. Select it again.")
end

local function item(b)
    local name,dirty=files.document(b,true)
    if not name then return end
    return {name=name,buf=b,tick=api.nvim_buf_get_changedtick(b),dirty=dirty,
        file=name=="" and ("[Untitled "..b.."]") or vim.fs.basename(name),
        stamp=stamp(name),saved=vim.b[b].cpp_saved_stamp,listed=vim.bo[b].buflisted}
end
local function unchanged(x)
    local b=x.buf
    return api.nvim_buf_is_valid(b) and api.nvim_buf_get_name(b)==x.name
        and api.nvim_buf_get_changedtick(b)==x.tick and vim.bo[b].modified==x.dirty
        and vim.bo[b].buflisted==x.listed and vim.b[b].cpp_saved_stamp==x.saved
        and stamp(x.name)==x.stamp
end
local function scope(t,initial)
    local count=0
    if initial then t.docs,t.dirty,t.by={},{},{} end
    for _,b in ipairs(api.nvim_list_bufs()) do
        local x=initial and item(b) or t.by[b]
        if x then
            count=count+1
            if initial then
                t.docs[count],t.by[b]=x,x
                if x.dirty then t.dirty[#t.dirty+1]=x end
            elseif not unchanged(x) or not files.document(b,true) then return false end
            local policy=vim.bo[b].bufhidden
            assert(policy=="" or policy=="hide","Finish the temporary document first: "..x.file)
        elseif not initial and files.document(b,true) then return false end
    end
    return count==#t.docs
end

local function execute(t)
    check(t)
    assert(scope(t,false),"Open files changed. Review again.")
    for _,x in ipairs(t.dirty) do
        if not x.discard then
            t.writing=x
            actions.save(x,x,x.path,function()
                origin(t)
                assert(unchanged(x),"File or buffer changed. Review again.")
            end)
            t.saved=t.saved+1
            local saved=assert(item(x.buf),"Saved file changed.")
            assert(not saved.dirty,"File edited after save.")
            for k,v in pairs(saved) do x[k]=v end
            x.dirty=false
            t.writing=nil
        end
    end
    check(t)
    assert(scope(t,false),"Open files changed. Review again.")
    if t.create then
        t.create()
        t.created=true
        t.initial=t.target.initial
        t.target=V.describe(t.target.root)
        t.create=nil
        t.proof=target(t)
        check(t)
        assert(scope(t,false),"Open files changed while creating the new project.")
    end
    t.committing=true
    return require("core.project.transition").run(t,unchanged,function()
        M.guard()
        assert(vim.deep_equal(t.proof,target(t)),"Selected project changed while opening.")
    end)
end

local function prompt(t,message)
    scope(t,true)
    t.message,t.problem=message,nil
    if t.writing then
        for i,x in ipairs(t.dirty) do if x.buf==t.writing.buf then t.problem=i end end
        t.writing=nil
    end
    t.running=false
    ui().show(t)
end

function M.request(v,create,enter,after)
    assert(not S.ticket and not S.staging,"Finish the current project switch first.")
    require("core.project.navigation").ready()
    local source=S.active
    if not source then
        local root=E.root()
        if root and V.regular(root.."/CMakeLists.txt") then source=S.begin(root,E.identity(root)) end
    end
    if source then
        assert(source.identity and E.identity(source.root)==source.identity,"Opened project directory replaced. Review the workspace first.")
        if v.root==source.root and not create then
            for tab in pairs(source.tabs) do
                if api.nvim_tabpage_is_valid(tab) then
                    if not source.tabs[api.nvim_get_current_tabpage()] then api.nvim_set_current_tabpage(tab) end
                    assert(vim.fn.getcwd()==v.root,"Restore the project directory first.")
                    require("core.workspace").focus()
                    V.summary(v,V.context(v.root,true))
                    if after then M.guard() after(false) end
                    return v
                end
            end
        end
    end
    local ok,why=pcall(M.guard)
    if not ok then
        if source then ui().blocked(vim.fs.basename(source.root),reason(why)) end
        return nil,reason(why)
    end
    if not source then
        if create then create() return after(false) end
        local opened=enter(v)
        if after then after(false) end
        return opened
    end
    local t={source=source,target=v,create=create,after=after,saved=0,win=api.nvim_get_current_win(),
        buf=api.nvim_get_current_buf(),cwd=vim.fn.getcwd()}
    t.proof=target(t)
    function t.cancel()
        if S.ticket==t then S.ticket=nil end
    end
    function t.apply()
        if S.ticket~=t or t.running then return end
        t.running=true
        local success,e=pcall(execute,t)
        if success then
            t.cancel()
            if after then after(true) end
            return
        end
        local msg=reason(e)
        if t.writing then msg="Save failed: "..t.writing.file.." — "..msg end
        if not t.committing and not t.created and pcall(check,t) then
            local shown,failed=pcall(prompt,t,msg)
            if shown then return end
            msg=reason(failed)
        end
        t.cancel()
        if t.saved>0 then msg=msg.." ("..t.saved.." already saved.)" end
        if t.created then msg=msg.." Created files kept at "..v.root end
        local ready,err=pcall(M.guard)
        if not ready then ui().blocked(vim.fs.basename(source.root),reason(err)) else warn(msg) end
    end
    S.ticket=t
    local shown,err=pcall(prompt,t)
    if not shown then t.cancel() error(err,0) end
    return true
end
return M
