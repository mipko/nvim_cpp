local T=dofile("tools/test-observation-env.lua")
local uv=vim.uv
local function only(report,kind,role)
    for _,change in ipairs(report.changes) do
        if change.kind==kind and change.role==role then return change end
    end
    error(vim.inspect(report))
end

T.group("optional cmakeFiles validation, malformed objects and stale evidence",function(dir)
    local S,C,D=T.services()
    local f=T.synthetic(dir)
    local c,r,a=f.read()
    assert(r.capabilities.cmakeFiles and a.cmakeFiles==1)
    assert(S.record(c,r,a))
    local rec=S.load(c).latest
    T.write(f.dir.."inputs.json","{")
    T.failure("malformed_json",D.read(f.ctx))
    assert(C.check(f.ctx,rec).generation=="stale_generation")
    f.inputs.version.major=2
    f.publish()
    T.failure("unsupported_version",D.read(f.ctx))
    f.inputs.version.major=1
    f.inputs.inputs[1].isExternal="yes"
    f.publish()
    T.failure("invalid_schema",D.read(f.ctx))
    f.inputs.inputs[1].isExternal=nil
    f.inputs.paths={source=dir,build=f.ctx.build_dir}
    f.publish()
    T.failure("identity_mismatch",D.read(f.ctx))
    f.index.objects[2].jsonFile="../outside.json"
    f.publish()
    T.failure("invalid_reference",D.read(f.ctx))
    f.index.objects[2]=nil
    f.index.reply["cmakeFiles-v1"]=nil
    f.publish()
    local older=assert(D.read(f.ctx))
    local gap=assert(C.capture(f.ctx,older))
    assert(not older.capabilities.cmakeFiles and not gap.cmakeFiles and gap.coverage=="incomplete")
    assert(C.check(f.ctx,rec).generation=="changed")
    T.write(f.dir.."error-z.json","{}")
    assert(C.check(f.ctx,rec).generation=="failed")
    assert(S.load(c).latest.index.name==rec.index.name)
end)

T.group("content digest, replacement, metadata and explicit file roles",function(dir)
    local _,C=T.services()
    local f=T.synthetic(dir)
    local root=f.root
    local input=root.."/included.cmake"
    local _,r,old=f.read()
    local function compare()
        local new=assert(C.capture(f.ctx,old))
        local report=C.compare(old,new)
        old=new
        return report
    end
    T.write(root.."/ordinary.cpp","int x;")
    assert(compare().status=="unchanged_within_coverage")
    local st=uv.fs_stat(input)
    T.write(input,"# edited")
    assert(uv.fs_utime(input,st.atime.sec,st.mtime.sec))
    assert(st.size==uv.fs_stat(input).size and st.mtime.sec==uv.fs_stat(input).mtime.sec)
    assert(only(compare(),"content","cmake").path==input)
    T.write(dir.."/new",T.read(input))
    assert(uv.fs_rename(dir.."/new",input))
    local report=compare()
    assert(report.build and only(report,"replacement","cmake").replaced)
    assert(uv.fs_unlink(input))
    only(compare(),"missing","cmake")
    T.write(root.."/.project.json","{}")
    local metadata=compare()
    assert(not metadata.build and metadata.managed)
    only(metadata,"appeared","manifest")
    T.write(root.."/.project.json","{ }")
    only(compare(),"content","manifest")
    T.write(root.."/cmake/targets.cmake","#fragment")
    only(compare(),"appeared","fragment")
    T.write(root.."/cmake/targets.cmake","#new")
    only(compare(),"content","fragment")
    T.write(root.."/detail.json","{ }")
    only(compare(),"content","preset")
    T.write(root.."/CMakePresets.json","{}")
    only(compare(),"content","preset")
    T.write(root.."/CMakeLists.txt","#changed")
    assert(compare().build)
    r.cmakeFiles.inputs={{path="ordinary.cpp"}}
    local current=C.capture(f.ctx,r)
    local changed=C.compare(old,current)
    only(changed,"newly_reported","cmake")
    only(changed,"no_longer_reported","cmake")
    T.write(root.."/ordinary.cpp","int y;")
    assert(C.compare(current,C.capture(f.ctx,current)).build)
end)

T.group("no external opens, missing generated input and unreadable files",function(dir,mock)
    local _,C=T.services()
    local f=T.synthetic(dir)
    local external=dir.."/outside"
    T.write(external,"external sentinel")
    assert(uv.fs_symlink(external,f.root.."/link"))
    local extra={{path=external},{path=dir.."/fake.cmake",isCMake=true},
        {path="link"},{path="build/test/generated",isGenerated=true}}
    vim.list_extend(f.inputs.inputs,extra)
    local open=uv.fs_open
    mock(uv,"fs_open",function(path,...)
        assert(vim.startswith(path,f.root.."/") and not vim.endswith(path,"/link"))
        return open(path,...)
    end)
    local _,_,old=f.read()
    assert(old.files[external].state=="restricted" and not old.files[external].digest)
    assert(old.files[dir.."/fake.cmake"].state=="restricted")
    assert(old.files[f.root.."/link"].state=="unsafe_path")
    assert(old.files[f.ctx.build_dir.."/generated"].state=="missing")
    mock(uv,"fs_open",function(path,...)
        if vim.endswith(path,"/included.cmake") then return nil,"EACCES" end
        return open(path,...)
    end)
    local new=assert(C.capture(f.ctx,old))
    assert(C.compare(old,new).build)
    assert(new.files[f.root.."/included.cmake"].state=="unreadable")
end)

T.group("concurrent input replacement and resource bounds",function(dir,mock)
    local _,C=T.services()
    local f=T.synthetic(dir)
    local _,r=f.read()
    local read=uv.fs_read
    local changed=false
    mock(uv,"fs_read",function(...)
        local bytes=read(...)
        if bytes=="# original" then
            T.write(dir.."/other","# changed")
            assert(uv.fs_rename(dir.."/other",f.root.."/CMakeLists.txt"))
            changed=true
        end
        return bytes
    end)
    T.failure("concurrent_change",C.capture(f.ctx,r))
    assert(changed)
    T.write(f.root.."/included.cmake",string.rep("x",2097153))
    T.failure("resource_limit",C.capture(f.ctx,r))
    T.write(f.root.."/included.cmake","")
    for i=1,2049 do table.insert(r.cmakeFiles.inputs,{path="module"..i}) end
    T.failure("resource_limit",C.capture(f.ctx,r))
end)

local function standard(dir)
    local root=dir.."/standard"
    T.write(root.."/CMakeLists.txt",[[
cmake_minimum_required(VERSION 3.25)
project(First LANGUAGES CXX)
include(module.cmake)
add_subdirectory(sub)
if(EXTRA)
    include(conditional.cmake)
    add_executable(extra main.cpp)
endif()
add_executable(app main.cpp)
]])
    T.write(root.."/sub/CMakeLists.txt","project(Nested LANGUAGES CXX)")
    for _,file in ipairs({"module.cmake","conditional.cmake","tool.cmake","main.cpp"}) do
        T.write(root.."/"..file,"")
    end
    return root
end

T.group("real conditional inputs, nested projects, toolchain and explicit reconfigure",function(dir)
    local S,C=T.services()
    local root=standard(dir)
    local ctx={root=root,build_dir=dir.."/out",generator="Ninja"}
    local function run(option)
        local result=T.configure(ctx,{"-DEXTRA="..option,"-DCMAKE_TOOLCHAIN_FILE="..root.."/tool.cmake"})
        local c=assert(S.context(result))
        local evidence=assert(C.capture(ctx,result))
        assert(S.record(c,result,evidence))
        return assert(S.load(c)),evidence
    end
    local first,old=run("ON")
    assert(not first.context.preset and first.latest.graph.name=="" and #first.latest.graph.targets==2)
    for _,file in ipairs({"module.cmake","sub/CMakeLists.txt","tool.cmake","conditional.cmake"}) do
        local path=root.."/"..file
        assert(old.files[path].reported,file)
        T.write(path,T.read(path).."\n# updated")
        local report=assert(C.check(ctx,first.latest))
        assert(report.build)
        local found=false
        for _,item in ipairs(report.changes) do if item.path==path and item.kind=="content" then found=true end end
        assert(found,file)
    end
    local latest,now=run("OFF")
    assert(#latest.latest.graph.targets==1 and #latest.protected.graph.targets==2)
    assert(latest.diverged and not latest.synchronized and not now.files[root.."/conditional.cmake"])
    assert(uv.fs_stat(root.."/conditional.cmake") and not uv.fs_stat(root.."/.project.json"))
end)

T.group("real Ninja Multi-Config snapshots and unknown preset",function(dir)
    local S,C=T.services()
    local root=standard(dir)
    local ctx={root=root,build_dir=dir.."/multi",generator="Ninja Multi-Config"}
    local result=T.configure(ctx)
    local inputs=assert(C.capture(ctx,result))
    T.failure("ambiguous_configuration",S.context(result))
    local keys={}
    for _,config in ipairs(result.configurations) do
        local c=assert(S.context(result,config.name))
        local key=assert(S.key(c))
        assert(not keys[key] and S.record(c,result,inputs))
        keys[key]=true
        assert(S.load(c).latest.graph.name==config.name)
    end
    assert(vim.tbl_count(keys)>=2)
    T.failure("ambiguous_history",S.find(ctx))
end)

local function engine(dir,mock)
    local f=T.synthetic(dir)
    T.write(f.root.."/CMakePresets.json",T.presets("test"))
    vim.cmd.cd(f.root)
    local c=require("core.cmake")
    local calls={}
    mock(vim,"system",function(args,opts,cb)
        assert(opts.cwd==f.root)
        table.insert(calls,{args=args,cb=cb})
        return {}
    end)
    function f.finish(code)
        local call=calls[#calls]
        local done=false
        call.cb({code=code or 0,stdout="",stderr=""})
        vim.schedule(function() done=true end)
        assert(vim.wait(1000,function() return done end))
    end
    function f.refresh(expected,during)
        local count,status,reason=0
        local ok,stage=c.refresh_project(f.root,"test",nil,nil,function(outcome,err)
            count,status,reason=count+1,outcome,err
        end)
        assert(ok and stage=="scheduled")
        f.publish()
        if during then during() end
        f.finish(expected=="exit" and 2 or 0)
        assert(count==1 and status==(expected=="exit" and "failed" or expected),reason)
        return reason
    end
    return f,c,calls
end

T.group("ready reuse, metadata-only edit, stale continuation and drift guard",function(dir,mock)
    local S=T.services()
    local f,c,calls=engine(dir,mock)
    f.refresh("completed")
    local first=assert(S.find(f.ctx))
    assert(c.project_context().observation_storage=="recorded")
    assert(uv.fs_stat(f.ctx.build_dir.."/.cmake/api/v1/query/client-nvim-cpp/cmakeFiles-v1"))
    assert(c.use_preset("test") and #calls==1)
    T.write(f.root.."/.project.json","{}")
    assert(c.use_preset("test") and #calls==1 and c.project_context().ready)
    assert(not pcall(c.begin_mutation,f.root,"test","Add"))
    assert(#calls==1)
    c.test()
    assert(#calls==2)
    T.write(f.root.."/included.cmake","# new")
    f.finish()
    assert(not c.project_context().ready and #calls==2)
    f.refresh("completed")
    local rec=assert(S.find(f.ctx))
    assert(rec.diverged and rec.protected.index.name==first.latest.index.name)
    assert(not pcall(c.begin_mutation,f.root,"test","Import"))
    T.write(f.root.."/CMakeLists.txt","# edited")
    assert(c.use_preset("test") and not c.project_context().ready and #calls==4)
    assert(calls[4].args[2]=="--preset")
    f.publish()
    f.finish()
    assert(c.project_context().ready)
    assert(T.read(f.root.."/.project.json")=="{}")
end)

T.group("failed configure, failed discovery and configure-time input change",function(dir,mock)
    local S=T.services()
    local f,c=engine(dir,mock)
    f.refresh("completed")
    local stored=assert(S.find(f.ctx))
    assert(stored.latest.correlation=="new_inputs")
    f.refresh("exit")
    f.refresh("failed",function() T.write(f.dir.."inputs.json","{") end)
    local reason=f.refresh("failed",function() T.write(f.root.."/included.cmake","# concurrently modified") end)
    assert(reason:find("changed during configure") and not c.project_context().ready)
    assert(S.find(f.ctx).revision==stored.revision)
end)

T.group("storage failure leaves configured memory separate from disk",function(dir,mock,trace)
    local S=T.services()
    local f,c=engine(dir,mock)
    f.refresh("completed")
    local prior=S.find(f.ctx)
    local rename=uv.fs_rename
    mock(uv,"fs_rename",function(a,b)
        if b:find("cpp-observations-v1",1,true) then return nil,"EACCES" end
        return rename(a,b)
    end)
    f.refresh("completed")
    local state=c.project_context()
    assert(state.ready and state.observation_storage=="unavailable")
    assert(table.concat(trace):find("Observation not saved",1,true))
    assert(S.find(f.ctx).revision==prior.revision)
    assert(not pcall(c.begin_mutation,f.root,"test","Import"))
end)

T.group("unsafe cmakeFiles query and status redraw cannot trigger execution",function(dir,mock)
    local f,c,calls=engine(dir,mock)
    local path=f.ctx.build_dir.."/.cmake/api/v1/query/client-nvim-cpp"
    vim.fn.mkdir(path,"p")
    assert(uv.fs_symlink(f.root.."/CMakeLists.txt",path.."/cmakeFiles-v1"))
    assert(not c.refresh_project(f.root,"test") and #calls==0)
    assert(T.read(f.root.."/CMakeLists.txt")=="# original")
    assert(uv.fs_unlink(path.."/cmakeFiles-v1"))
    f.refresh("completed")
    local S,C=T.services()
    local scans=0
    local function scan() scans=scans+1 end
    mock(S,"find",scan)
    mock(C,"capture",scan)
    for _=1,30 do c.status() c.project_context() end
    assert(scans==0 and #calls==1)
end)

T.group("missing build directory and edited includes block managed writes",function(dir,mock)
    local f,c,calls=engine(dir,mock)
    f.refresh("completed")
    local old=T.read(f.root.."/included.cmake")
    T.write(f.root.."/included.cmake","# external")
    local ok,err=pcall(c.begin_mutation,f.root,"test","Change")
    assert(not ok and err:find("divergence") and #calls==1)
    T.write(f.root.."/included.cmake",old)
    assert(uv.fs_rename(f.ctx.build_dir,dir.."/old"))
    ok,err=pcall(c.begin_mutation,f.root,"test","Change")
    assert(not ok and err:find("identity_mismatch") and #calls==1)
end)

T.group("real standard engine preset switch, source changes and protected history",function(dir,mock,trace)
    local S=T.services()
    local root=standard(dir)
    local presets={version=3,configurePresets={}}
    for i,name in ipairs({"first","second"}) do
        presets.configurePresets[i]={name=name,generator="Ninja",binaryDir=root.."/build/"..name,
            cacheVariables={EXTRA=i==1 and "ON" or "OFF"}}
    end
    T.write(root.."/CMakePresets.json",vim.json.encode(presets))
    vim.cmd.cd(root)
    local engine=require("core.cmake")
    local calls=0
    mock(vim,"system",function(args,opts,cb)
        assert(args[1]=="cmake" and args[2]=="--preset" and opts.cwd==root)
        calls=calls+1
        return T.system(args,opts,cb)
    end)
    local function configure(name)
        local status
        local ok,state=engine.refresh_project(root,name,nil,nil,function(s) status=s end)
        assert(ok and state=="scheduled")
        assert(vim.wait(30000,function() return status~=nil end))
        assert(status=="completed" and engine.project_context().observation_storage=="recorded",
            table.concat(trace,"\n"))
        return assert(S.find({root=root,build_dir=root.."/build/"..name,preset=name}))
    end
    local original=configure("first")
    assert(#original.latest.graph.targets==2)
    T.write(root.."/main.cpp","int main(){}")
    assert(engine.use_preset("first") and calls==1)
    T.write(root.."/module.cmake","# changed")
    assert(engine.use_preset("first") and calls==2)
    assert(vim.wait(30000,function() return not engine.project_context().busy end))
    local next_record=assert(S.find(original.context))
    assert(next_record.diverged and next_record.protected.index.name==original.latest.index.name)
    local second=configure("second")
    assert(#second.latest.graph.targets==1 and not second.synchronized and calls==3)
    assert(not uv.fs_stat(root.."/.project.json") and engine.project_context().preset=="second")
end)

T.finish(12)
