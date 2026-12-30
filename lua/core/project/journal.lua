-- The exclusive directory reserves a canonical project for this protocol.
-- Private state is never executable. Only known configuration bytes can be
-- backed up. Creation receipts are required before any recovery unlink.
local M={}
local uv,sha=vim.uv,vim.fn.sha256
local IO=require("core.project.observation_io")
local limit=12*1024^2
local active={}
local session=sha(tostring(uv.hrtime())..":"..uv.os_getpid())
local allowed={["CMakeUserPresets.json"]=true,["CMakePresets.json"]=true,["CMakeLists.txt"]=true,[".project.json"]=true,["cmake/targets.cmake"]=true,
    ["cmake/subprojects.json"]=true,["cmake/subprojects.cmake"]=true}
local function checked(ok,reason) assert(ok,reason) return ok end
local function stat(path)
    local s,err,code=uv.fs_lstat(path)
    assert(s or code=="ENOENT",err)
    return s
end
local function identity(path)
    local s=stat(path)
    if not s then return false end
    assert(s.type=="directory" and uv.fs_realpath(path)==path,"Unsafe directory: "..path)
    return IO.identity(s)
end
local function sync(path)
    local fd=assert(uv.fs_open(path,"r",0))
    local ok,err=uv.fs_fsync(fd)
    assert(uv.fs_close(fd))
    assert(ok,err)
end
local function folder(root,create)
    assert(root:sub(1,1)=="/" and root~="/" and vim.fs.normalize(root,{expand_env=false})==root)
    local state=vim.fn.stdpath("state")
    assert(not IO.inside(root,state) and not IO.inside(state,root),"Unsafe transaction state")
    local base=state.."/cpp-transactions-v1"
    local path="/"
    for part in base:gmatch("[^/]+") do
        path=vim.fs.joinpath(path,part)
        if not stat(path) then
            if not create then return nil end
            local ok,_,reason=uv.fs_mkdir(path,448)
            assert(ok or reason=="EEXIST","Private recovery directory unavailable")
        end
        assert(identity(path))
    end
    local dir=base.."/"..sha(root)
    for _,name in ipairs({base,dir}) do
        local st=stat(name)
        if st then
            assert(identity(name) and st.uid==uv.getuid() and st.mode%512==448,"Unsafe recovery directory")
        end
    end
    return dir
end

function M.pending(root)
    local dir=folder(root,false)
    return dir and stat(dir)~=nil or false
end

function M.digest(bytes)
    if bytes:find("%z") then return sha("binary:"..vim.base64.encode(bytes)) end
    return sha(bytes)
end

local function valid(rel)
    return type(rel)=="string" and #rel<=4096 and rel~="" and rel:sub(1,1)~="/"
        and not rel:find("%c") and not ("/"..rel.."/"):find("/%.%./")
        and vim.fs.normalize("/"..rel,{expand_env=false})=="/"..rel
end

local function pathcheck(j)
    assert(identity(j.dir)==j.lock,"Reservation changed")
    local destination=j.kind=="composition_hold" and not j.identity and not next(j.files)
    assert(identity(vim.fs.dirname(j.root))==j.parent and (destination or identity(j.root)==j.identity),
        "Project directory replaced")
    for path,id in pairs(j.dirs) do
        assert(valid(path) and identity(j.root.."/"..path)==id,"Parent directory changed")
    end
end

local function persist(j)
    local data=vim.json.encode(j)
    local raw=vim.json.encode({schema=1,payload=data,checksum=sha(data)})
    assert(#raw<=limit and identity(j.dir)==j.lock,"Journal limit or reservation changed")
    IO.replace(j.dir,"journal.json",raw,active[j.root].revision,limit,checked,nil,true)
    local bytes,_,st=IO.read(j.dir,j.dir.."/journal.json",limit,true)
    assert(bytes==raw,"Journal write verification failed")
    active[j.root].revision=IO.stamp(st)..":"..sha(bytes)
    sync(j.dir)
end

local members
local function release(j)
    if j.members then
        for _,hold in ipairs(members(j)) do
            active[hold.root]={revision=hold.revision,id=hold.id}
            release(hold)
        end
    end
    local raw,_,s=IO.read(j.dir,j.dir.."/journal.json",limit,true)
    assert(identity(j.dir)==j.lock and raw and IO.stamp(s)..":"..sha(raw)==active[j.root].revision,
        "Recovery evidence changed")
    assert(uv.fs_unlink(j.dir.."/journal.json"))
    active[j.root]=nil
    assert(uv.fs_rmdir(j.dir))
end

function M.start(root,kind,files,originals,digests,coordinator)
    local dir=folder(root,true)
    assert(not stat(dir) and not active[root],"Project reserved or interrupted. Use ProjectRecover")
    local j={root=root,dir=dir,kind=kind,coordinator=coordinator,parent=assert(identity(vim.fs.dirname(root))),
        identity=identity(root),session=session,pid=uv.os_getpid(),id=sha(session..uv.hrtime()),
        files=vim.empty_dict(),dirs=vim.empty_dict(),created={},stage="journaled",committed=false}
    assert(vim.tbl_count(files)<=4096,"Transaction file limit")
    for rel,content in pairs(files) do
        assert(valid(rel),"Invalid transaction path")
        local path=root.."/"..rel
        local original=originals and originals[rel]
        local entry={before=false,after=digests and content or M.digest(content)}
        if original then
            local bytes,_,st=IO.read(root,path,2097152)
            assert(allowed[rel] and bytes==original and st.uid==uv.getuid() and st.mode%4096<512,
                "Unsafe original or changed file: "..rel)
            entry.before,entry.bytes,entry.stamp,entry.mode=sha(bytes),bytes,IO.stamp(st),st.mode%512
        else
            assert(not stat(path),"Destination collision: "..rel)
        end
        local parent=vim.fs.dirname(rel)
        while parent and parent~="." and parent~="" do
            local id=identity(root.."/"..parent)
            if id then j.dirs[parent]=id end
            parent=vim.fs.dirname(parent)
        end
        j.files[rel]=entry
    end
    assert(uv.fs_mkdir(dir,448),"Concurrent project reservation")
    j.lock=identity(dir)
    active[root]={id=j.id,revision=false}
    local ok,err=pcall(function()
        sync(vim.fs.dirname(dir))
        pathcheck(j)
        persist(j)
    end)
    if not ok then
        active[root]=nil
        if identity(dir)==j.lock then uv.fs_rmdir(dir) end -- empty reservation only
        error(err,0)
    end
    return j
end

function M.stage(j,stage)
    if not j then return end
    pathcheck(j)
    if j.members then members(j) end
    j.stage=stage
    persist(j)
end

function M.directory(j,path)
    if not j then return end
    if path==j.root then j.identity=assert(identity(path))
    else j.dirs[path:sub(#j.root+2)]=assert(identity(path)) end
    j.created[#j.created+1]=path==j.root and "." or path:sub(#j.root+2)
    M.stage(j,"applying")
end

function M.check(j,path)
    pathcheck(j)
    local rel=path:sub(#j.root+2)
    local e=assert(j.files[rel])
    if e.before then
        local bytes,_,st=IO.read(j.root,path,2097152)
        assert(st and IO.stamp(st)==e.stamp and sha(bytes)==e.before,"Original changed: "..rel)
    else assert(not stat(path),"Destination collision: "..rel) end
    return e
end

function M.written(j,path)
    if not j then return end
    pathcheck(j)
    local e=j.files[path:sub(#j.root+2)]
    local bytes,_,s=IO.read(j.root,path,32*1024^2)
    assert(bytes and M.digest(bytes)==e.after,"Write verification failed: "..path)
    e.written=IO.stamp(s)
    M.stage(j,"applying")
end

function M.commit(j,permit)
    M.stage(j,"validated")
    for rel,e in pairs(j.files) do
        local path=j.root.."/"..rel
        local data,_,st=IO.read(j.root,path,32*1024^2)
        assert(data and IO.stamp(st)==e.written and M.digest(data)==e.after,"Changed before commit: "..rel)
        sync(path)
    end
    for rel in pairs(j.dirs) do sync(j.root.."/"..rel) end
    sync(j.root)
    sync(vim.fs.dirname(j.root))
    j.committed=true
    -- Once commit publication starts, an I/O failure can be ambiguous.
    -- Leave evidence and never start an automatic reverse transaction.
    local ok,err=pcall(M.stage,j,permit and "refresh_pending" or "committed")
    if not ok then
        active[j.root]=nil
        error("Commit journal uncertain. Source retained. Use ProjectRecover: "..tostring(err),0)
    end
    if permit then permit.journal=j else M.finish(j,"completed") end
end

function M.finish(j,stage)
    if not j then return end
    local ok,err=pcall(function()
        j.stage=stage
        persist(j)
        if stage~="recovery_required" then release(j) end
    end)
    active[j.root]=nil
    for path,id in pairs(j.members or {}) do
        if active[path] and active[path].id==id then active[path]=nil end
    end
    if not ok then require("core.project.dialog").notify("Recovery journal retained. Inspect ProjectRecover: "..tostring(err),vim.log.levels.ERROR) end
end

local function inspect(root)
    local dir=assert(folder(root,false),"No recovery state")
    local raw,err,st=IO.read(dir,dir.."/journal.json",limit,true)
    assert(raw,"Missing or unsafe recovery journal: "..tostring(err))
    local header=IO.decode(raw)
    assert(header.schema==1 and sha(header.payload)==header.checksum,"Invalid journal checksum")
    local j=IO.decode(header.payload)
    assert(j.dir==dir and j.root==root and type(j.id)=="string" and #j.id==64
        and type(j.pid)=="number" and j.pid>0 and j.pid%1==0 and j.pid<=2147483647
        and type(j.session)=="string" and #j.session==64 and type(j.committed)=="boolean"
        and vim.tbl_count(j.files)<=4096 and vim.islist(j.created),"Invalid recovery identity")
    local pre={journaled=true,applying=true,probe=true,validated=true,recovery_required=true,
        rolled_back=true,recovering=true}
    local post={committed=true,refresh_pending=true,refresh_failed=true,authority_pending=true,
        authority_failed=true,completed=true}
    assert((j.committed and post or pre)[j.stage],"Invalid journal stage")
    pathcheck(j)
    local v={root=root,revision=IO.stamp(st)..":"..sha(raw),stage=j.stage,id=j.id,kind=j.kind,
        committed=j.committed,files={},safe=true,dirs=j.created}
    if j.displaced then
        local item=j.displaced
        assert(valid(item.source) and type(item.destination)=="string"
            and vim.startswith(item.destination,dir..".recovery-") and IO.valid_identity(item.identity),
            "Invalid recovery location")
        v.displaced=item
        local st=stat(root.."/"..item.source)
        -- Never replay a move from private data. A precommit interruption
        -- requires the original object back in place before restoring metadata.
        if not j.committed and (not st or IO.identity(st)~=item.identity) then v.safe=false end
    end
    local live,_,code=uv.kill(j.pid,0)
    if j.kind=="composition_hold" then
        assert(not j.members and not next(j.files) and #j.created==0 and j.coordinator~=root,
            "Invalid composition reservation")
        if M.pending(j.coordinator) then v.live,v.safe=true,false end
        v.kind=v.kind.." for "..j.coordinator
    end
    if j.members then members(j) end
    if active[root] or (j.session~=session and (live or code~="ESRCH")) then
        v.safe=false
        v.live=true
    end
    for _,rel in ipairs(j.created) do
        assert(rel=="." or valid(rel) and j.dirs[rel],"Invalid recovery directory")
    end
    for rel,e in pairs(j.files) do
        assert(valid(rel) and type(e.after)=="string" and #e.after==64,"Invalid recovery path")
        assert(e.before==false or allowed[rel] and type(e.bytes)=="string"
            and e.before==sha(e.bytes) and type(e.mode)=="number" and e.mode>=0 and e.mode<512,
            "Invalid or missing recovery bytes")
        local bytes,reason,s=IO.read(root,root.."/"..rel,32*1024^2)
        if j.identity==false and not bytes and e.before==false then reason="missing" end
        local digest=bytes and M.digest(bytes) or false
        local status
        if not bytes and reason~="missing" then status="unsafe"
        elseif digest==e.before then status="original"
        elseif digest==e.after and e.written and IO.stamp(s)==e.written then status="written"
        else status="conflict" end
        if status=="unsafe" or status=="conflict" then v.safe=false end
        v.files[rel]={status=status,before=e.before,after=e.after,current=digest}
    end
    return v,j
end

-- Only the parent owns source receipts. Empty reservations cannot
-- independently restore files, even if the process exits mid-copy.
members=function(j)
    assert(j.kind=="subproject" and vim.tbl_count(j.members)<=18,"Invalid composition")
    local list={}
    for root,id in pairs(j.members) do
        assert(root~=j.root and type(id)=="string","Invalid member")
        if M.pending(root) then
            local dir=folder(root,false)
            local bytes,_,s=IO.read(dir,dir.."/journal.json",limit,true)
            local header=IO.decode(assert(bytes))
            assert(header.schema==1 and sha(header.payload)==header.checksum,"Invalid member checksum")
            local h=IO.decode(header.payload)
            assert(h.kind=="composition_hold" and not h.members and h.id==id and h.root==root
                and h.dir==dir and h.coordinator==j.root and not next(h.files) and #h.created==0,
                "Reservation mismatch")
            pathcheck(h)
            h.revision=IO.stamp(s)..":"..sha(bytes)
            assert(not active[root] or active[root].revision==h.revision,"Reservation changed")
            list[#list+1]=h
        else
            assert(j.committed or j.stage=="recovering" or j.stage=="rolled_back",
                "Missing composition reservation")
        end
    end
    return list
end

function M.compound(root,roots,hashes,originals)
    local ordered=vim.tbl_keys(roots)
    table.sort(ordered)
    local holds,writer={},nil
    local ok,err=pcall(function()
        for _,path in ipairs(ordered) do
            if path==root then
                writer=M.start(root,"subproject",hashes,originals,true)
            else
                holds[path]=M.start(path,"composition_hold",{},nil,nil,root)
            end
        end
        writer.members=vim.empty_dict()
        for path,h in pairs(holds) do writer.members[path]=h.id end
        M.stage(writer,"journaled")
    end)
    if not ok then
        if writer then writer.members=nil M.finish(writer,"rolled_back") end
        for _,h in pairs(holds) do M.finish(h,"rolled_back") end
        error(err,0)
    end
    return writer
end

function M.inspect(root)
    local ok,v=pcall(inspect,root)
    if ok then return v end
    return nil,tostring(v)
end

local function undo(j,v)
    if not j.committed then
        j.session,j.pid=session,uv.os_getpid()
        M.stage(j,"recovering")
        local names=vim.tbl_keys(v.files)
        table.sort(names,function(a,b)
            if a=="cmake/ide-review-required" then return false end
            if b=="cmake/ide-review-required" then return true end
            return a<b
        end)
        for _,rel in ipairs(names) do
            if v.files[rel].status=="written" then
                pathcheck(j)
                local path,e=j.root.."/"..rel,j.files[rel]
                local data,_,s=IO.read(j.root,path,32*1024^2)
                assert(s and IO.stamp(s)==e.written and M.digest(data)==e.after,"Recovery conflict")
                if e.before then
                    assert(s.mode%512==e.mode,"Recovery mode changed")
                    require("core.project.transactions").restore_checked(path,data,e.bytes,e.written)
                    assert(IO.read(j.root,path,2097152)==e.bytes)
                    sync(path)
                else assert(uv.fs_unlink(path)) end
                sync(vim.fs.dirname(path))
            end
        end
        for i=#j.created,1,-1 do
            local rel=j.created[i]
            local path=rel=="." and j.root or j.root.."/"..rel
            local expected=rel=="." and j.identity or j.dirs[rel]
            if identity(path)==expected then uv.fs_rmdir(path) end -- only empty directories
        end
    end
end

function M.abort(j)
    local ok,why=pcall(function()
        local v,current=inspect(j.root)
        assert(v.id==j.id and not j.committed and not current.committed
            and active[j.root].revision==v.revision,"Journal changed")
        for rel,file in pairs(v.files) do
            assert(file.status=="written" or file.status=="original","Conflict: "..rel)
        end
        undo(current,v)
    end)
    M.finish(j,ok and "rolled_back" or "recovery_required")
    return ok and not M.pending(j.root),why
end

local function restore(v)
    local now,j=inspect(v.root)
    assert(not now.live,"Active or uncertain process reservation")
    assert(now.safe and vim.deep_equal(now,v),"Conflicting or changed recovery evidence")
    local guard=j.dir.."/recovering"
    assert(uv.fs_mkdir(guard,448),"Recovery already reserved")
    local lock=identity(guard)
    local ok,err=pcall(function()
        assert(vim.deep_equal(inspect(v.root),v),"Recovery changed")
        for _,buf in ipairs(vim.api.nvim_list_bufs()) do
            local name=vim.api.nvim_buf_get_name(buf)
            if vim.bo[buf].modified and (IO.inside(v.root,name) or IO.inside(v.root,uv.fs_realpath(name) or name)) then
                error("Preserve modified buffers before recovery")
            end
        end
        active[v.root]={id=j.id,revision=v.revision}
        undo(j,v)
    end)
    assert(identity(guard)==lock and uv.fs_rmdir(guard),"Recovery lock changed")
    if not ok then active[v.root]=nil error(err,0) end
    release(j)
    return j.committed and "Source committed. Configure and review explicitly." or "Original files restored."
end

function M.recover(view,confirmed)
    if confirmed~=true then return nil,"Cancelled" end
    local ok,why=require("core.cmake").can_switch_project()
    if not ok or require("core.performance").is_busy() then return nil,why or "Busy" end
    local success,value=pcall(restore,view)
    if success then return true,value end
    return nil,tostring(value)
end

function M.setup()
    if vim.fn.exists(":ProjectRecover")~=0 then return end
    vim.api.nvim_create_user_command("ProjectRecover",function(args)
        local root=args.args~="" and vim.fn.fnamemodify(args.args,":p"):gsub("/+$","") or uv.cwd()
        local v,why=M.inspect(root)
        if not v then return require("core.project.dialog").notify(why,vim.log.levels.WARN) end
        local origin=uv.cwd()
        local lines={root,v.kind.."  "..v.id,"Stage "..v.stage.."   committed "..tostring(v.committed),
            not v.safe and (v.live and "Active or uncertain owner" or "Conflict. Preserve for manual recovery")
            or v.committed and "a  acknowledge only, retain committed source" or "a  restore verified originals",
            "q  cancel"}
        if v.displaced then
            table.insert(lines,"Original  "..v.displaced.source)
            table.insert(lines,"Recovery  "..v.displaced.destination)
            if not v.committed then table.insert(lines,"Restore the original item before recovering declarations.") end
        end
        for _,rel in ipairs(vim.fn.sort(vim.tbl_keys(v.files))) do
            local e=v.files[rel]
            vim.list_extend(lines,{rel.."  "..e.status,"original "..tostring(e.before),
                "expected "..e.after,"current "..tostring(e.current)})
        end
        for _,rel in ipairs(v.dirs) do table.insert(lines,"Created directory "..rel) end
        local b=vim.api.nvim_create_buf(false,true)
        vim.bo[b].bufhidden="wipe"
        vim.api.nvim_buf_set_lines(b,0,-1,false,lines)
        vim.bo[b].modifiable=false
        local w=vim.api.nvim_open_win(b,true,{relative="editor",style="minimal",border="rounded",
            row=2,col=2,title_pos="center",width=math.max(1,vim.o.columns-6),height=math.max(1,vim.o.lines-6),title=" Project recovery "})
        vim.w[w].project_review=true
        require("core.project.surface").style(w)
        vim.wo[w].wrap=true
        local function close() if vim.api.nvim_win_is_valid(w) then vim.api.nvim_win_close(w,true) end end
        for _,key in ipairs({"q","<Esc>","<C-q>"}) do vim.keymap.set("n",key,close,{buffer=b}) end
        if v.safe then vim.keymap.set("n","a",function()
            if origin~=uv.cwd() or not vim.api.nvim_win_is_valid(w) then return end
            close()
            local _,msg=M.recover(v,true)
            require("core.project.dialog").notify(msg)
        end,{buffer=b}) end
    end,{nargs="?",complete="dir"})
end
return M
