local T=dofile("tools/test-ownership-env.lua")
local uv,api,base=vim.uv,vim.api,vim.uv.cwd()
local function child(h,root,lib,extra)
    T.write(root.."/CMakePresets.json",T.read(h.root.."/CMakePresets.json"))
    T.write(root.."/CMakeLists.txt","cmake_minimum_required(VERSION 3.25)\nproject("..lib
        .."Project LANGUAGES CXX)\nset(CMAKE_CXX_EXTENSIONS OFF)\nadd_library("..lib.." STATIC lib.cpp)\n"..(extra or ""))
    if extra and extra:find("task.cpp") then T.write(root.."/task.cpp","int main(){}\n") end
    T.write(root.."/lib.cpp","int "..lib.."(){return 21;}\n")
    return root
end

local function standalone(h,path,mock)
    local process,confirm=vim.system,vim.fn.confirm
    mock(vim.fn,"confirm",function(msg,buttons,default)
        if uv.cwd()==path then
            assert(default==1 and msg:find(path,1,true))
            return 2
        end
        return confirm(msg,buttons,default)
    end)
    mock(vim,"system",function(args,opts,cb)
        if opts.cwd==path then
            assert(args[1]=="cmake" and args[2]=="--preset")
            return T.system(args,opts,cb)
        end
        return process(args,opts,cb)
    end)
    vim.cmd.cd(path)
    local result
    h.c.refresh_project(path,h.preset,nil,nil,function(status) result=status end)
    assert(vim.wait(20000,function() return result end) and result=="completed",h.logs())
    assert(h.c.project_context().root==path)
    vim.cmd.cd(h.root)
end

local function work(dir,mock,trace,extra,standard)
    local h=T.work(dir,mock,trace,"",standard)
    h.sp=require("core.project.subprojects")
    h.j=require("core.project.journal")
    h.src=child(h,dir.."/original","part",extra)
    standalone(h,h.src,mock)
    h.configure()
    if not standard then h.accept() end
    h.opts={mode="copy",source=h.src,path="one",links=standard and {} or {{parent="Sample",library="part"}}}
    function h.plan(opts) return assert(h.sp.prepare(opts or h.opts)) end
    function h.apply(plan,want,choice)
        local n,status,why,metrics=0
        h.sp.decide(plan,choice~=false,function(s,reason,m)
            n,status,why,metrics=n+1,s,reason,m
        end)
        assert(vim.wait(25000,function() return status~=nil end))
        assert(n==1 and status==want,tostring(status).." "..tostring(why).." "..h.logs())
        return why,metrics
    end
    return h
end

local function run(args,cwd)
    local r=T.system(args,{cwd=cwd,text=true}):wait(30000)
    assert(r.code==0,r.stderr..r.stdout)
    return r.stdout
end

T.group("subprojects imported symbol builds links and runs under explicit review",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    local files=T.read(h.src.."/CMakeLists.txt")
    T.write(h.src.."/binary.dat","a\0b")
    T.write(h.src.."/.git/HEAD","fixture")
    T.write(h.root.."/main.cpp",'#include <cstdio>\nint part(); int main(){std::printf("%d\\n",part());}\n')
    local plan=h.plan()
    assert(h.plan().fingerprint==plan.fingerprint)
    plan=h.plan()
    local ui=require("core.project.subproject_ui")
    local start=uv.hrtime()
    ui.preview(plan)
    local uiTime=(uv.hrtime()-start)/1e6
    vim.fn.maparg("q","n",false,true).callback()
    plan=h.plan()
    local _,metrics=h.apply(plan,"committed_review_required")
    metrics.ui=uiTime
    metrics.files=#plan.inventory.files
    metrics.bytes=plan.inventory.bytes
    print("COMPOSITION small",vim.json.encode(metrics))
    assert(T.read(h.cmake)==h.original..plan.hook and T.read(h.src.."/CMakeLists.txt")==files)
    assert(T.read(h.root.."/one/binary.dat")=="a\0b" and not uv.fs_stat(h.root.."/one/.git"))
    assert(not h.request().approved)
    h.accept()
    assert(h.synced().targets.part.state=="External")
    h.add("ordinary")
    assert(uv.fs_stat(h.root.."/ordinary.hpp") and h.synced().targets.part.state=="External",h.logs())
    run({"cmake","--build","--preset",h.preset},h.root)
    assert(run({h.ctx.build_dir.."/Sample"},h.root)=="21\n")
end)
local function refused(h,opts,reason)
    local plan,err=h.sp.prepare(opts)
    assert(not plan and err:find(reason,1,true),tostring(err))
end

T.group("subprojects nested standalone identities and parent ownership remain separate",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    local path=child(h,h.root.."/nested","nestedLib")
    standalone(h,path,mock)
    local childEvidence=assert(h.sp.inspect(path,h.preset))
    local presets=T.read(path.."/CMakePresets.json")
    local plan=h.plan({mode="nested",path="nested"})
    assert(plan.child.context.rootIdentity~=plan.context.rootIdentity)
    h.apply(plan,"committed_review_required")
    h.accept()
    assert(h.synced().targets.nestedLib.state=="External")
    run({"cmake","--build","--preset",h.preset},path)
    run({"cmake","--build","--preset",h.preset},h.root)
    assert(uv.fs_stat(childEvidence.context.build_dir.."/libnestedLib.a"))
    assert(uv.fs_stat(h.ctx.build_dir.."/"..plan.entry.binary.."/libnestedLib.a"))
    assert(T.read(path.."/CMakePresets.json")==presets and assert(h.sp.inspect(path,h.preset)).revision==childEvidence.revision)
end)

T.group("subprojects multiple library registrations and reviewed logical detachment",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    local one=h.plan()
    h.apply(one,"committed_review_required")
    h.accept()
    local two=child(h,h.root.."/two","other")
    standalone(h,two,mock)
    local second=h.plan({mode="nested",path="two",links={{parent="Sample",library="other"}}})
    assert(one.entry.binary~=second.entry.binary)
    h.apply(second,"committed_review_required")
    h.accept()
    T.write(h.root.."/main.cpp",'#include <cstdio>\nint part(),other(); int main(){std::printf("%d\\n",part()+other());}\n')
    run({"cmake","--build","--preset",h.preset},h.root)
    assert(run({h.ctx.build_dir.."/Sample"},h.root)=="42\n")
    refused(h,{mode="detach",path="one"},"Explicitly include")
    T.write(h.root.."/main.cpp",'#include <cstdio>\nint other(); int main(){std::printf("%d\\n",other());}\n')
    local start=uv.hrtime()
    h.apply(h.plan({mode="detach",path="one",removeLinks=true}),"committed_review_required")
    print("DETACH small ms",(uv.hrtime()-start)/1e6)
    h.accept()
    local v=h.synced()
    assert(not v.targets.part and v.targets.other.state=="External" and #v.composition.children==1)
    assert(T.read(h.root.."/one/lib.cpp")==T.read(h.src.."/lib.cpp"))
    run({"cmake","--build","--preset",h.preset},h.root)
    assert(run({h.ctx.build_dir.."/Sample"},h.root)=="21\n")
    standalone(h,h.root.."/one",mock)
end)

T.group("subprojects managed child copy keeps metadata without private approval",function(dir,mock,trace)
    local h=work(dir,mock,trace,nil,true)
    local m=require("core.project.model").new({name="Worker",standard=20})
    local files,dirs=require("core.project.generator").plan(m)
    local src=dir.."/Worker"
    assert(require("core.project.transactions").create(src,files,dirs))
    standalone(h,src,mock)
    vim.cmd.cd(src)
    local v=h.request()
    T.ok(h.o.decide(v,"approve"))
    vim.cmd.cd(h.root)
    local p=h.plan({mode="copy",source=src,path="worker"})
    assert(p.child.approval)
    h.apply(p,"completed")
    local dest=h.root.."/worker"
    assert(T.read(dest.."/.project.json")==files[".project.json"] and not vim.uv.fs_stat(h.manifest))
    standalone(h,dest,mock)
    local copied=assert(h.sp.inspect(dest,h.preset))
    assert(not copied.approval and copied.context.rootIdentity~=p.sourceIdentity)
    assert(assert(h.sp.inspect(src,h.preset)).approval==p.child.approval)
end)

T.group("subprojects namespace binary overlap and path refusals",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    local G=require("core.project.subproject_registry")
    local old=T.read(h.path())
    refused(h,{mode="copy",path="one",source=h.root},"Overlapping")
    refused(h,{mode="nested",path="../test"},"Unsafe child")
    refused(h,{mode="nested",path="one",source=h.src},"Nested child")
    assert(uv.fs_symlink(h.src,h.root.."/alias"))
    refused(h,{mode="nested",path="alias"},"unsafe")
    local collision=child(h,h.root.."/collision","Sample")
    standalone(h,collision,mock)
    refused(h,{mode="nested",path="collision"},"Target collision")
    refused(h,{mode="copy",source=h.src,path="one",links={{parent="Sample",library="Missing"}}},"leaf static")
    local bin=h.ctx.build_dir.."/ide-children"
    assert(uv.fs_symlink(h.src,bin))
    refused(h,h.opts,"unsafe or noncanonical")
    assert(uv.fs_unlink(bin) and not uv.fs_stat(h.src.."/"..G.entry("one","copy").id))
    vim.fn.mkdir(h.ctx.build_dir.."/"..G.entry("one","copy").binary,"p")
    refused(h,h.opts,"binary directory collision")
    assert(T.read(h.path())==old and T.read(h.cmake)==h.original)
end)

T.group("subprojects closed canonical registry and overlap validation",function()
    local G=require("core.project.subproject_registry")
    local a=G.entry("libs/x","copy",{{parent="Host",library="Static"}})
    local reg={schema=1,children={a}}
    local data,code=G.render(reg)
    assert(data==G.render(vim.json.decode(data)) and code:find('add_subdirectory("libs/x" "',1,true))
    local function bad(expected)
        local ok,e=pcall(G.render,reg)
        assert(not ok and e:find(expected,1,true),tostring(e))
    end
    reg.children[2]=a
    bad("Duplicate")
    reg.children[2]=G.entry("libs/x/more","nested")
    bad("Overlapping")
    reg.children[2]=G.entry("independent","nested")
    reg.children[2].binary=a.binary
    bad("invalid registration")
    reg.children[2]=nil
    a.trust=true
    bad("Unexpected integration fields")
    a.trust=nil
    a.links[1].library="bad;name"
    bad("Invalid or duplicate")
end)

local function intact(h)
    assert(T.read(h.cmake)==h.original and not uv.fs_stat(h.root.."/cmake/subprojects.json")
        and not uv.fs_stat(h.root.."/one") and not h.j.pending(h.src) and not h.j.pending(h.root))
end

T.group("subprojects cancellation and duplicate decision are inert",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    local before=h.calls
    local p=h.plan()
    h.apply(p,"cancelled",false)
    assert(h.apply(p,"stale"):find("Superseded"))
    local old=h.plan()
    local new=h.plan()
    assert(h.apply(old,"stale"):find("Superseded"))
    h.apply(new,"cancelled",false)
    assert(h.calls==before)
    intact(h)
end)

T.group("subprojects protected buffers workspace and changed preview rejection",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    local p=h.plan()
    local config=require("core.project.configuration")
    local env=config.environment
    mock(config,"environment",function() return "different" end)
    assert(h.apply(p,"stale"):find("environment changed"))
    mock(config,"environment",env)
    p=h.plan()
    p.files[1].content="forged"
    assert(h.apply(p,"stale"):find("Stale"))
    p=h.plan()
    vim.cmd.cd(h.src)
    assert(h.apply(p,"stale"):find("Stale"))
    vim.cmd.cd(h.root)
    p=h.plan()
    vim.cmd.edit(h.src.."/lib.cpp")
    api.nvim_buf_set_lines(0,0,1,false,{"unsaved"})
    local why=h.apply(p,"stale")
    assert(why:find("modified") and vim.bo.modified and not T.read(h.src.."/lib.cpp"):find("unsaved"),why)
    intact(h)
end)

T.group("subprojects source and parent drift during review or operation start",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    local p=h.plan()
    T.write(h.src.."/new.cpp","file")
    assert(h.apply(p,"stale"):find("inventory"))
    p=h.plan()
    local hit=false
    local start=h.c.begin_integration
    mock(h.c,"begin_integration",function(...)
        local op=start(...)
        hit=true
        T.write(h.cmake,h.original.."# concurrent\n")
        return op
    end)
    assert(h.apply(p,"stale"):find("Configuration changed") and hit)
    assert(T.read(h.cmake)==h.original.."# concurrent\n" and not uv.fs_stat(h.root.."/one"))
end)

T.group("subprojects missing unsupported and stale standalone evidence",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    local path=child(h,dir.."/new","extra")
    local calls=h.calls
    local v,why=h.sp.inspect(path,h.preset)
    assert(not v and (why:find("configure") or why:find("missing")),why)
    local presets=T.read(path.."/CMakePresets.json")
    T.write(path.."/CMakePresets.json",presets:gsub("Ninja","Ninja Multi-Config"))
    v,why=h.sp.inspect(path,h.preset)
    assert(not v and why:find("single%-config"),why)
    T.write(h.src.."/CMakeLists.txt","# stale")
    refused(h,h.opts,"Stale standalone")
    assert(h.calls==calls)
    intact(h)
end)

T.group("subprojects exact snapshot and outstanding participant reservations",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    local p=h.plan()
    local j=h.j.start(h.src,"managed",{})
    assert(h.apply(p,"stale"):find("reserved"))
    local ok,err=pcall(h.j.compound,h.root,p.roots,{},nil)
    assert(not ok and err:find("reserved") and h.j.pending(h.src) and not h.j.pending(h.root))
    h.j.finish(j,"rolled_back")
    p=h.plan()
    local f=T.file(p.child.context)
    T.write(f,T.read(f))
    assert(h.apply(p,"stale"):find("revision changed"))
    intact(h)
end)

T.group("subprojects journal failure precedes every source write",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    local p=h.plan()
    local hit=false
    local io=require("core.project.observation_io")
    local replace=io.replace
    mock(io,"replace",function(folder,name,...)
        if name=="journal.json" then hit=true error("journal injection") end
        return replace(folder,name,...)
    end)
    assert(h.apply(p,"journal_failed"):find("journal injection") and hit)
    intact(h)
end)

T.group("subprojects copy failure rolls back only verified entries",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    local p=h.plan()
    local hit=false
    local open=uv.fs_open
    mock(uv,"fs_open",function(path,flags,...)
        if flags=="wx" and path==p.destination.."/lib.cpp" then hit=true return nil,"copy injection" end
        return open(path,flags,...)
    end)
    assert(h.apply(p,"copy_rolled_back"):find("copy injection") and hit)
    intact(h)
end)

T.group("subprojects failed root replacement restores registry and copy",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    local p=h.plan()
    local rename,hit=uv.fs_rename,false
    mock(uv,"fs_rename",function(from,to)
        if to==h.cmake then hit=true return nil,"root injection" end
        return rename(from,to)
    end)
    local err=h.apply(p,"write_rolled_back")
    assert(hit and err:find("root injection"),err)
    intact(h)
end)

T.group("subprojects collision created at operation start is preserved",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    local p=h.plan()
    local start=h.c.begin_integration
    mock(h.c,"begin_integration",function(...)
        local op=start(...)
        T.write(p.destination.."/local","other")
        return op
    end)
    assert(h.apply(p,"stale"):find("Destination collision"))
    assert(T.read(p.destination.."/local")=="other" and T.read(h.cmake)==h.original)
end)

T.group("subprojects configure failure restores bytes and original approval",function(dir,mock,trace)
    local h=work(dir,mock,trace,'if(NOT PROJECT_IS_TOP_LEVEL)\nmessage(FATAL_ERROR "FAIL_CHILD")\nendif()\n')
    local old=T.read(h.path())
    local err=h.apply(h.plan(),"probe_rolled_back")
    assert(err:find("FAIL_CHILD") and T.read(h.path())==old,err)
    intact(h)
end)

T.group("subprojects configure success with parent effect or conditional child refused",function(dir,mock,trace)
    local h=work(dir,mock,trace,'if(NOT PROJECT_IS_TOP_LEVEL)\ntarget_compile_definitions(Sample PRIVATE ALTERED=1)\nendif()\n')
    assert(h.apply(h.plan(),"probe_rolled_back"):find("parent target missing or changed"))
    intact(h)
    h.configure()
    h.accept()
    T.write(h.src.."/CMakeLists.txt","cmake_minimum_required(VERSION 3.25)\nproject(Child LANGUAGES CXX)\n"
        .."if(PROJECT_IS_TOP_LEVEL)\nadd_library(part STATIC lib.cpp)\nendif()\n")
    standalone(h,h.src,mock)
    h.opts.links={}
    assert(h.apply(h.plan(),"probe_rolled_back"):find("child target missing or changed"))
    intact(h)
end)

T.group("subprojects copied content changed during probe requires manual recovery",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    local p=h.plan()
    local file=p.destination.."/lib.cpp"
    h.before=function() T.write(file,"external") end
    local err=h.apply(p,"recovery_required")
    assert(err:find("ProjectRecover") and h.j.pending(h.root) and T.read(file)=="external",err)
    local v=assert(h.j.inspect(h.root))
    assert(not v.safe and v.files["one/lib.cpp"].status=="conflict")
    local ok,why=h.j.recover(v,true)
    assert(not ok and why:find("Conflicting") and T.read(file)=="external")
end)

T.group("subprojects postcommit refresh failure retains source blocks stale approval",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    local p=h.plan()
    local prior=T.read(h.path())
    local hit=false
    local sys=vim.system
    mock(vim,"system",function(args,opts,cb)
        if cb then
            hit=true
            vim.schedule(function() cb({code=1,stdout="",stderr="refresh injection"}) end)
            return {}
        end
        return sys(args,opts,cb)
    end)
    h.apply(p,"committed_refresh_failed")
    assert(hit and T.read(h.cmake)==h.original..p.hook and T.read(h.path())==prior)
    local ok,why=pcall(h.c.begin_mutation,h.root,h.preset,"guard")
    assert(not ok and (tostring(why):find("Ownership") or tostring(why):find("Integration")),tostring(why))
end)

T.group("subprojects observation and ownership persistence stay distinct",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    local p=h.plan()
    local prior=T.read(h.path())
    local save,called=h.s.record,false
    mock(h.s,"record",function() called=true return nil,{message="observation injection",code="io"} end)
    h.apply(p,"committed_observation_failed")
    assert(called and T.read(h.cmake)==h.original..p.hook and T.read(h.path())==prior)
    mock(h.s,"record",save)
    h.configure()
    local hit=false
    mock(h.store,"save",function() hit=true error("decision injection") end)
    local ok,why=h.o.decide(h.request(),"approve")
    assert(not ok and why and hit and not h.request().approved and T.read(h.path())==prior)
end)

local function interrupt(dir,p)
    local file=dir.."/interrupt.lua"
    T.write(file,[[package.path=vim.uv.cwd().."/lua/?.lua;"..package.path
local f=assert(io.open(arg[1],"rb"))
local p=vim.json.decode(f:read("*a"))
f:close()
local tx=require("core.project.transactions")
local _,kind,why=tx.compose(p,{},function() end,function()
    vim.uv.kill(vim.uv.os_getpid(),9)
end,{})
error(tostring(kind).." "..tostring(why))
]])
    T.write(dir.."/fixture.json",vim.json.encode(p))
    local r=T.system({"nvim","--headless","-u","NONE","-i","NONE","-n","--noplugin","-l",file,dir.."/fixture.json"},
        {text=true,cwd=base}):wait(15000)
    assert(r.signal==9,r.stderr)
end

T.group("subprojects interrupted parent copy recovers receipts and preserves unrelated bytes",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    local p=h.plan()
    interrupt(dir,p)
    assert(h.j.pending(h.src) and h.j.pending(p.destination))
    local hold=assert(h.j.inspect(h.src))
    assert(not hold.safe and hold.live)
    local v=assert(h.j.inspect(h.root))
    assert(v.safe and v.stage=="probe" and not v.committed and v.files["one/lib.cpp"].status=="written")
    local ok,reason=h.j.recover(v,false)
    assert(not ok and reason=="Cancelled" and T.read(h.cmake)==h.original..p.hook)
    T.write(p.destination.."/local","external")
    local calls=h.calls
    assert(h.j.recover(v,true))
    assert(h.calls==calls and T.read(h.cmake)==h.original and not uv.fs_stat(p.destination.."/lib.cpp")
        and T.read(p.destination.."/local")=="external" and not h.j.pending(h.src)
        and not h.j.pending(p.destination) and not h.j.pending(h.root))
end)

T.group("subprojects interrupted detach restores exact link and registry bytes",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    h.apply(h.plan(),"committed_review_required")
    h.accept()
    local p=h.plan({mode="detach",path="one",removeLinks=true})
    interrupt(dir,p)
    local v=assert(h.j.inspect(h.root))
    assert(v.safe and v.stage=="probe" and v.files[p.files[1].path].status=="written")
    assert(h.j.recover(v,true))
    for _,e in ipairs(p.files) do assert(T.read(h.root.."/"..e.path)==e.original) end
    assert(T.read(p.source.."/lib.cpp")==T.read(h.src.."/lib.cpp") and not h.j.pending(p.source))
end)

local function key(k)
    local m=vim.fn.maparg(k,"n",false,true)
    assert(m.buffer==1 and m.callback,k)
    return m.callback
end
local function shown()
    return table.concat(api.nvim_buf_get_lines(0,0,-1,false),"\n")
end

T.group("subprojects native command mapping focus stale form and explicit review",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    h.manager.setup()
    assert(vim.fn.exists(":ProjectSubprojects")==2 and vim.fn.exists(":ProjectSync")==2)
    assert(vim.fn.maparg("<leader>jS","n",false,true).desc=="Manage CMake Subprojects")
    for _,k in ipairs({"js","jA","ja"}) do assert(vim.fn.maparg("<leader>"..k,"n")~="") end
    local parent=api.nvim_get_current_win()
    local calls=h.calls
    local options={mode="copy",source=h.src,path="one",childPreset=h.preset,link=true,parent="Sample",library="part"}
    local function open()
        vim.cmd.ProjectSubprojects()
        assert(h.form.title=="CMake Subprojects")
        h.form.on_change(options)
        assert(table.concat(h.form.preview(options)):find("Sample →",1,true) or
            table.concat(h.form.preview(options)):find("Sample   →   part",1,true))
        assert(not h.form.validate(options))
        return h.form
    end
    local expired=open()
    local now=open()
    expired.on_submit()
    assert(h.logs():find("Stale form"))
    now.on_cancel()
    assert(api.nvim_get_current_win()==parent and h.calls==calls)
    local plan=h.plan()
    require("core.project.subproject_ui").preview(plan)
    assert(shown():find("part  STATIC_LIBRARY"))
    assert(shown():find("target_link_libraries(Sample PRIVATE part)",1,true) and shown():find("Exact suffix"))
    key("q")()
    assert(h.calls==calls and api.nvim_get_current_win()==parent)
    intact(h)
    local reviews=0
    mock(require("core.project.synchronization"),"open",function() reviews=reviews+1 end)
    h.choice=2
    open().on_submit()
    assert(vim.wait(15000,function() return h.logs():find("Changes applied") end),h.logs())
    assert(reviews==0 and api.nvim_get_current_win()==parent)
    assert(not h.request().approved and h.c.project_context().target=="all")
end)

T.group("subprojects large configured child inventory and paged preview costs",function(dir,mock,trace)
    local lines={}
    for i=1,100 do lines[i]=("add_library(unit%d STATIC lib.cpp)"):format(i) end
    local h=work(dir,mock,trace,table.concat(lines,"\n").."\n")
    for i=1,48 do T.write(h.src.."/data/"..i,string.rep("x",4096)) end
    local p=h.plan()
    local ui=require("core.project.subproject_ui")
    local t=uv.hrtime()
    ui.preview(p)
    local pageTime=(uv.hrtime()-t)/1e6
    assert(shown():find("Page 1/") and #api.nvim_buf_get_lines(0,0,-1,false)<=61)
    key("]")()
    assert(shown():find("Page 2/"))
    key("<Esc>")()
    assert(h.apply(p,"stale"):find("Superseded"))
    p=h.plan()
    local _,metrics=h.apply(p,"committed_review_required")
    metrics.ui=pageTime
    metrics.files=#p.inventory.files
    metrics.bytes=p.inventory.bytes
    metrics.targets=#p.child.targets
    h.accept()
    local start=uv.hrtime()
    h.apply(h.plan({mode="detach",path="one",removeLinks=true}),"committed_review_required")
    metrics.detach=(uv.hrtime()-start)/1e6
    print("COMPOSITION large",vim.json.encode(metrics))
    assert(metrics.targets==101 and uv.fs_stat(h.root.."/one/data/48"))
end)

T.group("subprojects failed detachment probe and external reference refusal",function(dir,mock,trace)
    local h=work(dir,mock,trace,nil,true)
    h.apply(h.plan(),"completed")
    local detach={mode="detach",path="one"}
    local p=h.plan(detach)
    local process=vim.system
    local hit=false
    mock(vim,"system",function(args,opts,cb)
        if not cb and vim.tbl_contains(args,"-B") then
            hit=true
            return {wait=function() return {code=1,stderr="detach injection"} end}
        end
        return process(args,opts,cb)
    end)
    assert(h.apply(p,"probe_rolled_back"):find("detach injection") and hit)
    for _,e in ipairs(p.files) do assert(T.read(h.root.."/"..e.path)==e.original) end
    local root=h.original.."target_link_libraries(Sample PRIVATE part)\n"
        ..require("core.project.subproject_registry").hook
    T.write(h.cmake,root)
    h.configure()
    refused(h,detach,"External reference")
    assert(T.read(h.cmake)==root and T.read(p.destination.."/lib.cpp")==T.read(h.src.."/lib.cpp"))
end)

T.group("subprojects malformed metadata recursive child and ambiguous evidence refusal",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    local G=require("core.project.subproject_registry")
    local data,code=G.render({schema=1,children={}})
    T.write(h.src.."/cmake/subprojects.json",data)
    T.write(h.src.."/cmake/subprojects.cmake",code)
    standalone(h,h.src,mock)
    refused(h,h.opts,"Recursive integration")
    local old=T.read(h.path())
    T.write(h.root.."/cmake/subprojects.json",data)
    T.write(h.root.."/cmake/subprojects.cmake",code.."# external")
    local invalid,why=h.sp.inspect(h.root,h.preset,true)
    assert(not invalid and why:find("Changed or unsupported") and T.read(h.path())==old)
    local t={name="a",id="one"}
    local ok,err=pcall(require("core.project.subproject_graph").index,{targets={t,t},abstractTargets={}})
    assert(not ok and err:find("Ambiguous target") and T.read(h.cmake)==h.original)
end)

T.group("subprojects missing capability and unverified relationship block integration",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    local plan=require("core.project.subproject_plan")
    local inspect=plan.inspect
    local issue="capability"
    mock(plan,"inspect",function(...)
        local v,e,peers=inspect(...)
        if issue=="capability" then v.capabilities.linkLibraries=false
        else v.targets[1].issues.unresolved_relationship=true end
        return v,e,peers
    end)
    refused(h,h.opts,"Missing input or direct")
    issue="relationship"
    refused(h,h.opts,"Unresolved target relationship")
    intact(h)
end)

T.group("subprojects selected child launch prevents detachment",function(dir,mock,trace)
    local h=work(dir,mock,trace,"add_executable(Tool task.cpp)\n",true)
    h.apply(h.plan(),"completed")
    local c=h.c.project_context
    mock(h.c,"project_context",function()
        local v=c()
        v.launch="Tool"
        return v
    end)
    refused(h,{mode="detach",path="one"},"Select a retained")
    assert(T.read(h.root.."/one/task.cpp")==T.read(h.src.."/task.cpp"))
end)

T.group("subprojects unexpected destination entry stays outside rollback",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    local p=h.plan()
    local path=p.destination.."/.git/new"
    h.before=function() T.write(path,"unrecognized") end
    assert(h.apply(p,"probe_rolled_back"):find("Unexpected destination"))
    assert(T.read(path)=="unrecognized" and not uv.fs_stat(p.destination.."/lib.cpp")
        and T.read(h.cmake)==h.original)
end)

T.finish(29)
