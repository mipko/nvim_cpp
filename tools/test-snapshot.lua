local T=dofile("tools/test-observation-env.lua")
local uv=vim.uv

local function saved(dir)
    local S=T.services()
    local f=T.synthetic(dir)
    local c,r,a=f.read()
    local size,err=S.record(c,r,a)
    assert(size,vim.inspect(err))
    return S,c,r,a,T.file(c),f
end

T.group("private observation round trip, restart and no trust",function(dir,mock)
    local S,C,D=T.services()
    local f=T.synthetic(dir)
    f.objects[1].compileGroups={{language="CXX",sourceIndexes={},defines={{define="PRIVATE_FIXTURE=42"}},
        compileCommandFragments={{fragment="-DPRIVATE_FIXTURE=42"}}}}
    f.objects[1].extension="ignored project value"
    local c,r,a=f.read()
    T.failure("missing",S.load(c))
    T.failure("uncorrelated",S.record(c,D.read(f.ctx),a))
    assert(S.record(c,r,a))
    local path=T.file(c)
    assert(uv.fs_stat(path).mode%512==384 and uv.fs_stat(vim.fs.dirname(path)).mode%512==448)
    local raw=T.read(path)
    assert(not raw:find("PRIVATE_FIXTURE") and not raw:find("ignored project value"))
    assert(not raw:find("byId") and not raw:find("byName") and not raw:find("# original"))
    assert(not uv.fs_stat(f.root.."/.project.json"))
    package.loaded["core.project.snapshot"]=nil
    local rec=assert(require("core.project.snapshot").load(c))
    assert(not rec.synchronized and not rec.protected and rec.latest.graph.name=="")
    assert(#rec.latest.graph.targets==1 and vim.islist(rec.latest.graph.targets[1].sources))
    assert(rec.latest.inputs.files[f.root.."/.project.json"].state=="missing")
    assert(not C.check(f.ctx,rec.latest).build)
    vim.cmd.cd(f.root)
    local engine=require("core.cmake")
    assert(not engine.project_context().ready)
    mock(vim.fn,"confirm",function() return 1 end)
    assert(not engine.use_preset("test"))
    assert(not engine.project_context().ready)
end)

T.group("context keys separate exact identities and replaced directories",function(dir)
    local S,c,r,a,path,f=saved(dir)
    local first=S.key(c)
    assert(first==S.key(vim.deepcopy(c)))
    local seen={[first]=true}
    for _,field in ipairs({"configuration","preset","generator","platform","cmake"}) do
        local x=vim.deepcopy(c)
        if field=="configuration" or field=="preset" then x[field]=nil else x[field]="different" end
        local k=assert(S.key(x))
        assert(not seen[k])
        seen[k]=true
    end
    local b=T.synthetic(dir.."/other")
    local other=b.read()
    assert(not seen[S.key(other)] and not S.load(other))
    local x=vim.deepcopy(c)
    x.build_dir=c.root
    x.buildIdentity=c.rootIdentity
    assert(not seen[S.key(x)])
    assert(uv.fs_rename(f.ctx.build_dir,dir.."/old"))
    vim.fn.mkdir(f.ctx.build_dir,"p")
    T.failure("identity_mismatch",S.load(c))
    T.failure("identity_mismatch",S.find(f.ctx))
    assert(uv.fs_stat(path))
end)

T.group("corrupt unsupported wrong-context and oversized records never replaced",function(dir)
    local S,c,r,a,path=saved(dir)
    local data=T.read(path)
    local function reject(bytes,code)
        T.write(path,bytes)
        T.failure(code,S.load(c))
        T.failure(code,S.record(c,r,a))
        assert(T.read(path)==bytes)
    end
    reject("{","invalid_state")
    reject("[]","invalid_state")
    reject('{"schema":2}',"unsupported_schema")
    local function corrupt(change,code)
        local e=vim.json.decode(data)
        local record=vim.json.decode(e.payload)
        change(record)
        e.payload=vim.json.encode(record)
        e.checksum=vim.fn.sha256(e.payload)
        reject(vim.json.encode(e),code)
    end
    corrupt(function(x) x.context.preset="another" end,"identity_mismatch")
    corrupt(function(x) x.latest.graph.projects={} end,"invalid_state")
    corrupt(function(x) x.latest.graph.targets[1].directoryIndex=4 end,"invalid_state")
    corrupt(function(x) x.latest.inputs.files={} end,"invalid_state")
    local fd=assert(uv.fs_open(path,"w",384))
    assert(uv.fs_ftruncate(fd,16777217) and uv.fs_close(fd))
    T.failure("resource_limit",S.load(c))
    T.failure("resource_limit",S.record(c,r,a))
    assert(uv.fs_stat(path).size==16777217)
end)

T.group("state permissions, symlinks and special files",function(dir)
    local S,c,r,a,path=saved(dir)
    assert(uv.fs_chmod(path,420))
    T.failure("permissions",S.load(c))
    T.failure("permissions",S.record(c,r,a))
    local backup=dir.."/original"
    assert(uv.fs_rename(path,backup))
    assert(uv.fs_symlink(backup,path))
    T.failure("unsafe_path",S.load(c))
    T.failure("unsafe_path",S.record(c,r,a))
    assert(uv.fs_unlink(path))
    assert(T.system({"mkfifo",path}):wait().code==0)
    T.failure("unsafe_path",S.load(c))
    assert(uv.fs_unlink(path))
    local folder=vim.fs.dirname(path)
    assert(uv.fs_rename(folder,dir.."/moved") and uv.fs_symlink(dir.."/moved",folder))
    T.failure("unsafe_state",S.record(c,r,a))
    assert(uv.fs_stat(backup))
end)

for _,mode in ipairs({"short_write","close_failed","rename_failed","concurrent_state"}) do
    T.group("snapshot replacement fault "..mode,function(dir,mock)
        local S,c,r,a,path=saved(dir)
        local original=T.read(path)
        local open,write,close,rename=uv.fs_mkstemp,uv.fs_write,uv.fs_close,uv.fs_rename
        local temp,hit=nil,false
        mock(uv,"fs_mkstemp",function(...)
            local fd,tmp=open(...)
            temp=fd
            return fd,tmp
        end)
        mock(uv,"fs_write",function(fd,bytes,offset)
            if mode=="short_write" and fd==temp then
                hit=true
                return write(fd,bytes:sub(1,25),offset)
            elseif mode=="concurrent_state" and fd==temp then
                hit=true
                T.write(dir.."/other",original)
                assert(uv.fs_chmod(dir.."/other",384) and rename(dir.."/other",path))
            end
            return write(fd,bytes,offset)
        end)
        mock(uv,"fs_close",function(fd)
            local ok=close(fd)
            if mode=="close_failed" and temp==fd and not hit then hit=true return nil end
            return ok
        end)
        mock(uv,"fs_rename",function(...)
            if mode=="rename_failed" then hit=true return nil end
            return rename(...)
        end)
        T.failure(mode,S.record(c,r,a))
        assert(hit and original==T.read(path) and S.load(c))
        assert(#vim.fn.glob(vim.fs.dirname(path).."/.pending-*",false,true)==0)
    end)
end

T.group("bounded retention across unchanged, external edit and reconfigure",function(dir)
    local S,c,r,a,path,f=saved(dir)
    local first=r.index.name
    local original=assert(S.load(c))
    assert(S.compare_reference(c).index.name==first)
    for i=1,4 do
        if i==2 then T.write(f.root.."/included.cmake","# changed") end
        local ctx,result,inputs=f.read()
        assert(S.record(ctx,result,inputs))
        local rec=assert(S.load(c))
        assert(rec.protected.index.name==first and not rec.synchronized)
        assert(rec.latest.index.name==result.index.name and rec.diverged==(i>=2))
        if i>=2 then assert(rec.beforeDrift and rec.beforeDrift.index.name~=first) end
        assert(not rec.history)
    end
    T.failure("concurrent_state",S.record(c,r,a,{expected=original.revision}))
    assert(uv.fs_stat(path) and S.compare_reference(c).index.name==first)
end)

T.group("snapshot timings 300 targets 6000 sources",function(dir)
    local S,C=T.services()
    local f=T.synthetic(dir,300)
    for i,t in ipairs(f.objects) do
        for j=1,20 do t.sources[j]={path=("src/%d-%d.cpp"):format(i,j)} end
    end
    for i=1,100 do
        local path="cfg/"..i..".cmake"
        T.write(f.root.."/"..path,string.rep("# configuration input\n",40))
        table.insert(f.inputs.inputs,{path=path})
    end
    local c,r=f.read()
    local function measure(fn,...)
        local start=uv.hrtime()
        local value,err=fn(...)
        assert(value,vim.inspect(err))
        return (uv.hrtime()-start)/1e6,value
    end
    for i=1,3 do
        T.write(f.root.."/included.cmake","# module")
        collectgarbage("collect")
        local heap=collectgarbage("count")
        local cap,a=measure(C.capture,f.ctx,r)
        local timings={}
        local write,size=measure(S.record,c,r,a,{timings=timings})
        local load,rec=measure(S.load,c)
        local same,x=measure(C.check,f.ctx,rec.latest)
        T.write(f.root.."/included.cmake","# edited")
        local diff,y=measure(C.check,f.ctx,rec.latest)
        assert(not x.build and y.build)
        collectgarbage("collect")
        local delta=collectgarbage("count")-heap
        assert(#rec.latest.graph.targets==300 and #rec.latest.graph.targets[300].sources==20)
        print(("observation %d inputs=%d bytes=%d snapshot=%d capture=%.2f serialize=%.2f write=%.2f read=%.2f unchanged=%.2f changed=%.2f KiB=%.1f")
            :format(i,a.count,a.bytes,size,cap,timings.serialize,write,load,same,diff,delta))
    end
end)

T.group("mismatched capture, changed generation and bounded context count",function(dir)
    local S,C,D=T.services()
    local f=T.synthetic(dir)
    local c,r,a=f.read()
    assert(S.record(c,r,a))
    local prior=assert(S.load(c))
    local _,next_result,next_inputs=f.read()
    T.failure("uncorrelated",S.record(c,next_result,a))
    T.failure("stale_generation",S.record(c,r,a))
    assert(prior.revision==S.load(c).revision)
    local path=T.file(c)
    local parent=vim.fs.dirname(path)
    for i=1,16 do T.write(parent.."/"..("%064x"):format(i)..".json","{}") end
    T.failure("record_limit",S.record(c,next_result,next_inputs))
    assert(prior.revision==S.load(c).revision)
end)

T.group("root replacement cannot inherit history or readiness",function(dir)
    local S,c,r,a,path,f=saved(dir)
    local savedRoot=dir.."/original"
    assert(uv.fs_rename(c.root,savedRoot))
    vim.fn.mkdir(c.root,"p")
    assert(uv.fs_rename(savedRoot.."/build",c.root.."/build"))
    T.failure("identity_mismatch",S.load(c))
    T.failure("identity_mismatch",S.find(f.ctx))
    assert(uv.fs_stat(path))
end)

T.finish(12)
