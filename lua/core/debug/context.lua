-- A context is a single selection at one stop. Object identity matters:
-- adapters can recycle frame ids and variable references after any resume.
local api=vim.api
local dap=require("dap")
local M={notify=require("core.project.dialog").notify}
function M.here()
    return M.tab==api.nvim_get_current_tabpage() and (not vim.t.cpp_dock_root or vim.t.cpp_dock_root==M.root)
end
function M.available()
    if not M.session or M.here() then return true end
    M.notify("Return to the active debugger tab")
    return false
end
function M.live(c)
    return c and M.current==c and M.here() and dap.session()==c.session
        and c.session.stopped_thread_id==c.thread and c.session.current_frame==c.frame
end
function M.get()
    if M.live(M.current) then return M.current end
    M.notify("Pause in the active project's debugger first")
end
function M.request(c,cmd,args,cb)
    if not M.live(c) then return end
    c.session:request_with_timeout(cmd,args,3500,function(err,res)
        if not M.live(c) then return end
        if err or not res then
            local why=err and (err.message or ((err.body or {}).error or {}).format or tostring(err)) or "No response"
            return cb(why:gsub("%s+"," "):sub(1,250),nil)
        end
        cb(nil,res)
    end)
end
function M.evaluate(c,expr,cb)
    M.request(c,"evaluate",{context="watch",expression=expr,frameId=c.frame.id},cb)
end
function M.bind(session)
    M.session=session
    M.root=session.config.cwd or vim.t.cpp_dock_root or vim.fn.getcwd()
    M.tab=api.nvim_get_current_tabpage()
    M.width,M.endian=require("core.debug.bytes").target(session.config)
end
function M.select(s)
    if s~=M.session or not s.current_frame or not s.stopped_thread_id then return end
    local f=s.current_frame
    local frames=(s.threads[s.stopped_thread_id] or {}).frames or {}
    local depth=0
    for i,v in ipairs(frames) do if v.id==f.id then depth=#frames-i+1 break end end
    local scope=table.concat({s.stopped_thread_id,depth,f.name or "",(f.source or {}).path or ""},"|")
    M.current={session=s,thread=s.stopped_thread_id,frame=f,scope=scope}
    return M.current
end
return M
