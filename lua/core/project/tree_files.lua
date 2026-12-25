-- Linux release platform. Pin the actual parent directory across mkdirat
-- and renameat2, never follow a replaced final component or clobber a name.
local M={}
local uv=vim.uv
local IO=require("core.project.observation_io")
local E=require("core.execution")
local J=require("core.project.journal")
local function libc()
    assert(uv.os_uname().sysname=="Linux","This filesystem operation requires Linux")
    local ffi=require("ffi")
    ffi.cdef[[
        int mkdirat(int, const char *, unsigned int);
        int renameat2(int, const char *, int, const char *, unsigned int);
    ]]
    return ffi
end
local function pinned(parent,id,fn)
    assert(id and E.identity(parent)==id,"Parent directory changed")
    local fd=assert(uv.fs_open(parent,65536+131072,0)) -- Linux O_DIRECTORY | O_NOFOLLOW
    local ok,why=pcall(function()
        local st=assert(uv.fs_fstat(fd))
        assert(st.type=="directory" and IO.identity(st)==id and E.identity(parent)==id,"Directory was replaced")
        fn(fd)
    end)
    local closed=uv.fs_close(fd)
    assert(ok,why)
    assert(closed,"Could not close directory")
end
function M.part(name)
    assert(type(name)=="string" and name~="" and vim.trim(name)~="","Enter a directory name.")
    assert(#name<=255 and name~="." and name~=".." and not name:find("[/\\:%c]") and not name:match("[%. ]$"),
        "Use one name without separators, controls or a trailing dot or space.")
    local low=name:lower()
    assert(not (low:match("^%.") or low=="cmake" or low=="cmakefiles" or low=="_deps"
        or low=="build" or low:match("^cmake%-build") or low=="project.json"
        or low:match("^cmake.*%.json$") or low:match("%.cmake$") or low=="cmakelists.txt"
        or low=="cmakecache.txt" or low=="compile_commands.json"),"Protected project or build path: "..name)
end
function M.parent(root,path,build)
    assert(IO.inside(root,path) and E.identity(root),"Select a directory in this project")
    local dir=root
    for part in path:sub(#root+2):gmatch("[^/]+") do
        M.part(part)
        dir=dir.."/"..part
        assert(E.identity(dir),"Missing or linked directory: "..dir)
        assert(dir~=build and not uv.fs_lstat(dir.."/CMakeCache.txt") and not uv.fs_lstat(dir.."/.git")
            and not uv.fs_lstat(dir.."/.project.json") and not uv.fs_lstat(dir.."/CMakePresets.json"),
            "Open the independent project or choose a source directory.")
    end
    assert(path==dir and uv.fs_access(path,"WX"),"Directory is unavailable or not writable")
    return E.identity(path)
end

function M.destination(c,name)
    M.part(name)
    local path=c.parent.."/"..name
    assert(path~=c.ctx.dir,"Reserved build directory")
    local st,err,code=uv.fs_lstat(path)
    assert(not st,"A "..(st and st.type or "file").." named "..name.." already exists.")
    assert(code=="ENOENT",err)
    return path
end

function M.create(c,name)
    local ffi=libc()
    c.check()
    local path=M.destination(c,name)
    local j=J.start(c.root,"directory",{})
    local made
    local ok,why=pcall(function()
        pinned(c.parent,c.parentID,function(fd)
            c.check(true)
            M.destination(c,name)
            local rc=ffi.C.mkdirat(fd,name,493)
            if rc~=0 then error("Cannot create directory. Check permissions and name. System error "..ffi.errno()) end
            made=true
            assert(E.identity(path) and E.identity(c.parent)==c.parentID,"Recheck the directory location")
            assert(uv.fs_fsync(fd))
        end)
    end)
    J.finish(j,made and "completed" or "rolled_back")
    if not ok then error((made and "Directory created. Verification failed. " or "")..tostring(why),0) end
    local shown,issue=pcall(c.refresh,path)
    if not shown then error("Directory created. Refresh with r. "..tostring(issue),0) end
end

-- Files-only creation shares the native templates and the project journal,
-- but never requests a CMake operation or a managed declaration permit.
local function free(c,path)
    assert(path~=c.ctx.dir,"Reserved build directory.")
    local _,err,code=uv.fs_lstat(path)
    assert(code=="ENOENT",err and code~="ENOENT" and err or path:sub(#c.root+2).." already exists.")
    for _,b in ipairs(vim.api.nvim_list_bufs()) do
        if vim.api.nvim_buf_is_loaded(b) and vim.api.nvim_buf_get_name(b)==path then
            error("Already open in the editor: "..path:sub(#c.root+2),0)
        end
    end
end

function M.plan(c,kind,name)
    local templates=require("core.project.templates")
    assert(kind=="pair" or kind=="source" or kind=="header","Choose a file type.")
    assert(name~="","Enter a base name.")
    if kind=="source" then name=name:gsub("%.cpp$","")
    elseif kind=="header" then name=name:gsub("%.hpp$","") end
    M.part(name)
    assert(name==vim.trim(name) and not name:find('[%."]') and #name<=251,
        "Use a base name without quotes, extensions or surrounding spaces.")
    local paths,files={},{}
    local function add(file,content)
        local rel=c.dir=="" and file or c.dir.."/"..file
        local path=c.root.."/"..rel
        assert(#path<4096 and path==c.parent.."/"..file,"Invalid destination.")
        free(c,path)
        paths[#paths+1]=rel
        files[rel]=content
    end
    if kind~="header" then add(name..".cpp",templates.source(kind=="pair" and name..".hpp" or nil)) end
    if kind~="source" then add(name..".hpp",templates.header()) end
    return paths,files
end

function M.publish(c,kind,name)
    c.check()
    local paths,files=M.plan(c,kind,name)
    local journal=J.start(c.root,"files",files)
    local made={}
    local ok,why=pcall(function()
        pinned(c.parent,c.parentID,function(parent)
            for _,rel in ipairs(paths) do
                c.check(true)
                local path=c.root.."/"..rel
                free(c,path)
                J.check(journal,path)
                -- wx is O_CREAT|O_EXCL. Linux resolves the pinned descriptor,
                -- so even a renamed parent cannot redirect a write.
                local localpath="/proc/self/fd/"..parent.."/"..vim.fs.basename(rel)
                local fd=assert(uv.fs_open(localpath,"wx",420))
                local receipt={}
                made[rel]=receipt
                local wrote,err=pcall(function()
                    local bytes=files[rel]
                    assert(uv.fs_write(fd,bytes,0)==#bytes,"Incomplete write: "..rel)
                    receipt.stamp=IO.stamp(assert(uv.fs_fstat(fd)))
                    assert(uv.fs_fsync(fd))
                end)
                local closed=uv.fs_close(fd)
                assert(wrote,err)
                assert(closed,"Could not close "..rel)
                c.check(true)
                J.written(journal,path)
                assert(journal.files[rel].written==receipt.stamp,"File changed: "..rel)
            end
            c.check(true)
            J.commit(journal)
        end)
    end)
    if ok then return paths end
    if journal.committed then
        error("Files retained. Check "..table.concat(paths,", ").." and ProjectRecover. "..tostring(why),0)
    end
    -- A collision on member two must not make member one permanent.
    -- Never treat a competing file as ours, even if its text is identical.
    local remaining={}
    for rel,receipt in pairs(made) do
        local reverted=pcall(function()
            pinned(c.parent,c.parentID,function(parent)
                local data,_,st=IO.read(c.root,c.root.."/"..rel,4096)
                assert(st and data==files[rel] and IO.stamp(st)==receipt.stamp)
                local path="/proc/self/fd/"..parent.."/"..vim.fs.basename(rel)
                assert(IO.stamp(assert(uv.fs_lstat(path)))==receipt.stamp)
                assert(uv.fs_unlink(path))
                assert(uv.fs_fsync(parent))
            end)
        end)
        if not reverted then remaining[#remaining+1]=rel end
    end
    J.finish(journal,#remaining>0 and "recovery_required" or "rolled_back")
    if #remaining>0 then
        error("Incomplete rollback. Inspect "..table.concat(remaining,", ").." and ProjectRecover. "..tostring(why),0)
    end
    error("Creation cancelled. No new files retained by the IDE. "..tostring(why),0)
end

function M.move(from,parentID,to,destID,verify)
    local ffi=libc()
    pinned(vim.fs.dirname(from),parentID,function(src)
        pinned(vim.fs.dirname(to),destID,function(dst)
            verify()
            if ffi.C.renameat2(src,vim.fs.basename(from),dst,vim.fs.basename(to),1)~=0 then
                error("Cannot move safely. Check permissions, filesystem and destination. Error "..ffi.errno(),0)
            end
        end)
    end)
end
return M
