local M={}
local dialog=require("core.project.dialog")
local uv,fs=vim.uv,vim.fs
local active

function M.active() return active and not active.closed end

function M.open(opts)
    opts=opts or {}
    if M.active() then return end
    local root=opts.root and assert(uv.fs_realpath(opts.root))
    local function allowed(path)
        local real=uv.fs_realpath(path)
        return real and (not root or real==root or vim.startswith(real,root.."/")) and real
    end
    local path=fs.normalize(opts.start~="" and opts.start or uv.cwd())
    if path:sub(1,1)~="/" then path=fs.joinpath(uv.cwd(),path) end
    while vim.fn.isdirectory(path)==0 do
        if path==fs.dirname(path) then break end
        path=fs.dirname(path)
    end
    path=allowed(path) or root or uv.cwd()
    local hidden,entries,created=false,{},nil
    local function load(dir,v,d)
        local real=allowed(fs.normalize(dir))
        local handle=real and uv.fs_scandir(real)
        if not handle then return "Choose an accessible directory"..(root and " within this project" or "") end
        local list={}
        while true do
            local name,kind=uv.fs_scandir_next(handle)
            if not name then break end
            if (hidden or name:sub(1,1)~=".") and not name:find("%c") then
                local full=fs.joinpath(real,name)
                if kind=="directory" or (kind=="link" or not kind or kind=="unknown")
                    and allowed(full) and vim.fn.isdirectory(full)==1 then
                    table.insert(list,{label="▸  "..name.."/",value=full})
                end
            end
        end
        table.sort(list,function(a,b) return a.label:lower()<b.label:lower() end)
        if real~=root and real~="/" then table.insert(list,1,{label="↑  ..",value=fs.dirname(real)}) end
        path,entries,v.path=real,list,real
        d.indices.entries,d.filters.entries=1,nil
    end
    local function create(v,d)
        local name=v.folder
        if name=="" or name=="." or name==".." or name:find("[/%c]") then return "Enter a single folder name" end
        if v.path~=path or allowed(path)~=path then return "Check the current path first" end
        local child=fs.joinpath(path,name)
        local ok,err=uv.fs_mkdir(child,493)
        if not ok then return tostring(err) end
        created=child
        d.focus="entries"
        return load(child,v,d)
    end
    local keys={
        h=function(v,d,render) d.error=load(fs.dirname(path),v,d) render() end,
        ["."]=function(v,d,render) hidden=not hidden d.error=load(path,v,d) render() end,
        s=function(_,_,_,_,submit) submit() end,
        p=function(_,d,render,activate) d.focus="path" render() activate() end,
    }
    local fields={
        {type="input",name="path",label="Current path",default=path},
        {type="list",name="entries",label="Folders   •   h Parent    . Hidden    / Filter",single=true,
            options=function() return entries end,enter=load,empty="No folders",height=10},
    }
    if not opts.readonly then
        table.insert(fields,{type="input",name="folder",label="New folder name",default=opts.new_directory_default,
            accept=function(v,d) if d.quick then d.quick=nil return create(v,d) end end})
        table.insert(fields,{type="action",name="mkdir",label="+ New Folder",run=create})
        keys.n=function(_,d,render,activate) d.quick=true d.focus="folder" render() activate() end
    end
    active=dialog.open({title=opts.readonly and "Open Project" or "Select Folder",nested=true,
        focus="entries",fields=fields,keys=keys,hint=opts.readonly and "p Path   s Open   Esc Cancel" or "p Path   n New folder   s Select",
        submit_label=opts.readonly and "Open Project" or "Select Folder",
        on_change=function(v,name,_,d)
            if not name or name=="path" then
                d.error=load(v.path,v,d)
                if not d.error then d.focus="entries" end
            end
        end,
        validate=function(v)
            if v.path~=path or allowed(path)~=path or vim.fn.isdirectory(path)==0 then return "Check the folder path" end
        end,
        on_submit=function() opts.on_select(path,created==path) end,on_cancel=opts.on_cancel})
end
return M
