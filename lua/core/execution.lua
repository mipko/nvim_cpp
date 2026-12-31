-- Bind explicit operations to their workspace and saved inputs.
local M = {}
local uv = vim.uv
local api = vim.api

function M.root(writing)
    local cwd=vim.fn.getcwd()
    local path=vim.fs.root(cwd,{"CMakeLists.txt","CMakePresets.json"})
    if not path then return end
    local root=uv.fs_realpath(path)
    -- nvim_buf_call temporarily enters the buffer being written, which
    -- may itself belong to a verified external target.
    if not writing and (vim.b.cpp_outside_project or vim.b.cpp_source_root and vim.b.cpp_source_root~=root) then return end
    if not require("core.project.session").allows(root) then return end
    local opened=vim.t.cpp_open_root
    if opened and cwd==opened.path and root~=opened.path then return end
    if opened and root==opened.path and M.identity(root)~=opened.identity then return end
    return root
end

function M.identity(root)
    local st = uv.fs_stat(root)
    if st and st.type == "directory" and uv.fs_realpath(root) == root then
        return require("core.project.observation_io").identity(st)
    end
end

local function relevant(path, root, only)
    if not vim.startswith(path, root .. "/") then return false end
    local nearest = vim.fs.root(vim.fs.dirname(path), {"CMakePresets.json",".project.json"})
    if nearest and uv.fs_realpath(nearest) ~= root then return false end
    if only then return path == only end
    if not nearest and not uv.fs_stat(root.."/CMakeLists.txt") then return false end
    local name = vim.fs.basename(path)
    local ext = name:match("%.([^.]+)$")
    local types = { c=true, cc=true, cpp=true, cxx=true, cu=true, h=true,
        hh=true, hpp=true, hxx=true, inl=true, cmake=true }
    return types[ext] or name == "CMakeLists.txt" or name == ".project.json"
        or name == "CMakePresets.json" or name == "CMakeUserPresets.json"
end

local function stamp(path)
    local st=uv.fs_lstat(path)
    if st and st.type=="file" and st.nlink==1 then
        return require("core.project.observation_io").stamp(st)
    end
end

function M.track_saves()
    api.nvim_create_autocmd({"BufReadPost","BufWritePost","BufNewFile","BufFilePost","FileType"},{
        group=api.nvim_create_augroup("CppSaveBeforeBuild",{clear=true}),
        callback=function(event)
            local path=api.nvim_buf_get_name(event.buf)
            if vim.bo[event.buf].buftype~="" then return end
            if path=="" then
                vim.b[event.buf].cpp_unnamed_root=M.root()
            elseif event.event~="FileType" then
                vim.b[event.buf].cpp_saved_stamp=event.event~="BufFilePost" and stamp(path) or nil
                vim.b[event.buf].cpp_new_file=event.event=="BufNewFile" and not uv.fs_lstat(path)
            end
        end,
    })
end

-- Use Neovim's normal write path, including format-on-save hooks. Recheck
-- the destination after earlier buffers and pre-write hooks have run.
function M.write(item,valid)
    local buf,path=item.buf,item.path
    local function check()
        assert(item.name==path and api.nvim_buf_get_name(buf)==path,"Unsafe file alias")
        assert(not vim.bo[buf].readonly,"Buffer is read-only")
        local st=uv.fs_lstat(path)
        if st then
            assert(st.type=="file" and st.nlink==1 and uv.fs_realpath(path)==path,"Unsafe file link")
            assert(vim.b[buf].cpp_saved_stamp==stamp(path) and item.stamp==stamp(path),"File changed on disk. Review and save manually.")
            assert(uv.fs_access(path,"W"),"Permission denied")
        else
            local dir=vim.fs.dirname(path)
            assert(vim.b[buf].cpp_new_file and not item.stamp and uv.fs_realpath(dir)==dir,"Missing file. Review and save manually.")
        end
    end
    assert(valid() and api.nvim_buf_is_loaded(buf) and api.nvim_buf_get_changedtick(buf)==item.tick,
        "Buffer or project changed. Review and save manually.")
    check()
    -- Neovim can clear 'modified' after a BufWritePost hook edits text.
    -- Remember the formatted contents at the end of BufWritePre too.
    local function digest()
        return vim.fn.sha256(vim.base64.encode(vim.mpack.encode(api.nvim_buf_get_lines(buf,0,-1,false))))
    end
    local formatted
    local guard=api.nvim_create_autocmd("BufWritePre",{buffer=buf,callback=function()
        check()
        assert(valid(true),"Workspace changed during save")
        formatted=digest()
    end})
    local ok,err=pcall(api.nvim_buf_call,buf,function() vim.cmd("silent write") end)
    pcall(api.nvim_del_autocmd,guard)
    if formatted and api.nvim_buf_is_loaded(buf) and digest()~=formatted then
        vim.bo[buf].modified=true
        error("Buffer edited by a post-write hook. Check changes and save again.",0)
    end
    if not ok then error(err,0) end
    local after=stamp(path)
    assert(after and after~=item.stamp and after==vim.b[buf].cpp_saved_stamp
        and api.nvim_buf_get_name(buf)==path and not vim.bo[buf].modified,"Write did not finish cleanly. Check file and write hooks.")
    assert(valid(),"Workspace changed during save")
end

local function dirty(root, only)
    local entries = {}
    for _, buf in ipairs(api.nvim_list_bufs()) do
        if api.nvim_buf_is_loaded(buf) and vim.bo[buf].buftype == ""
            and vim.bo[buf].modified then
            local name = api.nvim_buf_get_name(buf)
            if name ~= "" then
                local path = uv.fs_realpath(name) or vim.fs.normalize(name)
                if relevant(path, root, only) then
                    entries[#entries+1] = {
                        buf=buf, name=name, path=path, stamp=stamp(path), tick=api.nvim_buf_get_changedtick(buf),
                    }
                end
            end
        end
    end
    return entries
end

M.dirty=dirty
function M.prepare(root, valid, disk_only, only)
    local list=dirty(root,only)
    if not disk_only and vim.g.cpp_save_before_build==true then
        local sources=vim.tbl_filter(function(item)
            return require("core.project.navigation_model").kind(item.path)
                and require("core.project.metadata").root(item.path)==root
        end,list)
        if #sources<#list then
            require("core.project.dialog").notify("Using saved configuration files.",vim.log.levels.WARN)
        end
        list=sources
    end
    if #list>0 and (disk_only or vim.g.cpp_save_before_build~=true) then
        require("core.project.dialog").notify("Using saved files. Unsaved edits are excluded.",vim.log.levels.WARN)
    elseif #list>0 then
        for _, item in ipairs(list) do
            local buf = item.buf
            if not valid() or not api.nvim_buf_is_loaded(buf)
                or api.nvim_buf_get_name(buf) ~= item.name
                or api.nvim_buf_get_changedtick(buf) ~= item.tick
                or item.name~=item.path or uv.fs_realpath(item.name) ~= item.path
                or not vim.b[buf].cpp_saved_stamp or vim.b[buf].cpp_saved_stamp~=stamp(item.path)
                or not relevant(item.path, root, only) then
                return nil, "Cancelled: file or workspace changed, save manually"
            end
            local ok, err = pcall(M.write,item,valid)
            if not ok or vim.bo[buf].modified then
                return nil, "Save failed: " .. tostring(err or item.name)
            end
        end
    end
    if not valid() then return nil, "Cancelled: workspace changed" end
    return true,nil,#list>0 and (disk_only or vim.g.cpp_save_before_build~=true)
end

function M.valid(op,writing)
    local p = op.project
    return not op.cancelled and op.tab==api.nvim_get_current_tabpage() and op.cwd==vim.fn.getcwd()
        and p.operation == op and p.root == op.root and M.root(writing) == op.root
        and M.identity(op.root) == op.identity
        and p.target == op.target and p.preset == op.preset
end

function M.begin(p, action, disk_only, only, selecting, restart)
    if not p then return nil, "No active CMake project" end
    if p.busy then return nil, "CMake is busy" end
    local ok,reason=require("core.cmake").can_switch_project(restart)
    if not ok then return nil,reason end
    local checked,pending=pcall(require("core.project.journal").pending,p.root)
    if not checked or pending then return nil,"Project reserved or interrupted. Inspect ProjectRecover." end
    if only then
        only = uv.fs_realpath(only) or vim.fs.normalize(only)
        if not relevant(only, p.root, only) then
            return nil, "Cancelled: source outside active project"
        end
    end
    local op = {action=action,project=p, root=p.root, target=p.target, preset=p.preset,
        cwd=vim.fn.getcwd(), tab=api.nvim_get_current_tabpage(),
        identity=M.identity(p.root)}
    if not op.identity or op.identity ~= p.identity or M.root() ~= p.root then
        return nil, "Cancelled: project changed"
    end
    p.review_epoch=(p.review_epoch or 0)+1
    p.operation = op
    local ok,err=true,nil
    if not selecting then
        ok,err,op.saved_files=M.prepare(p.root,function() return M.valid(op) end,disk_only,only)
    end
    if not ok then
        if p.operation == op then p.operation = nil end
        return nil, err
    end
    return op
end

return M
