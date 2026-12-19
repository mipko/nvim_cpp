local T = dofile("tools/test-env.lua")
local R = dofile("tools/test-reply.lua")
local D = require("core.project.discovery")
local uv = vim.uv

local function fixture(dir, n)
    return R.fixture(dir, dir.."/build", n or 1)
end

local function read(ctx, proof)
    local result, err = D.read(ctx,proof)
    assert(result, vim.inspect(err))
    return result
end

local function failure(code, result, err)
    assert(not result and err.code == code and err.stage and err.message
        and err.context and type(err.retryable)=="boolean", vim.inspect(err))
end

local function prove(ctx, before)
    local op = {}
    return {context=ctx, before=before, success=true, operation=op, current=op}
end

T.group("older model, empty configuration and selection",function(dir)
    local f = fixture(dir,0)
    f.index.extra = {ignored=true}
    f.write()
    local r = read(f.ctx)
    assert(r.schema==1 and not r.presetKnown and not r.capabilities.fileSets)
    assert(not r.capabilities.interfaceSources and not r.capabilities.linkLibraries)
    assert(r.freshness=="unknown" and r.inputFreshness=="unknown")
    assert(#D.select(r,"").targets==0 and D.select(r).name=="")
    failure("unknown_configuration",D.select(r,"Debug"))
    f.model.configurations[2]=f.config
    f.write()
    failure("ambiguous_configuration",D.select(read(f.ctx),""))
end)

T.group("2.12 shared objects, multiple file sets and declaration evidence",function(dir,mock)
    local f=fixture(dir)
    f.version.minor=12
    f.config.abstractTargets={}
    f.config.directories[1].jsonFile="directory.json"
    local obj=f.objects[1]
    obj.codemodelVersion=f.version
    local graph={files={"CMakeLists.txt"},commands={"target_sources"},
        nodes={{file=0},{file=0,line=10,command=0,parent=0}}}
    obj.backtraceGraph=graph
    obj.sources={{path="x.hpp",fileSetIndex=0,fileSetIndexes={0,1},backtraces={0,1}}}
    obj.fileSets={}
    for i=1,2 do
        obj.fileSets[i]={name="set"..i,type="HEADERS",visibility="PUBLIC",baseDirectories={dir}}
    end
    local detail={paths=obj.paths,codemodelVersion=f.version,backtraceGraph=graph,
        installers={{type="target",component="sample",targetIndex=0,targetId=obj.id,backtrace=0}}}
    T.write(f.dir.."directory.json",vim.json.encode(detail))
    f.config.name="Debug"
    f.model.configurations[2]=vim.deepcopy(f.config)
    f.model.configurations[2].name="Release"
    f.write()
    local opens=0
    local open=uv.fs_open
    mock(uv,"fs_open",function(...)
        opens=opens+1
        return open(...)
    end)
    f.ctx.configuration="Release"
    local result=read(f.ctx)
    assert(result.stats.files==4 and opens==4 and result.capabilities.interfaceIncludes)
    local selected=D.select(result)
    assert(selected.name=="Release" and #selected.abstractTargets==0)
    local src=selected.targets[1].sources[1]
    assert(#src.fileSetIndexes==2 and src.backtraces[2]==1)
    detail.installers[1].targetIndex=1
    T.write(f.dir.."directory.json",vim.json.encode(detail))
    failure("invalid_reference",D.read(f.ctx))
end)

T.group("schema and identity rejection matrix",function(dir)
    local cases = {
        {"invalid_schema",function(f) f.config.name=nil end},
        {"invalid_schema",function(f) f.index.objects=nil end},
        {"invalid_index",function(f) f.index.objects={} end},
        {"invalid_schema",function(f) f.config.targets=vim.empty_dict() end},
        {"invalid_schema",function(f) f.model.kind="other" end},
        {"invalid_schema",function(f) f.version.minor=-1 end},
        {"unsupported_version",function(f) f.version.major=3 end},
        {"invalid_schema",function(f) f.objects[1].sources=nil end},
        {"invalid_schema",function(f) f.objects[1].artifacts=false end},
        {"missing_codemodel",function(f) f.index.reply=vim.empty_dict() end},
        {"identity_mismatch",function(f) f.model.paths.source=f.ctx.build_dir end},
        {"identity_mismatch",function(f) f.model.paths.build=dir end},
        {"identity_mismatch",function(f) f.ctx.generator="Other" end},
        {"identity_mismatch",function(f) f.objects[1].id="other" end},
        {"invalid_reference",function(f) f.objects[1].backtrace=-1 end},
        {"invalid_reference",function(f) f.config.projects[1].directoryIndexes={1} end},
        {"invalid_reference",function(f) f.objects[1].sources={{path="x",compileGroupIndex=0}} end},
        {"invalid_reference",function(f) f.objects[1].sources={{path="x",fileSetIndexes={1}}} end},
        {"invalid_reference",function(f) f.config.targets[1].jsonFile="absent.json" end},
        {"invalid_reference",function(f) f.index.reply["codemodel-v2"].jsonFile="a/../x.json" end},
        {"invalid_reference",function(f) f.config.targets[1].jsonFile=dir.."/x.json" end},
        {"invalid_reference",function(f) f.config.targets[1].jsonFile="x.txt" end},
    }
    for _, pair in ipairs(cases) do
        local f = fixture(dir)
        pair[2](f)
        f.write()
        failure(pair[1],D.read(f.ctx))
    end
    local f = fixture(dir)
    T.write(f.dir.."app1.json",string.rep("[",65)..string.rep("]",65))
    failure("resource_limit",D.read(f.ctx))
    T.write(f.dir.."app1.json","[]")
    failure("invalid_schema",D.read(f.ctx))
    T.write(f.dir.."app1.json","{")
    failure("malformed_json",D.read(f.ctx))
    print("schema/identity cases",#cases+3)
end)

T.group("no symlink, FIFO or oversized reply reads",function(dir)
    local f = fixture(dir)
    local path = f.dir.."app1.json"
    assert(uv.fs_rename(path,path..".original"))
    assert(uv.fs_symlink(path..".original",path))
    failure("invalid_reference",D.read(f.ctx))
    assert(uv.fs_unlink(path))
    assert(T.system({"mkfifo",path}):wait().code==0)
    failure("invalid_reference",D.read(f.ctx))
    assert(uv.fs_unlink(path))
    T.write(path,"")
    local fd=assert(uv.fs_open(path,"w",384))
    assert(uv.fs_ftruncate(fd,8388609))
    assert(uv.fs_close(fd))
    failure("resource_limit",D.read(f.ctx))
    assert(uv.fs_rename(f.dir,f.dir:sub(1,-2).."-real"))
    assert(uv.fs_symlink(f.dir:sub(1,-2).."-real",f.dir:sub(1,-2)))
    failure("invalid_reference",D.read(f.ctx))
end)

T.group("backtrace graph and hierarchy bounds",function(dir)
    local f = fixture(dir)
    local g = f.objects[1].backtraceGraph
    g.files={"CMakeLists.txt"}
    g.nodes={{file=0,parent=1},{file=0,parent=0}}
    f.write()
    failure("invalid_reference",D.read(f.ctx))
    g.nodes[2].parent=nil
    g.nodes[2].command=0
    f.write()
    failure("invalid_reference",D.read(f.ctx))
    g.nodes={{file=0}}
    for i=2,129 do g.nodes[i]={file=0,parent=i-2} end
    f.write()
    failure("resource_limit",D.read(f.ctx))
    g.nodes[129]=nil
    f.config.directories[1].parentIndex=0
    f.write()
    failure("invalid_reference",D.read(f.ctx))
end)

T.group("latest index across success, failure and corruption",function(dir)
    local f = fixture(dir)
    T.write(f.dir.."error-w.json","{}")
    assert(read(f.ctx).index.suffix=="x")
    T.write(f.dir.."error-y.json","{}")
    failure("current_generation_error",D.read(f.ctx))
    T.write(f.dir.."index-z.json","{")
    failure("malformed_json",D.read(f.ctx))
    T.write(f.dir.."error-z.json","{}")
    failure("invalid_index",D.read(f.ctx))
    assert(uv.fs_unlink(f.dir.."error-z.json"))
    T.write(f.dir.."index-!.json","{}")
    failure("invalid_index",D.inspect_index(f.ctx))
end)

T.group("operation correlation, unchanged and stale objects",function(dir)
    local f = fixture(dir)
    f.ctx.preset="test"
    local before = assert(D.inspect_index(f.ctx))
    local e = prove(f.ctx,before)
    failure("uncertain_freshness",D.read(f.ctx,e))
    R.publish(f.dir,1)
    e.current={}
    failure("uncertain_freshness",D.read(f.ctx,e))
    e.current=e.operation
    e.before={context=f.ctx,suffix="x"}
    failure("uncertain_freshness",D.read(f.ctx,e))
    e.before=before
    local r = read(f.ctx,e)
    assert(r.freshness=="observed_after_configure" and r.inputFreshness=="unknown")
    assert(read(f.ctx,{previous=r}).freshness=="previously_observed")
    f.objects[1].artifacts={}
    f.write()
    failure("stale_generation",D.read(f.ctx,{previous=r}))
    failure("stale_generation",D.verify(f.ctx,r))
    assert(#r.configurations[1].targets[1].artifacts==1)
end)

T.group("concurrent change, one retry only",function(dir,mock)
    local f = fixture(dir)
    local original,changes,limit = uv.fs_read,0,1
    mock(uv,"fs_read",function(...)
        local data = original(...)
        if changes<limit and data:find('"codemodel%-v2"') then
            changes=changes+1
            R.publish(f.dir,changes)
        end
        return data
    end)
    local retried=read(f.ctx)
    assert(retried.index.suffix=="x00001" and changes==1 and retried.attempts==2)
    limit=4
    failure("concurrent_change",D.read(f.ctx))
    assert(changes==3)
end)

T.group("object replacement during read without index change",function(dir,mock)
    local f=fixture(dir)
    local original=uv.fs_read
    local swaps=0
    mock(uv,"fs_read",function(...)
        local data=original(...)
        if data:find("EXECUTABLE",1,true) then
            swaps=swaps+1
            T.write(f.dir.."replacement",data.." ")
            assert(uv.fs_rename(f.dir.."replacement",f.dir.."app1.json"))
        end
        return data
    end)
    failure("concurrent_change",D.read(f.ctx))
    assert(swaps==2)
end)

T.group("target multimap, unknown types, duplicate sources and optional edges",function(dir)
    local f = fixture(dir,2)
    local a,b = unpack(f.objects)
    f.config.targets[2].name=a.name
    b.name,b.type=a.name,"FUTURE_TYPE"
    b.dependencies={{id="not-reported"}}
    a.sources={{path="build/generated",isGenerated=true},{path="build/generated",isGenerated=true}}
    a.artifacts={{path="/external/example"}}
    f.write()
    local r = read(f.ctx)
    local c = D.select(r)
    assert(#c.byName.app1==2 and c.byId.id2.type=="FUTURE_TYPE")
    assert(#c.byId.id1.sources==2 and c.byId.id1.sources[1].location=="build")
    assert(c.byId.id1.artifacts[1].location=="external")
    assert(#r.diagnostics==1 and r.diagnostics[1].code=="unresolved_dependency")
end)

-- The only real configure inputs below are this literal fixture or the
-- reviewed managed generator. No toolchain injection, package fetch or run.
local function configure(root,build,generator,option)
    T.write(build.."/.cmake/api/v1/query/codemodel-v2","")
    local process=T.system({"cmake","-S",root,"-B",build,"-G",generator,option or "-DEXTRA=OFF"},
        {cwd=root,text=true}):wait()
    assert(process.code==0,process.stderr)
    return {root=root,build_dir=build,generator=generator}
end

local function standard(dir)
    local root=dir.."/standard"
    T.write(dir.."/outside.cpp","int outside;")
    for _,file in ipairs({"app.cpp","dbg.cpp","lib.cpp","include/api.hpp","api.cpp",
        "plain/one.cpp","nested/two.cpp"}) do T.write(root.."/"..file,"") end
    T.write(root.."/plain/CMakeLists.txt","add_library(plain STATIC one.cpp)")
    T.write(root.."/nested/CMakeLists.txt","project(Inner LANGUAGES CXX)\nadd_executable(other two.cpp)")
    T.write(root.."/CMakeLists.txt",[[
cmake_minimum_required(VERSION 3.23)
project(Outer LANGUAGES CXX)
add_subdirectory(plain)
add_subdirectory(nested)
add_library(objects OBJECT lib.cpp)
add_library(shared SHARED lib.cpp)
add_library(module MODULE lib.cpp)
add_library(api INTERFACE)
target_sources(api INTERFACE "${CMAKE_CURRENT_SOURCE_DIR}/api.cpp")
target_include_directories(api INTERFACE include)
add_library(imported INTERFACE IMPORTED)
if(CMAKE_VERSION VERSION_GREATER_EQUAL 4.2)
  add_library(marker INTERFACE SYMBOLIC)
endif()
add_custom_target(utility)
add_custom_command(OUTPUT generated.cpp COMMAND "${CMAKE_COMMAND}" -E touch generated.cpp)
add_executable(app app.cpp ../outside.cpp generated.cpp "$<$<CONFIG:Debug>:dbg.cpp>")
target_compile_definitions(app PRIVATE VALUE=42)
target_compile_options(app PRIVATE -Wall)
set_target_properties(app PROPERTIES CXX_STANDARD 20)
target_sources(app PRIVATE FILE_SET headers TYPE HEADERS BASE_DIRS include FILES include/api.hpp)
source_group("Application" FILES app.cpp)
target_link_libraries(app PRIVATE plain shared objects api imported)
add_dependencies(app utility)
install(TARGETS app RUNTIME DESTINATION bin)
if(EXTRA)
  add_executable(extra app.cpp)
endif()
]])
    return root
end

local function source(t,suffix)
    for _,s in ipairs(t.sources) do
        if vim.endswith(s.absolutePath,"/"..suffix) then return s end
    end
end

local function has(entries,key,value)
    for _,e in ipairs(entries or {}) do if e[key]==value then return true end end
    return false
end

T.group("real standard Ninja hierarchy, metadata and conditional targets",function(dir)
    local root=standard(dir)
    local r=read(configure(root,dir.."/debug","Ninja","-DEXTRA=ON"))
    local c=assert(D.select(r,""))
    local function one(name)
        assert(c.byName[name] and #c.byName[name]==1,name)
        return c.byName[name][1]
    end
    local app=one("app")
    assert(one("plain").type=="STATIC_LIBRARY" and one("shared").type=="SHARED_LIBRARY")
    assert(one("objects").type=="OBJECT_LIBRARY" and one("module").type=="MODULE_LIBRARY")
    assert(one("utility").type=="UTILITY" and one("other").type=="EXECUTABLE")
    assert(#c.directories==3 and #c.projects==2 and c.projects[2].parentIndex==0)
    assert(one("other").projectIndex==1 and one("plain").projectIndex==0)
    assert(source(one("other"),"nested/two.cpp").canonicalPath==root.."/nested/two.cpp")
    local gen=source(app,"generated.cpp")
    assert(gen.generated and gen.location=="build" and not uv.fs_stat(gen.absolutePath))
    assert(source(app,"outside.cpp").location=="external")
    local s=source(app,"app.cpp")
    assert(app.sourceGroups[s.sourceGroupIndex+1].name=="Application")
    assert(app.backtraceGraph.nodes[app.backtrace+1].line)
    local g=app.compileGroups[s.compileGroupIndex+1]
    assert(g.language=="CXX" and g.languageStandard.standard=="20")
    assert(has(g.defines,"define","VALUE=42") and has(g.includes,"path",root.."/include"))
    assert(has(g.compileCommandFragments,"fragment","-Wall"))
    assert(has(app.dependencies,"id",one("utility").id) and #app.link.commandFragments>0)
    local cap=r.capabilities
    if cap.abstractTargets then
        assert(one("imported").imported and one("imported").abstract)
        assert(one("api").abstract and one("api").type=="INTERFACE_LIBRARY")
        assert(one("marker").symbolic)
        assert(has(app.linkLibraries,"id",one("plain").id))
        assert(not has(app.linkLibraries,"id",one("utility").id))
    end
    if cap.interfaceSources then assert(#one("api").interfaceSources>0) end
    if cap.interfaceIncludes then assert(has(one("api").interfaceIncludes,"path",root.."/include")) end
    if cap.fileSets then assert(app.fileSets[1].name=="headers") end
    if cap.fileSetIndexes then assert(source(app,"api.hpp").fileSetIndexes[1]==0) end
    local off=D.select(read(configure(root,dir.."/off","Ninja")))
    assert(c.byName.extra and not off.byName.extra and not uv.fs_stat(root.."/.project.json"))
    print("real model",r.codemodelVersion.minor,#c.targets,#c.abstractTargets,r.stats.files)
end)

T.group("real Ninja Multi-Config separate artifacts and sources",function(dir)
    local root=standard(dir)
    local r=read(configure(root,dir.."/multi","Ninja Multi-Config"))
    assert(r.generator.multiConfig and #r.configurations>=2)
    failure("ambiguous_configuration",D.select(r))
    failure("unknown_configuration",D.select(r,"debug"))
    local debug=D.select(r,"Debug").byName.app[1]
    local release=D.select(r,"Release").byName.app[1]
    assert(source(debug,"dbg.cpp") and not source(release,"dbg.cpp"))
    assert(debug.artifacts[1].path~=release.artifacts[1].path)
    print("multi",#r.configurations,debug.artifacts[1].path,release.artifacts[1].path)
end)

local function digest(root)
    local hashes={}
    local function visit(path)
        local scan=assert(uv.fs_scandir(path))
        while true do
            local name,kind=uv.fs_scandir_next(scan)
            if not name then break end
            local child=path.."/"..name
            if kind=="directory" then visit(child)
            elseif kind=="file" then hashes[child]=vim.fn.sha256(T.read(child))
            else error("Unexpected fixture entry "..name) end
        end
    end
    visit(root)
    return hashes
end

T.group("real managed project and read-only observation",function(dir,mock)
    local root=dir.."/managed"
    local project=require("core.project.model").new({name="Example",tests=false})
    local files,folders=require("core.project.generator").plan(project)
    assert(require("core.project.transactions").create(root,files,folders))
    local ctx=configure(root,root.."/build/example","Ninja")
    local prior=digest(dir)
    local observed=0
    local open=uv.fs_open
    mock(uv,"fs_open",function(path,flags,mode)
        assert(path:find("/.cmake/api/v1/reply/",1,true))
        observed=observed+1
        return open(path,flags,mode)
    end)
    assert(D.inspect_index(ctx))
    local result=read(ctx)
    assert(observed==result.stats.files+1 and D.select(result).byName.Example)
    assert(prior[root.."/.project.json"] and vim.deep_equal(prior,digest(dir)))
    local empty=dir.."/empty"
    vim.fn.mkdir(empty,"p")
    failure("missing_reply",D.read({root=root,build_dir=empty}))
    assert(not uv.fs_stat(empty.."/.cmake"))
end)

local function engine(dir,mock,n)
    local root=dir.."/work"
    T.write(root.."/CMakePresets.json",T.presets("test"))
    local build=root.."/build/test"
    T.write(build.."/compile_commands.json","[]")
    local f=R.fixture(root,build,n)
    local calls={}
    vim.cmd.cd(root)
    mock(vim,"system",function(args,opts,cb)
        assert(opts.cwd==root)
        table.insert(calls,{args=args,cb=cb})
        return {}
    end)
    local cmake=require("core.cmake")
    local function finish(i)
        local done=false
        calls[i].cb({code=0,stdout="",stderr=""})
        vim.schedule(function() done=true end)
        assert(vim.wait(1000,function() return done end))
    end
    local function refresh(expected,change)
        local ready,terminal,actual,reason=0,0
        local ok,state=cmake.refresh_project(root,"test",function() ready=ready+1 end,nil,function(status,why)
            terminal=terminal+1
            actual,reason=status,why
        end)
        assert(ok and state=="scheduled")
        if change then change() end
        local i=#calls
        finish(i)
        finish(i)
        assert(actual==expected,reason)
        assert(terminal==1 and ready==(expected=="completed" and 1 or 0))
        assert(cmake.project_context().ready==(expected=="completed"))
    end
    return f,cmake,refresh,calls,finish
end

T.group("engine rejects unchanged, wrong identity and multi-config before publication",function(dir,mock)
    local f,c,refresh,calls=engine(dir,mock,1)
    refresh("failed")
    f.index.cmake.generator={multiConfig=true,name="Ninja Multi-Config"}
    f.write()
    refresh("failed",function() R.publish(f.dir,1) end)
    assert(#calls==2 and not uv.fs_lstat(f.ctx.root.."/compile_commands.json"))
    f.index.cmake.generator={multiConfig=false,name="Ninja"}
    f.write()
    refresh("completed",function() R.publish(f.dir,2) end)
    local previous=c.project_context()
    assert(previous.discovery=="verified" and previous.last_generation=="index-x00002.json")
    f.model.paths.build=dir
    f.write()
    refresh("failed",function() R.publish(f.dir,3) end)
    local failed=c.project_context()
    assert(failed.discovery=="stale" and failed.last_generation==previous.last_generation)
end)

T.group("engine refuses stale reads, ambiguous names and artifacts",function(dir,mock)
    local f,c,refresh,calls,finish=engine(dir,mock,4)
    f.objects[1].artifacts={}
    f.objects[2].artifacts={{path="a"},{path="b"}}
    f.objects[4].name="app3"
    f.config.targets[4].name="app3"
    f.write()
    refresh("completed",function() R.publish(f.dir,1) end)
    local names
    mock(vim.ui,"select",function(options) names=options end)
    c.select_target()
    assert(vim.deep_equal(names,{"all","app1","app2"}))
    local launched=false
    c.build_and_resolve(function() launched=true end)
    finish(2)
    assert(#calls==2 and not launched)
    T.write(f.dir.."error-y.json","{}")
    c.test()
    assert(#calls==2 and c.project_context().discovery=="stale")
end)

T.group("validated benchmark, debug and CTest dispatch",function(dir,mock)
    local f,c,refresh,calls,finish=engine(dir,mock,2)
    f.objects[2].name="benchmarks"
    f.config.targets[2].name="benchmarks"
    for i=1,2 do
        local path=f.ctx.build_dir.."/app"..i
        T.write(path,"inert")
        assert(uv.fs_chmod(path,448))
    end
    f.write()
    refresh("completed",function() R.publish(f.dir,1) end)
    local paths={}
    local function receive(path) table.insert(paths,path) end
    c.build_benchmarks(receive)
    finish(2)
    c.build_and_resolve(receive,"Debug")
    finish(3)
    assert(paths[1]==f.ctx.build_dir.."/app2" and paths[2]==f.ctx.build_dir.."/app1")
    c.test()
    finish(4)
    assert(calls[5].args[1]=="ctest" and calls[5].args[3]==f.ctx.build_dir)
    finish(5)
end)

T.group("repeatable large synthetic discovery",function(dir)
    local f=fixture(dir,300)
    for i,t in ipairs(f.objects) do
        for j=1,20 do t.sources[j]={path=("src/%d-%d.cpp"):format(i,j)} end
    end
    f.write()
    for iteration=1,3 do
        collectgarbage("collect")
        local heap=collectgarbage("count")
        local start=uv.hrtime()
        local r=read(f.ctx,prove(f.ctx,false))
        local ms=(uv.hrtime()-start)/1e6
        collectgarbage("collect")
        local delta=collectgarbage("count")-heap
        local startVerify=uv.hrtime()
        assert(D.verify(f.ctx,r))
        local verify=(uv.hrtime()-startVerify)/1e6
        local c=D.select(r)
        local count=0
        for _,t in ipairs(c.targets) do count=count+#t.sources end
        assert(#c.targets==300 and count==6000 and r.stats.files==302)
        print(("sample %d targets=300 sources=6000 files=302 bytes=%d ms=%.2f heapKiB=%.1f verifyMs=%.2f")
            :format(iteration,r.stats.bytes,ms,delta,verify))
    end
end)

T.group("external dispatch requires stable executable without a prompt",function(dir,mock)
    local f,c,refresh,calls,finish=engine(dir,mock,1)
    local path=dir.."/external"
    f.objects[1].artifacts={{path=path}}
    T.write(path,"inert")
    assert(uv.fs_chmod(path,448))
    f.write()
    refresh("completed",function() R.publish(f.dir,1) end)
    local stamp=c.artifact_stamp
    local seen,delivered=0,0
    mock(c,"artifact_stamp",function(file)
        seen=seen+1
        if seen==2 then T.write(path,"changed") end
        return stamp(file)
    end)
    for i=1,2 do
        c.build_and_resolve(function(p) assert(p==path) delivered=delivered+1 end)
        finish(i+1)
        assert(seen==2*i and delivered==i-1)
    end
end)

T.group("CMake 4.5 imported CXX_MODULES group omission and synthetic reply names",function(dir)
    local f=fixture(dir)
    f.version.minor=12
    local c=f.config
    local t=f.objects[1]
    local a=vim.deepcopy(t)
    a.name,a.id,a.abstract,a.imported="@cmake_cxx_std","import",true,true
    a.type,a.codemodelVersion="INTERFACE_LIBRARY",f.version
    a.fileSets={{name="CXX_MODULES",type="CXX_MODULES",visibility="PUBLIC",baseDirectories={"/"}}}
    a.sources={{path="std.cc",sourceGroupIndex=0,fileSetIndex=0,fileSetIndexes={0}}}
    a.interfaceSources=vim.deepcopy(a.sources)
    local name="target-@cmake_cxx_std-Debug-d7695dde02c2c396c3bc.json"
    c.abstractTargets={{name=a.name,id=a.id,jsonFile=name,directoryIndex=0,projectIndex=0}}
    c.directories[1].abstractTargetIndexes={0}
    c.projects[1].abstractTargetIndexes={0}
    c.directories[1].jsonFile="directory.json"
    T.write(f.dir.."directory.json",vim.json.encode({paths=t.paths,codemodelVersion=f.version,
        backtraceGraph=t.backtraceGraph,installers={}}))
    t.codemodelVersion=f.version
    t.name="@cmake_cxx_std@synth_0"
    c.targets[1].name=t.name
    c.targets[1].jsonFile="target-@cmake_cxx_std@synth_0-Debug-e8bd3958d22502b7276e.json"
    f.write()
    T.write(f.dir..name,vim.json.encode(a))
    T.write(f.dir..c.targets[1].jsonFile,vim.json.encode(t))
    local r=read(f.ctx,prove(f.ctx,false))
    assert(D.verify(f.ctx,r))
    assert(r.configurations[1].abstractTargets[1].sources[1].sourceGroupIndex==nil)
    a.sources[1].sourceGroupIndex=1
    T.write(f.dir..name,vim.json.encode(a))
    failure("invalid_reference",D.read(f.ctx))
end)
T.finish(19)
