local C=require("core.debug.context")
local D=require("core.debug.dock")
local B=require("core.debug.bytes")
local P=require("core.debug.preferences")
local S=require("core.project.surface")
local dialog=require("core.project.dialog")
local api=vim.api
local M={}
local project
local watches={name="Watches"}
local scopes={name="Scopes",roots={}}
local function load()
    local root=vim.t.cpp_dock_root or C.root or vim.fn.getcwd()
    if project and project.root==root then return end
    project=P.load(root)
    watches.roots,watches.choice,watches.top=project.list,nil,1
end
local function flatten(panel)
    local rows={}
    local function visit(list,depth)
        for _,node in ipairs(list or {}) do
            node.depth=depth
            rows[#rows+1]=node
            if node.expanded then visit(node.children,depth+1) end
        end
    end
    visit(panel.roots,0)
    panel.rows=rows
    panel.index=math.min(panel.index or 1,#rows)
    for i,node in ipairs(rows) do if panel.choice==node then panel.index=i break end end
    panel.index=math.max(1,panel.index)
    if not panel.choice then panel.choice=rows[panel.index] end
    return rows
end
local function draw(panel)
    local w=D.win(panel.name)
    if not w then return end
    local rows=flatten(panel)
    local width,h=api.nvim_win_get_width(w),api.nvim_win_get_height(w)-1
    local watching=panel==watches
    local out={}
    local multi=watching and h>=8
    local foot=watching and h>=5 and (width>=46 and 1 or 2) or 0
    local col=math.max(9,math.floor(width*.48))
    if multi then out[1]={{S.fit("  Expression",col,true).." Value","IdeLabel"}} end
    local count=math.max(1,math.floor((h-foot-#out)/(multi and 2 or 1)))
    local pos=panel.index
    local top=math.max(1,math.min(panel.top or 1,pos,math.max(1,#rows-count+1)))
    panel.top=math.max(top,pos-count+1)
    panel.positions={}
    local cursor=1
    for i=panel.top,math.min(#rows,panel.top+count-1) do
        local node=rows[i]
        local selected=i==pos
        local marker=(selected and ">" or " ")..string.rep(" ",math.min(node.depth,4))
            ..(node.more and "+" or node.ref and (node.expanded and "-" or "+") or " ")
        local label=node.name or node.expression
        local v=node.error or node.value or (node.scope or node.more) and "" or "Not stopped"
        local changed=node.changed and C.live(node.ctx)
        local color=node.error and "IdeWarn" or changed and "IdeChanged" or "IdeValue"
        if not C.live(node.ctx) then color="IdeMuted" end
        local prefix=changed and "*" or " "
        local line={{S.fit(marker..label,col,true),node.scope and "IdeAccent" or nil},
            {prefix..S.fit(v,width-col-1),color},focus=selected and "IdeInspectionRow"}
        if not multi and v:match("^0x%x+$") and #v>width-col-1 then
            line[2][1]=" ? Address"
        end
        if selected then cursor=#out+1 end
        out[#out+1]=line
        panel.positions[#out]=i
        if multi then
            local extra=node.type or ""
            if (v:match("^0x%x+$") or v:match("^%-?%d+$")) and #v>width-col-1 then
                extra=v.." "..S.fit(extra,width-4-#v)
                line[2][1]=changed and "* see below" or " see below"
            end
            out[#out+1]={{"   "..S.fit(extra,width-3),"IdeMuted"},focus=selected and "IdeInspectionRow"}
            panel.positions[#out]=i
        end
    end
    if #rows==0 then out[#out+1]={{watching and "  + Add a watch" or "  Not stopped","IdeMuted"}} end
    if foot>0 then
        while #out<h-foot do out[#out+1]={} end
        if foot==2 then out[#out+1]={{" + Add  Del Remove  ? Help","IdeLabel"}} end
        out[#out+1]={{foot==2 and " Enter Value  i Memory" or " + Add  Del Remove  Enter Value  i Mem  ? Help","IdeLabel"}}
    end
    S.paint(D.buffer(panel.name),out)
    api.nvim_win_set_cursor(w,{cursor,0})
    api.nvim_win_call(w,function() vim.fn.winrestview({topline=1,leftcol=0}) end)
    local status=not C.session and "Not stopped" or C.live(C.current) and "Paused" or "Running / stale"
    vim.wo[w].winbar="%#IdeTitle#  "..panel.name:upper().."  |  "..status
    require("core.workspace").paint()
end
function M.draw() draw(watches) draw(scopes) end
local function selected()
    local w=api.nvim_get_current_win()
    for _,panel in ipairs({watches,scopes}) do
        if w==D.win(panel.name) then
            local i=panel.positions[api.nvim_win_get_cursor(w)[1]]
            if i then return panel.rows[i],panel end
        end
    end
end
function M.expression()
    local node=selected()
    if node and C.live(node.ctx) and not node.error then return node.expression end
end
local function move(panel,i)
    panel.index=math.max(1,math.min(i,#panel.rows))
    panel.choice=panel.rows[panel.index]
    draw(panel)
end
local function reset(node)
    node.ctx,node.ref,node.parent,node.changed,node.error,node.loading=nil,nil,nil,nil,nil,nil
    for _,child in ipairs(node.children or {}) do reset(child) end
end
local function result(c,node,r,parent)
    local v=r.result or r.value
    node.value,node.type,node.ctx,node.parent=v,r.type,c,parent
    node.address=r.memoryReference
    node.ref=r.variablesReference and r.variablesReference>0 and r.variablesReference or nil
    node.readonly=vim.tbl_contains((r.presentationHint or {}).attributes or {},"readOnly")
    node.error=nil
    if not v then node.error="Unavailable"
    elseif v:lower():find("optimized out",1,true) then node.error="Optimized out" end
    if node.error then
        node.changed,node.last,node.lastScope,node.ref=nil,nil,nil,nil
    else
        node.changed=node.lastScope==c.scope and node.last~=nil and node.last~=v
        node.last,node.lastScope=v,c.scope
    end
    if not node.ref then node.children=nil end
end
local function children(c,panel,node,offset)
    if not C.live(c) or node.ctx~=c or not node.ref or node.loading or node.depth and node.depth>=10 then return end
    offset=offset or 0
    local limit=32
    local token={}
    node.loading=token
    C.request(c,"variables",{variablesReference=node.ref,start=offset,count=limit},function(err,r)
        if node.loading~=token then return end
        node.loading=nil
        if err then node.error=err return draw(panel) end
        local old,list=node.children or {},{}
        for j=1,offset do list[j]=old[j] end
        local vars=r.variables or {}
        local first=#vars>limit and offset+1 or 1
        if offset>0 and vars[first] and old[1] and vars[first].name==old[1].name then vars={} end
        for i=first,math.min(first+limit-1,#vars) do
            local var=vars[i]
            local j=#list+1
            local child=old[j]
            if not child or child.name~=var.name or child.expression~=var.evaluateName then
                child={name=var.name,expression=var.evaluateName}
            end
            result(c,child,var,node.ref)
            child.readonly=child.readonly or node.readonly or (node.type or ""):match("^const ")
            list[j]=child
            if child.expanded then children(c,panel,child) end
        end
        if #list-offset==limit then list[#list+1]={more=node,name="More...",ctx=c} end
        node.children=list
        draw(panel)
    end)
end
local function evaluate(c,node)
    reset(node)
    node.value="Loading..."
    local token={}
    node.pending=token
    C.evaluate(c,node.expression,function(err,r)
        if node.pending~=token or not vim.list_contains(watches.roots,node) then return end
        if err then
            local why=err:lower()
            node.error=why:find("optimized") and "Optimized out" or
                (why:find("undeclared") or why:find("not found")) and "Out of scope" or "Could not evaluate"
            node.details=err
            node.value,node.type,node.children,node.last=nil,nil,nil,nil
        else
            result(c,node,r)
            if node.expanded then children(c,watches,node) end
        end
        draw(watches)
    end)
end
function M.refresh(c)
    load()
    local old=scopes.roots
    scopes.roots={}
    for i,s in ipairs(c.frame.scopes or {}) do
        local node=old[i]
        if not node or node.name~=s.name then node={name=s.name,scope=true,expanded=not s.expensive} end
        reset(node)
        node.ref,node.ctx=s.variablesReference,c
        scopes.roots[i]=node
        if node.expanded then children(c,scopes,node) end
    end
    for _,node in ipairs(watches.roots) do evaluate(c,node) end
    M.draw()
end
function M.show(focus)
    if not C.available() then return end
    load()
    D.right("Watches",focus)
    M.draw()
end
local function change(index,expr)
    if not C.available() then return end
    load()
    local list=watches.roots
    if index and not list[index] then return end
    if expr then
        if type(expr)~="string" or #expr>512 or not expr:find("%S") or expr:find("[%c`]") then return end
        if not index and #list>=100 then return end
        local node={expression=expr}
        list[index or #list+1]=node
        watches.choice=node
        if C.live(C.current) then evaluate(C.current,node) end
    elseif index then
        table.remove(list,index)
        watches.choice=list[index] or list[index-1]
        C.notify("Watch removed")
    end
    P.save(project)
    draw(watches)
end
function M.form(initial,index)
    if not C.available() then return end
    load()
    local p=project
    local old=index and p.list[index]
    dialog.compact({title=index and "Edit Watch" or "Add Watch",label="Expression",initial=initial,
        info=index and {{"Previous",initial}} or {{"Frame",C.live(C.current) and C.current.frame.name or "Next stop"}},
        note="LLDB evaluates watches at each stop. Calls may have effects.",
        action=index and "Apply Edit" or "Add Watch",
        submit=function(s,done)
            if not s:find("%S") then return done("Enter an expression") end
            if #s>512 or s:find("[%c`]") or s:find("%+%+") or s:find("%-%-") or s:find(";")
                or s:find("[^<>=!]=[^=]") then return done("Use a single expression without assignments") end
            if not index and #p.list>=100 then return done("Remove a watch first (100 maximum)") end
            done()
        end,
        done=function(s)
            if not s or p~=project or (index and old~=p.list[index]) then return end
            change(index,s)
            M.show(false)
        end})
end
function M.root(action)
    local node,panel=selected()
    if panel~=watches then return M.show(true) end
    for i,r in ipairs(watches.roots) do
        if node==r then
            if action=="edit" then return M.form(r.expression,i) end
            return change(i)
        end
    end
    C.notify("Select a top-level watch")
end
local function expand(panel,node)
    if not node or not C.live(node.ctx) then return end
    if node.more then return children(node.ctx,panel,node.more,#node.more.children-1) end
    if not node.ref then return C.notify("No children") end
    node.expanded=not node.expanded
    if node.expanded and (not node.children or not node.children[1] or node.children[1].ctx~=node.ctx) then children(node.ctx,panel,node) end
    draw(panel)
end
-- Bind assignments to the current frame and the adapter's actual child.
-- LLDB describes *p as *(p) and indexes arrays using names such as [2].
local function path(expr)
    if type(expr)~="string" then return end
    local name=expr:match("^%*%(([%a_][%w_]*)%)$") or expr:match("^%*([%a_][%w_]*)$")
    if name then return "*"..name end
    if P.path(expr) then return expr end
end

local function assignment(c,node,ready)
    local cap=c.session.capabilities
    local expr=path(node.expression)
    if cap.supportsSetExpression then
        return ready("setExpression",{expression=expr,frameId=c.frame.id})
    end
    if not cap.supportsSetVariable then return C.notify("Adapter cannot edit this value") end
    local function use(ref,name)
        ready("setVariable",{variablesReference=ref,name=name})
    end
    if expr:sub(1,1)=="*" and node.address then
        -- LLDB can enumerate a synthetic "*p" child but reject that name
        -- for setVariable. Only use a real scalar with identical storage.
        local alias
        for _,scope in ipairs(scopes.roots) do
            for _,v in ipairs(scope.children or {}) do
                if v.ctx==c and v.address==node.address and v.type==node.type and v.value==node.value
                    and v.expression==v.name and P.path(v.name) and not v.readonly then
                    if alias then return C.notify("Ambiguous pointer target") end
                    alias=v
                end
            end
        end
        if alias then return use(alias.parent,alias.name) end
    end
    if node.parent then return use(node.parent,node.name) end
    local prefix=expr:match("^(.*)%.[%a_][%w_]*$") or expr:match("^(.*)%[%d+%]$")
        or expr:match("^%*(.+)$") or expr:match("^(.*)%->[%a_][%w_]*$")
    if prefix then
        return C.evaluate(c,prefix,function(err,parent)
            if err or not parent.variablesReference or parent.variablesReference<=0 or (parent.type or ""):match("^const ") then
                return C.notify("No editable parent")
            end
            local ref=parent.variablesReference
            local offset=tonumber(expr:match("%[(%d+)%]$")) or 0
            C.request(c,"variables",{variablesReference=ref,start=offset,count=128},function(reason,r)
                if reason then return C.notify(reason) end
                local found
                for _,v in ipairs(r.variables or {}) do
                    if path(v.evaluateName)==expr and v.type==node.type and v.value==node.value
                        and v.memoryReference==node.address
                        and not vim.tbl_contains((v.presentationHint or {}).attributes or {},"readOnly") then
                        if found then return C.notify("Ambiguous variable") end
                        found=v
                    end
                end
                if found then return use(ref,found.name) end
                C.notify("Expand the parent and select an editable child")
            end)
        end)
    end
    local found
    for _,scope in ipairs(scopes.roots) do
        for _,v in ipairs(scope.children or {}) do
            if v.ctx==c and v.expression==expr and v.type==node.type and v.value==node.value
                and v.address==node.address and not v.readonly then
                if found then return C.notify("Ambiguous variable") end
                found=v
            end
        end
    end
    if found then return use(found.parent,found.name) end
    C.notify("Select an editable variable in an expanded scope")
end
local cancel,applying
function M.invalidate(ended)
    if cancel then
        local sent=applying
        cancel()
        C.notify(sent and "Update not confirmed" or "Edit canceled: debugger context changed")
    end
    for _,p in ipairs({watches,scopes}) do
        for _,node in ipairs(p.roots or {}) do
            reset(node)
            if ended then
                node.last,node.children,node.value,node.lastScope,node.pending=nil,nil,nil,nil,nil
            end
        end
    end
    if ended then
        project=nil
        for _,p in ipairs({watches,scopes}) do
            p.roots,p.rows,p.choice,p.positions,p.index,p.top={},{},nil,{},1,1
            S.paint(D.buffer(p.name),{})
        end
    end
    M.draw()
end
local function edit_value()
    local node,panel=selected()
    local c=C.get()
    if not c or applying or cancel then return end
    if not node or node.ctx~=c or node.error or node.readonly or not B.kind(node.type,C.width)
        or not path(node.expression) then return C.notify("Value unavailable or read-only. Use o for children.") end
    local win=D.win(panel.name)
    local function same()
        return C.live(c) and node.ctx==c and D.win(panel.name)==win and
            panel.rows[panel.positions[api.nvim_win_get_cursor(win)[1]]]==node
    end
    assignment(c,node,function(command,args)
        if not same() or cancel or api.nvim_get_current_win()~=win then return end
        cancel=dialog.compact({title="Edit Value",label="New value",initial=node.value,
            info={{"Variable",node.expression},{"Type",node.type},{"Current value",node.value}},
            note="Changes the value in the paused program, not your source code.",action="Apply Value",
            done=function() cancel=nil applying=nil end,
            submit=function(text,done)
                if not same() then cancel() return C.notify("Edit canceled: variable changed") end
                if not B.literal(text,node.type,C.width) then return done("Enter a valid "..node.type.." literal within range") end
                if applying then return end
                applying=true
                local function identity(v)
                    return v and v.type==node.type and v.memoryReference==node.address
                end
                local function finish(message)
                    applying=nil
                    done()
                    C.notify(message)
                    -- The scopes response refreshes Watches and Memory for this stop.
                    if C.live(c) then c.session:_request_scopes(c.frame) end
                end
                C.evaluate(c,node.expression,function(_,before)
                    if not applying then return end
                    if not same() or not identity(before) or before.result~=node.value then
                        return finish("Value or storage changed. Assignment canceled.")
                    end
                    args.value=text
                    C.request(c,command,args,function(err,response)
                        if not applying then return end
                        if err then return finish("Update not confirmed: "..err) end
                        C.evaluate(c,node.expression,function(reason,after)
                            if not applying then return end
                            local confirmed=not reason and same() and identity(after)
                                and (not response.memoryReference or response.memoryReference==node.address)
                                and B.matches(text,after.result,node.type,C.width)
                            finish(confirmed and "Value updated" or "Update not confirmed by debugger readback")
                        end)
                    end)
                end)
            end})
    end)
end
function M.setup(ui,inspect)
    watches.roots={}
    -- Replace the prompt element API and renderer together. The plugin's
    -- send_to_watches, floating element and our dock use the same list.
    local elem=ui.elements.watches
    elem.add=function(s) if s then change(nil,s) else M.form("") end end
    elem.edit=function(i,s) change(i,s) end
    elem.remove=function(i) change(i) end
    elem.get=function()
        if not C.available() then return {} end
        load()
        return vim.tbl_map(function(n) return {expression=n.expression,expanded=n.expanded or false} end,watches.roots)
    end
    elem.toggle_expand=function(i) expand(watches,watches.roots[i]) end
    for _,panel in ipairs({watches,scopes}) do
        local name=panel.name
        local element=ui.elements[name:lower()]
        element.buffer=function() return D.buffer(name) end
        element.render=function() draw(panel) end
        local function bind(keys,fn,label) D.bind(name,keys,fn,label) end
        bind({"<LeftMouse>"},function()
            local click=vim.fn.getmousepos()
            if click.winid~=D.win(name) then
                -- Only replay a native source header press. The winbar owns
                -- region lookup and validation, including the debug lock.
                if click.line==0 and click.winrow==1 and click.winid~=0
                    and vim.wo[click.winid].winbar:find("@v:lua.CppFileClick@",1,true) then
                    api.nvim_feedkeys(vim.keycode("<LeftMouse>"),"in",false)
                end
                return
            end
            api.nvim_set_current_win(click.winid)
            local index=panel.positions[click.line]
            if index then move(panel,index) end
        end,"Select variable")
        bind({"j","<Down>"},function() move(panel,panel.index+1) end,"Next variable")
        bind({"k","<Up>"},function() move(panel,panel.index-1) end,"Previous variable")
        bind({"gg"},function() move(panel,1) end,"First variable")
        bind({"G"},function() move(panel,#panel.rows) end,"Last variable")
        bind({"i","m"},function() inspect() end,"Inspect memory")
        bind({"o","za"},function() expand(panel,selected()) end,"Expand or collapse")
        bind({"r"},function() local c=C.get() if c then c.session:_request_scopes(c.frame) end end,"Refresh values")
        bind({"K"},function()
            local n=selected()
            local lines={n and n.expression or name,n and (n.details or n.value) or "",n and n.type or "",
                "+ / a / Insert  Add Watch   Del / d  Remove root","Enter  Edit Value   e  Edit expression","o / za  Expand   i / m  Memory   r  Refresh   Ctrl+Q Hide"}
            if panel==scopes then lines[4]="a Add Watch   Enter Expand   e Edit Value" lines[5]="i / m  Inspect memory" end
            dialog.review({title=name,lines=lines,actions={"Close"},help="Enter or Esc Close"},function() end)
        end,"Variable details and keys")
    end
    local function bind(keys,fn,label) D.bind("Watches",keys,fn,label) end
    bind({"+","a","<Insert>"},function() M.form("") end,"Add Watch")
    bind({"<Del>","d"},function() M.root("remove") end,"Remove watch")
    bind({"e"},function() M.root("edit") end,"Edit expression")
    bind({"<CR>"},edit_value,"Edit Value")
    D.bind("Scopes",{"a"},function()
        local expr=M.expression()
        if expr then M.form(expr) else C.notify("Select a variable") end
    end,"Add Watch")
    D.bind("Scopes",{"<CR>","<2-LeftMouse>"},function() expand(scopes,selected()) end,"Expand variable")
    D.bind("Scopes",{"e"},edit_value,"Edit Value")
end
return M
