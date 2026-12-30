local M={}
local U=require("core.project.preset_pages")
local F=require("core.project.preset_fields")
local O=require("core.project.preset_options")
local Plan=require("core.project.preset_plan")
local Review=require("core.project.preset_review")
local JSON=require("core.project.preset_json")
local S=require("core.project.surface")
local labels={configure="Configure",build="Build",test="Test"}
local other={{"displayName","Display name"},{"description","Description"},{"hidden","Hidden template","bool"}}
local flags={{"CMAKE_C_FLAGS","C flags"},{"CMAKE_CXX_FLAGS","C++ flags"},{"CMAKE_EXE_LINKER_FLAGS","Linker flags"},
    {"CMAKE_SHARED_LINKER_FLAGS","Shared linker"}}
local build={{"targets","Targets","list"},{"jobs","Jobs","number"},{"cleanFirst","Clean first","bool"},
    {"verbose","Verbose","bool"},{"nativeToolOptions","Native options","list"}}
local test={{"output.outputOnFailure","Output on failure","bool"},{"filter.include.name","Include regex"},
    {"filter.include.label","Include label"},{"filter.exclude.name","Exclude regex"},{"filter.exclude.label","Exclude label"},
    {"execution.jobs","Parallel jobs","number"},{"execution.stopOnFailure","Stop on failure","bool"},
    {"execution.timeout","Timeout","number"}}
local default="Project default"
local function display(v)
    if v==nil then return "Inherited / default" end
    if Plan.secrets(v) then return "********" end
    return F.show(v)
end
local function assign(x,key,v)
    local old=F.get(x,key)
    if type(old)=="table" and key:find("^cacheVariables%.") and v~=nil then
        local obj=vim.deepcopy(old) obj.value=v v=obj
    end
    F.set(x,key,v)
end
local function combo(w,id,label,value,values,set,custom)
    local function pick()
        local choices=vim.list_extend({default},values)
        if custom then table.insert(choices,"Custom…") end
        U.pick(label,choices,value or default,function(s)
            if s=="Custom…" then return U.input(w,value or "",function(v) assert(v~="","Value required") set(v) end) end
            if s==default then s=nil end
            set(s) w.render()
        end)
    end
    U.field(w,id,label,(value and tostring(value) or default).."  v",pick)
end
local function path(g,w,key,label,value,set,kind,name)
    local shown=value and value:gsub("^%${sourceDir}/",""):gsub("%${presetName}",function() return name end)
    if shown and shown:sub(1,1)=="/" then shown=vim.fs.relpath(g.root,shown) or shown end
    U.text(w,key,label,value or "",function(s) set(s~="" and s or nil) end,{root=g.root,kind=kind},shown)
end
local function fields(g,d,w,items)
    local x=d.value
    for _,item in ipairs(items) do
        local key,label,kind=unpack(item)
        if key:match("^CMAKE_") then key="cacheVariables."..key end
        local value=F.get(x,key)
        if type(value)=="table" and key:match("^cacheVariables%.") then value=value.value end
        local function put(v) assign(x,key,v) w.render() end
        if kind=="bool" then
            U.field(w,key,label,display(value),function()
                U.pick(label,{"Inherit","True","False"},value==nil and "Inherit" or value and "True" or "False",function(id)
                    if id=="Inherit" then put(nil) else put(id=="True") end
                end)
            end)
        elseif kind=="list" then
            U.field(w,key,label,value and display(value) or "None",function() F.ordered(g,d,key,w.render) end)
        elseif kind=="ref" then
            U.field(w,key,label,display(value),function() F.pickRef(g,d,w,key) end)
        elseif kind=="file" or kind=="directory" then
            if Plan.secrets(value) then U.field(w,key,label,"Preserved • see source") else path(g,w,key,label,value,put,kind,x.name) end
        elseif type(value)=="table" or Plan.secrets(value) then
            U.field(w,key,label,"Preserved • see source")
        else
            U.text(w,key,label,value~=nil and value~=vim.NIL and tostring(value) or "",function(v)
                if kind=="number" then
                    assert(v:match("^%d+$") and tonumber(v)<=2147483647,"Enter a nonnegative integer.")
                    v=tonumber(v)
                end
                put(v)
            end,nil,display(value))
        end
    end
end
local function reset(d,w)
    local id=w.focus
    if id=="configuration" then d.configuration=nil
    elseif id=="compiler" then
        d.chosen=nil
        F.set(d.value,"cacheVariables.CMAKE_C_COMPILER",nil)
        F.set(d.value,"cacheVariables.CMAKE_CXX_COMPILER",nil)
    elseif w.actions[id] and w.fields[id] and id~="name" and id~="scope" and id~="optimization" and id~="sanitizer"
        and not id:match("^group/") then F.set(d.value,id,nil) end
    w.render()
end

local function compiler(g,d,w)
    local x=d.value
    local function set(c,cpp,touched)
        d.chosen=require("core.project.compiler_identity").selection(c or "",cpp or "")
        if not touched or touched[1] then assign(x,"cacheVariables.CMAKE_C_COMPILER",c) end
        if not touched or touched[2] then assign(x,"cacheVariables.CMAKE_CXX_COMPILER",cpp) end
        w.render()
    end
    local function custom()
        local v,touched={},{}
        for i,key in ipairs({"CMAKE_C_COMPILER","CMAKE_CXX_COMPILER"}) do
            local value=O.get(x,key)
            v[i]=type(value)=="string" and value or ""
        end
        local function put(i,s) v[i],touched[i]=s,true end
        U.page("Custom Compilers",1,function(a)
            for i,label in ipairs({"C compiler","C++ compiler"}) do
                local raw=O.get(x,i==1 and "CMAKE_C_COMPILER" or "CMAKE_CXX_COMPILER")
                U.text(a,i,label,v[i],function(s) put(i,s) end,{root=g.root,kind="compiler"},
                    not touched[i] and raw==vim.NIL and "(unset)" or nil)
            end
            a:line("Set C, C++ or both. Del clears a local override.","IdeLabel")
            a:button("cancel","Cancel",function() a:close() end)
            a:button("apply","Apply",function()
                for i,s in ipairs(v) do
                    if touched[i] and s~="" and not s:find("%$") and (s:find("[;%c]") or vim.fn.executable(s)~=1) then
                        return U.lines("Compiler Unavailable",{"Choose an executable file.",s})
                    end
                end
                a:close(function() set(v[1]~="" and v[1] or nil,v[2]~="" and v[2] or nil,touched) end)
            end,"IdePrimary")
            a.hint="Type/Edit  F2 Complete  F3 Browse  Tab Move"
        end,nil,function(a,bind)
            bind("<Del>","Clear path",function() if type(a.focus)=="number" then put(a.focus,"") a.render() end end)
        end)
    end
    local languages=d.original and vim.deep_equal(x,d.original.values) and Plan.languages(g,d.context,d.original)
    local pair=O.pair(x)
    local active=pair and pair.cxx or (O.get(x,"CMAKE_C_COMPILER") or O.get(x,"CMAKE_CXX_COMPILER")) and "custom" or "default"
    U.page("Compiler",active,function(a)
        local function option(id,label,fn)
            a:option(id,(active==id and "(*) " or "( ) ")..label,function() a:close(fn) end)
        end
        option("default",default,function() set(nil,nil) end)
        if languages and not (languages.C and languages.CXX) then
            local lang=languages.C and "C" or languages.CXX and "C++"
            a:line(lang and lang.." only in this build. Del clears a path in Custom."
                or "Neither C nor C++ enabled in this build.","IdeLabel")
            if lang and active=="default" and not x.inherits then
                for _,p in ipairs(O.drivers()) do
                    local c,cpp=O.suggest(p,languages)
                    local path=c or cpp
                    option("single/"..path,p.family.."   "..lang.." only   "..path,function() set(c,cpp) end)
                end
            end
        end
        a:line("Detected pairs","IdeAccent")
        for _,p in ipairs(O.drivers()) do
            option(p.cxx,p.label:gsub("   .*","").."   "..p.c.."   "..p.cxx,function() set(p.c,p.cxx) end)
        end
        a:line("Custom","IdeAccent")
        option("custom","Choose compiler paths…",custom)
        a:button("back","Cancel",function() a:close() end)
        a:button("refresh","Refresh",function() O.drivers(true) require("core.cmake").refresh_compiler() a.render() end)
    end)
end

-- Each child owns just its draft copy. Closing never applies it.
local function group(g,parent,win,title,focus,draw,vars)
    local d={kind=parent.kind,original=parent.original,shared=parent.shared,root=g.root,value=vim.deepcopy(parent.value)}
    U.page(title,focus,function(w)
        draw(w,d)
        w:button("cancel","Cancel",function() w:close() end)
        w:button("apply","Apply",function()
            w:close(function()
                parent.value=d.value
                if parent.simpleFlags and not O.current(parent.value) then parent.simpleFlags=nil end
                if parent.value.hidden then parent.withBuild,parent.withTest=false,false end
                win.render()
            end)
        end,"IdePrimary")
    end,nil,function(w,bind)
        bind("<Del>","Inherit",function() if vars then w.edit(true) else reset(d,w) end end)
        if vars then
            bind("+","Add",function() w.focus="add" w.render() w.edit() end)
            bind("e","Edit",function() w.edit() end)
        end
    end)
end
local function advanced(g,d,win)
    group(g,d,win,"Advanced","inherits",function(a,draft)
        local x=draft.value
        fields(g,draft,a,{{"inherits","Inherit from","list"}})
        if d.kind=="configure" then
            fields(g,draft,a,{{"toolchainFile","Toolchain file","file"},{"installDir","Install directory","directory"}})
            combo(a,"cacheVariables.CMAKE_C_STANDARD","C standard",O.get(x,"CMAKE_C_STANDARD"),
                {"90","99","11","17","23"},function(v) assign(x,"cacheVariables.CMAKE_C_STANDARD",v) end)
            a:line("Settings","IdeAccent")
            local n=0
            for _,f in ipairs(flags) do if O.get(x,f[1]) then n=n+1 end end
            a:option("flags","Compiler & linker flags    "..(n==0 and "Default" or n.." set").."    >",function()
                group(g,draft,a,"Compiler & Linker Flags","cacheVariables.CMAKE_C_FLAGS",function(w,child)
                    fields(g,child,w,flags)
                    w:line("Raw CMake flags. Check compiler and link compatibility.","IdeLabel")
                end)
            end)
        else fields(g,draft,a,{{"inheritConfigureEnvironment","Configure env","bool"}}) end
        for _,key in ipairs(d.kind=="configure" and {"cacheVariables","environment"} or {"environment"}) do
            local label=key=="cacheVariables" and "Cache variables" or "Environment"
            U.field(a,"group/"..key,label,vim.tbl_count(x[key] or {}).." local   >",function()
                group(g,draft,a,label,"add",function(w,child)
                    F.variables(g,child,key,w)
                end,true)
            end)
        end
        a:option("other","Other settings    Name, template and more   >",function()
            group(g,draft,a,"Other Settings","displayName",function(w,child)
                fields(g,child,w,other)
                if d.kind=="configure" then fields(g,child,w,{{"architecture","Architecture"},{"toolset","Toolset"},
                    {"CMAKE_CONFIGURATION_TYPES","Configurations"}}) end
                w:option("raw","View JSON…   Unedited fields are preserved.",function() Review.json(child.value) end)
            end)
        end)
        a.hint="Tab Move  Del Inherit  F3 Browse  F1 Help"
    end)
end
local function configure(g,d,w)
    local x=d.value
    local function variable(k) return O.get(x,"CMAKE_"..k) end
    local pair=O.pair(x)
    local label=pair and pair.label:gsub("   .*","") or (variable("C_COMPILER") or variable("CXX_COMPILER")) and "Custom" or default
    U.field(w,"compiler","Compiler",label.."  v",function() compiler(g,d,w) end)
    local multi=O.multi(x.generator or d.inheritedGenerator)
    local builds={"Debug","Release","RelWithDebInfo","MinSizeRel"}
    if multi then
        local cfg=variable("CONFIGURATION_TYPES")
        if type(cfg)=="string" then builds=vim.split(cfg,";",{plain=true}) else table.remove(builds) end
        combo(w,"configuration","Configuration",d.configuration,builds,function(v) d.configuration=v end,true)
    else
        combo(w,"cacheVariables.CMAKE_BUILD_TYPE","Build type",variable("BUILD_TYPE"),builds,
            function(v) assign(x,"cacheVariables.CMAKE_BUILD_TYPE",v) end,true)
    end
    local std=variable("CXX_STANDARD")
    combo(w,"cacheVariables.CMAKE_CXX_STANDARD","C++ standard",std and "C++"..tostring(std),
        {"C++98","C++11","C++14","C++17","C++20","C++23","C++26"},
        function(v) assign(x,"cacheVariables.CMAKE_CXX_STANDARD",v and v:sub(4)) end)
    combo(w,"generator","Generator",x.generator,d.generators,function(v)
        if O.multi(v) and not multi then
            d.configuration=variable("BUILD_TYPE") or "Debug"
            F.set(x,"cacheVariables.CMAKE_BUILD_TYPE",nil)
        elseif multi and not O.multi(v) then
            assign(x,"cacheVariables.CMAKE_BUILD_TYPE",d.configuration) d.configuration=nil
        end
        x.generator=v
    end)
    local opt,san=O.current(x)
    local function option(id,label,choices,value)
        U.field(w,id,label,value and value.."  v" or "Advanced flags",function()
            U.pick(label,choices,value,function(s)
                local ok,why=pcall(O.change,x,id=="optimization" and s or opt,id=="sanitizer" and s or san)
                if not ok then return U.lines("Check Flags",{(tostring(why):gsub("^.-%.lua:%d+: ",""))}) end
                d.simpleFlags=true w.render()
            end)
        end)
    end
    option("optimization","Optimization",O.optimizations,opt)
    option("sanitizer","Sanitizer",O.sanitizers,san)
    if Plan.secrets(x.binaryDir) then U.field(w,"binaryDir","Build directory","Preserved • see source")
    else path(g,w,"binaryDir","Build directory",x.binaryDir,function(v) x.binaryDir=v end,"directory",x.name) end
end
local function start(ctx,g,d,home)
    d.root,d.context=g.root,ctx
    local config=d.kind=="configure"
    if config then
        O.drivers()
        if not d.value.generator and d.value.inherits then
            local name=type(d.value.inherits)=="table" and d.value.inherits[1] or d.value.inherits
            local ok,base=pcall(require("core.project.presets").resolve,g.root,g.sets.configure,name)
            if ok then d.inheritedGenerator=base.generator end
        end
        d.generators={}
        for _,v in ipairs(require("core.project.presets").generators(g.root)) do table.insert(d.generators,v.name) end
        if O.multi(d.value.generator or d.inheritedGenerator) then d.configuration=d.original and ctx.project.preset==d.value.name and ctx.project.configuration or "Debug" end
    end
    local initial,scope,matching,cfg=vim.deepcopy(d.value),d.shared,d.withBuild,d.configuration
    d.notice=require("core.project.preset_manager").notice(g.root)
    local verb=d.original and "Save" or "Create"
    local function discard(w)
        if vim.deep_equal(initial,d.value) and scope==d.shared and d.withBuild==matching and cfg==d.configuration then return w:close(home) end
        U.lines("Discard Draft?",{"Unsaved changes will be lost. No preset file has changed."},
            {{"Discard Draft",function() w:close(home) end,nil,"IdeDanger"}},nil,"discard")
    end
    local function save(w,activate,preview)
        if w.resize or w.closed or activate and (not config or d.value.hidden) then return end
        d.activate=activate
        Review.open(g,ctx,d,w,preview)
    end
    U.page((d.original and "Edit " or "New ")..(config and "" or labels[d.kind].." ").."Preset",
        d.original and (config and "compiler" or "configurePreset") or "name",function(w)
        w.project=ctx.project.name or vim.fs.basename(g.root)
        local x=d.value
        if d.original then U.field(w,"name","Name",x.name.." (fixed)")
        else U.text(w,"name","Name",x.name,function(s) x.name=s end) end
        if config then configure(g,d,w)
        else
            fields(g,d,w,{{"configurePreset","Configure preset","ref"},{"configuration","Configuration"}})
            fields(g,d,w,d.kind=="build" and build or test)
        end
        U.scope(w,d)
        if d.shared then w:line("Shared project file • check local paths.","IdeWarn")
        elseif d.notice:find("Already tracked") then w:line("Personal file tracked by Git.","IdeWarn") end
        if config and not d.original and not x.hidden then
            w:line("Options","IdeAccent")
            w:option("matching",(d.withBuild and "[x]" or "[ ]").." Create matching build and test presets",function()
                d.withBuild=not d.withBuild d.withTest=d.withBuild w.render()
            end)
        end
        if config and d.original and not x.hidden then
            local s=g.entries[x.name]
            if s then
                w:line(("Linked presets     %d build, %d test"):format(#s.build,#s.test),"IdeLabel")
            end
        end
        if x.hidden then w:line("Hidden template • activation unavailable.","IdeWarn") end
        if config and O.multi(x.generator or d.inheritedGenerator) and not d.withBuild then
            w:line("Configuration applies on activation. Edit recipes separately.","IdeLabel")
        end
        local n=vim.tbl_count(x.environment or {})+vim.tbl_count(x.cacheVariables or {})
        w:option("advanced","Advanced…    "..(config and "Flags, cache, environment" or "Inheritance and environment").." ("..n..")  >",function() advanced(g,d,w) end)
        w:button("cancel","Cancel",function() discard(w) end)
        w:button("preview","Preview",function() save(w,false,true) end)
        w:button("save",verb,function() save(w,false) end,"IdePrimary")
        if config then w:button("activate",verb.." & Activate",function() save(w,true) end,"IdePrimary",x.hidden) end
        w.hint="Tab Move  Enter Select  Ctrl+S "..verb.."  F1 Help"
    end,home,function(w,bind)
        for _,key in ipairs({"<Esc>","<C-q>","<C-c>"}) do bind(key,"Cancel",function() discard(w) end) end
        function w.cancel() discard(w) end
        function w.save() save(w,false) end
        bind("<C-s>",verb,w.save)
        bind("<Del>","Inherit",function() reset(d,w) end)
        w.shortcuts={"Type to replace a field or Enter to edit it. Ctrl+L shows the full value.",
            "Ctrl+S saves only. Activate runs Configure on trusted projects. No build.",
            "C++ standard and flags are requests. Verify effective options after building.",
            "Personal uses CMakeUserPresets.json. Shared uses CMakePresets.json."}
    end)
end
function M.new(ctx,g,k,home)
    local config=k=="configure"
    start(ctx,g,{kind=k,value=config and O.default(g) or {name="",configurePreset=g.names[1]},
        shared=false,withBuild=config,withTest=config},home)
end
function M.edit(ctx,g,n,home)
    start(ctx,g,{kind=n.kind,value=vim.deepcopy(n.values),original=n,shared=n.origin=="Shared"},home)
end
function M.clone(ctx,g,n,home)
    local d={kind=n.kind,shared=false}
    local duplicate=false
    local name=n.values.name.."-copy"
    local dir="${sourceDir}/out/${presetName}"
    U.page("Clone / Derive Preset","derive",function(w)
        w:line(n.values.name.."   |   "..n.origin,"IdeAccent")
        w:option("derive",(duplicate and "( ) " or "(*) ").."Derive with inheritance",function() duplicate=false w.render() end)
        w:option("copy",(duplicate and "(*) " or "( ) ").."Duplicate explicit fields",function() duplicate=true w.render() end)
        U.text(w,"name","Name",name,function(v) name=v end)
        U.scope(w,d)
        if d.kind=="configure" then path(g,w,"binaryDir","Build directory",dir,function(v) dir=v end,"directory",name) end
        w:button("back","Cancel",function() w:close(home) end)
        w:button("edit","Edit Draft",function()
            if d.shared and n.origin=="Personal" and not duplicate then
                return U.lines("Shared Preset Needs Shared References",{"Choose Personal or duplicate with legal references."})
            end
            if duplicate and n.file~=Plan.path(g.root,d.shared) and
                (JSON.encode(n.values):find("${fileDir}",1,true) or n.values.vendor) then
                return U.lines("File-relative Value",{"Derive instead. A duplicate could change macro expansion."})
            end
            local x=duplicate and vim.deepcopy(n.values) or {inherits=n.values.name}
            x.name=name
            if n.kind=="configure" then x.binaryDir=dir end
            d.value=x
            if duplicate then d.copy=n end
            w:close(function() start(ctx,g,d,home) end)
        end,"IdePrimary")
    end,home)
end
function M.details(ctx,g,n,home,status)
    local x,p=n.values,ctx.project
    local s=n.kind=="configure" and g.entries[x.name]
    local verified=s and p.ready and not p.tree and p.preset==x.name and p.settings.hash==g.hash
    local drivers=s and p.preset==x.name and not p.tree and require("core.project.compiler_identity").visible(p)
    if drivers and not verified and drivers.hash~=g.hash then drivers=nil end
    local dir=verified and p.dir or s and s.dir
    local compiler=verified and p.compiler or s and (s.compilerPath or s.cCompiler)
    U.page("Preset Details","back",function(w)
        local function line(k,v)
            if v and v~="" then w:line(S.fit(k,16,true)..S.fit(tostring(v),w.w-20)) end
        end
        w:line(S.fit(x.name.."   |   "..n.origin.."   |   "..status,w.w-4),"IdeAccent")
        line("Type",n.kind.."   /   Schema "..n.version)
        if not n.available then w:line(x.hidden and "For inheritance only." or "Unavailable under current CMake conditions.","IdeWarn") end
        if n.origin=="Included" or not labels[n.kind] then w:line("Read only. Open Source for manual editing.","IdeWarn") end
        if x.description and not Plan.secrets(x.description) then w:line(x.description) end
        w:line(verified and "Build • verified" or "Build • declared","IdeAccent")
        if n.kind=="configure" then
            if drivers then
                for _,row in ipairs(drivers.details) do w:line(row) end
            else line("Requested",compiler or "Project default") end
            line("Configuration",verified and p.configuration or s and s.configuration)
            line("C++ standard",O.get(x,"CMAKE_CXX_STANDARD"))
            line("Generator",verified and p.cache and p.cache.CMAKE_GENERATOR or s and s.generator or x.generator)
            line("Build directory",dir and (vim.fs.relpath(g.root,dir) or dir) or x.binaryDir)
        else
            line("Configure",x.configurePreset) line("Configuration",x.configuration)
            line("Targets",x.targets and display(x.targets)) line("Jobs",x.jobs)
        end
        line("Defined in",vim.fs.relpath(g.root,n.file) or n.file)
        w:option("paths","Full paths…",function()
            local paths={n.file,dir or ""}
            if drivers then vim.list_extend(paths,drivers.details)
            elseif compiler then table.insert(paths,compiler) end
            U.lines("Full Paths",paths)
        end)
        w:option("json","View JSON…",function() Review.json(x) end)
        w:button("back","Back",function() w:close() end)
        w:button("source","Open Source",function() w:close(function() U.openSource(n.file,n) end) end)
        if labels[n.kind] then
            if n.origin~="Included" then
                w:button("edit","Edit",function() w:close(function() M.edit(ctx,g,n,home) end) end)
            end
            w:button("derive","Derive",function() w:close(function() M.clone(ctx,g,n,home) end) end)
            if not Plan.blocked(n,Plan.roles(p)) then
                w:button("delete","Delete",function() w:close(function() M.delete(ctx,g,n,home) end) end,"IdeDanger")
            end
        end
    end,home)
end
function M.delete(ctx,g,n,home)
    local roles=Plan.roles(ctx.project)
    local why=Plan.blocked(n,roles)
    if why then
        local lines={{why,"IdeWarn"},n.values.name}
        local byFile={}
        for _,x in ipairs(n.users) do
            byFile[x.file]=byFile[x.file] or {}
            table.insert(byFile[x.file],x.kind.."    "..x.values.name)
        end
        for file,users in pairs(byFile) do
            table.insert(lines,{vim.fs.relpath(g.root,file) or file,"IdeAccent"})
            vim.list_extend(lines,users)
        end
        return U.lines(roles[n.kind][n.values.name] and "Preset Is In Use" or "Preset Cannot Be Deleted",lines,
            {{"Open F4",require("core.cmake").select_preset}},home)
    end
    Review.open(g,ctx,{kind=n.kind,original=n,value=n.values,remove=true,shared=n.origin=="Shared",home=home})
end
return M
