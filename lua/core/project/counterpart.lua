local M={}
local V=require("core.project.navigation_model")
local nav=require("core.project.navigation")
local IO=require("core.project.observation_io")
local E=require("core.execution")
local api,uv=vim.api,vim.uv
local method="textDocument/switchSourceHeader"
local pending
local function stem(path) return vim.fs.basename(path):match("^(.+)%.[^.]+$") end

-- A parent graph may describe nested projects. A switch stays within
-- the originating CMake directory boundary even in that graph.
local function boundary(root,path)
    if not IO.inside(root,path) then return end
    local dir=vim.fs.dirname(path)
    for _=1,48 do
        if dir==root then return root end
        if uv.fs_lstat(dir.."/CMakeLists.txt") or uv.fs_lstat(dir.."/CMakePresets.json") then return dir end
        dir=vim.fs.dirname(dir)
    end
end

local function allowed(root,path)
    if #path>4096 or path:find("%c") or not IO.inside(root,path) or vim.fs.normalize(path,{expand_env=false})~=path then return false end
    for part in path:sub(#root+2):gmatch("[^/]+") do
        if part:sub(1,1)=="." or part=="build" or part=="CMakeFiles" or part=="_deps"
            or part:match("^cmake%-build%-") then return false end
    end
    return true
end

local function shares(a,b)
    for name in pairs(a or {}) do if b and b[name] then return true end end
    return false
end

function M.candidates(v,file)
    local kind,name=V.kind(file),stem(file)
    local base=boundary(v.root,file)
    assert(base and name and kind,"Expected a project header or source")
    local here=vim.fs.dirname(file)
    local dirs={[here]=3,[base]=1,[base.."/src"]=1,[base.."/include"]=1}
    local rel=here:sub(#base+2)
    for from,to in pairs({src="include",include="src"}) do
        if rel==from or vim.startswith(rel,from.."/") then
            dirs[base.."/"..to..rel:sub(#from+1)]=2
        end
    end
    local options,seen={},{}
    local input=v.files[file] or {}
    local count=0
    local function candidate(path)
        if seen[path] or not V.kind(path) or V.kind(path)==kind or stem(path)~=name then return end
        seen[path]=true
        if not allowed(v.root,path) then return end
        count=count+1
        assert(count<=128,"Too many plausible counterparts. Use ProjectStructure.")
        local stamp=V.regular(path)
        if not stamp or boundary(v.root,path)~=base then return end
        local f=v.files[path] or {}
        local shared=shares(input.observed,f.observed)
        local declared=not v.record and shares(input.declared,f.declared)
        local rank=(shared and 100 or 0)+(dirs[vim.fs.dirname(path)] or 0)*10+(declared and 1 or 0)
        local names=f.observed and next(f.observed) and f.observed or f.declared or {}
        local members=vim.tbl_keys(names)
        table.sort(members)
        local label=path:sub(#v.root+2).."  •  "..(base==v.root and v.name or base:sub(#v.root+2))
            ..(f.generated and "  Generated" or "")..(shared and "  shared target" or "")
            ..(#members>0 and "  "..table.concat(members,", ",1,math.min(6,#members)) or "  membership unknown")
            ..(#members>6 and (" +%d"):format(#members-6) or "")
        options[#options+1]={path=path,label=label,detail=table.concat(members,", "),rank=rank,stamp=stamp,generated=f.generated}
    end
    for path,f in pairs(v.files) do
        if not v.record or next(f.observed) then candidate(path) end
    end
    for dir in pairs(dirs) do
        for _,ext in ipairs(kind=="header" and {"c","cc","cpp","cxx","C","cu"} or
            {"h","hh","hpp","hxx","H","inl"}) do candidate(dir.."/"..name.."."..ext) end
    end
    table.sort(options,function(a,b)
        if a.rank~=b.rank then return a.rank>b.rank end
        return a.path<b.path
    end)
    return options
end

local function stop(t)
    if t.timer and not t.timer:is_closing() then t.timer:stop() t.timer:close() end
    if t.request then pcall(t.client.cancel_request,t.client,t.request) end
    t.request=nil
end

function M.cancel()
    local t=pending
    pending=nil
    if t then stop(t) end
end

local function valid(t)
    if pending~=t or vim.v.exiting~=vim.NIL or t.win~=api.nvim_get_current_win()
        or t.tab~=api.nvim_get_current_tabpage() or t.buf~=api.nvim_get_current_buf()
        or t.cwd~=vim.fn.getcwd() or api.nvim_buf_get_name(t.buf)~=t.file
        or api.nvim_buf_get_changedtick(t.buf)~=t.tick or V.regular(t.file)~=t.stamp
        or V.root()~=t.root or E.identity(t.root)~=t.identity then return false end
    local now=V.context(t.root,false)
    for _,k in ipairs({"root","preset","epoch","target","launch","last_generation","ready"}) do
        if now[k]~=t.context[k] then return false end
    end
    return true
end

local function guarded(t,fn)
    if pending~=t then return end
    local ok,err=pcall(function()
        if not valid(t) then M.cancel() return end
        fn()
    end)
    if not ok then
        if pending==t then M.cancel() end
        nav.warn(err)
    end
end

local function open(t,path,id)
    assert(boundary(t.root,path)==t.boundary and valid(t),"Expired file selection")
    M.cancel()
    nav.edit(path,id)
end

local function fallback(t)
    -- For synchronous local fallback, start() just verified the engine.
    -- A delayed response requires a fresh check. Both paths validate disk evidence.
    local view=V.prepare(false,not t.client and t.context or nil)
    local choices=M.candidates(view,t.file)
    if #choices==0 then
        M.cancel()
        return nav.warn("No existing counterpart in this project")
    end
    if #choices==1 and not choices[1].generated then return open(t,choices[1].path,choices[1].stamp) end
    local offered={}
    for _,item in ipairs(choices) do offered[item]={item.path,item.stamp} end
    t.opening=true
    vim.ui.select(choices,{prompt="Switch Header / Source",action="Open",subtitle=vim.fs.basename(t.file).."   •   Select matching "..(V.kind(t.file)=="header" and "implementation" or "header"),
        format_item=function(item) return item.path:sub(#view.root+2) end,
        detail=function(item) return item.generated and "Generated" or item.detail end},
        function(choice)
            guarded(t,function()
                if not choice then return M.cancel() end
                local exact=assert(offered[choice],"Unknown counterpart")
                assert(V.current(view),"Project evidence changed. Retry switching.")
                open(t,exact[1],exact[2])
            end)
        end)
    t.opening=false
end

local function client_for(t)
    local best,length,ambiguous=nil,-1,false
    for _,c in ipairs(vim.lsp.get_clients({name="clangd",bufnr=t.buf})) do
        local root=c.root_dir or (c.config and c.config.root_dir)
        if type(root)=="string" and (root==t.boundary or root==t.root)
            and (not c.supports_method or c:supports_method(method,t.buf)) then
            if #root>length then best,length,ambiguous=c,#root,false
            elseif #root==length then ambiguous=true end
        end
    end
    if not ambiguous then return best end
end

local function counterpart(t,uri)
    if type(uri)~="string" or #uri>12288 or not uri:match("^file:///[^/]")
        or uri:find("[?#%c]") or uri:gsub("%%%x%x",""):find("%%") then return end
    local path=vim.uri_to_fname(uri)
    if not allowed(t.root,path) or not V.kind(path) or V.kind(t.file)==V.kind(path)
        or stem(path)~=stem(t.file) then return end
    local id=V.regular(path)
    if id and boundary(t.root,path)==t.boundary then return path,id end
end

local function start()
    M.cancel()
    local win=nav.code_window()
    local file=api.nvim_buf_get_name(0)
    local root=V.root()
    assert(V.kind(file) and stem(file) and allowed(root,file),"Expected a local project header or source")
    local t={win=win,tab=api.nvim_get_current_tabpage(),buf=api.nvim_get_current_buf(),
        tick=api.nvim_buf_get_changedtick(0),file=file,stamp=assert(V.regular(file),"Unsafe or missing source"),
        context=V.context(root,true),root=root,identity=E.identity(root),cwd=vim.fn.getcwd(),
        boundary=assert(boundary(root,file),"Project boundary unavailable")}
    t.client=client_for(t)
    pending=t
    if not t.client then return guarded(t,function() fallback(t) end) end
    local replied=false
    local function answer(err,result,ctx)
        if replied or t~=pending then return end
        replied=true
        if not t.timeout then t.request=nil end
        stop(t)
        guarded(t,function()
            if not err and (not ctx or ctx.client_id==t.client.id and ctx.bufnr==t.buf)
                and client_for(t)==t.client then
                local ok,path,id=pcall(counterpart,t,result)
                if ok and path then return open(t,path,id) end
            end
            fallback(t)
        end)
    end
    local ok,sent,id=pcall(t.client.request,t.client,method,{uri=vim.uri_from_fname(file)},
        vim.schedule_wrap(answer),t.buf)
    if not ok or not sent then return answer(true) end
    t.request=id
    t.timer=vim.defer_fn(function() t.timeout=true answer(true) end,1200)
end

function M.switch()
    local ok,err=pcall(start)
    if not ok then M.cancel() nav.warn(err) end
end

api.nvim_create_autocmd({"BufLeave","WinLeave","TabLeave","DirChanged","VimLeavePre"},{
    group=api.nvim_create_augroup("ProjectCounterpart",{clear=true}),callback=function(event)
        if not pending then return end
        if event.event=="BufLeave" or event.event=="WinLeave" then
            if pending.opening or api.nvim_get_current_win()~=pending.win then return end
        end
        M.cancel()
    end})
return M
