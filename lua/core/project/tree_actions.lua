-- A tree row identifies a destination. The existing project engine still
-- owns authorization, probe, publication, observation and refresh.
local M={}
local api,uv=vim.api,vim.uv
local F=require("core.project.tree_files")
local E=require("core.execution")
local IO=require("core.project.observation_io")
local V=require("core.project.navigation_model")
local J=require("core.project.journal")
local C=require("core.cmake")
local sheet=require("core.project.sheet")
local ui=require("core.project.dialog")
local targets=require("core.project.tree_targets")
local items=require("core.project.items")
local model=require("core.project.model")
local tx=require("core.project.transactions")
local function clean(e) return (tostring(e):gsub("^.-%.lua:%d+: ","")) end
local function relative(c,path) return path:sub(#c.root+2) end
local function destination(c)
    return vim.fs.basename(c.root).."/"..(c.dir=="" and "" or c.dir.."/")
end
local function capture(v,node,owner,refresh,removing,same)
    local root=v.root
    assert(V.root()==root and E.identity(root)==v.identity,"Project replaced. Reopen it.")
    local now=V.prepare(true)
    local ctx=now.selection
    assert(vim.deep_equal(now.manifest,v.manifest),"Declarations changed. Refresh with r.")
    local path=node.directory or node.file and node.file.path
    if node.file then
        assert(not node.file.external and not node.file.generated,"Select a local source file.")
    end
    local parent
    if node.id=="root" then parent=root
    elseif node.child then
        assert(node.child.identity==E.identity(node.child.root),"Child replaced. Refresh with r.")
        error("Open this subproject with Enter first. Use ProjectSubprojects for integration.",0)
    elseif node.target then
        if removing then parent=root
        else
            assert(now.record and V.current(v),"Verify the target with F4 or choose a real folder.")
            local dir=node.target.directory
            if dir then
                parent=dir=="." and root or dir:sub(1,1)=="/" and dir or root.."/"..dir
            else
                for _,f in ipairs(node.target.files) do
                    local d=vim.fs.dirname(f.path)
                    assert(not parent or d==parent,"Ambiguous destination. Select a source directory instead.")
                    parent=d
                end
            end
        end
    elseif path then parent=(removing or node.file) and vim.fs.dirname(path) or path end
    assert(parent,"Select a real folder, file or project root.")
    if owner or node.target then
        assert(v.selection.last_generation==ctx.last_generation and v.selection.preset==ctx.preset,
            "Target configuration changed. Refresh with r.")
    end
    local c={root=root,view=now,ctx=ctx,m=now.manifest,owner=owner and owner.name,refresh=refresh,
        path=path,parent=parent,node=node,dir=parent:sub(#root+2),tab=api.nvim_get_current_tabpage()}
    c.parentID=F.parent(root,parent,ctx.dir)
    local function inputs()
        local result={}
        for _,rel in ipairs({"CMakeLists.txt","CMakePresets.json","CMakeUserPresets.json",".project.json","cmake/targets.cmake"}) do
            local st=uv.fs_lstat(root.."/"..rel)
            result[rel]=st and IO.stamp(st) or false
        end
        return result
    end
    local initial=inputs()
    function c.unchanged() assert(vim.deep_equal(initial,inputs()),"Project declarations changed. Refresh with r.") end
    function c.origin()
        assert(api.nvim_get_current_tabpage()==c.tab and E.root()==root and E.identity(root)==v.identity,
            "Workspace changed. Reopen the operation.")
        assert(not same or same(),"Selected project item changed. Reopen Add Project Item.")
        assert(F.parent(root,parent,ctx.dir)==c.parentID,"Destination replaced.")
        if path then
            local st=uv.fs_lstat(path)
            assert(st and node.identity and IO.identity(st)==node.identity and uv.fs_realpath(path)==path,
                "Selected item replaced or linked. Refresh with r.")
        end
    end
    function c.check(reserved,transition)
        c.origin()
        assert(C.can_switch_project())
        assert(not vim.t.cpp_creating,"Project creation in progress.")
        if not reserved then assert(not J.pending(root),"Project reserved. Check ProjectRecover.") end
        local live=C.project_context()
        for _,key in ipairs({"preset","target","launch","configuration","dir","tree"}) do
            assert(live[key]==ctx[key],"Configuration or target changed. Review again.")
        end
        if not transition then
            c.unchanged()
            if node.target and not removing and not reserved then
                assert(V.current(now),"Target changed. Refresh or choose a real folder.")
            end
            assert(live.epoch==ctx.epoch and live.last_generation==ctx.last_generation,"Project operation changed. Review again.")
        end
        return true
    end
    function c.guard(files)
        c.check(false,true)
        c.unchanged()
        return require("core.project").mutation_ready(files)
    end
    c.check()
    if not c.m then c.reason="External CMake controls target registration."
    elseif ctx.tree then c.reason="Select a managed project preset with F4."
    elseif now.incomplete or now.metadataChanged or now.registryIssue then c.reason="Review changed declarations with ProjectSync."
    elseif require("core.project.ownership").unmanaged(root) then c.reason="Unmanaged mode. Review project declarations."
    elseif c.dir~="" and not model.valid_path(c.dir) then c.reason="Managed paths require simple directory names." end
    return c
end

local function directory(c)
    local name=""
    sheet.open({title="Create Directory",focus="name",width=74,edit=true,draw=function(d)
        d:line("Create a directory inside the selected folder.","IdeLabel")
        d:gap() d:line("Parent directory","IdeLabel") d:line(destination(c),"IdeAccent")
        d:gap() d:line("Directory name","IdeLabel")
        d:input("name",name,function(s) name=s end)
        local ok,path=pcall(F.destination,c,name)
        d:gap()
        if ok then d:line("New directory: "..relative(c,path).."/","IdeValue")
        else d:line("! "..clean(path),"IdeError") end
        d:gap() d:line("No CMake files will be changed.","IdeOk")
        d:button("cancel","Cancel",function() d:close() end)
        d:button("create","Create Directory",function()
            d:close(function() F.create(c,name) end)
        end,"IdePrimary",not ok)
    end})
end

local types={
    {"pair","Source + Header","Create matching .cpp and .hpp files"},
    {"source","C++ Source File","Create a .cpp file"},
    {"header","C++ Header File","Create a .hpp file"},
    {"existing","Existing File","Register a file without changing its contents"},
    {"directory","Directory","Create a plain directory"},
    {"static","Static Library","Create a static library target"},
    {"shared","Shared Library","Create a shared library target"},
    {"executable","Executable","Create an executable target"},
    {"child","CMake Subproject","Create a standalone nested project. Integrate separately."},
}

local function new_child(c,name)
    c.check()
    local child=model.new({name=name,compiler=c.ctx.preset and c.ctx.preset:match("^gcc") and "gcc" or "clang"})
    local files,dirs=require("core.project.generator").plan(child)
    local path=F.destination(c,name)
    local hold=J.start(c.root,"nested",{})
    local ok,why=pcall(function()
        c.check(true)
        assert(tx.create(path,files,dirs,true))
    end)
    J.finish(hold,ok and "completed" or "rolled_back")
    assert(ok,why)
    local shown=pcall(c.refresh)
    ui.notify("Created standalone project "..path..(shown and ". Parent unchanged." or ". Refresh with r."))
end

local function form(c,item)
    local kind=item[1]
    local existing=kind=="existing"
    local register=existing
    local child=kind=="child"
    local name=existing and c.node.file and vim.fs.basename(c.path) or ""
    local choices=register and c.eligible or {}
    local selected=#choices==1 and choices[1] or nil
    if register then assert(#choices>0,"No eligible managed targets. Verify the active preset.") end
    local function plan()
        if child then
            assert(model.valid_name(name),"Enter a valid CMake project name.")
            F.destination(c,name)
            return {name=name},{name.."/CMakeLists.txt",name.."/.project.json",name.."/main.cpp","Other native project files"}
        end
        local v={kind=kind,name=name,directory=c.dir,target=selected and selected.name}
        if existing then
            F.part(name)
            local path=c.parent.."/"..name
            assert(V.regular(path),"Choose an existing regular source or header in the destination.")
            v.record=require("core.project.import").internal(c.root,path)
            v.stamp=IO.stamp(uv.fs_lstat(path))
        end
        local trial=vim.deepcopy(v)
        if register and not selected then
            trial.target=choices[1].name
            if existing then
                for _,t in ipairs(choices) do
                    local candidate=model.find_target(c.m,t.name)
                    if not vim.tbl_contains(candidate.sources,v.record.destination)
                        and not vim.tbl_contains(candidate.headers,v.record.destination) then trial.target=t.name break end
                end
            end
        end
        local _,files,first=items.plan(c.m,trial)
        local paths={first}
        for path in pairs(files) do
            assert(not uv.fs_lstat(c.root.."/"..path),"Already exists: "..path)
            if path~=first then table.insert(paths,path) end
        end
        return v,paths
    end
    local function apply(values)
        c.check()
        if child then return new_child(c,values.name) end
        local function guard(files)
            if existing then
                local st=uv.fs_lstat(values.record.source)
                assert(st and IO.stamp(st)==values.stamp,"Existing file changed. Review again.")
            end
            return c.guard(files)
        end
        assert(guard())
        items.apply(c.root,c.m,values,guard,false,function(first)
            assert(E.root()==c.root and c.tab==api.nvim_get_current_tabpage(),"Workspace changed.")
            c.refresh()
            local path=c.root.."/"..first
            local id=assert(V.regular(path),"Source is missing or unsafe.")
            local editor=require("core.workspace").ensure_source()
            api.nvim_set_current_win(editor)
            require("core.project.navigation").edit(path,id)
        end)
    end
    sheet.open({title="Add "..item[2],focus="name",edit=true,draw=function(d)
        d:line("Destination: "..destination(c),"IdeAccent")
        d:gap() d:line(existing and "Existing file name" or child and "Project name" or "Base name","IdeLabel")
        d:input("name",name,function(s) name=s end)
        if register then
            d:gap() d:line("Destination target","IdeLabel")
            local label=selected and selected.name.." ("..selected.type..")" or "Choose a target"
            d:line(label.."    [Choose >]","IdeField",d.focus=="target")
            d:control("target",function()
                local available=choices
                if existing and name~="" then
                    local rel=relative(c,c.parent.."/"..name)
                    available=vim.tbl_filter(function(t)
                        local target=model.find_target(c.m,t.name)
                        return not (vim.tbl_contains(target.sources,rel) or vim.tbl_contains(target.headers,rel))
                    end,choices)
                end
                if #available==0 then return ui.notify("Already registered in every managed target.") end
                ui.select(available,{prompt="Choose Build Target",tree=true,active=selected,
                    subtitle="Select the target for the new project item.",
                    format_item=function(t) return t.name.."   "..t.type.."   "..t.path end},
                    function(t) if t then selected=t end d.render() end)
            end)
        end
        local ok,v,paths=pcall(plan)
        d:gap()
        if ok then
            d:line(existing and "Register without copying" or "Files to create","IdeLabel")
            for _,path in ipairs(paths) do d:line("+ "..path,"IdeOk") end
        else d:line("! "..clean(v),"IdeError") end
        d:gap()
        if child then d:line("Standalone native project. Parent CMake stays unchanged.","IdeValue")
        elseif register and not selected then d:line("Choose the managed target to update.","IdeWarn")
        else d:line("CMake registration: "..(register and selected.name or name).." (probe and refresh)","IdeValue") end
        d:line("Existing files will not be overwritten.","IdeLabel")
        d:button("cancel","Cancel",function() d:close() end)
        d:button("submit",existing and "Register" or child and "Create Project" or "Create Files",function()
            d:close(function() apply(v) end)
        end,"IdePrimary",not ok or register and not selected)
    end})
end

local function reveal(c,first,description)
    local path=c.root.."/"..first
    local shown,why=pcall(c.refresh,description and path or nil)
    local opened,err=pcall(function()
        assert(c.tab==api.nvim_get_current_tabpage() and E.root()==c.root,"Workspace changed.")
        local id=assert(V.regular(path),"Missing or replaced file.")
        api.nvim_set_current_win(require("core.workspace").ensure_source())
        require("core.project.navigation").edit(path,id)
    end)
    if not shown then ui.notify("Files created. Tree refresh failed. Press r. "..clean(why),vim.log.levels.WARN)
    elseif not opened then ui.notify("Files created. Could not open "..first..". "..clean(err),vim.log.levels.WARN)
    elseif description then ui.notify(description) end
end

local function source_form(c,item)
    local kind=item[1]
    local selected
    for _,t in ipairs(c.eligible) do
        if c.node.target and c.owner==t.name or not c.node.target and not c.mixed and #c.eligible==1 then selected=t end
    end
    local pending
    if c.retry then
        for _,m in ipairs(c.m.targets) do
            if c.node.target and m.name==c.owner or not c.node.target and #c.m.targets==1 then pending=m end
        end
    end
    local choice=#c.eligible>0 or pending~=nil
    local register=choice and (selected~=nil or not c.node.target and not c.mixed and not pending)
    local name=""
    local function plan()
        local paths=F.plan(c,kind,name)
        if register then
            local target=selected or pending or c.eligible[1]
            local values={kind=kind,name=name,directory=c.dir,target=target.name}
            local _,files=items.plan(c.m,values)
            for _,path in ipairs(paths) do assert(files[path],"Use a managed base name.") end
            return paths,values
        end
        return paths
    end
    local function apply()
        c.check()
        local paths,values=plan()
        if values then
            assert(selected or pending,"Choose a verified target first.")
            if not pending then assert(V.current(c.view),"Target information changed. Refresh and review again.") end
            return items.apply(c.root,c.m,values,c.guard,false,function(first)
                reveal(c,first)
            end,c.retry)
        end
        paths=F.publish(c,kind,name)
        reveal(c,paths[1],"Created "..table.concat(paths," and ").." | CMake unchanged (files only)")
    end
    local function toggle(d)
        if choice then
            register=not register
            d.focus="registration"
        end
    end
    sheet.open({title="Add "..item[2],focus="name",width=choice and 84 or 80,edit=true,
        move=choice and toggle or nil,draw=function(d)
        local tiny=d.w<60 and vim.o.lines<23
        d:line(tiny and destination(c)..(register and "   |   Register" or "   |   Files only")
            or "Destination: "..destination(c),"IdeAccent")
        d:gap() d:line("Base name","IdeLabel")
        d:input("name",name,function(s) name=s end)
        local ok,paths,values=pcall(plan)
        local function preview()
            d:gap()
            if ok then
                if not tiny then d:line("Files to create","IdeLabel") end
                for _,path in ipairs(paths) do d:line("+ "..path,"IdeOk") end
            else
                d:line("! "..clean(paths),"IdeError")
                if name~="" and kind=="pair" then d:line("Choose another name. Neither file will be created.","IdeLabel") end
            end
        end
        if choice then
            d:gap() d:line("CMake registration","IdeLabel")
            local active=d.focus=="registration"
            d:line((register and "(*) " or "( ) ")..(pending and "Verify and register with "..pending.name
                or "Create files and register with a managed target"),register and "IdeAccent" or nil,active and register and pending~=nil)
            if not pending then
                local label=selected and selected.name.." ("..selected.type..")" or "Choose a target"
                d:line(label.."    [Choose >]","IdeField",active and register)
            end
            d:line((register and "( ) " or "(*) ").."Create files only",not register and "IdeAccent" or nil,
                active and not register)
            d:control("registration",function()
                if pending then toggle(d) d.render() return end
                targets.choose(c,selected,function(t)
                    if t then selected,register=t,true end
                    d.render()
                end)
            end)
            preview()
            d:gap()
            if register then
                d:line(pending and "Configure & Retry must verify this target before writing."
                    or selected and "Registration: "..selected.name or "Choose a target before registering files.","IdeAccent")
                d:line("Only the verified managed declarations will be updated.","IdeOk")
            end
            d.hint="Tab Move  Up/Down Select  Enter Activate  Esc Cancel"
        else
            preview()
            if not tiny then
                d:gap() d:line("CMake registration","IdeLabel")
                d:line(c.m and "Files only" or "Files only (external CMake project)","IdeStrong")
                if c.blocked then d:line(c.blocked,"IdeWarn") end
            end
        end
        if not register then
            d:gap()
            if name~="" and not ok then d:line("Existing files will not be overwritten.","IdeOk")
            else
                d:line(tiny and "No CMake registration or edit by IDE."
                    or "The IDE will not edit CMake or register these files.","IdeOk")
                d:line("CMake may discover new files on its own.","IdeLabel")
            end
        end
        d:button("cancel","Cancel",function() d:close() end)
        d:button("submit",register and (pending and "Review verification" or "Create & Register") or "Create Files",
            function() d:close(function()
                local success,err=pcall(apply)
                if not success then sheet.message("Add Project Item",{clean(err)}) end
            end) end,"IdePrimary",not ok or register and not (selected or pending))
    end})
end

local convert={"convert","Convert Project...","Enable IDE metadata and review supported target management"}
local review={"review","Review CMake Targets...","View target ownership and available actions"}
local function picker(c)
    targets.inspect(c)
    local managed=#c.eligible>0
    local metadata=c.m or c.view.external
    local list={types[1],types[2],types[3]}
    if managed then list[#list+1]=types[4] end
    list[#list+1]=types[5]
    local section=#list+1
    if managed then vim.list_extend(list,{types[6],types[7],types[8],types[9]}) end
    list[#list+1]=metadata and review or convert
    if c.extension and not metadata then list[#list+1]=review end
    if not managed then list[#list+1]=types[9] end
    if managed or c.retry and #c.m.targets>1 then list[#list+1]={"options","More managed options...","Choose a relative folder and library links"} end
    local function choose(item)
        c.check()
        local kind=item[1]
        if kind=="directory" then return directory(c) end
        if kind=="convert" then return require("core.project.integration").from_add(c) end
        if kind=="review" then return targets.review(c) end
        if kind=="options" then return require("core.project").add() end
        if kind=="source" or kind=="header" or kind=="pair" then return source_form(c,item) end
        form(c,item)
    end
    sheet.open({title="Add Project Item",focus=1,
        move=function(d,delta) d.focus=(d.focus-1+delta)%#list+1 end,
        draw=function(d)
            local tiny=d.w<60
            local compact=d.compact or vim.o.columns<100 or #list>7 and vim.o.lines<40
            local status=not metadata and "CMake-managed externally"
                or not c.m and "IDE metadata enabled  |  CMake targets managed externally"
                or not managed and "Managed registrations need verification"
                or c.mixed and "Managed and external CMake targets" or "IDE-managed project"
            if compact then
                d:line(destination(c).."   |   "..(metadata and status or "External CMake"),"IdeAccent")
            else
                d:line("Destination: "..destination(c),"IdeAccent")
                d:line(status,"IdeLabel")
            end
            for i,item in ipairs(list) do
                if i==1 or i==section then
                    d:line()
                    if not tiny then
                        d:line(i==1 and "Create files and directories" or "CMake project management","IdeAccent")
                        if not compact then d:line() end
                    end
                end
                d:line((d.focus==i and "" or "  ")..item[2],"IdeStrong",d.focus==i)
                if not compact then d:line("    "..item[3],"IdeLabel") end
                d:control(i,function() d:close(function() choose(item) end) end)
            end
            if not tiny then d:line() end
            d:line(managed and "Choose registration or files only for new sources and headers."
                or tiny and "No CMake edits for file creation." or "Creating files does not edit CMake configuration.","IdeOk")
            d.hint="Up/Down Move   Enter Select   Esc Cancel"
        end})
end

function M.open(kind,v,node,owner,refresh,same)
    local c=capture(v,node,owner,refresh,kind=="remove",kind~="remove" and same or nil)
    if kind=="directory" then return directory(c) end
    if kind=="remove" then return require("core.project.tree_remove").open(c) end
    function c.again(review_targets)
        local ok,err=pcall(function()
            c.origin()
            local now=V.prepare(true)
            local next_c=capture(now,node,owner,refresh,false,same)
            next_c.again=c.again
            next_c.back=c.back
            if review_targets=="choose" then require("core.project.integration").from_add(next_c,true)
            elseif review_targets then targets.inspect(next_c) targets.review(next_c)
            else picker(next_c) end
        end)
        if not ok then ui.notify(clean(err),vim.log.levels.WARN) end
    end
    function c.back() c.again(false) end
    picker(c)
end
return M
