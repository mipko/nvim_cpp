-- Stream to the existing workspace output region. Quickfix remains the
-- navigable diagnostic list, including when the output has been hidden.
local M={}
local api=vim.api
local workspace=require("core.workspace")
local S=require("core.project.surface")
local limit=256*1024
local visible_jobs={}
local function visible(job)
    return job.win and api.nvim_win_is_valid(job.win) and api.nvim_win_get_buf(job.win)==job.buf
end
local function hide(job)
    if visible(job) then api.nvim_win_hide(job.win) end
end
local function diagnostics(job)
    if job.tab~=api.nvim_get_current_tabpage() then return end
    if job.qf and vim.fn.getqflist({id=0}).id~=job.qf then
        return require("core.project.dialog").notify("The diagnostic list has changed.")
    end
    hide(job)
    workspace.focus()
    vim.cmd("belowright copen "..math.min(10,math.floor(vim.o.lines*.28)))
    vim.w.cpp_output=true
    vim.wo.winbar="%#IdeTitle#  BUILD OUTPUT  |  Enter  Open diagnostic"
    workspace.anchor()
end
local function draw(job,state)
    job.status=state
    if not visible(job) then return end
    local w=api.nvim_win_get_width(job.win)
    local rows={{{S.fit("  "..job.caption.."   |   "..state,w),state=="Failed" and "IdeError" or "IdeAccent"}}}
    local op=job.op
    if op.saved_count>0 then
        rows[#rows+1]={{("  Saved %d modified file%s."):format(op.saved_count,op.saved_count==1 and "" or "s")}}
    end
    if op.save_warning then rows[#rows+1]={{"  "..op.save_warning,"IdeWarn"}} end
    local lines=vim.split(job.text,"\n",{plain=true,trimempty=true})
    -- Keep the status and save result visible even for verbose compilers.
    -- The full bounded diagnostic stream is available through quickfix.
    local room=math.max(1,api.nvim_win_get_height(job.win)-#rows-1)
    if state=="Failed" and #lines>room then
        local excerpt={}
        for _,s in ipairs(lines) do
            if s:find("error:") or s:find("CMake Error") or s:find("failed:") then excerpt[#excerpt+1]=s end
        end
        if #excerpt>0 then lines=excerpt end
    end
    for i=math.max(1,#lines-room+1),#lines do
        local s=lines[i]:gsub(vim.pesc(op.root.."/"),"")
        local hl=s:find("error:") or s:find("Error") or s:find("FAILED") or s:find("failed:")
        rows[#rows+1]={{"  "..vim.fn.strtrans(s:sub(1,2048)),hl and "IdeError" or nil}}
    end
    S.paint(job.buf,rows)
    api.nvim_win_set_cursor(job.win,{#rows,0})
end

local function size(win)
    api.nvim_win_set_height(win,math.min(10,math.max(4,math.floor(vim.o.lines*.29))))
end
function M.resize()
    for win,job in pairs(visible_jobs) do
        if visible(job) then
            size(win)
            draw(job,job.status)
        else visible_jobs[win]=nil end
    end
end
function M.quickfix()
    for _,job in pairs(visible_jobs) do
        if visible(job) and job.tab==api.nvim_get_current_tabpage() and job.qf==vim.fn.getqflist({id=0}).id then
            return diagnostics(job)
        end
    end
    vim.cmd("copen")
end

local retained=setmetatable({},{__mode="v"})
local function attach(job,buf)
    local win=vim.fn.bufwinid(buf)
    if win==-1 then
        workspace.bottom(10)
        win=api.nvim_get_current_win()
        api.nvim_win_set_buf(win,buf)
        vim.w[win].cpp_output=true
    end
    job.buf,job.win=buf,win
    if not visible_jobs[win] then
        api.nvim_create_autocmd("WinClosed",{pattern=tostring(win),once=true,
            callback=function() visible_jobs[win]=nil end})
    end
    visible_jobs[win]=job
    size(win)
    S.style(win)
    vim.wo[win].winbar="%#IdeTitle#  BUILD OUTPUT"
    vim.wo[win].number=false
    vim.wo[win].relativenumber=false
    vim.wo[win].signcolumn="no"
    retained[buf]=job
end

function M.retained(job)
    return job and job.tab==api.nvim_get_current_tabpage() and job.buf
        and job.buf==vim.t.cpp_build_output and api.nvim_buf_is_valid(job.buf)
        and retained[job.buf]==job
end

-- Reopen the retained buffer only. Do not allocate a new job or stream.
function M.reveal(job)
    if not M.retained(job) then return end
    if not visible(job) then
        attach(job,job.buf)
        draw(job,job.status)
    end
    api.nvim_set_current_win(job.win)
end

function M.start(op,phase)
    local p=op.project
    local name=p.multi and (p.configuration or "") or ""
    local preset=phase=="Configuring" and op.requested or p.preset
    local label=p.tree and vim.fs.basename(p.dir) or preset
    local job={tab=op.tab,op=op,text="",phase=phase,caption=(label or "CMake")..
        (name~="" and " / "..name or "").."   |   "..(op.effective_target or op.build_target or p.target)..(op.build_recipe and " / "..op.build_recipe or "")}
    if #api.nvim_list_uis()>0 then
        local origin=api.nvim_get_current_win()
        local buf=vim.t.cpp_build_output
        if not buf or not api.nvim_buf_is_valid(buf) then
            buf=api.nvim_create_buf(false,true)
            vim.bo[buf].bufhidden="hide"
            vim.bo[buf].filetype="cpp_build"
            vim.bo[buf].undolevels=-1
            vim.t.cpp_build_output=buf
        end
        attach(job,buf)
        vim.keymap.set("n","<CR>",function() if job.qf then diagnostics(job) end end,{buffer=buf,desc="Open diagnostics when available"})
        vim.keymap.set("n","q",workspace.close,{buffer=buf,desc="Hide build output"})
        if api.nvim_win_is_valid(origin) then api.nvim_set_current_win(origin) else workspace.focus() end
        workspace.paint()
        draw(job,phase.."...")
    end
    function job.read(err,chunk)
        if job.done or not (chunk or err) then return end
        job.text=(job.text..(chunk or tostring(err))):sub(-limit)
        if not job.queued and job.buf then
            job.queued=true
            vim.schedule(function()
                vim.defer_fn(function()
                    job.queued=false
                    if not job.done then draw(job,phase.."...") end
                end,40)
            end)
        end
    end
    function job.finish(status)
        job.done=true
        job.qf=vim.fn.getqflist({id=0}).id
        draw(job,status)
        if status=="Built" and op.kind=="debug" then hide(job) end
    end
    return job
end

function M.failure(op,phase,reason,job)
    if #api.nvim_list_uis()==0 or op.tab~=api.nvim_get_current_tabpage() then return end
    local p=op.project
    local cfg=phase=="Configuring"
    local detail=tostring(reason):gsub("^.-%.lua:%d+: ","")
    if not cfg and detail:find("error:") then detail="Compilation failed." end
    if vim.g.cpp_ascii then detail=detail:gsub("•","-") end
    local details={{"Target       "..(op.effective_target or op.build_target or p.target),"IdeLabel"},
        {(p.tree and "Configuration" or "Preset      ").." "..(cfg and op.requested or p.preset or "")..
            (p.multi and " / "..p.configuration or ""),"IdeLabel"},{""},
        {"!  "..detail,"IdeError"},
        {cfg and "Build has not been started." or "Your previous executable has not been launched.","IdeLabel"}}
    require("core.project.save_dialog").open({title=cfg and "Configuration Failed" or "Build Failed",
        details=details,view=job and "View Build Errors" or "View File"},function(view)
        if not view then return end
        if job then diagnostics(job) else workspace.focus() end
    end)
end
return M
