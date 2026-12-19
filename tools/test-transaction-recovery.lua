local T=dofile("tools/test-env.lua")
local uv,base=vim.uv,vim.uv.cwd()
local function fixture(dir)
    local root=dir.."/root"
    T.write(root.."/CMakeLists.txt","# original\n")
    T.write(root.."/untouched","local")
    return root,require("core.project.journal")
end

local function interrupt(root,stage)
    local file=vim.fs.dirname(root).."/interrupt.lua"
    T.write(file,[[
package.path=vim.uv.cwd().."/lua/?.lua;"..package.path
local root,stage=arg[1],arg[2]
local J=require("core.project.journal")
local tx=require("core.project.transactions")
local j=J.start(root,"managed",{["CMakeLists.txt"]="# after\n",["new.cpp"]="new"},
    {["CMakeLists.txt"]="# original\n"})
local function stop(s)
    if stage==s then vim.uv.kill(vim.uv.os_getpid(),9) end
end
stop("journaled")
local path=root.."/CMakeLists.txt"
local e=J.check(j,path)
tx.restore_checked(path,"# original\n","# after\n",e.stamp)
J.written(j,path)
stop("applying")
local fd=assert(vim.uv.fs_open(root.."/new.cpp","wx",384))
assert(vim.uv.fs_write(fd,"new",0)==3)
assert(vim.uv.fs_close(fd))
J.written(j,root.."/new.cpp")
J.stage(j,"validated")
stop("validated")
J.commit(j,{})
stop("refresh_pending")
J.stage(j,"authority_pending")
stop("authority_pending")
error("fault not reached")
]])
    local r=T.system({"nvim","--headless","-u","NONE","-i","NONE","-n","--noplugin","-l",file,root,stage},
        {text=true,cwd=base}):wait(10000)
    assert(r.signal==9,r.stderr)
end

for _,stage in ipairs({"journaled","applying","validated","refresh_pending","authority_pending"}) do
    T.group("child interruption "..stage,function(dir)
        local root,J=fixture(dir)
        interrupt(root,stage)
        assert(J.pending(root))
        local v=assert(J.inspect(root))
        assert(v.stage==stage and v.safe,vim.inspect(v))
        local before=T.read(root.."/CMakeLists.txt")
        local ok,why=J.recover(v,false)
        assert(not ok and why=="Cancelled" and T.read(root.."/CMakeLists.txt")==before)
        assert(J.recover(v,true))
        assert(not J.pending(root) and T.read(root.."/untouched")=="local")
        local committed=stage:find("pending")~=nil
        assert(v.committed==committed and T.read(root.."/CMakeLists.txt")==
            (committed and "# after\n" or "# original\n"))
        assert((uv.fs_stat(root.."/new.cpp")~=nil)==committed)
    end)
end

T.group("reservation covers competing process and live owner recovery refusal",function(dir)
    local root,J=fixture(dir)
    local j=J.start(root,"managed",{})
    local file=dir.."/race.lua"
    T.write(file,[[
package.path=vim.uv.cwd().."/lua/?.lua;"..package.path
local J=require("core.project.journal")
local v=assert(J.inspect(arg[1]))
assert(v.live and not v.safe)
local ok,e=pcall(J.start,arg[1],"managed",{})
assert(not ok and e:find("reserved"))
]])
    local r=T.system({"nvim","--headless","-u","NONE","-i","NONE","-n","--noplugin","-l",file,root},{text=true,cwd=base}):wait()
    assert(r.code==0 and J.pending(root),r.stderr)
    J.finish(j,"rolled_back")
    assert(not J.pending(root))
end)

T.group("external bytes, absent backup and corrupt journal preserved",function(dir)
    local root,J=fixture(dir)
    interrupt(root,"validated")
    local v=assert(J.inspect(root))
    T.write(root.."/new.cpp","user")
    local ok,reason=J.recover(v,true)
    assert(not ok and reason:find("Conflicting") and T.read(root.."/new.cpp")=="user")
    local path=vim.fn.stdpath("state").."/cpp-transactions-v1/"..vim.fn.sha256(root).."/journal.json"
    local header=vim.json.decode(T.read(path))
    local data=vim.json.decode(header.payload)
    data.files["CMakeLists.txt"].bytes=nil
    header.payload=vim.json.encode(data)
    header.checksum=vim.fn.sha256(header.payload)
    T.write(path,vim.json.encode(header))
    local view,why=J.inspect(root)
    assert(not view and why:find("missing recovery bytes"),why)
    T.write(path,"{")
    assert(not J.inspect(root) and J.pending(root) and T.read(root.."/new.cpp")=="user")
end)

T.group("replaced source directory blocks recovery",function(dir)
    local root,J=fixture(dir)
    interrupt(root,"applying")
    assert(uv.fs_rename(root,dir.."/former"))
    T.write(root.."/CMakeLists.txt","user")
    local v,e=J.inspect(root)
    assert(not v and e:find("directory replaced") and T.read(root.."/CMakeLists.txt")=="user",e)
end)

for _,name in ipairs({"fs_fsync","fs_rename","fs_close","fs_write"}) do
    T.group("pre-write journal failure "..name,function(dir,mock)
        local root,J=fixture(dir)
        local fn,hit=uv[name],false
        mock(uv,name,function(...)
            if not hit then
                hit=true
                if name=="fs_close" then fn(...) end
                return nil,"injected journal error"
            end
            return fn(...)
        end)
        local ok,err=pcall(J.start,root,"managed",{["new.cpp"]="text"})
        assert(not ok and hit and (tostring(err):match("failed") or tostring(err):find("short_write")) or (not ok and hit and tostring(err):find("injected")),tostring(err))
        assert(not uv.fs_stat(root.."/new.cpp") and T.read(root.."/CMakeLists.txt")=="# original\n")
    end)
end
T.group("uncertain commit publication preserves source and explicit recovery",function(dir,mock)
    local root,J=fixture(dir)
    local hit=false
    local orig=J.stage
    mock(J,"stage",function(j,stage)
        if stage=="committed" then hit=true error("injected commit failure") end
        return orig(j,stage)
    end)
    local dst=dir.."/copy"
    local ok,err=require("core.project.transactions").clone(root,dst)
    assert(hit and not ok and err:find("Commit journal uncertain") and J.pending(dst),err)
    local v=assert(J.inspect(dst))
    assert(not v.committed and v.stage=="validated" and v.safe and T.read(dst.."/untouched")=="local")
    assert(J.recover(v,true))
    assert(not uv.fs_stat(dst) and T.read(root.."/untouched")=="local")
end)
T.finish(13)
