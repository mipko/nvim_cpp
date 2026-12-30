-- One root file per decision. Keep the original in the private recovery
-- journal until CMake accepts the published bytes in their real context.
local M={}
local uv=vim.uv
local J=require("core.project.journal")
local IO=require("core.project.observation_io")
local Plan=require("core.project.preset_plan")
local C=require("core.project.configuration")
local function verify(t)
    Plan.check(t.graph,t.context)
    for _,b in ipairs(t.builds) do
        Plan.recheckClear(t,b)
        C.check_path(b.dir)
        local id=require("core.execution").identity(b.dir)
        local cache=id and C.cache(t.graph.root,b.dir)
        assert(id==b.id and (cache and cache.digest)==b.digest,"Build directory changed. Review again.")
    end
end

-- RENAME_NOREPLACE prevents races on creation. On replacement RENAME_EXCHANGE
-- retains the displaced object until we can check its identity and bytes.
local function publish(t,j,name)
    local root=t.graph.root
    local ffi=require("ffi")
    ffi.cdef[[int renameat2(int, const char *, int, const char *, unsigned int);]]
    local dir=assert(uv.fs_open(root,65536+131072,0))
    local fd,tmp,id
    local ok,err=pcall(function()
        assert(IO.identity(uv.fs_fstat(dir))==t.graph.identity,"Root changed")
        local original=uv.fs_lstat(t.file)
        fd,tmp=uv.fs_mkstemp(root.."/.preset-XXXXXX")
        assert(fd,"Cannot stage preset file.")
        id=IO.identity(uv.fs_fstat(fd))
        assert(uv.fs_write(fd,t.bytes,0)==#t.bytes,"Incomplete preset write")
        assert(uv.fs_fchmod(fd,original and original.mode%512 or 384))
        assert(uv.fs_fsync(fd))
        assert(uv.fs_close(fd)) fd=nil
        verify(t)
        J.check(j,t.file)
        local raw,_,st=IO.read(root,tmp,1048576)
        assert(raw==t.bytes and IO.identity(st)==id,"Staging file changed")
        assert(ffi.C.renameat2(dir,vim.fs.basename(tmp),dir,name,t.before and 2 or 1)==0,
            "Could not publish atomically. Check concurrent edits and filesystem support.")
        local replaced=tmp
        tmp=nil
        if t.before then
            local prev,_,s=IO.read(root,replaced,1048576)
            assert(prev==t.before and IO.identity(s)==IO.identity(original) and s.mode==original.mode,
                "Concurrent replacement preserved at "..replaced)
            assert(uv.fs_unlink(replaced))
        end
        local body,_,saved=IO.read(root,t.file,1048576)
        assert(body==t.bytes and IO.identity(saved)==id,"Destination changed")
        J.written(j,t.file)
    end)
    if fd then uv.fs_close(fd) end
    if tmp and id then
        local s=uv.fs_lstat(tmp)
        if s and IO.identity(s)==id then uv.fs_unlink(tmp) end
    end
    uv.fs_close(dir)
    if not ok then error(err,0) end
end

function M.apply(t)
    if t.used or not Plan.consume(t) then return nil,"Review changed or already consumed.","stale" end
    t.used=true
    local g,ctx=t.graph,t.context
    local j,result
    local ok,why=pcall(function()
        verify(t)
        local name=vim.fs.basename(t.file)
        j=J.start(g.root,"preset",{[name]=t.bytes},{[name]=t.before})
        publish(t,j,name)
        Plan.guard(g,ctx)
        local accepted,nextGraph=pcall(Plan.scan,g.root)
        assert(accepted,"CMake rejected these presets. Check schema, required fields, conditions and references.")
        result=nextGraph
        assert(result.hash==t.hash,"Preset inputs changed during verification.")
        for file,stamp in pairs(t.stamps) do
            if file~=t.file then assert(result.stamps[file]==stamp,"Included file replaced.") end
        end
        Plan.check(result,ctx)
        J.commit(j)
        assert(not J.pending(g.root),"Inspect ProjectRecover.")
    end)
    if not ok then
        local text=tostring(why):gsub("^.-%.lua:%d+: ","")
        if not j then return nil,text,"stale" end
        if not j.committed and J.abort(j) then return nil,text,"rolled_back" end
        return nil,text.." Inspect :ProjectRecover. Journal directory "..j.dir,"recovery"
    end
    return result
end
return M
