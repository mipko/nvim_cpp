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
-- Read-only selection. Keep lexical spellings (including compiler symlinks).
-- Directory enumeration is separate from drawing, and only visible rows are statted.
function M.choose(root,value,kind,accept,complete)
    local U=require("core.project.preset_pages")
    local S=require("core.project.surface")
    local directory=kind=="directory"
    local filter,hidden,dir,entries,index,problem="",false,nil,{},1
    local function classify(path)
        local st=uv.fs_stat(path)
        if st and st.type=="directory" then return "Folder" end
        if not directory and st and st.type=="file" and uv.fs_access(path,kind=="compiler" and "X" or "R") then
            return kind=="compiler" and "Executable" or "File"
        end
        return "Unavailable"
    end
    local names={}
    local function search(s)
        filter,index,entries,problem=s,1,{".."},nil
        for _,name in ipairs(names) do
            if (hidden or name:sub(1,1)~=".") and name:lower():find(s:lower(),1,true) then
                entries[#entries+1]=name
            end
        end
        if #entries>1 and s~="" then index=2 end
    end
    local function load(path,s)
        local scan=uv.fs_access(path,"RX") and uv.fs_scandir(path)
        if not scan then problem="Cannot read this directory. Check permissions." return end
        dir,names=path,{}
        while true do
            local name=uv.fs_scandir_next(scan)
            if not name then break end
            if not name:find("%c") then names[#names+1]=name end
        end
        search(s or "")
    end
    local start=value:gsub("^%${sourceDir}",function() return root end)
    if start=="" or start:find("%$") then start=root end
    if start:sub(1,1)~="/" then start=fs.joinpath(root,start) end
    local prefix=complete and not start:match("/$") and fs.basename(start) or ""
    if complete and prefix~="" or classify(start)~="Folder" then start=fs.dirname(start) end
    while start~="/" and classify(start)~="Folder" do start=fs.dirname(start) end
    hidden=prefix:sub(1,1)=="."
    load(start,prefix)
    if not dir then load(root) problem="Cannot open the starting folder." end
    if not dir then return U.lines("Browse",{"Cannot read this folder."}) end
    local function select(d,use)
        local name=entries[index]
        local path=use and dir or name==".." and fs.dirname(dir) or fs.joinpath(dir,name)
        local typ=classify(path)
        if typ=="Unavailable" or use and (typ~="Folder" or not uv.fs_access(path,"RX")) then
            problem="Unavailable. Check the file type and permissions."
        elseif not use and typ=="Folder" then load(path)
        else return d:close(function() accept(path) end) end
        d.render()
    end
    local function find(d,c)
        d.focus="filter" d.render()
        U.input(d,c or filter,function(s) search(s) d.focus="list" end)
    end
    local function toggle(d) hidden=not hidden search(filter) d.render() end
    local function home(d) load(uv.os_homedir()) d.focus="list" d.render() end
    U.page(directory and "Choose Directory" or kind=="compiler" and "Choose Compiler" or "Choose File","list",function(d)
        d:line(S.fit(dir,d.w-4),"IdeAccent")
        U.field(d,"filter","Filter",filter=="" and "Type to search" or filter,function() find(d) end)
        d:control("list",function() select(d) end)
        local count=math.max(2,math.min(12,vim.o.lines-13))
        local first=math.max(1,math.min(index-math.floor(count/2),#entries-count+1))
        for i=first,math.min(#entries,first+count-1) do
            local name=entries[i]
            local typ=name==".." and "Parent" or classify(fs.joinpath(dir,name))
            local focus=d.focus=="list" and index==i
            local hl=focus and "IdeFocus" or typ=="Unavailable" and "IdeMuted" or typ=="Folder" and "IdeAccent" or "IdeField"
            d:line((index==i and "* " or "  ")..S.fit(name,d.w-20,true).." "..typ,hl,focus)
            d.rows[#d.rows].id="item"..i
            if focus then d.rows[#d.rows].focusId="list" end
            d.actions["item"..i]=function() index=i d.focus="list" select(d) end
        end
        d:line(problem or (#entries==1 and "No entries. " or "")..(index.."/"..#entries).."   . Hidden "..(hidden and "on" or "off"),problem and "IdeWarn" or "IdeLabel")
        d:button("cancel","Cancel",function() d:close() end)
        d:button("home","Home",function() home(d) end)
        d:button("hidden","Hidden",function() toggle(d) end)
        if directory then d:button("use","Use Directory",function() select(d,true) end,"IdePrimary")
        else d:button("choose","Select",function() select(d) end,"IdePrimary") end
        d.hint="Up/Down Move  / Filter  Enter Open  Esc Back"
    end,nil,function(d,bind)
        function d.type(c) find(d,c) end
        bind("/","Filter",function() find(d) end)
        bind(".","Hidden",function() toggle(d) end)
        bind("<Home>","Home",function() home(d) end)
        bind("<BS>","Parent",function() load(fs.dirname(dir)) d.focus="list" d.render() end)
        for k,n in pairs({["<Up>"]=-1,["<Down>"]=1,["<PageUp>"]=-10,["<PageDown>"]=10}) do
            bind(k,"Move",function() index=math.max(1,math.min(#entries,index+n)) d.focus="list" d.render() end)
        end
    end)
end
return M
