local T=dofile("tools/test-env.lua")
local uv,base=vim.uv,vim.uv.cwd()
local function fixture(dir)
    local src,dst=dir.."/source",dir.."/clone"
    T.write(src.."/CMakeLists.txt","project(Sample)")
    T.write(src.."/sub/CMakeLists.txt","project(Nested)")
    T.write(src.."/sub/resource","a\0\255b")
    T.write(src.."/sub/cache/CMakeCache.txt","exclude")
    T.write(src.."/.git/config","exclude")
    assert(uv.fs_chmod(src.."/sub/resource",2541))
    return src,dst,require("core.project.transactions"),require("core.project.journal")
end
T.group("clone binary, ordinary modes, nested sources and build exclusions",function(dir)
    local src,dst,tx,J=fixture(dir)
    local r,err=tx.clone(src,dst,{["CMakePresets.json"]="{}"})
    assert(r and r.files_copied==3,err)
    assert(T.read(dst.."/sub/resource")=="a\0\255b" and uv.fs_stat(dst.."/sub/resource").mode%4096==493)
    assert(T.read(dst.."/CMakePresets.json")=="{}" and not J.pending(dst))
    assert(not uv.fs_stat(dst.."/.git") and not uv.fs_stat(dst.."/sub/cache"))
    assert(uv.fs_link(src.."/sub/resource",src.."/alias"))
    local ok,why=tx.clone(src,dir.."/bad")
    assert(not ok and why:find("Unsafe clone input") and not uv.fs_stat(dir.."/bad"))
end)

for _,case in ipairs({"edit","replace","extra","destination","write"}) do
    T.group("clone interference "..case,function(dir,mock)
        local src,dst,tx,J=fixture(dir)
        local written,hit=J.written,false
        mock(J,"written",function(j,p)
            written(j,p)
            if hit then return end
            hit=true
            if case=="edit" then T.write(src.."/CMakeLists.txt","modified")
            elseif case=="replace" then
                assert(uv.fs_rename(src.."/sub/resource",dir.."/prior"))
                T.write(src.."/sub/resource","a\0\255b")
            elseif case=="extra" then T.write(dst.."/mine","retain")
            elseif case=="destination" then
                assert(uv.fs_rename(dst,dir.."/moved"))
                T.write(dst.."/mine","retain")
            else error("injected copy failure") end
        end)
        local ok,why=tx.clone(src,dst)
        local match={edit="Source changed",replace="Clone source changed",extra="Unexpected clone",
            destination="directory replaced",write="injected copy"}
        assert(hit and not ok and why:find(match[case]),why)
        if case=="extra" or case=="destination" then
            assert(T.read(dst.."/mine")=="retain" and J.pending(dst))
        else assert(not uv.fs_stat(dst) and not J.pending(dst)) end
    end)
end

T.group("interrupted clone restores only copied entries",function(dir)
    local src,dst,_,J=fixture(dir)
    local file=dir.."/interrupt.lua"
    T.write(file,[[
package.path=vim.uv.cwd().."/lua/?.lua;"..package.path
local J=require("core.project.journal")
local write=J.written
J.written=function(...) write(...) vim.uv.kill(vim.uv.os_getpid(),9) end
assert(require("core.project.transactions").clone(arg[1],arg[2]))
]])
    local r=T.system({"nvim","--headless","-u","NONE","-i","NONE","-n","--noplugin","-l",file,src,dst},
        {text=true,cwd=base}):wait(10000)
    assert(r.signal==9,r.stderr)
    T.write(dst.."/mine","safe")
    local v=assert(J.inspect(dst))
    assert(v.kind=="clone" and v.safe and v.files["CMakeLists.txt"].status=="written")
    assert(J.recover(v,true))
    assert(not uv.fs_stat(dst.."/CMakeLists.txt") and T.read(dst.."/mine")=="safe")
end)
T.finish(7)
