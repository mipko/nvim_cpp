local T=dofile("tools/test-ownership-env.lua")
local uv=vim.uv

T.group("generated declaration validation refuses ambiguous or mismatched presets",function(dir)
    local config=require("core.project.configuration")
    local file=dir.."/CMakePresets.json"
    T.write(file,T.presets("test"))
    assert(config.managed(dir,"test",true).hash==vim.fn.sha256(T.read(file)))
    for _,case in ipairs({{"hidden",true,"Hidden"},{"inherits","other","Unsupported field"},
        {"generator","Ninja Multi-Config","single-config"},{"binaryDir","/tmp","directory"},
        {"configurePreset","wrong","mismatch"},{"configuration","Release","mismatch"}}) do
        local p=vim.json.decode(T.presets("test"))
        local group=case[3]=="mismatch" and p.buildPresets or p.configurePresets
        group[1][case[1]]=case[2]
        T.write(file,vim.json.encode(p))
        local ok,why=pcall(config.managed,dir,"test",true)
        assert(not ok and tostring(why):find(case[3],1,true),tostring(why))
    end
    T.write(file,'{"version":5,"version":6}')
    local ok,why=pcall(config.managed,dir,"test")
    assert(not ok and why:find("Ambiguous"))
end)

T.group("private selection survives restart without execution and rejects identity reuse",function(dir,mock,trace)
    local h=T.work(dir,mock,trace)
    h.configure()
    local config=require("core.project.configuration")
    local id=require("core.execution").identity
    local p={root=h.root,identity=id(h.root)}
    config.load(p)
    assert(p.preset==h.preset and p.target=="all" and p.revision)
    package.loaded["core.cmake"]=nil
    local c=require("core.cmake")
    assert(c.project_context().preset==h.preset and not c.project_context().ready and h.calls==1)
    local path=vim.fn.stdpath("state").."/cpp-preferences-v1/"..vim.fn.sha256(h.root)..".json"
    assert(uv.fs_stat(path).mode%512==384)
    assert(uv.fs_rename(h.ctx.build_dir,dir.."/old-build"))
    assert(uv.fs_mkdir(h.ctx.build_dir,448))
    local ok,why=pcall(config.load,{root=h.root,identity=id(h.root)})
    assert(not ok and tostring(why):find("build identity"))
    assert(uv.fs_rename(h.root,dir.."/old"))
    assert(uv.fs_mkdir(h.root,448))
    ok,why=pcall(config.load,{root=h.root,identity=id(h.root)})
    assert(not ok and tostring(why):find("project identity"))
end)

T.group("invalid preferences and concurrent state refuse overwrite or launch",function(dir,mock,trace)
    local h=T.work(dir,mock,trace)
    h.configure()
    local config=require("core.project.configuration")
    local p={root=h.root,identity=require("core.execution").identity(h.root)}
    config.load(p)
    local path=vim.fn.stdpath("state").."/cpp-preferences-v1/"..vim.fn.sha256(h.root)..".json"
    local v=vim.json.decode(T.read(path))
    v.target="../bad"
    T.write(path,vim.json.encode(v))
    local ok,why=pcall(config.load,{root=h.root,identity=p.identity})
    assert(not ok and tostring(why):find("Invalid selection"))
    T.write(path,"{")
    ok,why=pcall(config.save,p)
    assert(not ok and tostring(why):find("concurrent_state") and T.read(path)=="{")
    package.loaded["core.cmake"]=nil
    local c=require("core.cmake")
    local asked=false
    mock(vim.ui,"select",function(_,opts,cb) asked=opts.prompt cb(nil) end)
    c.run()
    assert(h.calls==1 and not c.project_context().ready and asked=="Select CMake Preset" and T.read(path)=="{")
end)

T.group("ready evidence rejects changed configure environment",function(dir,mock,trace)
    local h=T.work(dir,mock,trace)
    h.configure()
    local old=vim.env.CXXFLAGS
    vim.env.CXXFLAGS="-DCHANGED"
    h.c.build()
    vim.env.CXXFLAGS=old
    assert(not h.c.project_context().ready and h.calls==1 and h.logs():find("environment changed"))
end)

T.group("model, generator and approval share closed schema and numeric triplet",function()
    local model=require("core.project.model")
    local generator=require("core.project.generator")
    local policy=require("core.project.ownership_policy")
    local m=model.new({name="App",standard=20})
    for _,version in ipairs({"1.2.3","1.2","1.2.3x","1.2.3.4"}) do
        m.version=version
        for _,ok in ipairs({(pcall(model.validate,m)),(pcall(generator.targets,m)),(pcall(policy.manifest,vim.json.encode(m)))}) do
            assert(ok==(version=="1.2.3"))
        end
    end
    m.version="1.2.3"
    m.targets[1].unrecognized=true
    local ok,why=pcall(model.validate,m)
    assert(not ok and tostring(why):find("Unsupported manifest field"))
end)

T.group("six real configurations distinguish request, observed flags, build and diagnostics",function(dir,mock,trace)
    local h=T.work(dir,mock,trace)
    local samples={
        {"debug","none seen","unknown"},{"release","none seen","-O3"},{"relwithdebinfo","none seen","-O2"},
        {"asan-ubsan","address,undefined","-O1"},{"ubsan","undefined","-O1"},{"tsan","thread","-O1"}}
    for _,sample in ipairs(samples) do
        local mode,sanitizer,opt=unpack(sample)
        local preset="clang-"..mode
        h.configure(preset)
        local bin=h.ctx.build_dir.."/Sample"
        local r=h.c.build_evidence(bin)
        assert(r.requested==preset and r.target=="Sample" and r.runtime=="unverified")
        assert(r.compile==sanitizer and r.link==sanitizer and r.optimization==opt,vim.inspect(r))
        local function run(source)
            T.write(h.root.."/main.cpp",source)
            local b=T.system({"cmake","--build","--preset",preset},{cwd=h.root,text=true}):wait(30000)
            assert(b.code==0,b.stdout..b.stderr)
            assert(h.c.build_evidence(bin).artifact)
            -- Leak tracing is a separate capability unavailable in the restricted
            -- runner. Keep ASan and UBSan enabled in the disposable child.
            return T.system({bin},{cwd=h.root,text=true,
                env=mode=="asan-ubsan" and {ASAN_OPTIONS="detect_leaks=0"} or nil}):wait(15000)
        end
        if mode=="ubsan" or mode=="asan-ubsan" then
            local bad=run(mode=="ubsan" and "int main(){volatile int n=2147483647; return n+1;}"
                or "int main(){volatile int n=2;int* p=new int[1];return p[n];}")
            assert(bad.code~=0 and bad.stderr:find(mode=="ubsan" and "runtime error" or "AddressSanitizer"),bad.stderr)
        elseif mode=="tsan" then
            local race=run([[#include <thread>
int n;
int main(){std::thread t([]{n++;});n++;t.join();}
]])
            assert(race.code~=0 and (race.stderr:find("ThreadSanitizer: data race")
                or race.stderr:find("FATAL: ThreadSanitizer") or race.stderr:find("ThreadSanitizer: CHECK failed")),race.stderr)
            print("TSan diagnostic",race.stderr:match("[^\n]+"))
        end
        local result=run("int main(){return 0;}\n")
        if mode=="tsan" and result.code~=0 then
            assert(result.stderr:find("FATAL: ThreadSanitizer") or result.stderr:find("ThreadSanitizer: CHECK failed"),result.stderr)
            print("TSan runtime unavailable",result.stderr:match("[^\n]+"))
        else assert(result.code==0 and result.signal==0,result.stderr) end
        print("evidence",preset,sanitizer,r.link,opt,result.code)
    end
end)
T.finish(6)
