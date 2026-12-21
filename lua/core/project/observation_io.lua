-- Shared local read policy for input fingerprints and private state.
local M = {}
local uv = vim.uv

function M.identity(st)
    return table.concat({st.dev,st.ino,st.birthtime.sec,st.birthtime.nsec},":")
end

function M.valid_identity(value)
    return type(value)=="string" and value:match("^%d+:%d+:%-?%d+:%d+$")~=nil
end

function M.stamp(st)
    return table.concat({M.identity(st),st.size,st.mtime.sec,st.mtime.nsec,
        st.ctime.sec,st.ctime.nsec},":")
end

function M.inside(root, path)
    return root == "/" or path == root or vim.startswith(path,root.."/")
end

-- The caller supplies an approved canonical base. Reject links even when
-- they would point back inside. Never open special files or hard links.
function M.read(base, path, limit, private)
    if not M.inside(base,path) or path == base or vim.fs.normalize(path,{expand_env=false}) ~= path
        or uv.fs_realpath(base) ~= base then return nil,"unsafe_path" end
    local current, stat = base, nil
    for part in path:sub(#base+1):gmatch("[^/]+") do
        current = vim.fs.joinpath(current,part)
        local _, code
        stat, _, code = uv.fs_lstat(current)
        if not stat then return nil, code == "ENOENT" and "missing" or "unreadable" end
        if current ~= path and stat.type ~= "directory" then return nil,"unsafe_path" end
    end
    if not stat or stat.type ~= "file" or stat.nlink ~= 1 then return nil,"unsafe_path" end
    if private and (stat.uid ~= uv.getuid() or stat.mode % 64 ~= 0) then return nil,"permissions" end
    if stat.size > limit then return nil,"resource_limit" end
    local stamp = M.stamp(stat)
    local fd = uv.fs_open(path,(uv.constants.O_NONBLOCK or 0)+(uv.constants.O_NOFOLLOW or 0),0)
    if not fd then return nil,"unreadable" end
    local ok, bytes = pcall(function()
        if M.stamp(uv.fs_fstat(fd)) ~= stamp then return end
        local data = uv.fs_read(fd,stat.size,0)
        if data and #data == stat.size and M.stamp(uv.fs_fstat(fd)) == stamp then return data end
    end)
    local closed = uv.fs_close(fd)
    local final = uv.fs_lstat(path)
    if not closed then return nil,"close_failed" end
    if not ok or not bytes or not final or M.stamp(final) ~= stamp or uv.fs_realpath(path) ~= path then
        return nil,"concurrent_change"
    end
    return bytes,nil,stat
end

-- Used for untrusted state and preset metadata. Count structural bytes
-- outside strings. Delegate all JSON syntax to Neovim.
function M.decode(data)
    local depth,tokens,quoted,escaped=0,0,false,false
    for i=1,#data do
        local b=data:byte(i)
        if escaped then escaped=false
        elseif quoted and b==92 then escaped=true
        elseif b==34 then quoted=not quoted
        elseif not quoted then
            if b==91 or b==123 then
                depth=depth+1
                if depth>64 then error("Excessive JSON nesting") end
            elseif b==93 or b==125 then depth=depth-1
            elseif b==44 or b==58 then
                tokens=tokens+1
                if tokens>1500000 then error("Excessive JSON structure") end
            end
        end
    end
    return vim.json.decode(data)
end

-- Single private file replacement. The caller validates the encoded format
-- before entry and supplies its own error boundary and expected revision.
function M.replace(dir,name,data,expected,limit,require_ok,revalidate,durable,public)
    assert(not name:find("/") and #data<=limit)
    local fd,tmp=uv.fs_mkstemp(dir.."/.pending-XXXXXX")
    require_ok(fd,"create_failed")
    local initial=uv.fs_fstat(fd)
    local function owned()
        local st=uv.fs_lstat(tmp)
        return st and initial and M.identity(st)==M.identity(initial)
    end
    local ok,err=pcall(function()
        require_ok(initial and initial.mode%64==0,"permissions")
        require_ok(uv.fs_write(fd,data,0)==#data,"short_write")
        if durable then require_ok(uv.fs_fsync(fd),"sync_failed") end
        local closed=uv.fs_close(fd)
        fd=nil
        require_ok(closed,"close_failed")
        local written=M.read(dir,tmp,limit,true)
        require_ok(written==data and owned(),"write_verification")
        if revalidate then revalidate() end
        local current,reason,st=M.read(dir,dir.."/"..name,limit,not public)
        local revision=current and M.stamp(st)..":"..vim.fn.sha256(current) or false
        require_ok((current or reason=="missing") and revision==expected,"concurrent_state")
        require_ok(owned(),"write_verification")
        require_ok(uv.fs_rename(tmp,dir.."/"..name),"rename_failed")
    end)
    if not ok then
        if fd then pcall(uv.fs_close,fd) end
        if owned() then uv.fs_unlink(tmp) end
        error(err,0)
    end
end

return M
