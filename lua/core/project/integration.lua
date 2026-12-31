-- One assessment per effective tab/root. Previews never confer authority to
-- edit arbitrary project declarations or change the user's build definitions.
local M={}
local api=vim.api
local B=require("core.project.baseline")
local C=require("core.project.configuration")
local E=require("core.execution")
local UI=require("core.project.dialog")
local Setup=require("core.project.build_setup")
local J=require("core.project.journal")
local engine=require("core.cmake")
local function warn(e) UI.notify(tostring(e),vim.log.levels.WARN) end
local function current(v)
    return api.nvim_get_current_tabpage()==v.tab and E.root()==v.root and E.identity(v.root)==v.identity
end
local function show(v,spec,done)
    if not current(v) then return end
    spec.project,spec.root=v.name,v.root
    return UI.review(spec,function(action,item)
        if not current(v) then return end
        local ok,err=pcall(done,action,item)
        if not ok then warn(err) end
    end)
end
local function details(v,back,restore)
    local lines={{"Scope   "..(v.base and (v.base.name.." / "..v.base.configuration) or "No verified baseline"),"IdeAccent"},
        "Only observed targets in this configuration are compared."}
    vim.list_extend(lines,v.changes)
    vim.list_extend(lines,v.details)
    if v.issue then table.insert(lines,v.issue) end
    for _,file in ipairs({"CMakeLists.txt","CMakePresets.json"}) do
        local a=v.base and v.base.files[file] or false
        local z=v.files[file]
        if restore then a,z=z,a end
        if a and z and a~=z then
            table.insert(lines,{file,"IdeAccent"})
            local diff=vim.text.diff(a,z,{result_type="unified",ctxlen=2})
            for line in diff:gmatch("[^\n]+") do
                local sign=line:sub(1,1)
                table.insert(lines,{line,sign=="+" and "IdeOk" or sign=="-" and "IdeError" or "IdeLabel"})
            end
        end
    end
    show(v,{title="Review CMake Changes",lines=lines,actions={"Back","Close"},
        help="↑↓ Scroll    Page Up/Down    Enter Select    Esc Back"},function(a) if a~="Close" then back() end end)
end

local choices,preview
local function run(v,s,mode,flow)
    local close
    v.initial=#v.changes
    local function after(status,reason)
        if close then close() end
        local rollback="No metadata changes committed"
        if status~="completed" and v.journal and not v.journal.committed then
            local ok=J.abort(v.journal)
            rollback=ok and "Rolled back the planned writes" or "Recovery required. Inspect :ProjectRecover"
        elseif J.pending(v.root) then rollback="Recovery required. Inspect :ProjectRecover" end
        if not current(v) then return end
        if flow then return flow.finish(status,reason) end
        if status=="cancelled" then return warn(reason) end
        if status~="completed" then
            return show(v,{title=mode=="convert" and "CMake Conversion Failed" or "Project Update Failed",
                lines={{"Project validation failed","IdeError"},tostring(reason):gsub("^.-%.lua:%d+: ",""),
                "",{"Recovery","IdeAccent"},rollback,"Build output may remain in "..s.dir},
                actions={"View output","Review again","Open without changes"}},function(a)
                if a=="View output" then vim.cmd.copen() elseif a=="Review again" then M.open() end
            end)
        end
        if mode=="validate" and v.state=="changed" then return choices(v) end
        require("core.project.structure").refresh(v.root)
        UI.notify((mode=="convert" and "Project converted" or mode=="validate" and "Selected graph verified" or
            "Project synchronized").." • "..s.name..(v.backup and " • Backup "..v.backup or ""))
    end
    local function before()
        v.operation=engine.project_context().epoch
        B.recheck(v)
        if mode=="restore" then B.restore(v,s) end
    end
    local started=engine.integration(v.root,s,function(p)
        if flow then
            flow.guard()
            assert(p.ready and p.persistence=="recorded" and not p.invalid,
                "Could not verify configuration storage. Check private project state.")
        end
        B.publish(v,p,mode)
    end,after,before,flow~=nil)
    if started and engine.project_context().busy then
        close=show(v,{title=mode=="convert" and "Converting CMake Project" or "Updating IDE Project",
            lines={{"✓  Checked project files","IdeOk"},{"…  Configuring "..s.name,"IdeAccent"},
                "   Waiting for verified target data","   Project state has not been saved yet."},
            actions={"Hide progress","Cancel operation"},help="Tab Actions    Enter Select    Esc Hide"},
            function(a) if a=="Cancel operation" then engine.cancel() end end)
    end
end
local function selected(v)
    if v.ctx.variant then return end
    if v.ctx.tree and v.ctx.dir then
        local ok,value=pcall(C.tree,v.root,v.ctx.dir,v.ctx.preset)
        if ok then return value end
    end
    local cat=v.catalog
    return cat and (cat.entries[v.ctx.preset] or cat.entries[cat.names[1]])
end
preview=function(v,s,mode)
    local convert=mode=="convert"
    local function choose()
        Setup.choose(v,function(item) preview(v,item,mode) end,true)
    end
    if not s or not s.dir then return choose() end
    local title=convert and "Convert CMake Project" or "Update IDE Project"
    local primary=convert and "Convert Project" or "Update IDE Project"
    local lines={{"BUILD CONFIGURATION","IdeAccent"},(s.tree and "Build tree   " or "Preset       ")..s.name,
        "Compiler     "..(s.compilerPath or "Project / environment default"),
        "Generator    "..(s.generator or "CMake default"),"Build output "..s.dir,"",
        {"PROJECT INTEGRATION","IdeAccent"},
        {v.pointer and ".project.json           Keep generated registrations" or
            ".project.json           "..(convert and "Create" or "Update").." with verified project data","IdeOk"},
        "Private baseline        Record approved configuration",
        {"CMake files and sources stay unchanged.","IdeOk"},"",
        "Configure "..s.name.." to verify targets. This may run project commands."}
    show(v,{title=title,lines=lines,actions={"Back","Choose configuration",primary},focus=3,
        help="Tab Select action    Enter Confirm    Esc Back"},function(a)
        if a==primary then run(v,s,mode)
        elseif a=="Choose configuration" then choose()
        else choices(v) end
    end)
end
local function restore(v)
    local b=v.base
    local lines={{"Current contents of these files will be replaced in full.","IdeWarn"},""}
    for _,file in ipairs({"CMakeLists.txt","CMakePresets.json"}) do
        if v.restore[file] then table.insert(lines,file.."    Restore approved contents    Backup: Yes") end
    end
    vim.list_extend(lines,{"","Back up exact current files before writing. Keep all sources.",
        "Configure "..b.name.." to validate. This may run project commands.",b.dir})
    show(v,{title="Restore IDE CMake Configuration",lines=lines,
        actions={"Cancel","View exact diff","Restore CMake Files"}},function(a)
        if a=="View exact diff" then return details(v,function() restore(v) end,true) end
        if a~="Restore CMake Files" then return choices(v) end
        local s=b.tree and C.tree(v.root,b.dir,b.name) or {name=b.name,dir=b.dir}
        run(v,s,"restore")
    end)
end

choices=function(v)
    local state=v.state
    if state=="recover" then
        return show(v,{title="Project Recovery Required",lines={{v.reason,"IdeWarn"}},
            actions={"Open without changes","Inspect"}},function(a)
            if a=="Inspect" then
                if J.pending(v.root) then vim.cmd.ProjectRecover()
                else require("core.project.navigation").edit(v.root.."/.project.json",
                    require("core.project.navigation_model").regular(v.root.."/.project.json")) end
            end
        end)
    end
    if state=="external" then
        local count=v.catalog and tostring(#v.catalog.names).." available" or "Check preset files"
        return show(v,{title="Existing CMake Project",
            lines={{"CMake project detected","IdeOk"},"","CMakeLists.txt             Found",
                "Configure presets          "..count,"IDE project management     Not enabled","",
                "Convert to enable project management and synchronization.",
                {"Existing CMake files and sources will be preserved.","IdeOk"},""},
            choices={{"Convert to Neovim C++ IDE project"},{"Open as ordinary CMake project"}},
            actions={"Open without conversion","Continue"}},function(a,i)
            if a and a~="Open without conversion" and i==1 then preview(v,selected(v),"convert") end
        end)
    end
    if state=="validate" then
        local b=v.base
        return show(v,{title="Verify Project Configuration",
            lines={{"Project state not yet verified","IdeWarn"},"Inputs changed or dynamic inputs need a fresh graph.",
                "Validation runs CMake project commands. No source files are edited.",""},
            choices={{"Configure and validate "..b.name},{"Choose another build configuration"},
                {"Open without changes"},{"View technical details"}}},function(a,i)
            if not a then return end
            if i==1 then
                local s=b.tree and C.tree(v.root,b.dir,b.name) or C.preset(v.root,b.name)
                s.selected=b.configuration
                run(v,s,"validate")
            elseif i==2 then preview(v,nil,"update")
            elseif i==4 then details(v,function() choices(v) end) end
        end)
    end
    local lines={{state=="clean" and "No changes in the approved scope" or state=="missing" and
        "No verified prior CMake configuration exists" or "Changes detected","IdeWarn"}}
    if v.base then
        table.insert(lines,{"Compared with "..v.base.name.." / "..v.base.configuration.." only","IdeLabel"})
    end
    for i=1,math.min(#v.changes,3) do table.insert(lines,v.changes[i]) end
    if #v.changes>3 then table.insert(lines,"And "..(#v.changes-3).." more. View details.") end
    table.insert(lines,"")
    show(v,{title="Project Synchronization",lines=lines,
        choices={{"Update IDE project from CMake","Keep current CMake files and refresh project data."},
            {"Restore IDE CMake configuration",v.unavailable and "Unavailable. "..v.unavailable or "Review the last approved files.",
                disabled=v.unavailable~=nil},{"Open without changes"}},
        actions={"View details","Continue"}},function(a,i)
        if a=="View details" then return details(v,function() choices(v) end) end
        if not a or i==3 then return end
        if i==1 then return preview(v,selected(v),"update") end
        if not v.unavailable then restore(v) else choices(v) end
    end)
end

-- Add Item retains its destination through the same assessment, configure,
-- publication and recovery path used by ProjectAdopt.
function M.from_add(c,choose)
    c.check()
    local v=B.inspect(c.root)
    assert(v.state=="external","Project metadata changed. Reopen Add Project Item.")
    local s=selected(v)
    if v.ctx.variant then s=engine.integration_variant(c.root) end
    require("core.project.conversion").open(c,v,s,choose,function(spec,flow)
        run(v,spec,"convert",flow)
    end)
end

function M.open(automatic)
    local root=E.root()
    if not root then return warn("Open a CMake project first.") end
    local ok,v=pcall(B.inspect,root)
    if not ok then return warn(v) end
    if automatic==true and v.state=="clean" then return end
    choices(v)
end
function M.enter(root)
    local id=E.identity(root)
    local tab=api.nvim_get_current_tabpage()
    local token=root..":"..id
    if vim.t.cpp_assessed==token or vim.t.cpp_pending==token then return end
    local session=require("core.project.session")
    local epoch=session.active
    vim.t.cpp_pending=token
    vim.schedule(function()
        if session.active~=epoch or not api.nvim_tabpage_is_valid(tab) or vim.t[tab].cpp_pending~=token then return end
        vim.t[tab].cpp_pending=nil
        if tab~=api.nvim_get_current_tabpage() or root~=E.root() or id~=E.identity(root) or vim.bo.buftype~="" then return end
        vim.t.cpp_assessed=token
        if vim.t.cpp_dock_root~=root or not vim.t.cpp_dock or not api.nvim_win_is_valid(vim.t.cpp_dock) then
            local ok,err=pcall(require("core.workspace").pin,root)
            if not ok then warn(err) end
        end
        if root==E.root() and vim.t.cpp_creating~=root then M.open(true) end
    end)
end
return M
