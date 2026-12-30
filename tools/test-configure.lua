-- Real processes only for explicitly created, disposable drivers/projects.
local T=dofile("tools/test-env.lua")
local uv=vim.uv
local function key(k) assert(vim.fn.maparg(k,"n",false,true).callback,k)() end
local function wait(fn) assert(vim.wait(25000,fn,15),"Timed out") end
local function program(path,body)
    T.write(path,"#!/bin/sh\n"..body.."\n")
    assert(uv.fs_chmod(path,448))
    return path
end
local function sample(x,y)
    local function driver(path) return path and {id="GNU",version="16.2.0",path=path} end
    return {ready=true,settings={},cache={},last_discovery={compilers={CXX=driver(x),C=driver(y)}}}
end
local function bind(p,force)
    return require("core.project.compiler_identity").bind(p,{targets={{sources={
        {absolutePath="x.c",compileGroupIndex=0},{absolutePath="x.cpp",compileGroupIndex=1},
        {absolutePath="x.h"}},compileGroups={{language="C"},{language="CXX"}}}}},function() return true end,force)
end
T.group("CI-ID01 CI-ID04 generic evidence, collision, noise, wrappers and novel names",function(root)
    local I=require("core.project.compiler_identity")
    local x=program(root.."/ftlc","echo 'ftlc 0.4.26 (x64-linux)'")
    local p=sample(x,x)
    assert(bind(p).main.label=="ftlc")
    p.grants=I.selection(x)
    bind(p)
    wait(function() return p.compiler=="FTLC 0.4.26" end)
    assert(p.drivers.CXX.versionID=="16.2.0" and p.last_discovery.compilers.C.id=="GNU")
    for _,id in ipairs({"River Forge","Vortex","alt"..uv.hrtime()}) do
        local r=I.parse(id:gsub(" ",""),"","noise\r\n\27]0;hidden\7\27[31m"..id.." version 4.12.9-rc1+b\27[0m\r\n",0)
        assert(r and r.version=="4.12.9-rc1+b")
    end
    for _,s in ipairs({"x 2025.08.20","x 10.4 compatible","x target x86_64","error: x 2.4","x 3.2\nx 2.3",
        "x 4.5%{execute}","x 4.5\255","lib 2.5","x 1.0"..string.rep("!",20000)}) do
        local r=I.parse("x",s,"",0)
        assert(not r or not r.version,s:sub(1,50))
    end
    assert(not I.parse("x","x 2.0","",1))
    assert(I.parse("aarch64-velvet-9","velvet version 9.3","",0).version=="9.3")
end)

T.group("CI-ID02 CI-ID03 CI-ID08 mixed languages, actual forwarding driver and launcher",function(root,m)
    local I=require("core.project.compiler_identity")
    local wrap=program(root.."/forward",'exec /usr/bin/g++ "$@"')
    local launcher=program(root.."/launch",'echo launched >> "'..root..'/trace"\nexec "$@"')
    local p=sample(wrap,"/usr/bin/clang")
    p.cache.CMAKE_CXX_COMPILER_LAUNCHER=launcher
    p.grants=I.selection(wrap)
    bind(p)
    wait(function() return p.drivers.CXX.reported and p.drivers.C.version end)
    assert(I.get(p.drivers,"x.c").name=="Clang" and I.get(p.drivers,"x.cpp").label=="forward")
    assert(I.get(p.drivers,"x.h").label=="Mixed" and p.drivers.CXX.launcher==launcher)
    T.write(root.."/main.cpp","int main(){return 0;}")
    assert(T.system({launcher,wrap,"main.cpp","-o","app"},{cwd=root}):wait().code==0)
    assert(T.system({root.."/app"},{cwd=root}):wait().code==0 and T.read(root.."/trace")=="launched\n")
    for _,tool in ipairs({"/usr/bin/cc","/usr/bin/c++"}) do
        local q=sample(nil,tool)
        q.grants=I.selection(tool)
        bind(q)
        wait(function() return q.drivers.C.version end)
    end
end)
T.group("CI-ID05 CI-ID06 CI-ID07 trust, deduplication, freshness, abort, overflow and timeout",function(root,m)
    local I=require("core.project.compiler_identity")
    local file=root.."/star $(touch injected)"
    local count=root.."/calls"
    program(file,'echo a >> "'..count..'"\nsleep .1\necho something')
    local p=sample(file,file)
    for _=1,5 do bind(p) end
    assert(not uv.fs_stat(count))
    p.grants=I.selection(file)
    for _=1,10 do bind(p) end
    vim.wait(400)
    bind(p)
    assert(T.read(count)=="a\n" and not uv.fs_stat(root.."/injected"))
    bind(p,true)
    vim.wait(380)
    assert(T.read(count)=="a\na\n")
    local path=root.."/stone"
    local tool=program(root.."/a","echo stone 1.2")
    assert(uv.fs_symlink(tool,path))
    local q=sample(path)
    q.grants=I.selection(path)
    bind(q)
    wait(function() return q.compiler=="Stone 1.2" end)
    assert(uv.fs_unlink(path))
    assert(uv.fs_symlink(program(root.."/b","echo stone 3.4"),path))
    assert(bind(q).main.label=="stone")
    q.grants=I.selection(path) bind(q)
    wait(function() return q.compiler=="Stone 3.4" end)
    program(root.."/b","echo stone 5.5")
    assert(bind(q).main.label=="stone")
    assert(uv.fs_unlink(path))
    assert(bind(q).main.label=="stone")
    local handles={}
    local spawn=uv.spawn
    m(uv,"spawn",function(...)
        local h,pid=spawn(...)
        handles[#handles+1]=h
        assert(vim.iter(handles):filter(function(a) return not a:is_closing() end):fold(0,function(n) return n+1 end)<=2)
        return h,pid
    end)
    for i,body in ipairs({"sleep 10","kill -9 $$","yes junk","exit 7","sleep .1; echo swift5 4.1"}) do
        local exe=program(root.."/swift"..i,body)
        local a=sample(exe)
        a.grants=I.selection(exe) bind(a)
        if i==5 then a.ready=false q=a end
    end
    vim.wait(1900)
    assert(#handles==4 and q.compiler=="swift5",#handles) -- fifth was revoked before launch
    for _,h in ipairs(handles) do assert(h:is_closing()) end
    local stuck=sample(program(root.."/wait","sleep 20"))
    stuck.grants=I.selection(root.."/wait") bind(stuck)
    I.cancel() vim.wait(200)
    assert(handles[#handles]:is_closing())
end)

local function fixture(root,m,body)
    T.write(root.."/CMakeLists.txt",[[cmake_minimum_required(VERSION 3.25)
project(Proof LANGUAGES CXX)
message(STATUS "stream one")
message("stream two")
add_executable(app main.cpp)
enable_testing()
add_test(NAME unit COMMAND app)
]]..(body or ""))
    T.write(root.."/main.cpp","int main(){return 0;}\n")
    local preset={version=6,configurePresets={{name="proof",generator="Ninja",binaryDir="${sourceDir}/tree x",
        cacheVariables={PERSIST="on",CMAKE_BUILD_TYPE="Debug"}}}}
    T.write(root.."/CMakePresets.json",vim.json.encode(preset))
    local calls={}
    m(vim,"system",function(args,...)
        calls[#calls+1]=args
        return T.system(args,...)
    end)
    local c=require("core.cmake")
    local p
    c.use_preset("proof",false,function(v) p=v end)
    wait(function() return not c.project_context().busy end)
    assert(p and p.ready)
    return c,p,calls
end
T.group("CFG01 CFG02 UI01 UI02 UI03 exact Fresh and Cancel, both streams, history and F4 draft",function(root,m)
    local c,p,calls=fixture(root,m)
    local log=require("core.configure_output")
    local text=log.text(log.latest(p))
    assert(text:find("stream one") and text:find("stream two"))
    local cache=p.dir.."/CMakeCache.txt"
    local original=T.read(root.."/CMakePresets.json")
    T.write(cache,T.read(cache).."\nSENTINEL:STRING=yes\n")
    T.write(p.dir.."/CMakeFiles/delete-me","reset")
    T.write(p.dir.."/keep","kept") T.write(root.."/other/keep","kept")
    c.configure() wait(function() return not p.busy end)
    local before=T.read(cache)
    assert(before:find("SENTINEL"))
    local n=#calls
    c.select_preset()
    key("o") key("q") key("r") key("<CR>")
    assert(T.read(cache)==before and #calls==n and p.ready)
    key("r") key("<Tab>")
    local dispatch=vim.fn.maparg("<CR>","n",false,true).callback
    dispatch() dispatch()
    assert(#calls==n+1 and not p.ready and p.busy)
    wait(function() return not p.busy end)
    local a=log.latest(p)
    assert(a.fresh and a.state=="Exit 0" and p.ready,a.reason)
    assert(vim.deep_equal(calls[#calls],{"cmake","--fresh","--preset","proof"}))
    assert(not T.read(cache):find("SENTINEL") and T.read(cache):find("PERSIST:UNINITIALIZED=on"))
    assert(not uv.fs_stat(p.dir.."/CMakeFiles/delete-me") and not uv.fs_stat(p.dir.."/app"))
    assert(T.read(root.."/CMakePresets.json")==original and T.read(root.."/other/keep")==T.read(p.dir.."/keep"))
    c.configure_output() key("[") assert(not vim.api.nvim_buf_get_lines(0,0,1,false)[1]:find("fresh"))
    key("]") key("q")
    c.build() wait(function() return not p.busy end)
    assert(uv.fs_stat(p.dir.."/app") and log.latest(p)==a)
end)
T.group("CFG03 refuses stale review, unsafe metadata, unsupported capability and shared aliases",function(root,m)
    local c,p,calls=fixture(root,m)
    local fresh=require("core.project.fresh")
    local function ok() return pcall(fresh.plan,p,{[root]=p}) end
    assert(ok())
    local n=#calls
    c.reconfigure_fresh()
    local cache=p.dir.."/CMakeCache.txt"
    local old=T.read(cache)
    T.write(cache,old.."\nCHANGED:BOOL=1\n")
    key("<Tab>") key("<CR>")
    assert(#calls==n and T.read(cache)~=old)
    T.write(cache,old)
    local v=p.last_discovery.cmakeVersion
    local original=v.major
    v.major=2 assert(not ok()) v.major=original
    local dir=p.dir.."/CMakeFiles"
    assert(uv.fs_rename(dir,dir..".old"))
    assert(uv.fs_symlink(dir..".old",dir))
    assert(not ok() and #calls==n)
    assert(uv.fs_unlink(dir)) assert(uv.fs_rename(dir..".old",dir))
    local f=root.."/CMakePresets.json"
    local x=vim.json.decode(T.read(f))
    table.insert(x.configurePresets,{name="other",inherits="proof"})
    T.write(f,vim.json.encode(x))
    c.configure() wait(function() return not p.busy end)
    assert(p.ready and not ok())
end)
T.group("CFG04 failed Fresh, cancelled process, rejected spawn and ordinary recovery",function(root,m)
    local c,p=fixture(root,m,[[if(EXISTS "${CMAKE_SOURCE_DIR}/fail")
 message(FATAL_ERROR "failure fixture")
endif()
]])
    local log=require("core.configure_output")
    T.write(root.."/fail","1")
    c.reconfigure_fresh() key("<Tab>") key("<CR>")
    wait(function() return not p.busy end)
    assert(not p.ready and log.latest(p).code==1 and log.latest(p).state=="Failed exit 1")
    assert(uv.fs_unlink(root.."/fail"))
    c.configure() wait(function() return not p.busy end)
    assert(p.ready)
    c.configure() c.cancel() wait(function() return not p.busy end)
    assert(not p.ready and log.latest(p).state=="Canceled")
    m(vim,"system",function() error("Spawn refused") end)
    c.configure()
    assert(not p.ready and log.latest(p).state=="Failed to start")
end)
T.group("CFG05 bounded session history, split secrets and UTF-8, late data",function(r)
    local log=require("core.configure_output")
    local op={root=r}
    local s={dir=r.."/out",name="one"}
    local first=log.start(op,s,{"cmake","-DPASSWORD=bad"})
    local feed=log.reader(first,"out")
    feed(nil,"A\195") feed(nil,"\169\r\n\27[31mTO") feed(nil,"KEN=hidden\27[0m\nend")
    log.exit(first,{code=0}) log.finish(first,"failed","Bad graph")
    feed(nil,"late")
    assert(first.state=="Verification failed" and not first.command:find("bad"))
    assert(log.text(first)=="Aé\n[redacted]\nend\n",log.text(first))
    for i=1,11 do
        if i>5 then s.name="other"..i end
        local a=log.start(op,s,{"cmake"})
        for _=1,1080 do log.reader(a,"err")(nil,string.rep("x",1024).."\n") end
        log.exit(a,{code=0}) log.finish(a,"completed")
        assert(a.truncated and #log.text(a)<=1024*1024)
    end
    assert(first.evicted and not log.find(r,2))
end)
T.group("CFG03 direct external tree with spaces, dirty buffers, missing and wrong cache",function(r,m)
    local c=require("core.cmake")
    m(vim,"system",T.system)
    local source=r.."/source"
    T.write(source.."/CMakeLists.txt","cmake_minimum_required(VERSION 3.25)\nproject(Direct LANGUAGES C)\n")
    vim.cmd.cd(source)
    local dir=r.."/build area"
    local s={tree=true,new=true,dir=dir,name="external",args={"-G","Ninja","-DKEEP:STRING=on"}}
    local p
    c.use_preset(s.name,false,function(x) p=x end,nil,source,nil,s)
    wait(function() return not c.project_context().busy end)
    assert(p and p.ready)
    local f=require("core.project.fresh")
    local function valid() return pcall(f.plan,p,{[source]=p}) end
    assert(valid())
    p.busy=true assert(not valid()) p.busy=false
    vim.cmd.edit("CMakeLists.txt") vim.bo.modified=true
    assert(not valid()) vim.bo.modified=false
    local cache=dir.."/CMakeCache.txt"
    local original=T.read(cache)
    T.write(cache,original:gsub(vim.pesc(source),r))
    assert(not valid())
    assert(uv.fs_unlink(cache)) assert(not valid())
    T.write(cache,original)
    c.reconfigure_fresh() key("<Tab>") key("<CR>")
    wait(function() return not p.busy end)
    local a=require("core.configure_output").latest(p)
    assert(p.ready and a.fresh and a.command:find("%-%-fresh %-S") and T.read(cache):find("KEEP:STRING=on"))
    assert(p.drivers.C and not p.drivers.CXX)
end)
T.group("CI-ID09 CI-ID12 F4 memory paints, draft typing, directional return and no execution",function(r,m)
    local c,p,calls=fixture(r,m)
    wait(function() return p.drivers.CXX.version end)
    local count,n=0,#calls
    local function forbid() count=count+1 error("identity hot path") end
    local ops={"fs_stat","fs_lstat","fs_open","fs_realpath","fs_scandir","spawn","new_timer"}
    local orig={}
    for _,k in ipairs(ops) do orig[k]=uv[k] m(uv,k,forbid) end
    for i=1,10000 do assert(c.presentation().compiler==p.compiler) end
    for _,k in ipairs(ops) do uv[k]=orig[k] end
    assert(count==0)
    c.select_preset()
    local function view() return table.concat(vim.api.nvim_buf_get_lines(0,0,-1,false),"\n") end
    assert(view():find("Configure Output"))
    key("<CR>") key("<Down>") key("<CR>") key("<Tab>") key("<CR>")
    vim.api.nvim_buf_set_lines(0,0,-1,false,{"mbnor"})
    key("<CR>")
    local before=view()
    key("o") key("q")
    assert(view()==before and before:find("mbnor"))
    key("r") assert(vim.b.cpp_help_title=="Fresh Unavailable") key("<Esc>") key("<Esc>")
    assert(#calls==n)
end)
T.finish(9)
