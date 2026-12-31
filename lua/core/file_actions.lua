local M={}
local api,uv=vim.api,vim.uv
local files=require("core.files")
local function check(item,ticket)
    assert(files.valid(item),"Document changed. Select it again.")
    if ticket then
        assert(ticket.tick==api.nvim_buf_get_changedtick(item.buf) and ticket.dirty==vim.bo[item.buf].modified,
            "Changes have been updated. Review them again.")
    end
end
function M.ticket(item)
    check(item)
    return {tick=api.nvim_buf_get_changedtick(item.buf),dirty=vim.bo[item.buf].modified}
end

local function guard()
    assert(require("core.cmake").navigation_ready())
    assert(not vim.o.autochdir,"Disable autochdir before switching files.")
    assert(not require("core.project.synchronization").preparing(),"Finish project review first.")
end
function M.browsing(fn)
    local metadata=require("core.project.metadata")
    local previous=metadata.browsing
    metadata.browsing=true
    local ok,why=pcall(fn)
    metadata.browsing=previous
    if not ok then error(why,0) end
end
local function replace(w,b)
    local current=vim.bo[api.nvim_win_get_buf(w)]
    assert(not vim.wo[w].winfixbuf and (current.bufhidden=="" or current.bufhidden=="hide"),
        "This window cannot safely hide its document.")
    assert(vim.o.hidden or not current.modified,"Save this file first or enable hidden buffers.")
    api.nvim_win_set_buf(w,b)
    assert(api.nvim_win_get_buf(w)==b,"Window changed during navigation.")
end
local session=require("core.project.session")
local pending,serial=nil,0
local function clear_view()
    if session.staging or session.ticket or session.active and not session.active.tabs[api.nvim_get_current_tabpage()] then return false end
    for _,w in ipairs(api.nvim_tabpage_list_wins(0)) do
        if vim.w[w].cpp_dialog or vim.w[w].project_review then return false end
    end
    return true
end
M.clear_view=clear_view
local function remember(win)
    local b=api.nvim_win_get_buf(win)
    return {source=files.by[b],win=win,tab=api.nvim_get_current_tabpage(),
        epoch=session.active,view=vim.fn.winsaveview(),tick=api.nvim_buf_get_changedtick(b)}
end
local function active(t)
    return t.epoch==session.active and t.tab==api.nvim_get_current_tabpage()
        and t.win==api.nvim_get_current_win() and files.valid(t.source)
        and t.source.buf==api.nvim_get_current_buf() and not vim.wo.previewwindow and clear_view()
end

-- Only an explicit selection (or cancelling its own temporary popup) may
-- enter Insert. Never move a different split to the original view.
local function restore(item,win,memo)
    if not item or not memo or memo.epoch~=session.active or win~=api.nvim_get_current_win()
        or item.buf~=api.nvim_get_current_buf() or not files.valid(item)
        or vim.wo.previewwindow or vim.fn.mode(1)~="n" or not clear_view() or vim.bo.readonly or not vim.bo.modifiable then return end
    local append=false
    if memo.win==win and memo.tick==api.nvim_buf_get_changedtick(item.buf) then
        vim.fn.winrestview(memo.view)
        append=memo.view.col>=#api.nvim_get_current_line()
    end
    vim.cmd.startinsert({bang=append})
end
function M.resume(t)
    if active(t) then restore(t.source,t.win,t) end
end

local function navigate(item,finish,origin,header)
    local epoch=session.active
    if origin then
        assert(epoch==origin.epoch and origin.tab==api.nvim_get_current_tabpage()
            and api.nvim_win_is_valid(origin.win) and files.valid(origin.source)
            and api.nvim_win_get_buf(origin.win)==origin.source.buf,"Document changed. Select it again.")
    end
    check(item)
    if not finish then assert(clear_view(),"Return to the active workspace first.") end
    local bar=require("core.filebar")
    local target=origin and origin.win or header and header.win or assert(bar.source(),"Return to a source window first.")
    if header then
        assert(header.tab==api.nvim_get_current_tabpage() and header.epoch==epoch and bar.regular(target)
            and api.nvim_win_get_buf(target)==header.buf and session.includes(header.buf) and not session.staging
            and not session.ticket and (not epoch or epoch.tabs[header.tab]),"Workspace changed. Select the file again.")
    end
    local fromEditor=target==api.nvim_get_current_win()
    local source=files.by[api.nvim_win_get_buf(target)]
    if api.nvim_win_get_buf(target)~=item.buf then
        guard()
        for _,w in ipairs(api.nvim_tabpage_list_wins(0)) do
            if api.nvim_win_get_config(w).relative=="" and not vim.wo[w].previewwindow
                and api.nvim_win_get_buf(w)==item.buf then target=w break end
        end
    elseif not finish and target==api.nvim_get_current_win() then return end
    local here=api.nvim_get_current_win()
    M.browsing(function()
        if api.nvim_win_get_buf(target)~=item.buf then replace(target,item.buf) end
        check(item)
        assert(here==api.nvim_get_current_win() and epoch==session.active,"Navigation interrupted.")
        if finish then finish() end
        api.nvim_set_current_win(target)
        assert(api.nvim_get_current_buf()==item.buf and epoch==session.active,"Navigation interrupted.")
    end)
    if source and source~=item and (origin or fromEditor) then
        -- Store just this view, never the operation or a reference to its destination.
        source.insert=origin and origin.source==source and {
            epoch=epoch,win=origin.win,view=origin.view,tick=origin.tick,
        } or nil
    end
    files.invalidate()
    restore(item,target,origin and item==origin.source and origin or item.insert)
end

-- Complete native InsertLeave before changing windows. Put the continuation
-- ahead of typeahead and bind it to this single source and destination.
function M.complete(id)
    local t=pending
    if not t or id~=t.id then return end
    pending=nil
    api.nvim_del_autocmd(t.cleanup)
    local ok,err=pcall(function()
        -- Non-nested user hooks may suppress the target's BufDelete or BufFilePost.
        if type(t.item)=="table" then files.invalidate(t.item.buf) end
        files.flush()
        assert(active(t) and vim.fn.mode(1)=="n","Navigation interrupted.")
        if type(t.item)=="string" then
            if not require("core.open_files").show(t.item,t) then M.resume(t) end
        else
            navigate(t.item,nil,t)
        end
    end)
    if not ok then
        M.resume(t)
        require("core.project.dialog").notify(err,vim.log.levels.WARN)
    end
end
function M.open(item,finish,origin,header)
    if pending then return end
    local ok,why=pcall(function()
        if vim.fn.mode(1):sub(1,1)~="i" then return navigate(item,finish,origin,header) end
        local t=remember(api.nvim_get_current_win())
        if not active(t) or item==t.source then return end
        if type(item)~="string" then check(item) guard() end
        serial=serial+1
        t.item,t.id=item,serial
        local cancel=vim.fn.pumvisible()==1 and "<C-e>" or ""
        local keys=cancel.."<C-\\><C-n><Cmd>lua require('core.file_actions').complete("..serial..")<CR>"
        -- A user hook can interrupt typeahead. Do not keep a live decision
        -- or lock out subsequent inputs if the continuation never runs.
        t.cleanup=api.nvim_create_autocmd("SafeState",{once=true,callback=function()
            if pending==t then pending=nil end
        end})
        pending=t
        api.nvim_feedkeys(vim.keycode(keys),"in",false)
    end)
    if not ok then
        pending=nil
        if finish then return tostring(why) end
        require("core.project.dialog").notify(why,vim.log.levels.WARN)
    end
end

function M.save(item,ticket,path,validate)
    if validate then validate(item) else check(item,ticket) end
    local b=item.buf
    assert(ticket.dirty and not vim.bo[b].readonly,"Read-only file. Changes kept.")
    local name=item.name
    if name=="" then
        assert(path and vim.trim(path)~="" and not path:find("%c"),"Enter a file path.")
        name=vim.fn.fnamemodify(path,":p")
        local dir=vim.fs.dirname(name)
        local _,_,code=uv.fs_lstat(name)
        assert(code=="ENOENT" and uv.fs_realpath(dir)==dir and uv.fs_access(dir,"W"),
            "Choose an unused name in a writable folder.")
        for _,other in ipairs(api.nvim_list_bufs()) do
            assert(api.nvim_buf_get_name(other)~=name,"Name already in use.")
        end
        api.nvim_buf_set_name(b,name)
        assert(api.nvim_buf_get_name(b)==name and not uv.fs_lstat(name),"Destination changed. Save cancelled.")
        vim.b[b].cpp_new_file=true
        files.invalidate(b)
    end
    require("core.execution").write({buf=b,name=name,path=name,stamp=vim.b[b].cpp_saved_stamp,tick=ticket.tick},
        function() return api.nvim_buf_is_valid(b) and api.nvim_buf_get_name(b)==name end)
    if validate then files.invalidate(b) return end
    files.invalidate(b)
    files.flush()
    return assert(files.by[b],"File is no longer listed.")
end

function M.close(item,ticket,discard)
    guard()
    check(item,ticket)
    assert(ticket.dirty==discard,"Review unsaved changes first.")
    local b=item.buf
    local nextfile=files.list[item.index+1] or files.list[item.index-1]
    local views=vim.fn.win_findbuf(b)
    for _,w in ipairs(views) do
        assert(api.nvim_win_get_config(w).relative=="" and not vim.wo[w].winfixbuf,
            "Close the preview or unlock the window first.")
    end
    M.browsing(function()
        local fallback=nextfile and nextfile.buf
        for _,w in ipairs(views) do
            if nextfile then check(nextfile) end
            fallback=fallback or api.nvim_create_buf(true,false)
            check(item,ticket)
            assert(api.nvim_win_get_buf(w)==b,"View changed. Close cancelled.")
            replace(w,fallback)
        end
        assert(#vim.fn.win_findbuf(b)==0,"Document reopened. Close cancelled.")
        guard()
        check(item,ticket)
        api.nvim_buf_delete(b,{force=discard})
    end)
    files.invalidate(b)
    files.flush()
end
return M
