-- Disposable fixtures only. Explicit BASE pairs exist solely in test memory.
local T=dofile("tools/test-observation-env.lua")
local R=require("core.project.reconciliation")
local N=require("core.project.reconciliation_model")
local Match=require("core.project.reconciliation_match")
local model=require("core.project.model")
local uv=vim.uv

local function ok(value,err)
    assert(value,vim.inspect(err))
    return value
end

local function find(plan,domain,name,field)
    for _,e in ipairs(plan.entries) do
        if e.domain==domain and e.entity==name and e.field==field then return e end
    end
end

local function unit(plan,field,name)
    return assert(find(plan,"common",name or "Sample",field),field)
end

local function source(ctx,path)
    return {path=path,absolutePath=ctx.root.."/"..path,location="workspace",generated=false}
end

local function fixture(dir,n)
    local f=T.synthetic(dir,n)
    local m=model.new({name="Sample"})
    f.objects[1].name="Sample"
    f.config.targets[1].name="Sample"
    for i,t in ipairs(f.objects) do
        t.sources={{path="main.cpp"},{path="app.hpp"}}
        t.backtraceGraph={files={"cmake/targets.cmake"},commands={"add_executable"},nodes={{file=0,line=i,command=0}}}
        t.backtrace=0
        if i>1 then
            t.type="STATIC_LIBRARY"
            m.targets[i]=model.target(t.name,"static",{"main.cpp"},{"app.hpp"})
        end
    end
    local bytes=model.encode(m)
    T.write(f.root.."/.project.json",bytes)
    local c,r,a=f.read()
    local side=ok(R.project(c,r,a,"verified"))
    local previous=vim.deepcopy(side)
    previous.state="historical"
    return {ours={context=c,model=m},theirs=side,revision="first",
        base={schema=1,agreed=true,id="fixture-pair",manifestHash=vim.fn.sha256(bytes),
            indexHash=r.index.hash,ours={context=c,bytes=bytes},theirs=previous}},f,c,r,a
end

local function set_sources(args,ours,theirs)
    args.ours.model.targets[1].sources=ours
    local files={source(args.theirs.context,"app.hpp")}
    for _,path in ipairs(theirs) do table.insert(files,source(args.theirs.context,path)) end
    args.theirs.observation.graph.targets[1].sources=files
end

T.group("paired BASE truth table and disjoint membership edits",function(dir)
    local args=fixture(dir)
    local a,b,c={"main.cpp"},{"b.cpp"},{"c.cpp"}
    for _,case in ipairs({
        {a,a,"unchanged"},{b,a,"managed_side"},{a,b,"evaluated_side"},
        {b,b,"convergent"},{b,c,"conflict"},
        {{"main.cpp","b.cpp"},{"main.cpp","c.cpp"},"potentially_compatible_disjoint"},
    }) do
        set_sources(args,case[1],case[2])
        local plan=ok(R.compare(args.base,args.ours,args.theirs))
        local e=unit(plan,"sources")
        assert(e.classification==case[3],e.classification)
        assert(not plan.applicable and plan.baseline=="paired")
        if case[3]=="conflict" then
            assert(#plan.conflicts==1 and e.evidence.ours["main.cpp"]==-1 and e.evidence.theirs["c.cpp"]==1)
        end
    end
end)

T.group("historical, digest-only and unbound pairs rejected",function(dir)
    local args=fixture(dir)
    for _,mutate in ipairs({
        function(x) x.base=x.base.theirs.observation end,
        function(x) x.base.ours=nil end,
        function(x) x.base.ours.bytes=nil end,
        function(x) x.base.manifestHash="invalid" end,
        function(x) x.base.indexHash="invalid" end,
        function(x) x.base.agreed=false end,
        function(x) x.base.ours.bytes=x.base.ours.bytes.." " end,
        function(x) x.base.ours.model=model.new({name="Other"}) end,
    }) do
        local copy=vim.deepcopy(args)
        mutate(copy)
        T.failure("invalid_base",R.prepare(copy))
    end
    args.base=nil
    set_sources(args,{"new.cpp"},{"main.cpp"})
    local p=ok(R.prepare(args))
    assert(p.baseline=="missing" and p.status=="missing_base" and not p.applicable)
    assert(unit(p,"sources").classification=="difference" and not p.summary.managed_side)
end)

T.group("exact context, unsupported manifest and stale operands",function(dir)
    local args=fixture(dir)
    for _,key in ipairs({"configuration","root","build_dir","rootIdentity","buildIdentity","preset",
        "generator","platform","minor","cmake","discovery"}) do
        local other=vim.deepcopy(args.ours.context)
        other[key]="different"
        T.failure("incompatible_context",R.compare(nil,{context=other,model=args.ours.model},args.theirs))
    end
    local before=args.base.theirs.context.configuration
    args.base.theirs.context.configuration="Release"
    T.failure("incompatible_context",R.prepare(args))
    args.base.theirs.context.configuration=before
    args.theirs.state="stale"
    local p=ok(R.prepare(args))
    assert(p.status=="stale_evidence" and not find(p,"common","Sample","sources"))
    T.failure("stale_evidence",R.validate_plan(p,args))
    args.ours.model.schema_version=5
    T.failure("invalid_manifest",R.prepare(args))
end)

T.group("transient IDs, declaration relocation and target type conflicts",function(dir)
    local args=fixture(dir)
    local t=args.theirs.observation.graph.targets[1]
    t.id="unrelated-generation-id"
    local plan=ok(R.prepare(args))
    assert(unit(plan,"sources").classification=="unchanged" and not plan.summary.evaluated_change)
    t.backtraceGraph.files[1]="other.cmake"
    plan=ok(R.prepare(args))
    assert(unit(plan,"identity").evidence.historical=="candidate")
    assert(unit(plan,"sources").base.state=="unknown")
    t.type="SHARED_LIBRARY"
    plan=ok(R.prepare(args))
    assert(unit(plan,"identity").reason=="incompatible" and not find(plan,"common","Sample","sources"))
end)

T.group("ambiguous names and rename hints remain unassigned",function(dir)
    local args=fixture(dir,2)
    local targets=args.theirs.observation.graph.targets
    targets[1].name="renamed"
    local p=ok(R.prepare(args))
    local hint=find(p,"evaluated","Sample","correspondence")
    assert(hint.reason=="candidate" and hint.evidence.candidates[1]=="renamed")
    assert(unit(p,"identity").classification=="conditional_absence")
    targets[2].type="EXECUTABLE"
    p=ok(R.prepare(args))
    assert(#find(p,"evaluated","Sample","correspondence").evidence.candidates==2)
    targets[1].name,targets[2].name="Sample","Sample"
    p=ok(R.prepare(args))
    assert(unit(p,"identity").classification=="ambiguous_target_identity")
    assert(not find(p,"common","Sample","sources") and not p.ownership)
end)

T.group("shared, duplicate, generated, external, omitted header and unknown source",function(dir)
    local args=fixture(dir,2)
    local t=args.theirs.observation.graph.targets[1]
    local c=args.theirs.context
    t.sources={source(c,"x/a.cpp"),source(c,"y/a.cpp"),source(c,"x/a.cpp")}
    t.sources[4]={path="/ext/a.cpp",absolutePath="/ext/a.cpp",generated=false,location="external"}
    t.sources[5]={path=c.build_dir.."/made.cpp",absolutePath=c.build_dir.."/made.cpp",generated=true,location="build"}
    local p=ok(R.prepare(args))
    assert(unit(p,"sources").evidence.theirs["x/a.cpp"]==2)
    assert(unit(p,"sources").evidence.theirs["y/a.cpp"]==1)
    assert(unit(p,"sources","app2").classification=="unchanged")
    assert(unit(p,"headers").theirs.state=="not_observed" and p.summary.nonmanaged_source)
    t.sources[1].location="unknown"
    p=ok(R.prepare(args))
    assert(unit(p,"sources").theirs.state=="unknown" and p.summary.unknown_source_identity)
    assert(not p.apply and not p.applicable)
end)

local function modern(args)
    for _,side in ipairs({args.theirs,args.base.theirs}) do
        side.context.minor=12
        local caps=side.observation.capabilities
        for k in pairs(caps) do caps[k]=true end
    end
end

T.group("direct links, transitive and utility dependencies, missing capability",function(dir)
    local args=fixture(dir,3)
    local targets=args.theirs.observation.graph.targets
    targets[1].dependencies={{id="id3"},{id="id2"}}
    local p=ok(R.prepare(args))
    assert(unit(p,"dependencies").theirs.state=="unavailable")
    modern(args)
    targets[3].type="UTILITY"
    p=ok(R.prepare(args))
    assert(unit(p,"dependencies").theirs.state=="empty" and unit(p,"dependencies").classification=="unchanged")
    assert(find(p,"evaluated","Sample","dependencies"))
    targets[1].linkLibraries={{id="id2"}}
    args.ours.model.targets[1].dependencies={"app2"}
    p=ok(R.prepare(args))
    assert(unit(p,"dependencies").classification=="convergent")
    targets[1].linkLibraries={{id="unresolved"}}
    p=ok(R.prepare(args))
    assert(unit(p,"dependencies").theirs.state=="unknown" and p.summary.unresolved_relationship)
    targets[1].linkLibraries={{id="id2"}}
    targets[3].name="app2"
    p=ok(R.prepare(args))
    assert(unit(p,"dependencies").theirs.state=="unknown" and p.summary.related_conflict)
end)

T.group("parent removal versus modification and dangling relationships",function(dir)
    local args=fixture(dir,3)
    modern(args)
    args.ours.model.targets[2].dependencies={"app3"}
    args.ours.model.targets[3].dependencies={"app2"}
    T.failure("invalid_manifest",R.prepare(args))
    args.ours.model.targets[2].dependencies={}
    table.remove(args.ours.model.targets,3)
    local targets=args.theirs.observation.graph.targets
    targets[3].sources[1]=source(args.theirs.context,"alternative.cpp")
    targets[1].linkLibraries={{id="id3"}}
    local p=ok(R.prepare(args))
    assert(unit(p,"identity","app3").classification=="related_conflict")
    assert(find(p,"reference","Sample","detached:app3").classification=="related_conflict")
    assert(#p.conflicts>=2 and not p.applicable)
end)

T.group("privacy and equivalent live and stored projections",function(dir)
    local S,C=T.services()
    local args,f,c=fixture(dir)
    f.objects[1].compileGroups={{language="CXX",sourceIndexes={0},defines={{define="PRIVATE_CANARY=123"}},
        compileCommandFragments={{fragment="-first"},{fragment="-second"}}}}
    local ctx,result,inputs=f.read()
    assert(S.record(ctx,result,inputs))
    local rec=ok(S.load(c))
    assert(R.project(ctx,result,inputs).state=="historical")
    args.theirs=ok(R.project(ctx,result,inputs,"verified"))
    args.base=nil
    args.history={protected={context=c,observation=rec.latest,state="historical"}}
    local p=ok(R.prepare(args))
    assert(not find(p,"protected","Sample","compileGroups"))
    assert(not vim.json.encode(p):find("PRIVATE_CANARY") and not vim.json.encode(p):find("-first"))
    local group=result.configurations[1].targets[1].compileGroups[1]
    group.defines[1].define="PRIVATE_CANARY=124"
    args.theirs=ok(R.project(ctx,result,inputs,"verified"))
    assert(find(ok(R.prepare(args)),"protected","Sample","compileGroups"))
    group.defines[1].define="PRIVATE_CANARY=123"
    local parts=group.compileCommandFragments
    parts[1],parts[2]=parts[2],parts[1]
    args.theirs=ok(R.project(ctx,result,inputs,"verified"))
    assert(find(ok(R.prepare(args)),"protected","Sample","compileGroups"))
end)

T.group("determinism, map order, immutable inputs and stale revisions",function(dir)
    local args=fixture(dir)
    set_sources(args,{"b.cpp","a.cpp"},{"a.cpp","b.cpp"})
    local copy=vim.deepcopy(args)
    local p=ok(R.prepare(args))
    assert(vim.deep_equal(copy,args) and R.validate_plan(p,args))
    local reordered={}
    for _,key in ipairs({"revision","base","theirs","ours"}) do reordered[key]=args[key] end
    local q=ok(R.prepare(reordered))
    assert(p.fingerprint==q.fingerprint and vim.deep_equal(p,q))
    set_sources(args,{"a.cpp","b.cpp"},{"b.cpp","a.cpp"})
    q=ok(R.prepare(args))
    assert(p.semanticFingerprint==q.semanticFingerprint and unit(p,"sources").id==unit(q,"sources").id)
    for _,mutate in ipairs({
        function(x) x.revision="different" end,
        function(x) x.ours.model.cpp_standard=17 end,
        function(x) x.theirs.observation.objects["changed.json"]=vim.fn.sha256("other") end,
        function(x)
            local o=x.theirs.observation
            o.index.name="index-y.json"
            o.objects[o.index.name]=o.index.hash
            o.inputs.generation=o.index.name
        end,
    }) do
        local x=vim.deepcopy(copy)
        mutate(x)
        T.failure("stale_plan",R.validate_plan(p,x))
    end
    p.applicable=true
    T.failure("stale_plan",R.validate_plan(p,copy))
end)

T.group("bounded candidate and graph work",function(dir)
    local args=fixture(dir,17)
    for i,t in ipairs(args.theirs.observation.graph.targets) do
        t.name,t.type="new"..i,"EXECUTABLE"
    end
    T.failure("resource_limit",R.prepare(args))
    local huge={}
    for i=1,2049 do huge[i]={} end
    args.theirs.observation.graph.targets=huge
    T.failure("resource_limit",R.prepare(args))
end)

T.group("no auto configure, invalid manifest and stale on-disk evidence",function(dir,mock)
    local S=T.services()
    local _,f,c,r,a=fixture(dir)
    T.failure("configure_required",R.inspect(c))
    assert(S.record(c,r,a))
    local p=ok(R.inspect(c))
    assert(p.status=="missing_base" and R.validate_plan(p))
    local path=f.root.."/.project.json"
    local bytes=T.read(path)
    T.write(path,bytes.." ")
    T.failure("stale_plan",R.validate_plan(p))
    assert(ok(R.inspect(c)).manifest=="valid")
    T.write(path,"{")
    T.failure("invalid_manifest",R.inspect(c))
    T.write(path,bytes)
    local before=ok(R.inspect(c))
    T.write(f.dir.."app1.json","{}")
    assert(ok(R.inspect(c)).status=="stale_evidence")
    T.failure("stale_plan",R.validate_plan(before))
    f.publish()
    assert(ok(R.inspect(c)).status=="stale_evidence")
    local io_module=require("core.project.observation_io")
    local read=io_module.read
    local hit=false
    mock(io_module,"read",function(base,file,...)
        local data,err,st=read(base,file,...)
        if file==path and not hit then hit=true T.write(path,bytes.." ") end
        return data,err,st
    end)
    T.failure("stale_evidence",R.inspect(c))
    assert(hit)
end)

local function publish(ctx,flags,name)
    local S,C=T.services()
    local result=T.configure(ctx,flags)
    local exact=ok(S.context(result,name))
    assert(S.record(exact,result,ok(C.capture(ctx,result))))
    return exact,result
end

T.group("real managed history, drift, dirty buffers and byte preservation",function(dir,mock)
    local S=T.services()
    local root=dir.."/managed"
    local m=model.new({name="Sample"})
    local files,folders=require("core.project.generator").plan(m)
    assert(require("core.project.transactions").create(root,files,folders))
    local ctx={root=root,build_dir=dir.."/out",generator="Ninja"}
    local c=publish(ctx)
    local first=ok(R.inspect(c))
    assert(first.status=="missing_base" and unit(first,"sources").classification=="agreement")
    publish(ctx)
    T.write(root.."/other.cpp","int value;")
    T.write(root.."/CMakeLists.txt",files["CMakeLists.txt"].."\nadd_executable(Extra main.cpp)\ntarget_sources(Sample PRIVATE other.cpp)\n")
    publish(ctx)
    local rec=S.load(c)
    assert(rec.protected and rec.beforeDrift and rec.diverged)
    local paths={root.."/.project.json",root.."/CMakeLists.txt",root.."/cmake/targets.cmake",
        root.."/other.cpp",T.file(c),ctx.build_dir.."/.cmake/api/v1/query/codemodel-v2"}
    local original={}
    for i,path in ipairs(paths) do original[i]=T.read(path) end
    vim.cmd.edit(root.."/main.cpp")
    vim.api.nvim_buf_set_lines(0,0,-1,false,{"dirty"})
    local writes=0
    for _,key in ipairs({"fs_write","fs_mkdir","fs_rename","fs_unlink"}) do
        mock(uv,key,function() writes=writes+1 error("Unexpected mutation") end)
    end
    local plan=ok(R.inspect(c))
    assert(plan.status=="missing_base" and plan.evidence.diverged and not plan.applicable)
    for _,ref in ipairs({"protected","beforeDrift"}) do
        assert(plan.evidence.history[ref].generation==rec[ref].index.name)
        assert(find(plan,ref,"Sample","membership") and find(plan,ref,"Extra","correspondence"))
    end
    assert(unit(plan,"sources").classification=="difference")
    assert(unit(plan,"identity","Extra").classification=="evaluated_observation")
    assert(vim.bo.modified and vim.api.nvim_get_current_line()=="dirty" and writes==0)
    for i,path in ipairs(paths) do assert(T.read(path)==original[i]) end
    assert(not S.load(c).synchronized and S.load(c).diverged)
end)

T.group("real standard conditional, nested, generated, external and multi-config",function(dir)
    local root=dir.."/standard"
    T.write(root.."/main.cpp","int main(){}")
    T.write(root.."/debug.cpp","int debug;")
    T.write(dir.."/external.cpp","int external;")
    T.write(root.."/child/CMakeLists.txt","project(Child LANGUAGES CXX)\nadd_custom_target(utility)")
    T.write(root.."/CMakeLists.txt",[[
cmake_minimum_required(VERSION 3.25)
project(Standard LANGUAGES CXX)
add_subdirectory(child)
add_library(api INTERFACE IMPORTED)
add_custom_command(OUTPUT made.cpp COMMAND "${CMAKE_COMMAND}" -E touch made.cpp)
add_executable(App main.cpp made.cpp ../external.cpp "$<$<CONFIG:Debug>:debug.cpp>")
target_link_libraries(App PRIVATE api)
if(EXTRA)
    add_executable(Conditional main.cpp)
endif()
]])
    local ctx={root=root,build_dir=dir.."/multi",generator="Ninja Multi-Config"}
    local debug=publish(ctx,{"-DEXTRA=ON"},"Debug")
    local c,r=publish(ctx,{"-DEXTRA=OFF"},"Debug")
    local S,C=T.services()
    local release=S.context(r,"Release")
    assert(S.record(release,r,C.capture(ctx,r)))
    local p,q=ok(R.inspect(debug)),ok(R.inspect(release))
    assert(p.manifest=="missing" and not uv.fs_stat(root.."/.project.json"))
    assert(find(p,"protected","Conditional","correspondence").classification=="conditional_absence")
    assert(p.summary.nonmanaged_source and p.context.configuration~=q.context.configuration)
    local names={}
    for _,x in ipairs(p.observed) do names[x.identity.name]=x end
    assert(names.utility.identity.project=="Child" and names.api.identity.abstract and names.api.identity.imported)
    assert(vim.json.encode(p.observed):find("debug.cpp",1,true))
    assert(not vim.json.encode(q.observed):find("debug.cpp",1,true))
    assert(not uv.fs_stat(ctx.build_dir.."/made.cpp"))
end)

T.group("large unchanged, changed and ambiguous reconciliation",function(dir,mock)
    local f=T.synthetic(dir,300)
    local m=model.new({name="Sample"})
    m.main_target="app1"
    m.targets={}
    for i,t in ipairs(f.objects) do
        local target=model.target(t.name,"executable")
        m.targets[i]=target
        for j=1,20 do
            local path=("src/%d-%d.cpp"):format(i,j)
            t.sources[j]={path=path}
            target.sources[j]=path
        end
        if i>1 then t.dependencies={{id="id"..(i-1)}} end
    end
    local bytes=model.encode(m)
    T.write(f.root.."/.project.json",bytes)
    local c,r,a=f.read()
    local current=ok(R.project(c,r,a,"verified"))
    local historical=vim.deepcopy(current)
    historical.state="historical"
    local args={ours={context=c,model=m},theirs=current,
        base={schema=1,agreed=true,id="bench",ours={context=c,bytes=bytes},theirs=historical,
            indexHash=r.index.hash,manifestHash=vim.fn.sha256(bytes)}}
    local matching,finalize=0,0
    for _,key in ipairs({"history","common","index"}) do
        local fn=Match[key]
        mock(Match,key,function(...)
            local start=uv.hrtime()
            local x,y=fn(...)
            matching=matching+uv.hrtime()-start
            return x,y
        end)
    end
    local hash=N.hash
    mock(N,"hash",function(x)
        if type(x)=="table" and type(x[1])=="table" and x[1].rootIdentity and x[2] and x[3] then
            finalize=uv.hrtime()
        end
        return hash(x)
    end)
    for _,mode in ipairs({"unchanged","changed","ambiguous"}) do
        local targets=current.observation.graph.targets
        if mode=="changed" then
            for i=1,300,10 do targets[i].sources[1]=source(c,"new"..i..".cpp") end
        elseif mode=="ambiguous" then
            for i=2,300,2 do targets[i].name=targets[i-1].name end
        end
        matching,finalize=0,0
        collectgarbage("collect")
        local heap=collectgarbage("count")
        local start=uv.hrtime()
        local plan=ok(R.prepare(args))
        local elapsed=uv.hrtime()-start
        collectgarbage("collect")
        local delta=collectgarbage("count")-heap
        assert(finalize>start and matching>0 and #plan.observed==300)
        if mode=="unchanged" then assert(plan.summary.unchanged>=600)
        elseif mode=="changed" then assert(plan.summary.evaluated_side==30)
        else assert(plan.summary.ambiguous_target_identity>=150) end
        print(("planner %s targets=300 sources=6000 edges=299 match=%.2f compare=%.2f total=%.2f bytes=%d heapKiB=%.1f")
            :format(mode,matching/1e6,(finalize-start)/1e6,elapsed/1e6,#vim.json.encode(plan),delta))
    end
end)

T.group("omitted historical header, generated path and unresolved fragments stay uncertain",function(dir)
    local args=fixture(dir,2)
    modern(args)
    local t=args.theirs.observation.graph.targets[1]
    t.sources[2]=nil
    args.ours.model.targets[1].headers={}
    t.sources[1].generated=true
    t.linkLibraries={{fragmentDigest=vim.fn.sha256("-lsomething")}}
    local p=ok(R.prepare(args))
    assert(unit(p,"headers").classification=="uncertain")
    assert(unit(p,"sources").classification=="uncertain")
    assert(unit(p,"dependencies").classification=="uncertain")
    assert(not p.summary.convergent and not vim.json.encode(p):find("lsomething",1,true))
    assert(p.observed[1].details.membership[1].generated or p.observed[2].details.membership[1].generated)
end)

T.group("toolchain context, missing knowledge and plan isolation",function(dir)
    local args=fixture(dir)
    local a=args.theirs.observation.inputs
    local path=a.root.."/toolchain.cmake"
    a.files[path]={state="present",digest=vim.fn.sha256("compiler")}
    a.count=a.count+1
    T.failure("incompatible_context",R.prepare(args))
    args.base=nil
    local plan=ok(R.prepare(args))
    unit(plan,"sources").base.state="invented"
    T.failure("stale_plan",R.validate_plan(plan,args))
    assert(unit(ok(R.prepare(args)),"sources").base.state=="unknown")
    args.theirs.observation.graph.targets[1].type="FUTURE_TYPE"
    plan=ok(R.prepare(args))
    assert(plan.summary.evaluated_only_target and not plan.applicable)
    assert(plan.observed[1].identity.type=="FUTURE_TYPE")
end)

T.group("disjoint dependency additions, metadata and conditional parent conflict",function(dir)
    local args=fixture(dir,3)
    modern(args)
    local graph=args.theirs.observation.graph
    args.ours.model.targets[1].dependencies={"app2"}
    args.ours.model.cpp_standard=17
    graph.targets[1].linkLibraries={{id="id3"}}
    graph.targets[1].orderDependencies={{id="id2"}}
    local plan=ok(R.prepare(args))
    assert(unit(plan,"dependencies").classification=="potentially_compatible_disjoint")
    assert(find(plan,"managed","@project","standard").classification=="managed_only_metadata")
    assert(find(plan,"evaluated","Sample","orderDependencies"))
    args.ours.model.targets[3].sources={"changed.cpp"}
    table.remove(graph.targets)
    table.remove(graph.directories[1].targetIndexes)
    table.remove(graph.projects[1].targetIndexes)
    plan=ok(R.prepare(args))
    assert(unit(plan,"identity","app3").classification=="related_conflict")
    assert(unit(plan,"identity","app3").theirs.state=="not_observed")
    assert(not plan.applicable)
end)

T.group("explicit disk pair revalidation and managed project name changes",function(dir)
    local S=T.services()
    local args,f,c,r,a=fixture(dir)
    assert(S.record(c,r,a))
    local options={base=args.base}
    local p=ok(R.inspect(c,options))
    assert(p.baseline=="paired" and R.validate_plan(p,nil,options))
    T.failure("stale_plan",R.validate_plan(p))
    args.ours.model.name="Different"
    T.write(f.root.."/.project.json",model.encode(args.ours.model))
    T.failure("stale_plan",R.validate_plan(p,nil,options))
    local q=ok(R.inspect(c,options))
    local name=find(q,"managed","@project","name")
    assert(name.base.value=="Sample" and name.ours.value=="Different")
    assert(unit(q,"identity").reason=="candidate" and not find(q,"common","Sample","sources"))
    assert(not S.load(c).synchronized and not q.applicable)
end)

T.finish(19)
