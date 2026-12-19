local M={}
local G=require("core.project.subproject_registry")
local Graph=require("core.project.subproject_graph")
local A=require("core.project.adoption_plan")
local IO=require("core.project.observation_io")
local O=require("core.project.ownership")
local Store=require("core.project.ownership_store")
local J=require("core.project.journal")
local tx=require("core.project.transactions")
local N=require("core.project.reconciliation_model")
local config=require("core.project.configuration")
local sha,uv=vim.fn.sha256,vim.uv

local function dir(path,optional)
    local s,_,why=uv.fs_lstat(path)
    if not s and optional and why=="ENOENT" then return false end
    assert(s and s.type=="directory" and uv.fs_realpath(path)==path and path~="/",
        "Missing, unsafe or noncanonical directory: "..path)
    return IO.identity(s)
end

local function compiler(root,preset)
    local cfg=config.managed(root,preset)
    local data=IO.decode(assert(IO.read(root,root.."/CMakePresets.json",1048576)))
    for _,item in ipairs(data.configurePresets) do
        if item.name==preset then
            local vars=item.cacheVariables or {}
            assert(not item.environment and not item.toolchainFile and not vars.CMAKE_TOOLCHAIN_FILE
                and type(vars.CMAKE_CXX_COMPILER)=="string","Explicit C++ compiler without toolchain overrides required")
            return {compiler=vars.CMAKE_CXX_COMPILER,configuration=cfg.configuration,
                sanitizers=cfg.sanitizers or "",options=N.hash(vars)}
        end
    end
end

local function preferences(path)
    local p={root=path,identity=dir(path)}
    config.load(p)
    return p.revision
end

-- Historical standalone records are guards only. Parent evaluation is
-- never published to a child's private store, even for a copied project.
local function history(path)
    local c={root=path,build_dir=path}
    local stamp,records=A.peers(c)
    local prior=Store.load(records[1] and records[1].context or c)
    assert(not prior.missingRecord,"Missing child approval history")
    return N.hash({stamp,prior.revision,preferences(path)})
end

function M.histories(p)
    for path,stamp in pairs(p.histories) do
        assert(history(path)==stamp,"Standalone child evidence changed: "..path)
    end
end

function M.inspect(root,preset,parent)
    dir(root)
    assert(not J.pending(root),"Reserved or interrupted. Inspect ProjectRecover: "..root)
    local tool=compiler(root,preset)
    local ctx={root=root,preset=preset,build_dir=root.."/build/"..preset}
    local v
    if parent then v=O.integration(ctx)
    else
        local why
        v,why=require("core.project.reconciliation").inspect_evidence(ctx)
        if not v then error(why,0) end
    end
    local r=v.record
    local c,o=r.context,r.latest
    assert(c.generator=="Ninja" and not c.multi and c.configuration==tool.configuration,
        "Unsupported evaluated configuration")
    assert(v.plan.freshness=="verified" and not v.report.build and not v.report.managed,
        "Stale standalone observation. Configure explicitly in "..root)
    local prior=v.store or Store.load(c)
    local peers,related=A.peers(c)
    local includes={}
    for _,target in ipairs(o.graph.targets) do
        local paths={}
        for _,g in ipairs(target.compileGroups) do
            for _,inc in ipairs(g.includes or {}) do paths[inc.path]=true end
        end
        includes[target.name]=vim.fn.sort(vim.tbl_keys(paths))
    end
    local view={context=c,includes=includes,preferences=preferences(root),revision=r.revision,approval=prior.revision,peers=peers,
        generation=o.index,objects=N.hash(o.objects),inputs=N.hash(v.inputs.files),tool=tool,
        name=o.graph.projects[1].name,targets=v.plan.observed,hierarchy=v.plan.hierarchy,
        capabilities=o.capabilities,coverage=v.inputs.gaps,managed=v.bytes~=nil,approved=v.approved,
        registry=v.composition,approvalMissing=prior.missingRecord}
    -- A generated project without decision history can use the same verified
    -- declaration boundary as Add Item. Never revive stale or adopted scopes.
    view.canLink=v.approved or (parent and v.bytes~=nil and v.eligible and not prior.revision
        and not prior.missingRecord and (not r.diverged or v.composition~=nil) and not uv.fs_lstat(root.."/cmake/ide-review-required"))
    view.linkChoices={}
    for _,t in ipairs(o.graph.targets) do
        if parent and view.canLink and t.type=="EXECUTABLE" and v.plan.managedTargets[t.name]
            or not parent and t.type=="STATIC_LIBRARY" and not t.imported and not t.abstract
                and t.paths.source=="." and not next(t.dependencies or {}) and not next(t.linkLibraries or {}) then
            table.insert(view.linkChoices,t.name)
        end
    end
    return view,v,related
end

local function placement(p,v)
    local root=p.root
    if not v.bytes then
        for _,e in ipairs(p.parent.registry and p.parent.registry.children or {}) do
            assert(#e.links==0,"External parent cannot own managed links")
        end
    end
    p.cmakeDirectory=dir(root.."/cmake",true)
    local text,_,stat=IO.read(root,root.."/CMakeLists.txt",2097152)
    assert(text and not text:find("%z"),"Unsafe parent CMakeLists.txt")
    local prefix=text
    if p.parent.registry then
        assert(vim.endswith(text,G.hook),"Missing or changed subproject hook")
        prefix=text:sub(1,-#G.hook-1)
    end
    assert(not prefix:find("subprojects.cmake",1,true),"Duplicate integration hook")
    if v.bytes then
        local generated=require("core.project.generator").cmake_lists(IO.decode(v.bytes))
        assert(vim.trim(prefix)==vim.trim(generated),"Unsupported managed integration placement")
        assert(p.parent.canLink,"Parent declarations changed. Review them before editing.")
    else
        assert(not v.store.revision and not v.store.missingRecord and A.placement(prefix),
            "Unsupported standard integration placement or prior ownership")
    end
    local function edit(path,content,original,stamp)
        p.files[#p.files+1]={path=path,content=content,original=original,stamp=stamp,
            before=original and sha(original) or false,after=sha(content)}
    end
    local reg,stamp1,stamp2=G.read(root)
    assert(vim.deep_equal(reg,p.parent.registry),"Registry changed")
    local old,prior
    if reg then old,prior=G.render(reg) end
    local bytes,code=G.render(p.registry)
    edit(G.file,bytes,old,stamp1)
    edit(G.fragment,code,prior,stamp2)
    if not reg then
        p.hook=(vim.endswith(text,"\n") and "" or "\n")..G.hook
        edit("CMakeLists.txt",text..p.hook,text,IO.stamp(stat))
        p.required[root.."/CMakeLists.txt"]=sha(text..p.hook)
    end
    p.required[root.."/"..G.fragment]=sha(code)
end

-- include(CTest) reports this data template as external, even though it is
-- part of the system CMake installation. Pin its bytes across the transaction.
local template="/usr/share/cmake/Templates/CTestScript.cmake.in"
function M.template_digest()
    local data=assert(IO.read("/usr/share/cmake",template,1048576))
    return sha(data)
end

local function required(p,v,child)
    for path,f in pairs(v.record.latest.inputs.files) do
        if f.reported and f.scope=="workspace" then
            assert(f.digest,"Unverified workspace configuration input")
            if child then
                p.required[p.destination..path:sub(#p.source+1)]=f.digest
            elseif not (p.mode=="detach" and IO.inside(p.destination,path)) then
                p.required[path]=f.digest
            end
        elseif f.reported and f.scope=="external" and not f.isCMake then
            assert(path==template,"Unverified external configuration dependency")
            p.ctestTemplate=M.template_digest()
        end
    end
end

local function constraints(view)
    assert(view.capabilities.cmakeFiles and view.capabilities.linkLibraries,
        "Missing input or direct relationship capability")
    assert(not view.approvalMissing,"Missing ownership history")
    for _,x in ipairs(view.targets) do
        assert(not x.issues.unresolved_relationship and not x.issues.unknown_link,"Unresolved target relationship")
    end
end

local function reserve_child(p,path)
    assert(not J.pending(path),"Reserved child or unresolved ProjectRecover: "..path)
    p.roots[path]=true
    assert(not G.read(path),"Recursive integration is unsupported")
    local inventory=tx.inventory(path)
    assert(inventory.hashes["CMakeLists.txt"],"Missing independent child CMakeLists.txt")
    p.inventories[path]=inventory
    if not p.child or path~=p.source then p.histories[path]=history(path) end
end

local function location(p,opts)
    local dst=p.destination
    local base=vim.fs.dirname(dst)
    p.destinationParent=dir(base)
    while base~=p.root do
        assert(not uv.fs_lstat(base.."/CMakeLists.txt") and not uv.fs_lstat(base.."/CMakeCache.txt"),
            "Intermediate project or build tree")
        base=vim.fs.dirname(base)
    end
    if p.mode=="copy" then
        assert(not IO.inside(p.root,p.source) and not IO.inside(p.source,p.root),"Overlapping copy roots")
        assert(not dir(dst,true),"Destination collision")
        assert(not J.pending(dst),"Reserved destination")
        p.roots[dst]=true
    else
        assert(p.source==dst,"Nested child must match the exact parent-relative location")
    end
    p.sourceIdentity=dir(p.source)
    if p.mode=="detach" then
        for i,e in ipairs(p.registry.children) do
            if e.path==p.path then p.entry=table.remove(p.registry.children,i) break end
        end
        assert(p.entry,"Unknown subproject")
        assert(#p.entry.links==0 or opts.removeLinks==true,"Explicitly include removal of registered links")
    else
        p.entry=G.entry(p.path,p.mode,vim.deepcopy(opts.links or {}))
        table.insert(p.registry.children,p.entry)
        G.render(p.registry)
    end
end

local function linkable(p,v,child)
    local parent=Graph.index(v.record.latest.graph)
    local names=Graph.index(child.record.latest.graph)
    for name in pairs(names) do assert(not parent[name],"Target collision: "..name) end
    for _,l in ipairs(p.entry.links) do
        local t=names[l.library]
        assert(p.parent.canLink and v.plan.managedTargets[l.parent] and parent[l.parent].type=="EXECUTABLE"
            and t and t.type=="STATIC_LIBRARY" and not t.imported and not t.abstract
            and t.paths.source=="." and not next(t.dependencies or {}) and not next(t.linkLibraries or {}),
            "Require approved parent executable and concrete root leaf static library")
    end
end

function M.make(ctx,opts,metrics)
    local mode=opts.mode
    assert(mode=="copy" or mode=="nested" or mode=="detach","Unsupported integration mode")
    local path=G.path(opts.path)
    local root=ctx.root
    local destination=root.."/"..path
    local p={schema=1,environment=config.environment(),mode=mode,root=root,preset=ctx.preset,path=path,source=opts.source or destination,
        destination=destination,target=ctx.target,launch=ctx.launch,files={},roots={[root]=true},
        histories={},inventories={},required={}}
    local start=uv.hrtime()
    local parent,v,peers=M.inspect(root,p.preset,true)
    constraints(parent)
    p.parent,p.context=parent,parent.context
    p.registry=vim.deepcopy(parent.registry or {schema=1,children={}})
    assert(ctx.last_generation==parent.generation.name,"Parent generation superseded")
    location(p,opts)
    p.binaryBase=dir(p.context.build_dir.."/ide-children",true)
    for _,entry in ipairs(parent.registry and parent.registry.children or {}) do
        dir(p.context.build_dir.."/"..entry.binary)
    end
    local old=v.record.latest
    local expected,previous=Graph.project(p.context,old,parent.registry,p.entry)
    p.expected=expected
    required(p,v)
    placement(p,v)
    if mode~="detach" then
        assert(not next(previous.directories),"Child already evaluated by parent")
        assert(not G.read(p.source),"Recursive integration is unsupported")
        local child,e=M.inspect(p.source,opts.childPreset or p.preset,false)
        constraints(child)
        assert(vim.deep_equal(child.tool,parent.tool),"Incompatible compiler, preset options or configuration")
        p.child=child
        linkable(p,v,e)
        required(p,e,true)
        p.childExpected=Graph.project(child.context,e.record.latest,nil,{path="/",binary="/"})
        assert(next(p.childExpected.targets),"No standalone child target evidence")
        for _,d in ipairs(old.graph.directories) do
            assert(not IO.inside(p.entry.binary,d.build),"Binary directory collision")
        end
        assert(not dir(p.context.build_dir.."/"..p.entry.binary,true),"Existing binary directory collision")
    else
        assert(previous.directories["."],"Missing child evaluation")
        assert(not previous.targets[p.target] and not previous.targets[p.launch],
            "Select a retained parent build and launch target before detaching")
    end
    for _,r in ipairs(peers) do
        local _,other=Graph.project(r.context,r.latest,parent.registry,p.entry)
        if mode=="detach" then
            Graph.same(other,previous,"Peer child")
        else
            local names=Graph.index(r.latest.graph)
            for name in pairs(p.childExpected.targets) do assert(not names[name],"Peer target collision: "..name) end
        end
    end
    metrics.inspect=(uv.hrtime()-start)/1e6
    start=uv.hrtime()
    for _,e in ipairs(parent.registry and parent.registry.children or {}) do
        reserve_child(p,root.."/"..e.path)
    end
    if mode~="detach" then reserve_child(p,p.source) end
    if mode=="copy" then
        local dest={root=p.destination,build_dir=p.destination}
        local prior=Store.load(dest)
        assert(not prior.revision and not prior.missingRecord,"Prior destination approval history")
    end
    p.inventory=p.inventories[p.source]
    metrics.inventory=(uv.hrtime()-start)/1e6
    p.fingerprint=N.hash(p)
    return p
end

function M.locations(p)
    M.histories(p)
    assert(config.environment()==p.environment,"Configure environment changed")
    assert(dir(p.context.build_dir.."/ide-children",true)==p.binaryBase,
        "Binary directory parent changed")
    assert(preferences(p.root)==p.parent.preferences and (not p.child or preferences(p.source)==p.child.preferences),
        "Standalone selection changed")
    assert(dir(p.source)==p.sourceIdentity and dir(vim.fs.dirname(p.destination))==p.destinationParent,
        "Project location changed")
    if p.mode=="copy" then assert(not dir(p.destination,true),"Destination collision") end
    if p.mode~="detach" then
        assert(not dir(p.context.build_dir.."/"..p.entry.binary,true),"Binary directory collision")
    end
    assert(dir(p.root.."/cmake",true)==p.cmakeDirectory,"Integration directory changed")
    for path,inv in pairs(p.inventories) do
        assert(vim.deep_equal(tx.inventory(path),inv),"Changed child inventory")
    end
end
return M
