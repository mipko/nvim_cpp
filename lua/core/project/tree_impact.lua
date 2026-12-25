-- Explicit, bounded review evidence. A graph describes membership, never
-- ownership. Filesystem authority is limited to this exact confirmed item.
local M={}
local api,uv=vim.api,vim.uv
local F=require("core.project.tree_files")
local IO=require("core.project.observation_io")
local J=require("core.project.journal")
local E=require("core.execution")
local function sorted(set)
    local keys=vim.tbl_keys(set)
    table.sort(keys)
    return keys
end

local function inventory(path)
    local entries,bytes={},0
    local function visit(file,rel,depth)
        assert(depth<=32 and #entries<2048,"Too many items. Review a smaller directory.")
        F.part(vim.fs.basename(file))
        local st=assert(uv.fs_lstat(file))
        assert(st.uid==uv.getuid() and uv.fs_realpath(file)==file,"Linked or unowned item: "..file)
        local row={rel=rel,kind=st.type,id=IO.identity(st),mode=st.mode,mtime=st.mtime,nlink=st.nlink}
        entries[#entries+1]=row
        if st.type=="file" then
            bytes=bytes+st.size
            assert(st.nlink==1 and bytes<=32*1024^2,"Linked file or review exceeds 32 MiB: "..file)
            local data=assert(IO.read(vim.fs.dirname(file),file,32*1024^2),"Cannot verify "..file)
            row.digest=J.digest(data)
        elseif st.type=="directory" then
            local scan=assert(uv.fs_scandir(file))
            local names={}
            while true do
                local name=uv.fs_scandir_next(scan)
                if not name then break end
                assert(#names<2048,"Directory exceeds review limit")
                names[#names+1]=name
            end
            table.sort(names)
            for _,name in ipairs(names) do visit(file.."/"..name,rel.."/"..name,depth+1) end
        else error("Unsupported link or special file: "..file,0) end
        local after=assert(uv.fs_lstat(file))
        assert(IO.stamp(after)==IO.stamp(st),"Item changed during inspection.")
    end
    visit(path,"",0)
    return entries
end

local function tracked(root,rel)
    local git=false
    for dir in vim.fs.parents(root.."/"..rel) do
        if uv.fs_lstat(dir.."/.git") then git=true break end
    end
    if not git then return {} end
    local r=vim.system({"git","--no-optional-locks","--literal-pathspecs","-c","core.fsmonitor=false",
        "ls-files","--cached","-z","--",rel},{cwd=root,clear_env=true,env={PATH="/usr/bin:/bin",LC_ALL="C"}}):wait(3000)
    assert(r.code==0,"Cannot inspect Git index. Check repository access.")
    local files={}
    for name in r.stdout:gmatch("[^%z]+") do files[name]=true end
    return files
end

function M.buffers(path)
    local changed,all={},{}
    for _,b in ipairs(api.nvim_list_bufs()) do
        if api.nvim_buf_is_loaded(b) and vim.bo[b].buftype=="" then
            local name=api.nvim_buf_get_name(b)
            local file=uv.fs_realpath(name) or name
            if IO.inside(path,name) or IO.inside(path,file) then
                all[b]=name
                if vim.bo[b].modified then
                    local st=uv.fs_lstat(file)
                    changed[#changed+1]={name=name,path=file,stamp=st and IO.stamp(st),buf=b,tick=api.nvim_buf_get_changedtick(b)}
                end
            end
        end
    end
    return changed,all
end

function M.review(c)
    local path=assert(c.path,"Select a project file or directory.")
    assert(IO.inside(c.root,path) and c.root~=path,"The project root is protected.")
    assert(not c.ctx.dir or not IO.inside(path,c.ctx.dir),"The build directory is protected.")
    for _,key in ipairs({"config","state","data","cache"}) do
        local private=vim.fn.stdpath(key)
        assert(not IO.inside(path,private) and not IO.inside(private,path),"Private IDE directories are protected.")
    end
    for input in pairs(c.view.record and c.view.record.latest.inputs.files or {}) do
        assert(not IO.inside(path,input),"Protected CMake configuration input: "..input)
    end
    local toolchain=vim.env.CMAKE_TOOLCHAIN_FILE
    if toolchain and toolchain~="" then
        local name=toolchain:sub(1,1)=="/" and toolchain or c.root.."/"..toolchain
        assert(not IO.inside(path,uv.fs_realpath(name) or name),"Protected toolchain file.")
    end
    local rel=path:sub(#c.root+2)
    local rows=inventory(path)
    local git=tracked(c.root,rel)
    local changed,buffers=M.buffers(path)
    local a={path=path,rel=rel,rows=rows,git=git,dirty=changed,buffers=buffers,files={},details={},
        directory=rows[1].kind=="directory",count=math.max(1,#rows-1),tracked=0}
    local targets={}
    for _,r in ipairs(rows) do
        local name=rel..r.rel
        local member=c.view.files[c.root.."/"..name]
        local owners={}
        if member then
            assert(not member.external and not member.generated,"Generated or external file: "..name)
            for t in pairs(member.declared) do
                a.files[name]=true
                owners[t]=true
            end
            for t in pairs(member.observed) do
                if not member.declared[t] then a.external=true end
                owners[t]=true
            end
        end
        for t in pairs(owners) do targets[t]=true end
        if git[name] then a.tracked=a.tracked+1 end
        a.details[#a.details+1]=(git[name] and "Git  " or "     ")..name..(r.kind=="directory" and "/" or "")
            ..(next(owners) and "  -> "..table.concat(sorted(owners),", ") or "")
    end
    for name,member in pairs(c.view.files) do
        if IO.inside(path,name) and not uv.fs_lstat(name) and (next(member.declared) or next(member.observed)) then
            error("Missing registered item. Review "..name)
        end
    end
    a.targets=table.concat(sorted(targets),", ")
    return a
end

function M.recheck(c,a)
    c.check()
    assert(require("core.project.navigation_model").current(c.view),"Project changed. Reopen the review.")
    assert(vim.deep_equal(M.review(c),a),"Contents, buffers or registrations changed. Review again.")
end

-- A single no-replace rename preserves every descendant and all bytes.
-- The durable journal names the destination before the move. Never erase it.
function M.transfer(c,a)
    local stage={}
    function stage.apply(j)
        assert(uv.fs_lstat(j.dir).dev==uv.fs_lstat(a.path).dev,
            "Recovery requires private state on the same filesystem.")
        local dir=assert(uv.fs_mkdtemp(j.dir..".recovery-XXXXXX"))
        local id=assert(E.identity(dir))
        local st=assert(uv.fs_lstat(dir))
        assert(st.mode%512==448 and st.uid==uv.getuid() and st.dev==uv.fs_lstat(a.path).dev,
            "Recovery requires private state on the same filesystem.")
        local dest=dir.."/"..vim.fs.basename(a.path)
        stage.path=dest
        j.displaced={source=a.rel,destination=dest,identity=a.rows[1].id}
        J.stage(j,"applying")
        local function verify()
            assert(vim.deep_equal(tracked(c.root,a.rel),a.git),"Git index changed. Review again.")
            c.check(true,next(a.files)~=nil)
            assert(vim.deep_equal(inventory(a.path),a.rows),
                "Deletion impact changed. Reopen the review.")
            assert(#M.buffers(a.path)==0,"Modified buffers. Review again.")
            assert(E.identity(c.parent)==c.parentID and E.identity(dir)==id,"Directory changed")
        end
        F.move(a.path,c.parentID,dest,id,verify)
        stage.restore=function()
            F.move(dest,id,a.path,c.parentID,function()
                assert(vim.deep_equal(inventory(dest),a.rows),"Recovery item changed.")
            end)
        end
        assert(vim.deep_equal(inventory(dest),a.rows) and not uv.fs_lstat(a.path),"Recovery verification failed.")
        for _,folder in ipairs({c.parent,dir,vim.fs.dirname(dir)}) do
            local fd=assert(uv.fs_open(folder,"r",0))
            local ok=uv.fs_fsync(fd)
            uv.fs_close(fd)
            assert(ok,"Could not sync recovery location.")
        end
    end
    return stage
end

function M.plain(c,a,stage)
    local j=J.start(c.root,"filesystem",{})
    local ok,err=pcall(function()
        stage.apply(j)
        J.commit(j)
    end)
    if ok then return end
    if j.committed then error(tostring(err).." Check "..tostring(stage.path),0) end
    local restored,why=true,nil
    if stage.restore then restored,why=pcall(stage.restore) end
    J.finish(j,restored and "rolled_back" or "recovery_required")
    assert(restored,"Incomplete recovery. Inspect "..tostring(stage.path).." and ProjectRecover. "..tostring(why))
    error(err,0)
end
return M
