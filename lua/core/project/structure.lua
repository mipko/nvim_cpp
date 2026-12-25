local M={}
local api,uv=vim.api,vim.uv
local V=require("core.project.navigation_model")
local nav=require("core.project.navigation")
local E=require("core.execution")
local context=require("core.context")
local S=require("core.project.surface")
local drawers,history={},{}
local cursor=api.nvim_create_namespace("CppTreeFocus")
local function mark(s)
    api.nvim_buf_clear_namespace(s.buf,cursor,0,-1)
    local line=api.nvim_win_get_cursor(s.win)[1]
    if s.actions[line] then
        api.nvim_buf_set_extmark(s.buf,cursor,line-1,0,{virt_text={{">","IdeAccent"}},virt_text_pos="overlay"})
    end
end
local group=api.nvim_create_augroup("ProjectExplorer",{clear=true})
local function width() return math.min(36,math.max(20,math.floor(vim.o.columns*0.245))) end
local function valid(s)
    return s and drawers[s.tab]==s and api.nvim_win_is_valid(s.win) and api.nvim_win_get_buf(s.win)==s.buf
end
local function origin(s)
    return valid(s) and api.nvim_get_current_win()==s.win and (vim.t.cpp_dock==s.win or
        api.nvim_win_is_valid(s.editor) and api.nvim_win_get_buf(s.editor)==s.source) and api.nvim_get_current_tabpage()==s.tab and vim.fn.getcwd()==s.cwd
end

local function category(t)
    if t.imported or t.name:match("^@cmake_") then return "Dependencies" end
    if t.type:lower()=="executable" then
        if t.role=="test" or not t.role and (t.name=="tests" or t.name:match("_tests$")) then return "Tests" end
        if t.role=="benchmark" or not t.role and (t.name=="benchmarks" or t.name:match("_benchmarks?$")) then return "Benchmarks" end
        return "Executables"
    end
    if t.type:find("LIBRARY") or t.type=="static" or t.type=="shared" then return "Libraries" end
    return "Other targets"
end

local function nodes(v)
    local sections,targets,declared={},{},{}
    for _,name in ipairs({"Executables","Libraries","Tests","Benchmarks","Subprojects","Project files","Other targets","Dependencies"}) do
        local section={id=name,label=name,items={}}
        sections[name]=section
        table.insert(sections,section)
    end
    local function add(section,node)
        local items=sections[section].items
        items[#items+1]=node
    end
    for _,t in ipairs(v.targets) do
        if t.scope=="Manifest" then declared[t.name]=t end
        local prior=targets[t.name]
        if not prior or prior.scope=="Manifest" then targets[t.name]=t end
    end
    for _,t in ipairs(v.targets) do
        if targets[t.name]==t then
            local kind=category(t)
            local suffix=kind=="Libraries" and " ["..t.type:lower():gsub("_library","").."]" or ""
            local node={id="target:"..t.name,label=t.name..suffix,items={},edges=t.edges,target=t}
            add(kind,node)
            local seen={}
            local function member(f,registration)
                if seen[f.path] then return end
                seen[f.path]=true
                local path=f.external and f.path or f.path:sub(#v.root+2)
                if registration then path=path.." [declared]" end
                table.insert(node.items,{id=node.id.."/"..f.path,file=f,label=path})
            end
            for _,f in ipairs(t.files) do member(f) end
            -- A generated header can be registered but absent from the active graph.
            if declared[t.name] and declared[t.name]~=t then
                for _,f in ipairs(declared[t.name].files) do member(f,true) end
            end
        end
    end
    local children={}
    for _,e in ipairs(v.children) do
        children[e.rel]=true
        add("Subprojects",{id="child:"..e.rel,label=(e.registered and "✓ " or "")..e.rel,child=e})
        for _,link in ipairs(e.registered and e.registered.links or {}) do
            add("Subprojects",{label=link.parent.." → "..link.library})
        end
    end
    -- Bound enumeration independently of the configured graph. Never follow links.
    local budget=1500
    local function list(dir,prefix,depth,items)
        local scan=uv.fs_scandir(dir)
        if not scan then return end
        while budget>0 do
            local name,kind=uv.fs_scandir_next(scan)
            if not name then break end
            budget=budget-1
            local path,rel=dir.."/"..name,prefix..name
            if kind=="file" and not v.files[path] and (name:sub(1,1)~="." or name==".project.json") then
                items[#items+1]={id=path,label=name,file={path=path},loose=v.manifest and V.kind(path)}
            elseif kind=="directory" and depth<24 and not children[rel] and name:sub(1,1)~="."
                and name~="build" and name~="CMakeFiles" and name~="_deps" and not name:match("^cmake%-build")
                and path~=v.selection.dir and not uv.fs_lstat(path.."/CMakeCache.txt") then
                if V.regular(path.."/CMakeLists.txt") and require("core.project.metadata").root(path.."/CMakeLists.txt")==path then
                    add("Subprojects",{id="child:"..rel,label=rel,child={root=path,rel=rel,identity=E.identity(path),
                        entry=V.regular(path.."/CMakeLists.txt")}})
                else
                    local folder={id=path,label=name,items={},directory=path}
                    items[#items+1]=folder
                    list(path,rel.."/",depth+1,folder.items)
                end
            end
        end
        table.sort(items,function(a,b)
            if (not a.directory)==(not b.directory) then return a.label<b.label end
            return a.directory~=nil
        end)
    end
    list(v.root,"",0,sections["Project files"].items)
    local function directories(parent)
        local rows,dirs={},{}
        for _,node in ipairs(parent.items) do
            local group=rows
            if node.file and not node.file.external and not node.file.generated then
                local rel=node.file.path:sub(#v.root+2)
                local dir=""
                for part in rel:gmatch("([^/]+)/") do
                    dir=dir.."/"..part
                    if not dirs[dir] then
                        dirs[dir]={id="dir:"..parent.id..dir,label=part,items={},directory=v.root..dir}
                        group[#group+1]=dirs[dir]
                    end
                    group=dirs[dir].items
                end
                node.label=vim.fs.basename(node.label)
            end
            group[#group+1]=node
        end
        parent.items=rows
    end
    for _,section in ipairs(sections) do
        for _,node in ipairs(section.items) do if node.target then directories(node) end end
    end

    local missing={}
    local function check(n)
        if n.directory then n.identity=E.identity(n.directory) end
        if n.file and not n.file.generated and not n.file.external then
            local path=n.file.path
            if missing[path]==nil then
                local st=uv.fs_lstat(path)
                missing[path]=st and require("core.project.observation_io").identity(st) or false
            end
            n.identity=missing[path]
            n.missing=not n.identity
        end
        for _,c in ipairs(n.items or {}) do check(c) end
    end
    for _,section in ipairs(sections) do check(section) end
    return sections
end

local function draw(s)
    if not valid(s) then return end
    local w=api.nvim_win_get_width(s.win)
    local old=api.nvim_win_get_cursor(s.win)[1]
    local wanted=s.wanted or s.keys and s.keys[old] or s.memory.cursor
    s.wanted=nil
    local rows,actions,keys,positions,selected={},{},{},{},nil
    local query=s.query:lower()
    local dirty={}
    for _,b in ipairs(api.nvim_list_bufs()) do
        if vim.bo[b].buftype=="" and vim.bo[b].modified then dirty[api.nvim_buf_get_name(b)]=true end
    end
    local function matches(text) return text:lower():find(query,1,true) end
    local function add(n,depth,parent,open)
        local i=#rows+1
        local prefix=string.rep("  ",math.min(depth,math.floor(w/5))).." "
        local arrow=n.items and (open and "▾ " or "▸ ") or "  "
        local current=n.file and n.file.path==s.path
        local label=n.label..(n.loose and " [unregistered]" or "")
        if n.file then
            if n.file.generated then label="Generated "..vim.fs.basename(label)
            elseif n.file.external then label="External "..vim.fs.basename(label)
            elseif n.missing then label="Missing "..label end
        end
        local hl=current and "IdeOk" or depth<=1 and "IdeAccent" or n.child and "IdeOk" or nil
        if n.file and dirty[n.file.path] then
            hl="IdeWarn"
            label=S.fit(label,w-#prefix-5).." +"
        end
        rows[i]={{prefix..arrow,"IdeAccent"},{S.fit(label,w-#prefix-3),hl}}
        actions[i]={node=n,parent=parent,open=open}
        keys[i]=n.id
        if n.id then positions[n.id]=i end
        if current then selected=selected or i end
        return i
    end
    local memory=s.memory.open
    local root={id="root",items=s.sections,label=s.view.name:gsub(" %(directory%)$","")}
    local function contains(n)
        if matches(n.label) or n.file and matches(n.file.path) then return true end
        for _,child in ipairs(n.items or {}) do if contains(child) then return true end end
    end
    local function display(n,depth,parent,all)
        local open=memory[n.id]
        if open==nil then
            open=n.directory or depth<2 and n.label~="Dependencies" and (n.label~="Other targets" or #n.items<=10) or n.target and (n.target.name==s.view.selection.target
                or n.target.name==s.view.name or #n.items<=6 and #s.view.targets<16)
        end
        local match=all or matches(n.label)
        if not match and depth>0 and not contains(n) then return end
        open=query~="" or open
        local i=add(n,depth,parent,open)
        if open then
            for _,c in ipairs(n.items or {}) do
                if not c.items or #c.items>0 or c.target or c.directory then display(c,depth+1,i,match) end
            end
            if n.edges and s.edges then for _,edge in ipairs(n.edges) do add({label=edge},depth+1,i) end end
        end
    end
    display(root,0)
    if query~="" then add({label="Filter  "..s.query},0) end
    if not s.view.record then add({label="F4  Configure targets"},0) end
    local footer=context.footer(s.buf)
    if #rows+3<api.nvim_win_get_height(s.win)-1 then
        while #rows<api.nvim_win_get_height(s.win)-4 do rows[#rows+1]={} end
    end
    rows[#rows+1]=S.rule(w)
    for _,line in ipairs(footer) do rows[#rows+1]={{" "..line,"IdeLabel"}} end
    s.actions,s.keys=actions,keys
    S.paint(s.buf,rows)
    api.nvim_win_set_cursor(s.win,{positions[wanted] or selected or 1,0})
    mark(s)
end

local function follow(s,key)
    assert(origin(s),"Workspace changed or replaced. Reopen ProjectStructure.")
    local row=s.actions[api.nvim_win_get_cursor(0)[1]]
    if not row then return end
    local n=row.node
    if key=="h" and not row.open then
        if row.parent then api.nvim_win_set_cursor(0,{row.parent,0}) end
        return
    end
    if n.items then
        s.memory.open[n.id]=key=="l" or key~="h" and not row.open
        return draw(s)
    end
    if not (n.file or n.child) then return end
    if n.file and n.file.external then
        local f=n.file
        assert(s.view.record and next(f.observed) and f.kind and not f.path:find("%c"),"Unverified external source")
    end
    assert(V.current(s.view,n.file~=nil),"Project changed. Refresh with r.")
    local e=n.child
    if e then
        assert(e.identity and E.identity(e.root)==e.identity and V.regular(e.root.."/CMakeLists.txt")==e.entry,
            "Missing or replaced standalone project")
    else
        assert(V.regular(n.file.path) and uv.fs_access(n.file.path,"R"),"Missing or unsafe file, or unreadable: "..n.file.path)
    end
    local id=n.file and V.regular(n.file.path)
    if vim.t.cpp_dock==s.win then
        s.editor=require("core.workspace").ensure_source()
        s.source=api.nvim_win_get_buf(s.editor)
    end
    api.nvim_set_current_win(s.editor)
    assert(api.nvim_get_current_buf()==s.source and V.root()==s.view.root,"Origin changed")
    if e then nav.open(e.root) else nav.edit(n.file.path,id) end
end

local function close(s)
    if not valid(s) then return end
    s.memory.cursor=s.keys[api.nvim_win_get_cursor(s.win)[1]]
    drawers[s.tab]=nil
    api.nvim_win_close(s.win,true)
    if api.nvim_buf_is_valid(s.buf) then api.nvim_buf_delete(s.buf,{}) end
    if api.nvim_win_is_valid(s.editor) then api.nvim_set_current_win(s.editor) end
end

function M.present(v,wanted)
    local tab=api.nvim_get_current_tabpage()
    local s=drawers[tab]
    if valid(s) and s.view.root~=v.root then close(s) s=nil end
    if not valid(s) then
        history[tab]=history[tab] or {}
        local memory=history[tab][v.root] or {open={}}
        history[tab][v.root]=memory
        s={tab=tab,editor=nav.code_window(),source=api.nvim_get_current_buf(),path=api.nvim_buf_get_name(0),
            cwd=vim.fn.getcwd(),memory=memory,query="",buf=api.nvim_create_buf(false,true)}
        vim.bo[s.buf].bufhidden="hide"
        vim.bo[s.buf].filetype="cpp_project"
        s.win=api.nvim_open_win(s.buf,true,{split="left",win=-1,width=width(),style="minimal"})
        S.style(s.win)
        vim.wo[s.win].winfixwidth=true
        vim.wo[s.win].cursorline=true
        vim.wo[s.win].winbar="%#IdeTitle# PROJECT STRUCTURE"
        vim.w[s.win].cpp_aux=s.buf
        drawers[tab]=s
    end
    if not s.marker then
        s.marker=api.nvim_create_autocmd("CursorMoved",{buffer=s.buf,group=group,callback=function()
            if valid(s) and s.actions then mark(s) end
        end})
    end
    s.view,s.sections=v,nodes(v)
    local function reveal(node)
        if node.file then return node.file.path==s.path end
        for _,item in ipairs(node.items or {}) do
            if reveal(item) then
                if s.memory.open[node.id]==nil then s.memory.open[node.id]=true end
                return true
            end
        end
    end
    for _,section in ipairs(s.sections) do if reveal(section) then break end end
    if wanted then
        s.query,s.wanted="",wanted
        s.memory.open.root=true
        s.memory.open["Project files"]=true
        for parent in vim.fs.parents(wanted) do
            if parent==v.root then break end
            s.memory.open[parent]=true
        end
    end
    local function bind(key,fn)
        vim.keymap.set("n",key,function()
            if not valid(s) or s.view~=v then return end
            local ok,err=pcall(fn)
            if not ok then nav.warn(err) end
        end,{buffer=s.buf,nowait=true,silent=true})
    end
    local function act(which)
        assert(origin(s),"Project changed. Refresh with r.")
        local row=s.actions[api.nvim_win_get_cursor(s.win)[1]]
        assert(row and row.node.id,"Select a project file, folder or target.")
        local parent=row
        while parent and not parent.node.target do parent=s.actions[parent.parent] end
        local function refresh(path)
            assert(valid(s) and s.tab==api.nvim_get_current_tabpage() and V.root()==v.root,"Workspace changed")
            local now=V.prepare(true)
            assert(now.identity==v.identity,"Project replaced")
            M.present(now,path)
            if path then
                assert(s.keys[api.nvim_win_get_cursor(s.win)[1]]==path,"Directory outside the tree listing limit")
                api.nvim_set_current_win(s.win)
            end
        end
        local id=row.node.id
        local editor=s.editor
        local source=api.nvim_win_is_valid(editor) and api.nvim_win_get_buf(editor)
        local function same_row()
            return valid(s) and s.view.root==v.root and s.keys[api.nvim_win_get_cursor(s.win)[1]]==id
                and (not source or api.nvim_win_is_valid(editor) and api.nvim_win_get_buf(editor)==source)
        end
        require("core.project.tree_actions").open(which,v,row.node,parent and parent.node.target,refresh,same_row)
    end
    s.add=function() act("add") end
    local entries={}
    local function action(id,keys,title,fn,footer)
        entries[#entries+1]={id=id,keys=keys,title=title,footer=footer,category="Project management",run=function()
            if not valid(s) or s.view~=v then return end
            local ok,e=pcall(fn)
            if not ok then nav.warn(e) end
        end}
    end
    action("add",{"a","+"},"Add project item",function() act("add") end,"Add")
    action("directory",{"d"},"Create directory",function() act("directory") end,"New dir")
    action("remove",{"<Del>"},"Remove or delete project item",function() act("remove") end,"Remove")
    action("open",{"<CR>"},"Open file or expand/collapse folder",function() follow(s,"<CR>") end)
    action("refresh",{"r"},"Refresh project structure",function() if origin(s) then M.present(V.prepare(true)) end end)
    action("edges",{"D"},"Toggle dependency edges",function() s.edges=not s.edges draw(s) end)
    action("expand",{"l"},"Expand or open",function() follow(s,"l") end)
    action("collapse",{"h"},"Collapse or go to parent",function() follow(s,"h") end)
    bind("<2-LeftMouse>",function()
        local click=vim.fn.getmousepos()
        if click.winid~=s.win or not s.actions[click.line] then return end
        api.nvim_set_current_win(s.win)
        api.nvim_win_set_cursor(s.win,{click.line,0})
        follow(s,"<CR>")
    end)
    action("back",{"q","<Esc>"},"Return to editor",function()
        if vim.t.cpp_dock==s.win then require("core.workspace").focus() else close(s) end
    end)
    action("clear",{"x"},"Clear filter",function() s.query="" draw(s) end)
    action("filter",{"/"},"Filter targets or paths",function()
        vim.ui.input({prompt="Filter targets or paths",default=s.query},function(q)
            if q and origin(s) and s.view==v then s.query=q draw(s) end
        end)
    end)
    action("help",{"?"},"Context help",context.show,"Help")
    for _,entry in ipairs(entries) do
        local removing=entry.id=="remove"
        if removing or entry.id=="add" or entry.id=="directory" then
            entry.reason=removing and "Remove unavailable. Select a local file, folder or managed target."
                or entry.title.." unavailable. Select a local destination."
            entry.available=function()
                if not valid(s) then return false end
                local row=s.actions[api.nvim_win_get_cursor(s.win)[1]]
                local node=row and row.node
                return node and (not removing and node.id=="root" or node.directory or node.target
                    or node.file and not (node.generated or node.file.generated or node.file.external))
            end
        end
    end
    context.bind(s.buf,"Project Structure",entries)
    draw(s)
end

function M.add()
    local s=drawers[api.nvim_get_current_tabpage()]
    if origin(s) then return s.add() end
    nav.code_window()
    local v=V.prepare(true)
    local b,w=api.nvim_get_current_buf(),api.nvim_get_current_win()
    local path=api.nvim_buf_get_name(b)
    local node={id="root"}
    if path~="" then
        assert(vim.startswith(path,v.root.."/") and V.regular(path),"Select a local file or folder in Project Structure.")
        node={id=path,identity=V.regular(path),file=v.files[path] or {path=path}}
    end
    local function same() return api.nvim_win_is_valid(w) and api.nvim_win_get_buf(w)==b end
    require("core.project.tree_actions").open("add",v,node,nil,function(wanted)
        assert(same() and V.root()==v.root and E.identity(v.root)==v.identity,"Workspace changed")
        M.present(V.prepare(true),wanted)
    end,same)
end

function M.open()
    local ok,err=pcall(function()
        local s=drawers[api.nvim_get_current_tabpage()]
        if valid(s) and api.nvim_get_current_win()==s.win then if vim.t.cpp_dock==s.win then return require("core.workspace").focus() end return close(s) end
        if vim.t.cpp_dock and vim.bo.buftype~="" then require("core.workspace").focus() end
        nav.code_window()
        local v=V.prepare(true)
        if valid(s) and s.view.root==v.root then
            s.editor,s.source,s.path=api.nvim_get_current_win(),api.nvim_get_current_buf(),api.nvim_buf_get_name(0)
            api.nvim_set_current_win(s.win)
        end
        M.present(v)
    end)
    if not ok then nav.warn(err) end
end

function M.refresh(root)
    local s=drawers[api.nvim_get_current_tabpage()]
    if not valid(s) or s.view.root~=root then return end
    vim.schedule(function()
        if valid(s) and s.tab==api.nvim_get_current_tabpage() and vim.fn.getcwd()==s.cwd then
            local ok,v=pcall(V.prepare,true)
            if ok and v.root==root then M.present(v) end
        end
    end)
end

api.nvim_create_autocmd({"BufEnter","WinEnter"},{group=group,callback=function()
    local s=drawers[api.nvim_get_current_tabpage()]
    if valid(s) and vim.bo.buftype=="" and api.nvim_win_get_config(0).relative=="" then
        s.editor,s.source,s.path=api.nvim_get_current_win(),api.nvim_get_current_buf(),api.nvim_buf_get_name(0)
        vim.schedule(function() if valid(s) then draw(s) end end)
    end
end})
function M.redraw()
    local s=drawers[api.nvim_get_current_tabpage()]
    if valid(s) then draw(s) end
end
api.nvim_create_autocmd({"TextChanged","InsertLeave","BufWritePost"},{group=group,callback=function(event)
    local bo=vim.bo[event.buf]
    if bo.buftype=="" and bo.modified~=vim.b[event.buf].cpp_marked then
        vim.b[event.buf].cpp_marked=bo.modified
        vim.schedule(M.redraw)
    end
end})
api.nvim_create_autocmd("VimResized",{group=group,callback=function()
    local s=drawers[api.nvim_get_current_tabpage()]
    if valid(s) then api.nvim_win_set_width(s.win,width()) draw(s) end
end})
api.nvim_create_autocmd("TabClosed",{group=group,callback=function()
    vim.schedule(function()
        for tab in pairs(history) do
            if not api.nvim_tabpage_is_valid(tab) then drawers[tab],history[tab]=nil,nil end
        end
    end)
end})
return M
