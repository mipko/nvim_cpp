local T=dofile("tools/test-ownership-env.lua")
local uv=vim.uv

T.group("staged review cancellation and superseded evidence",function(dir,mock,trace)
    local h=T.work(dir,mock,trace)
    h.configure()
    local count,value,reason=0
    local function done(v,e) count,value,reason=count+1,v,e end
    local cancel=h.o.staged(done)
    cancel()
    assert(vim.wait(3000,function() return count>0 end))
    assert(not value and reason.code=="cancelled" and count==1,vim.inspect(reason))
    h.o.staged(done)
    assert(vim.wait(3000,function() return count==2 end))
    assert(value and value.eligible,vim.inspect(reason))
    value.plan.managedTargets.Sample=nil
    T.ok(h.o.decide(value,"approve"))
    assert(h.approval().bytes==T.read(h.manifest))
    h.o.staged(done)
    vim.cmd.cd(dir)
    assert(vim.wait(3000,function() return count==3 end))
    assert(not value and reason.code=="superseded_review",vim.inspect(reason))
end)

T.group("large two-context validation, content and private copy isolation",function(dir,mock,trace)
    local count=300
    local h=T.work(dir,mock,trace)
    local model=require("core.project.model")
    local policy=require("core.project.ownership_policy")
    local generator=require("core.project.generator")
    local R=require("core.project.reconciliation")
    local m=model.new({name="Sample",standard=20})
    local sources={}
    for i=1,20 do
        sources[i]="part"..i..".cpp"
        T.write(h.root.."/"..sources[i],"int part"..i..";")
    end
    m.targets[1].sources=sources
    m.targets[1].headers={}
    for i=2,count do m.targets[i]=model.target("Lib"..i,"static",sources) end
    T.write(h.manifest,model.encode(m))
    T.write(h.fragment,generator.targets(m))
    h.configure()
    h.accept()
    h.configure("clang-release")
    h.accept()
    h.configure("clang-debug")
    h.synced()
    local copy=h.store.load(h.exact)
    copy.current.bytes="changed"
    assert(h.approval().bytes~=copy.current.bytes)
    local samples={}
    local function measure(label,fn)
        collectgarbage("collect")
        local start,cpu=uv.hrtime(),os.clock()
        fn()
        samples[#samples+1]=("%s=%.1f/%.1f"):format(label,(uv.hrtime()-start)/1e6,(os.clock()-cpu)*1000)
    end
    measure("two",function() h.synced() end)
    local st=uv.fs_stat(h.cmake)
    local changed=h.original:gsub("Sample","Xample",1)
    assert(#changed==#h.original and changed~=h.original)
    T.write(h.cmake,changed)
    assert(uv.fs_utime(h.cmake,st.atime.sec,st.mtime.sec))
    measure("changed",function()
        assert(not h.request().approved and not pcall(h.c.begin_mutation,h.root,h.preset,"changed"))
    end)
    T.write(h.cmake,h.original)
    T.write(h.fragment,T.read(h.fragment).."# drift")
    measure("conflict",function()
        local v=h.request()
        assert(not v.eligible and not v.approved and table.concat(v.reasons):find("fragment"))
    end)
    print("multi bench ms wall/cpu "..table.concat(samples," "))
end)
T.finish(2)
