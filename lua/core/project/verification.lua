-- Project-bound verification. No mutation permit, execution or ownership
-- decision survives this dialog. Retry starts a new explicit operation.
local M={}
local api=vim.api
local E=require("core.execution")
local S=require("core.project.snapshot")
local UI=require("core.project.dialog")
local B=require("core.project.baseline")
local C=require("core.project.configuration")
local title="Project configuration"
local retry="Configure & Retry"

local function reason(e)
    if type(e)=="table" then return e.message or e.code end
    return (tostring(e):gsub("^.-%.lua:%d+: ",""))
end

local function advice(e)
    local code=type(e)=="table" and e.code
    if code=="permissions" or code=="unsafe_state" or code=="unreadable" then
        return "Check ownership and private access to the IDE state directory."
    elseif code=="initialization" then
        return "Check the saved baseline and review declarations with :ProjectReviewDeclarations."
    elseif code=="preferences" then
        return "Check the saved selection and its permissions. Reopen after repair."
    elseif code=="identity_mismatch" then
        return "The project or build directory has changed. Verify it before editing."
    elseif code=="ambiguous_state" then
        return "Conflicting private records. Preserve both histories for review."
    elseif code=="record_limit" then
        return "The history limit was reached. Preserve the records for manual review."
    elseif code=="invalid_state" or code=="unsupported_schema" or code=="unexpected_state" then
        return "Check the saved history. Restore a verified backup before retrying."
    elseif code then
        return "Check access to the saved history and available space, then retry."
    end
    return reason(e)
end

-- This is the same whole-fragment gate used by an actual managed edit.
-- A fresh graph alone cannot authorize the pending transaction.
function M.check(p)
    assert(p.ready and p.persistence=="recorded" and not p.invalid,"Verify the saved configuration first.")
    local c,err=S.context(p.last_discovery,p.configuration)
    if not c then error(err,0) end
    local ok,why=pcall(require("core.project.ownership").verify,c)
    if not ok then
        if type(why)=="table" then
            error("Check the saved declaration history with :ProjectReviewDeclarations ("..why.code..")",0)
        end
        error(reason(why),0)
    end
end

function M.problem(ctx,preset)
    if ctx.verification then return ctx.verification end
    local query={root=ctx.root,preset=preset,build_dir=ctx.root.."/build/"..preset}
    local record,err=S.find(query)
    if err and err.code~="missing" then return err end
    if ctx.invalid_selection then return {code="preferences",message=ctx.preference_error} end
    if not record and (ctx.observation_storage or ctx.preset) then
        return {code="missing",message="The saved observation is missing."}
    end
end

local function display(v,issue,attempt,configured)
    local function show(spec,fn)
        local answered=false
        spec.title=title
        UI.review(spec,function(action)
            if answered then return end
            answered=true
            if v.tab~=api.nvim_get_current_tabpage() or E.root()~=v.root or E.identity(v.root)~=v.identity then return end
            fn(action)
        end)
    end
    local lines={{"!  Project verification required","IdeWarn"},"",
        "Project: "..v.name,"Configuration: "..v.preset,""}
    if configured then
        table.insert(lines,"CMake configured successfully, but the IDE could not verify")
        table.insert(lines,"its saved project information.")
    end
    table.insert(lines,advice(issue))
    if v.paths then
        vim.list_extend(lines,{"",{"Pending operation","IdeAccent"}})
        for _,path in ipairs(v.paths) do table.insert(lines,{"  + "..path,"IdeOk"}) end
        table.insert(lines,"Check the project before adding these files.")
    end
    vim.list_extend(lines,{"","Existing source files will be preserved."})
    if attempt then table.insert(lines,"Retry runs CMake project commands.") end
    show({lines=lines,actions=attempt and {"Details","Cancel",retry} or {"Details","Cancel"},
        focus=2,help="← → Select     Enter Confirm     Esc Cancel"},function(action)
        if action=="Details" then
            local details={reason(issue),"Project directory  "..v.root,"Build directory  "..v.dir,
                "Device : inode : birth seconds : nanoseconds",
                "Current project  "..tostring(E.identity(v.root)),
                "Current build  "..tostring(E.identity(v.dir) or "missing or unsafe")}
            local function previous(c)
                table.insert(details,"Previous project  "..c.rootIdentity)
                table.insert(details,"Previous build  "..c.buildIdentity.."  "..c.build_dir)
                if c.cmake then table.insert(details,c.generator.." / "..c.configuration.." / CMake "..c.cmake) end
            end
            if v.previous then previous(v.previous) end
            local history,err=S.history({root=v.root,build_dir=v.dir,preset=v.preset})
            if err then table.insert(details,reason(err)) end
            for _,r in ipairs(history and history.records or {}) do previous(r.context) end
            local state=vim.fn.stdpath("state")
            local flat,overflow=S.observation_paths({root=v.root,build_dir=v.dir,preset=v.preset})
            table.insert(details,"Observations  "..flat)
            table.insert(details,"Overflow  "..overflow)
            table.insert(details,"Selection  "..state.."/cpp-preferences-v1/"..vim.fn.sha256(v.root)..".json")
            if v.preference_error then table.insert(details,v.preference_error) end
            show({lines=details,actions={"Back"},help="↑ ↓ Scroll     Enter Back     Esc Back"},
                function() display(v,issue,attempt,configured) end)
        elseif action==retry and attempt then
            local ok,why=pcall(attempt)
            if not ok then display(v,why,nil,false) end
        end
    end)
end

function M.open(ctx,preset,issue,pending)
    local engine=require("core.cmake")
    local root=ctx.root
    local v={name=vim.fs.basename(root),tab=api.nvim_get_current_tabpage(),identity=E.identity(root),
        root=root,dir=root.."/build/"..preset,preset=preset,previous=ctx.previous,preference_error=ctx.preference_error}
    if pending then v.paths=vim.tbl_keys(pending.files) table.sort(v.paths) end
    local build=E.identity(v.dir)
    local ok,initial=pcall(B.inspect,root)
    if ok then v.name=initial.name end
    local function attempt()
        local now=engine.project_context()
        assert(now and now.root==root and now.preset==ctx.preset and now.epoch==ctx.epoch
            and now.target==ctx.target and now.launch==ctx.launch and vim.fn.getcwd()==v.cwd
            and E.identity(v.dir)==build,"Selection or directory changed. Reopen the operation.")
        if not ok then error(initial,0) end
        B.recheck(initial)
        local history,problem=S.history({root=root,preset=preset,build_dir=v.dir})
        if not history then error(problem,0) end
        assert(initial.pointer and (initial.base or not initial.revision),
            "Check the private project baseline. Restore a verified backup before retrying.")
        C.managed(root,preset)
        if pending then pending.check() end
        local answered=false
        local function finish(status,err)
            if answered then return end
            answered=true
            if v.tab~=api.nvim_get_current_tabpage() or E.root()~=root or E.identity(root)~=v.identity then return end
            local live=engine.project_context()
            if status~="completed" then return display(v,live.verification or err,nil,live.verification~=nil) end
            local valid,why=pcall(function()
                B.recheck(initial)
                assert(live.ready and not live.invalid_selection and live.observation_storage=="recorded"
                    and live.preset==preset and live.target==ctx.target and live.launch==ctx.launch
                    and (not build or build==E.identity(v.dir)),"Project selection changed. Reopen the operation.")
                if pending then pending.check() pending.resume() end
            end)
            if not valid then display(v,why,nil,true) end
        end
        engine.refresh_project(root,preset,function(p)
            M.check(p)
            if initial.state=="missing" and B.native(root) then B.publish(initial,p,"create") end
        end,nil,finish)
    end
    v.cwd=vim.fn.getcwd()
    display(v,issue,attempt,ctx.verification~=nil)
end
return M
