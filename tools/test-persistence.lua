-- Real independent processes for restore and concurrent writers.
local T=dofile("tools/test-env.lua")
local uv=vim.uv
local base=uv.cwd()
local function record(i)
    local h=vim.fn.sha256(tostring(i))
    return {scope=h,context=h,lang="CXX",path="/example",real="/example",fingerprint=h}
end
if arg[1]=="write" then
    local store=require("core.project.driver_store")
    store.save(record(arg[2]),{name="Example",version="1.4"})
    assert(vim.wait(2000,function()
        local ok,result=pcall(store.load,record(arg[2]).scope)
        return ok and result.CXX~=nil
    end,10))
    return
elseif arg[1]=="open" then
    vim.cmd.cd(arg[2])
    local c=require("core.cmake")
    local ctx=c.preset_context().project
    local v=c.presentation()
    assert(not ctx.ready and not ctx.grants and not ctx.driverGraph and not ctx.last_discovery)
    assert((v.compiler or "-")==arg[3],vim.inspect(v))
    if v.compiler then
        assert(table.concat(v.details):find("Cached verified self%-report"))
        assert(v.driver.id=="GNU" and v.driver.cached and not ctx.settings and not ctx.cache)
    end
    return
end
local function child(...)
    return T.system({vim.v.progpath,"--headless","-u","NONE","-n","-i","NONE","--noplugin",
        "-l","tools/test-persistence.lua",...},{cwd=base,text=true})
end
local function done(job)
    local result=job:wait(5000)
    assert(result.code==0,result.stderr)
end
local function script(file,body)
    T.write(file,"#!/bin/sh\n"..body.."\n")
    assert(uv.fs_chmod(file,448))
    return file
end
local function fixture(r,m)
    m(vim,"system",T.system)
    local a=script(r.."/atlas",'if [ "$1" = --version ]; then echo v >> '..r..'/count; echo Atlas 1.2; else exec /usr/bin/g++ "$@"; fi')
    local b=script(r.."/lunar",'if [ "$1" = --version ]; then echo Lunar 2.9; else exec /usr/bin/g++ "$@"; fi')
    T.write(r.."/main.cpp","int main(){return 0;}\n")
    T.write(r.."/CMakeLists.txt","cmake_minimum_required(VERSION 3.25)\nproject(Id LANGUAGES CXX)\nadd_executable(app main.cpp)\n")
    local function spec(id,path)
        return {name=id,inherits="base",cacheVariables={CMAKE_CXX_COMPILER=path}}
    end
    T.write(r.."/CMakePresets.json",vim.json.encode({version=6,configurePresets={
        {name="base",hidden=true,generator="Ninja",binaryDir="${sourceDir}/out/${presetName}",cacheVariables={CMAKE_BUILD_TYPE="Debug"}},
        spec("a",a),spec("b",b)}}))
    local c=require("core.cmake")
    local function select(id,grant)
        local s=require("core.project.configuration").preset(r,id)
        if grant then s.chosen=require("core.project.compiler_identity").selection(s.compilerPath) end
        local p
        c.use_preset(id,false,function(v) p=v end,nil,r,nil,s)
        assert(vim.wait(15000,function() return not c.project_context().busy end,10))
        assert(p and p.ready and p.drivers.CXX.id=="GNU" and not p.drivers.C)
        if grant then assert(vim.wait(3000,function() return p.drivers.CXX.version end,10)) end
        return p
    end
    return select,c,a
end

T.group("IDP01 IDP02 IDP03 IDP04 IDP11 IDP12 real forwarding drivers, two restarts and history",function(r,m)
    local select,c,a=fixture(r,m)
    local p=select("a",true)
    assert(p.compiler=="Atlas 1.2")
    local old=require("core.configure_output").latest(p)
    local count=T.read(r.."/count")
    done(T.system({"cmake","--build",p.dir}))
    done(T.system({p.dir.."/app"}))
    for _=1,2 do done(child("open",r,"Atlas 1.2")) end
    assert(count==T.read(r.."/count"))
    assert(select("b",true).compiler=="Lunar 2.9")
    done(child("open",r,"Lunar 2.9"))
    assert(table.concat(old.drivers):find("Atlas 1.2") and not table.concat(old.drivers):find("Lunar"))
    assert(select("a").drivers.CXX.cached and c.presentation().compiler=="Atlas 1.2")
    local original=T.read(a)
    script(a..".new",original:sub(11):gsub("1%.2","3.6"))
    assert(uv.fs_rename(a..".new",a))
    done(child("open",r,"-"))
    require("core.project.compiler_identity").reconcile(p)
    assert(c.presentation().compiler=="atlas")
    c.refresh_compiler(p.drivers,require("core.project.compiler_identity").selection(a))
    assert(vim.wait(3000,function() return c.presentation().compiler=="Atlas 3.6" end,10))
    done(child("open",r,"Atlas 3.6"))
    T.write(r.."/CMakeLists.txt",T.read(r.."/CMakeLists.txt").."# new context\n")
    done(child("open",r,"-"))
end)
T.group("IDP08 IDP14 migration needs explicit Refresh, grants never restored",function(r,m)
    local select,c,a=fixture(r,m)
    local p=select("a")
    assert(p.compiler=="atlas" and not p.grants)
    done(child("open",r,"-"))
    c.refresh_compiler()
    assert(p.compiler=="atlas")
    c.refresh_compiler(p.drivers,require("core.project.compiler_identity").selection(a))
    assert(vim.wait(3000,function() return p.compiler=="Atlas 1.2" end))
    assert(not p.grants)
    local n=T.read(r.."/count")
    for _=1,2 do done(child("open",r,"Atlas 1.2")) end
    assert(T.read(r.."/count")==n)
    local cache=p.dir.."/CMakeCache.txt"
    T.write(cache,T.read(cache).."\nCMAKE_CXX_COMPILER_ARG1:STRING=--foreign\n")
    done(child("open",r,"-"))
end)

T.group("IDP05 IDP06 IDP07 IDP15 lexical, physical and context boundaries",function(r)
    local store=require("core.project.driver_store")
    local id=require("core.project.compiler_identity")
    local a=script(r.."/a","exit 0")
    local b=script(r.."/b","exit 1")
    local link=r.."/alias"
    local function point(x)
        if uv.fs_lstat(link) then assert(uv.fs_unlink(link)) end
        assert(uv.fs_symlink(x,link))
    end
    point(a)
    local first=id.stamp(link)
    assert(first and first~=id.stamp(a))
    point(b) assert(first~=id.stamp(link))
    assert(uv.fs_chmod(b,384)) assert(not id.stamp(link))
    assert(uv.fs_unlink(b)) assert(not id.stamp(link))
    local before=id.stamp(a)
    script(a,"exit 100")
    assert(before~=id.stamp(a))
    local p={root=r,identity=require("core.execution").identity(r),dir=r,preset="one",configuration="Debug"}
    local inputs={files={}}
    local cache={CMAKE_CXX_COMPILER_LAUNCHER=a..";--hello",CMAKE_TOOLCHAIN_FILE=a}
    local function context() return store.context(p,cache,inputs,"hash") end
    local hash=context()
    cache.CMAKE_CXX_COMPILER_LAUNCHER=a..";--other" assert(context()~=hash)
    cache.CMAKE_CXX_COMPILER_LAUNCHER=a..";--hello" assert(context()==hash)
    script(a,"exit 2") assert(context()~=hash)
    local key=store.scope(p)
    p.preset="two" assert(store.scope(p)~=key)
    p.preset="one" p.configuration="Release" assert(store.scope(p)~=key)
    local x=record("other")
    assert(not store.match(x,record("current")))
    local c=vim.deepcopy(x) c.lang="C"
    assert(not store.match(x,c))
end)
T.group("IDP10 atomic cooperating processes, bounded newest validations",function()
    local store=require("core.project.driver_store")
    local jobs={}
    for i=1,6 do jobs[i]=child("write",tostring(i)) end
    for _,job in ipairs(jobs) do done(job) end
    for i=1,6 do assert(store.load(record(i).scope).CXX) end
    for i=7,66 do store.save(record(i),{name="Example",version="2.0"}) end
    local n=0
    for i=1,66 do if store.load(record(i).scope).CXX then n=n+1 end end
    assert(n==64 and store.load(record(66).scope).CXX)
end)
T.group("IDP09 malformed and untrusted records fail closed without replacement",function(r)
    local store=require("core.project.driver_store")
    local f=require("core.project.configuration").directory(true).."/drivers-v1.json"
    local function reject()
        assert(not pcall(store.load,record(1).scope))
        assert(not pcall(store.save,record(1),{name="Example",version="1.0"}))
    end
    for _,text in ipairs({"{","not-json",'{"schema":3,"rows":[]}',string.rep(" ",131073)}) do
        T.write(f,text) assert(uv.fs_chmod(f,384))
        reject() assert(T.read(f)==text)
    end
    T.write(f,'{"schema":1,"rows":[]}')
    for _,mode in ipairs({256,420}) do assert(uv.fs_chmod(f,mode)) reject() end
    local target=r.."/safe"
    T.write(target,"private")
    assert(uv.fs_unlink(f)) assert(uv.fs_symlink(target,f))
    reject() assert(T.read(target)=="private") assert(uv.fs_unlink(f))
end)
T.finish(5)
