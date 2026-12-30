-- Read-only inventory and immutable review evidence. CMake decides availability.
local M={}
-- Keep the authorization private to the exact prepared object. A copied
-- table, changed action, changed payload or second delivery is not a ticket.
local tickets=setmetatable({},{__mode="k"})
local function decision(t)
    return {context=t.context,graph=t.graph,file=t.file,name=t.name,kind=t.kind,shared=t.shared,
        remove=t.remove,intent=t.intent,configuration=t.configuration,before=t.before,bytes=t.bytes,
        hash=t.hash,impact=t.impact,companions=vim.deepcopy(t.companions),builds=vim.deepcopy(t.builds),
        chosen=vim.deepcopy(t.chosen),proposal=vim.deepcopy(t.proposal)}
end
function M.consume(t)
    local old=tickets[t]
    tickets[t]=nil
    return old and old.context==t.context and old.graph==t.graph and vim.deep_equal(old,decision(t))
end
local uv=vim.uv
local C=require("core.project.configuration")
local P=require("core.project.presets")
local JSON=require("core.project.preset_json")
local IO=require("core.project.observation_io")
local E=require("core.execution")
local function list(x) return type(x)=="string" and {x} or x or {} end
local function path(root,shared) return root..(shared and "/CMakePresets.json" or "/CMakeUserPresets.json") end
M.path=path
local function valid(ok,text) if not ok then error(text,0) end end

local function link(sets)
    local visiting,done={},{}
    local function walk(n)
        valid(not visiting[n],"Inheritance cycle at "..n.values.name)
        if done[n] then return end
        visiting[n]=true
        local function add(kind,id)
            local ref=sets[kind] and sets[kind][id]
            valid(ref,"Missing "..tostring(kind).." reference: "..tostring(id))
            valid(n.origin=="Personal" or ref.origin~="Personal","Shared presets need shared references. Choose another parent or configuration.")
            ref.users[#ref.users+1]=n
            walk(ref)
        end
        for _,id in ipairs(list(n.values.inherits)) do add(n.kind,id) end
        if n.values.configurePreset then add("configure",n.values.configurePreset) end
        for _,s in ipairs(n.values.steps or {}) do add(s.type,s.name) end
        visiting[n],done[n]=nil,true
    end
    for _,set in pairs(sets) do for _,n in pairs(set) do walk(n) end end
end

local function classify(root,sets)
    for _,set in pairs(sets) do
        for _,n in pairs(set) do
            n.origin=n.file==path(root,true) and "Shared" or n.file==path(root,false) and "Personal" or "Included"
            n.users={}
        end
    end
    link(sets)
end
local function stamps(files)
    local t={}
    for file,info in pairs(files) do t[file]=info.stamp end
    return t
end
function M.scan(root)
    local g=P.catalog(root,C.decode,{})
    g.root,g.identity,g.stamps=root,assert(E.identity(root)),stamps(g.files)
    classify(root,g.sets)
    return g
end

function M.dirty(root,files)
    for _,b in ipairs(vim.api.nvim_list_bufs()) do
        if vim.bo[b].modified then
            local f=vim.api.nvim_buf_get_name(b)
            local r=uv.fs_realpath(f) or f
            if r==path(root,true) or r==path(root,false) or files[r] or files[f] then return b end
        end
    end
end

function M.roles(p)
    local t={configure={},build={},test={}}
    if p.preset and (not p.tree or p.variant and p.variant.base) then
        t.configure[p.preset]=true
        for _,k in ipairs({"build","test"}) do
            local name=p.settings and p.settings[k.."Preset"]
            if name then t[k][name]=true end
        end
    end
    for _,r in pairs(p.recipes or {}) do
        t.configure[r.preset]=true
        for _,k in ipairs({"build","test"}) do if r[k]~="" then t[k][r[k]]=true end end
    end
    return t
end

local function touches(n,roles,seen)
    if not n or seen[n] then return false end
    seen[n]=true
    if roles[n.kind] and roles[n.kind][n.values.name] then return true end
    for _,ref in ipairs(n.users) do if touches(ref,roles,seen) then return true end end
    return false
end
function M.blocked(n,roles)
    if n.origin=="Included" then return "Included definitions are read-only." end
    if roles[n.kind] and roles[n.kind][n.values.name] then return "Preset is in use. Select another preset first." end
    if #n.users>0 then return "Other presets refer to this definition." end
end

function M.sensitive(name)
    name=name:lower()
    for _,fragment in ipairs({"secret","pass","token","credential","auth","key","cookie","bearer","private"}) do
        if name:find(fragment,1,true) then return true end
    end
    return false
end
local function secrets(v)
    if type(v)=="string" then return v:find("://[^/]+@") or v:find("gh[pousr]_") or v:find("PRIVATE KEY") end
    if type(v)=="table" then
        for k,x in pairs(v) do
            if (M.sensitive(tostring(k)) and x~=vim.NIL and x~="") or secrets(x) then return true end
        end
    end
end
M.secrets=secrets

local function minimum(kind,x)
    local v=kind=="configure" and 1 or 2
    if x.installDir or x.toolchainFile or x.condition~=nil or kind=="configure" and not x.hidden and
        (not x.generator or not x.binaryDir) then v=3 end
    if x.resolvePackageReferences then v=math.max(v,4) end
    if x.trace then v=math.max(v,7) end
    if x["$comment"] or x.graphviz then v=math.max(v,10) end
    return v
end
local function guard(g,ctx)
    local root=g.root
    valid(ctx.valid() and E.identity(root)==g.identity,"Review no longer current. Reopen the manager.")
    valid(not M.dirty(root,g.files),"Unsaved changes in a preset file. Resolve them in the editor.")
    local st=uv.fs_stat(root)
    valid(st.uid==uv.getuid() and bit.band(st.mode,18)==0 and uv.fs_access(root,"WX"),"Unsafe or read-only project directory")
end
function M.check(g,ctx)
    guard(g,ctx)
    local _,keys,_,files=P.documents(g.root,C.decode,{})
    valid(vim.deep_equal(g.stamps,stamps(files)) and vim.fn.sha256(vim.json.encode(keys))==g.hash,
        "Review no longer current. A preset or included file changed.")
end

-- Only the applied definition can supply language evidence. A new name,
-- derived draft, changed option, different tree or toolchain is unknown.
-- Called at explicit edit/review boundaries, never during form rendering.
function M.languages(g,ctx,node)
    local p=ctx.project
    if not node or node.kind~="configure" or not p.ready or p.tree or p.variant or p.attached
        or p.preset~=node.values.name or p.root~=g.root or p.identity~=g.identity
        or not p.last_inputs or not p.last_discovery or not p.cache or not p.settings then return end
    local s=g.entries[p.preset]
    if not s or s.dir~=p.dir or s.definition~=p.settings.definition or p.settings.hash~=g.hash
        or s.toolchain or p.cache.CMAKE_TOOLCHAIN_FILE or p.multi or p.verification or p.invalid then return end
    local ok,languages=pcall(function()
        M.check(g,ctx)
        local discovery=require("core.project.discovery")
        local changes=require("core.project.change_detection")
        local context={root=p.root,build_dir=p.dir,preset=p.preset}
        local last=p.last_discovery
        assert(last.languages and last.cmakeFiles and discovery.select(last,p.configuration))
        assert(C.environment()==p.environment and #E.dirty(p.root)==0)
        assert(C.cache(p.root,p.dir).digest==p.cache.digest and discovery.verify(context,last))
        local now=assert(changes.capture(context,p.last_inputs))
        assert(not changes.compare(p.last_inputs,now).build)
        for _,gap in ipairs(now.gaps) do
            local input=now.files[gap:match("^[^:]+:(.*)$")]
            -- System CMake modules are deliberately outside the fingerprint
            -- reader. Any other gap in project input coverage is ambiguous.
            assert(gap=="environment_and_dynamic_inputs" or input and input.isCMake and input.state=="restricted")
        end
        return last.languages
    end)
    if ok then return languages end
end

-- Permit removal only of a local, unused input. Do not change a compiler
-- selected for an enabled language, reveal a hidden parent, or change any
-- other input during this exception. Recheck at the journal boundary.
local function canClear(g,ctx,old,value,lang)
    local key="CMAKE_"..lang.."_COMPILER"
    local vars=old.values.cacheVariables
    if not vars or not vars[key] or old.values.inherits or old.values.toolchainFile then return false end
    local copy=vim.deepcopy(old.values)
    require("core.project.preset_fields").set(copy,"cacheVariables."..key,nil)
    if not vim.deep_equal(value,copy) then return false end
    local languages=M.languages(g,ctx,old)
    return languages and not languages[lang]
end

function M.recheckClear(t,b)
    if b.clear then
        valid(canClear(t.graph,t.context,t.graph.sets.configure[t.name],t.proposal,b.clear),
            "Language evidence changed. Configure and review again.")
    end
end

local function verifyDir(g,n,old,sets,ctx,subject)
    if not n or n.kind~="configure" or n.values.hidden then return end
    local s=P.resolve(g.root,sets.configure,n.values.name)
    valid(s.dir and s.dir~=g.root and not IO.inside(s.dir,g.root),"Choose a separate binary directory.")
    if s.toolchain and (s.cCompiler or s.compilerPath) then
        error("Choose either a toolchain or explicit compilers. Review the inherited compiler settings.",0)
    end
    if require("core.project.preset_options").multi(s.generator) then
        valid(not s.configuration or s.configuration=="","Use build/test configuration instead of CMAKE_BUILD_TYPE for multi-config.")
    end
    if s.generator then
        local available=false
        for _,x in ipairs(P.generators(g.root)) do if x.name==s.generator then available=true end end
        valid(available,"Generator unavailable. Choose a supported generator.")
    end
    local prior=old and not old.values.hidden and P.resolve(g.root,g.sets.configure,old.values.name)
    for name,v in pairs(sets.configure) do
        if n~=v and not v.values.hidden and (not prior or s.dir~=prior.dir) then
            local ok,other=pcall(P.resolve,g.root,sets.configure,name)
            valid(not ok or other.dir~=s.dir,"Build directory conflict with "..name..". Choose a new build directory.")
        end
    end
    local id=E.identity(s.dir)
    C.check_path(s.dir)
    local cache=id and C.cache(g.root,s.dir)
    if id then
        valid(prior and prior.dir==s.dir or not uv.fs_scandir_next(assert(uv.fs_scandir(s.dir))),
            "Build directory conflict. Choose a new empty directory.")
    end
    local clear
    if cache then
        for _,k in ipairs({"generator","compilerPath","cCompiler","toolchain","fixedEnvironment"}) do
            if not prior or s[k]~=prior[k] then
                local lang=k=="compilerPath" and "CXX" or k=="cCompiler" and "C"
                valid(lang and prior and n==subject and not s[k] and not prior.fixedEnvironment
                    and canClear(g,ctx,old,n.values,lang),
                    "Build directory conflict. Compiler or toolchain changed. Choose a new directory.")
                clear=lang
            end
        end
        for _,k in ipairs({"CC","CXX","CMAKE_TOOLCHAIN_FILE","CMAKE_GENERATOR"}) do
            valid(prior.buildEnv[k]==s.buildEnv[k],"Build directory conflict. Toolchain environment changed.")
        end
        valid(not s.generator or cache.CMAKE_GENERATOR==s.generator,"Build directory conflict. Generator differs.")
    end
    require("core.project.compilers").check(g.root,s,cache)
    return {dir=s.dir,id=id,digest=cache and cache.digest,clear=clear}
end

-- Review plans never become authority to configure, adopt or stage files.
function M.prepare(g,ctx,d)
    M.check(g,ctx)
    local root,kind,old=g.root,d.kind,d.original
    local name=d.value.name
    local file=path(root,d.shared)
    valid(not d.activate or kind=="configure" and not d.remove and not d.value.hidden,"Cannot activate this preset.")
    if d.simpleFlags then
        local options=require("core.project.preset_options")
        local opt,san=options.current(d.value)
        valid(opt,"Custom flags changed. Review Advanced.")
        options.check(d.value,opt,san)
    end
    local roles=M.roles(ctx.project)
    if d.copy and d.copy.file~=file then
        valid(not d.value.vendor and not JSON.encode(d.value):find("${fileDir}",1,true),
            "File-relative duplicate. Derive instead to preserve the original context.")
    end
    valid(kind=="configure" or kind=="build" or kind=="test","Read-only preset type")
    valid(type(name)=="string" and vim.trim(name)~="" and #name<=200 and not name:find('[%c"/\\]') and name:sub(1,1)~="-",
        "Name required. Avoid control characters, quotes, separators and a leading dash.")
    if old then
        valid(name==old.values.name and g.sets[kind][old.values.name]==old and old.file==file,"Edit in the original file only.")
        if d.remove or name~=old.values.name then
            local why=M.blocked(old,roles)
            valid(not why,why)
        end
    end
    valid(not d.remove or old,"Nothing to delete")
    valid(not g.sets[kind][name] or g.sets[kind][name]==old,"Name already exists for this preset type.")
    if d.shared and not d.remove and secrets(d.value) then
        valid(old and vim.deep_equal(old.values,d.value),"Remove sensitive values before sharing. Nothing was copied.")
    end
    local info=g.files[file]
    local v=minimum(kind,d.value)
    if d.withBuild or d.withTest then
        valid(kind=="configure" and not d.remove and not d.value.hidden,"Companions need a visible configure preset.")
        v=math.max(v,2)
    end
    local before=info and info.doc or {version=v}
    valid(before.version>=v or d.remove or d.upgrade,"Field requires schema "..v..". Review the schema in the source file first.")
    local after=vim.deepcopy(before)
    if d.upgrade and not d.remove then after.version=math.max(before.version,v) end
    local k=kind.."Presets"
    local a=after[k] or {}
    after[k]=a
    if d.remove then table.remove(a,old.index) else a[old and old.index or #a+1]=vim.deepcopy(d.value) end
    local companions={}
    for _,key in ipairs({"build","test"}) do
        if key=="build" and d.withBuild or key=="test" and d.withTest then
            valid(not g.sets[key][name],"Name used by a "..key.." preset. Rename or disable matching presets.")
            local field=key.."Presets"
            after[field]=after[field] or {}
            table.insert(after[field],{name=name,configurePreset=name,configuration=d.configuration})
            table.insert(companions,key)
        end
    end
    local bytes=info and JSON.patch(info.bytes,before,after) or
        JSON.patch(('{\n  "version": %d\n}\n'):format(v),before,after)
    valid(#bytes<=1048576 and (not info or bytes~=info.bytes),"No changes or file too large.")
    local sets,keys,_,files=P.documents(root,C.decode,{file=file,bytes=bytes})
    classify(root,sets)
    local n=sets[kind][name]
    if n and kind~="configure" and not n.values.hidden then
        local id=P.resolve(root,sets[kind],name).configurePreset
        valid(id and sets.configure[id] and not sets.configure[id].values.hidden,"Choose an available configure preset.")
        valid(n.origin=="Personal" or sets.configure[id].origin~="Personal","Shared presets need a shared configuration.")
    end
    local builds={}
    local visited={}
    local function inspect(leaf,prior)
        if not leaf or visited[leaf] then return end
        visited[leaf]=true
        local b=verifyDir(g,leaf,prior,sets,ctx,n)
        if b then builds[#builds+1]=b end
        for _,user in ipairs(leaf.users) do
            if user.kind=="configure" then inspect(user,g.sets.configure[user.values.name]) end
        end
    end
    inspect(n,old)
    local impact=touches(old,roles,{})
    if old and not d.remove then
        local copy=vim.deepcopy(d.value)
        copy.displayName,copy.description=old.values.displayName,old.values.description
        if vim.deep_equal(copy,old.values) then impact=false end
    end
    local ticket={chosen=vim.deepcopy(d.chosen),intent=d.activate and "activate" or "save",configuration=d.configuration,proposal=vim.deepcopy(d.value),
        graph=g,context=ctx,kind=kind,name=name,file=file,before=info and info.bytes,bytes=bytes,
        shared=d.shared,remove=d.remove,companions=companions,impact=impact,builds=builds,stamp=info and info.stamp,
        version=after.version,upgrade=before.version~=after.version and before.version,hash=vim.fn.sha256(vim.json.encode(keys)),stamps=stamps(files),
        masked=secrets(after) or secrets(before),portable=not bytes:find('"/') and not bytes:find('environment')}
    tickets[ticket]=decision(ticket)
    return ticket
end
M.guard=guard
return M
