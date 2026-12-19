-- One save boundary for new builds. The owning CMake operation survives
-- the modal, any restart, configuration, build and executable selection.
local M={}
local api,uv=vim.api,vim.uv
local E=require("core.execution")
local config=require("core.project.configuration")
local io=require("core.project.observation_io")
local dialog=require("core.project.dialog")
local form=require("core.project.save_dialog")
local function warn(s) dialog.notify(s,vim.log.levels.WARN) end
local filename="execution.json"
local function preference()
    local dir=config.directory(false)
    if dir then
        local data,reason,st=io.read(dir,dir.."/"..filename,1024,true)
        assert(data or reason=="missing","Cannot read save setting: "..tostring(reason))
        if data then
            local record=io.decode(data)
            assert(record.schema==1 and type(record.auto_save_before_execution)=="boolean","Invalid save setting")
            return record.auto_save_before_execution,io.stamp(st)..":"..vim.fn.sha256(data)
        end
    end
    return false,false
end
local function persist(value,rev)
    local ok,why=pcall(function()
        local dir=config.directory(true)
        local data=vim.json.encode({schema=1,auto_save_before_execution=value})
        io.replace(dir,filename,data,rev,1024,assert,function() assert(config.directory(false)==dir) end,true)
        assert(preference()==value,"Could not verify setting")
    end)
    if not ok then
        why=tostring(why):gsub("^.-%.lua:%d+: ","")
        local messages={concurrent_state="Settings changed in another session.",create_failed="Cannot create settings file.",
            rename_failed="Cannot replace settings file.",sync_failed="Cannot sync settings to disk."}
        why=messages[why] or why
        warn("Save setting not updated. "..why)
    end
    return ok,why
end
function M.settings()
    if vim.w.cpp_dialog then return warn("Finish the active dialog first.") end
    local ok,value,rev=pcall(preference)
    if not ok then return warn(value) end
    form.open({setting=true,checked=value},function(apply,checked)
        if apply and checked~=value and persist(checked,rev) then
            dialog.notify(checked and "Automatic project saves enabled." or "Save confirmation enabled.")
        end
    end)
end

local function disk(path)
    local st=uv.fs_lstat(path)
    return st and io.stamp(st) or false
end
local function member_paths(p,prior)
    local paths={}
    for _,rel in ipairs({"CMakeLists.txt","CMakePresets.json","CMakeUserPresets.json",".project.json","cmake/subprojects.json"}) do
        paths[p.root.."/"..rel]=true
    end
    local ok,files=pcall(require("core.project.presets").inputs,p.root)
    if ok then for path in pairs(files) do paths[path]=true end end
    for path,f in pairs(p.last_inputs and p.last_inputs.files or prior and prior.inputs.files or {}) do
        if not (f.isCMake or f.isGenerated or f.scope=="build") then paths[path]=true end
    end
    local result=p.last_discovery or prior and prior.result
    local graph=result and require("core.project.discovery").select(result,p.configuration)
    for _,target in ipairs(graph and graph.targets or {}) do
        if not target.imported then
            for _,files in ipairs({target.sources or {},target.interfaceSources or {}}) do
                for _,f in ipairs(files) do
                    if not f.generated and f.location~="build" then paths[f.absolutePath]=true end
                end
            end
        end
    end
    return paths
end

local function relevant(p,paths,path)
    if paths[path] then return true end
    if not io.inside(p.root,path) or p.dir and io.inside(p.dir,path) then return false end
    local rel=path:sub(#p.root+2)
    if rel:match("^build/") or rel:find("/CMakeFiles/",1,true) or rel:match("^%.") then return false end
    local name=vim.fs.basename(path)
    if not (require("core.project.navigation_model").kind(path) or name=="CMakeLists.txt"
        or name:match("%.cmake$") or name:match("%.ipp$") or name:match("%.tpp$") or name:match("%.cppm$")) then return false end
    return require("core.project.metadata").root(path)==p.root
end

local unnamed={c=true,cpp=true,cmake=true,cuda=true,objc=true,objcpp=true}
local function collect(p,paths)
    local dirty,ticks,seen={},{},{}
    for _,buf in ipairs(api.nvim_list_bufs()) do
        local bo=vim.bo[buf]
        if api.nvim_buf_is_loaded(buf) and bo.buftype=="" then
            local name=api.nvim_buf_get_name(buf)
            local path=name~="" and (uv.fs_realpath(name) or name) or ""
            local blank=name=="" and unnamed[bo.filetype] and (vim.b[buf].cpp_unnamed_root==p.root
                or not vim.b[buf].cpp_unnamed_root and api.nvim_get_current_buf()==buf)
            if blank or relevant(p,paths,path) or name~=path and relevant(p,paths,name) then
                local tick=api.nvim_buf_get_changedtick(buf)
                ticks[buf]={name,tick}
                if not blank then paths[path]=true end
                if bo.modified then
                    local label=blank and ("[Unnamed buffer "..buf.."]") or io.inside(p.root,name) and name:sub(#p.root+2) or name
                    if seen[path] then
                        seen[path].problem="Conflicting modified aliases. Review both buffers and save manually."
                    else
                        local item={buf=buf,name=name,path=path,label=label,tick=tick,stamp=disk(path),
                            problem=blank and "Name and save this file first with :saveas." or nil}
                        dirty[#dirty+1]=item
                        seen[path]=item
                    end
                end
            end
        end
    end
    return dirty,ticks
end

-- Headers need not be listed by target_sources. Cover unopened local
-- headers too, without following links or walking an arbitrary build tree.
local function headers(p,paths)
    local left=12000
    local function visit(dir,depth)
        if left<=0 or depth>12 or dir==p.dir then return end
        local scan=uv.fs_scandir(dir)
        if not scan then return end
        while left>0 do
            local name,kind=uv.fs_scandir_next(scan)
            if not name then return end
            left=left-1
            local path=dir.."/"..name
            if kind=="directory" and name:sub(1,1)~="." and name~="build" and name~="_deps"
                and name~="CMakeFiles" and not name:match("^cmake%-build") and not uv.fs_lstat(path.."/CMakeCache.txt")
                and not uv.fs_lstat(path.."/.git") and not uv.fs_lstat(path.."/CMakePresets.json")
                and not uv.fs_lstat(path.."/.project.json") then
                visit(path,depth+1)
            elseif kind=="file" and require("core.project.navigation_model").kind(name)=="header" then
                paths[path]=true
            end
        end
    end
    visit(p.root,0)
end
local function snapshot(op)
    local paths=member_paths(op.project,op.prior)
    local dirty,ticks=collect(op.project,paths)
    if #dirty>0 then return nil,dirty[1] end
    headers(op.project,paths)
    for path in pairs(paths) do paths[path]=disk(path) end
    op.inputs={paths=paths,ticks=ticks}
    return true
end

-- Files may change even when the initial buffer set was clean. New clean
-- buffers are fine. A changed or removed tracked buffer invalidates the run.
function M.current(op)
    if not op.inputs then return true end
    local p,b=op.project,op.built
    if b and (p.dir~=b.dir or p.configuration~=b.config or p.last_discovery~=b.generation
        or p.launch~=b.launch or E.identity(b.dir)~=b.identity) then return false end
    for path,stamp in pairs(op.inputs.paths) do
        if stamp~=disk(path) then return false end
    end
    for b,t in pairs(op.inputs.ticks) do
        if not api.nvim_buf_is_loaded(b) or api.nvim_buf_get_name(b)~=t[1] or api.nvim_buf_get_changedtick(b)~=t[2] then return false end
    end
    local dirty=collect(op.project,member_paths(op.project,op.prior))
    return #dirty==0
end

M.changed="Files changed during the build. Build again."
function M.before_build(op)
    if not op.inputs then return end
    assert(M.current(op) and snapshot(op),M.changed)
    local p=op.project
    op.built={dir=p.dir,identity=E.identity(p.dir),config=p.configuration,generation=p.last_discovery,launch=p.launch}
end

local function failed(op,item,reason,saved,total)
    op.cancelled=true
    op.project.activity="Save failed"
    warn("Unable to save "..item.label)
    local reason_text=tostring(reason):gsub("^.-%.lua:%d+: ","")
    local details={{"!  "..item.label,"IdeError"},{reason_text,"IdeStrong"},{""}}
    if total>1 or #saved>0 then
        details[#details+1]={("Saved %d of %d. Remaining %d."):format(#saved,total,total-#saved),"IdeWarn"}
        for _,name in ipairs(saved) do details[#details+1]={"Saved  "..name} end
    end
    details[#details+1]={op.kind=="debug" and "Build and debugging have not been started." or "Build has not been started.","IdeLabel"}
    form.open({title="Unable to Save",details=details,view="View File"},function(view)
        if view and api.nvim_buf_is_loaded(item.buf) and op.tab==api.nvim_get_current_tabpage() then
            local win=require("core.workspace").source()
            if win then api.nvim_set_current_win(win) api.nvim_win_set_buf(win,item.buf) end
        end
    end)
end

function M.prepare(op,kind,restart,ready)
    local p=op.project
    op.kind=kind
    local cfg,dir,generation,launch=p.configuration,p.dir,p.last_discovery,p.launch
    local identity=dir and E.identity(dir)
    local function valid(writing)
        return E.valid(op,writing) and cfg==p.configuration and dir==p.dir and generation==p.last_discovery
            and launch==p.launch and (not dir or identity==E.identity(dir))
    end
    local function resume()
        if not valid() or not M.current(op) then return warn(M.changed) end
        local ok,why=pcall(ready,p)
        if not ok then warn(why) end
    end
    local function commit(list,remember,rev)
        if not valid() then return warn("Project or configuration changed. Try again.") end
        local saved={}
        for _,item in ipairs(list) do
            if item.problem then return failed(op,item,item.problem,saved,#list) end
            if not require("core.project.navigation_model").kind(item.path) then op.reconfigure=true end
            local ok,why=pcall(E.write,item,valid)
            if not ok then
                if api.nvim_buf_is_valid(item.buf) and disk(item.path)~=item.stamp
                    and vim.b[item.buf].cpp_saved_stamp==disk(item.path) then
                    saved[#saved+1]=item.label
                end
                return failed(op,item,why,saved,#list)
            end
            saved[#saved+1]=item.label
        end
        local ok,item=snapshot(op)
        if not ok then return failed(op,item,"Files changed during save. Check write hooks.",saved,#saved+1) end
        op.saved_count=#saved
        if remember and #saved>0 then
            local stored,why=persist(true,rev)
            if not stored then
                local readable,enabled=pcall(preference)
                op.save_warning=(readable and enabled and "Automatic saving already enabled. " or "Confirmation remains enabled. ")..why
                warn(op.save_warning)
            end
        end
        if not restart then return resume() end
        local dap=require("dap")
        if dap.session()~=restart or not valid() then return warn("Debug session changed. Restart cancelled.") end
        p.busy=true
        local started,problem=pcall(dap.terminate,{on_done=vim.schedule_wrap(function(err)
            p.busy=false
            if err or dap.session() or not restart.closed then return warn("Could not finish debugger. Restart cancelled.") end
            resume()
        end)})
        if not started then p.busy=false warn(problem) end
    end
    local function ask(list,retries)
        if #list==0 then return commit(list) end
        for _,f in ipairs(list) do if f.problem then return failed(op,f,f.problem,{},#list) end end
        local ok,auto,rev=pcall(preference)
        if not ok then warn(auto) elseif auto then return commit(list) end
        form.open({files=list,kind=kind},function(apply,remember)
            if not apply then op.cancelled=true return end
            if not valid() then return warn("Project or configuration changed. Try again.") end
            local fresh=collect(p,member_paths(p,op.prior))
            if not vim.deep_equal(fresh,list) then
                if retries==0 then return warn("Files changed again. Retry the command.") end
                return ask(fresh,retries-1)
            end
            commit(fresh,remember,rev)
        end)
    end
    return ask(collect(p,member_paths(p,op.prior)),1)
end
return M
