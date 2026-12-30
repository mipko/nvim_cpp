-- Preset sheets share the project controls, inline editor and hit testing.
local Sheet=require("core.project.sheet")
local UI=require("core.project.dialog")
local S=require("core.project.surface")
local M={}
function M.move(d,delta)
    if #d.order==0 or d.resize then return end
    local pos=1
    for i,id in ipairs(d.order) do if id==d.focus then pos=i end end
    d.focus=d.order[(pos-1+delta)%#d.order+1]
end
function M.page(title,focus,draw,back,keys,scroll,confirm)
    local project=vim.b.cpp_preset_project or vim.fs.basename(vim.fn.getcwd())
    local move
    if not scroll then move=M.move end
    return Sheet.open({title=title,preset=true,minimum=40,width=76,z=86,focus=focus,cancel=back,move=move,
        activate=function(id) return not confirm and id~="danger" and id~="save" and id~="activate" end,
        draw=function(d)
            d.hint=scroll and "Up/Down Scroll   Tab Actions   Esc Back" or "Tab Move   Enter Select   Esc Back   F1 Help"
            d.project=project
            draw(d)
            vim.b[d.buf].cpp_preset_project=d.project
        end,
        controls=function(d,bind)
            function d.help()
                local lines={"Tab / Shift+Tab    Next / previous control.",
                    "Enter selects. Esc returns without applying.",
                    "Click to focus a final action. Enter confirms.",
                    "Del outside an input restores inheritance.",
                    "F2 completes paths. F3 opens the browser."}
                vim.list_extend(lines,d.shortcuts or {})
                M.lines("Help - "..title,lines)
            end
            bind("<F1>","Context help",d.help)
            bind("?","Context help",d.help)
            bind("<F3>","Browse",function() if d.paths[d.focus] then d.paths[d.focus]() end end)
            for _,key in ipairs({"<F2>","<C-Space>"}) do
                bind(key,"Complete path",function() if d.paths[d.focus] then d.paths[d.focus](true) end end)
            end
            bind("<C-l>","Full value",function()
                local f=d.fields[d.focus]
                if f then M.lines("Full Value",{f.value}) end
            end)
            -- A printable key replaces the suggested text. Enter instead
            -- edits in place with Neovim's normal insert-mode cursor.
            for i=33,126 do
                local c=string.char(i)
                bind(c=="<" and "<lt>" or c,"Type in field",function()
                    if d.text[d.focus] then d.text[d.focus](c)
                    elseif d.type then d.type(c)
                    elseif c=="q" then if d.cancel then d.cancel() else d:close() end
                    elseif c=="?" then d.help()
                    elseif c=="j" or c=="k" then
                        local delta=c=="j" and 1 or -1
                        if move then move(d,delta) else d.top=d.top+delta end
                        d.render(scroll)
                    end
                end)
            end
            if keys then keys(d,bind) end
        end})
end
function M.input(d,value,accept)
    local id=d.focus
    d.field=d.fields[id]
    local function finish(text,delta)
        if d.closed or text==nil then return end
        local ok,why=pcall(accept,text)
        if not ok then return M.lines("Check Field",{(tostring(why):gsub("^.-%.lua:%d+: ",""))}) end
        if d.closed then return end
        if type(delta)=="number" and delta~=0 then M.move(d,delta) end
        d.render()
        if delta=="help" then d.help()
        elseif delta==0 and d.save then d.save()
        elseif (delta=="browse" or delta=="complete") and d.paths[id] then d.paths[id](delta=="complete") end
    end
    UI.edit(d,d.row,2,d.w-4,value,finish,nil,nil,{help=true,path=d.paths[id],click=d.click})
end
function M.pick(prompt,values,active,set,format)
    if #values==0 then return M.lines(prompt,{"No compatible choices available."}) end
    local focus=1
    for i,v in ipairs(values) do if v==active then focus=i end end
    return M.page(prompt,focus,function(w)
        for i,v in ipairs(values) do
            w:option(i,(v==active and "(*) " or "( ) ")..(format and format(v) or v),function()
                w:close(function() set(v) end)
            end)
        end
        w:button("back","Cancel",function() w:close() end)
    end)
end

function M.field(d,id,label,value,fn,style,browse)
    local n=math.min(21,math.floor(d.w*.34))
    local size=d.w-n-5-(browse and 12 or 0)
    value=tostring(value)
    if browse and vim.fn.strdisplaywidth(value)>size-2 then
        local base=vim.fs.basename(value)
        if vim.fn.strdisplaywidth(base)<=size-4 then value="…/"..base end
    end
    local rows=d.rows
    local row={hits={}}
    rows[#rows+1]=row
    local function control(key,text,action,hl,a,b)
        local focus=d.focus==key
        if action then
            d:control(key,action)
            table.insert(row.hits,{id=key,start=a,stop=b})
        end
        if focus then d.at=#rows end
        table.insert(row,{(focus and "> " or "  ")..text,focus and "IdeFocus" or hl or "IdeField"})
    end
    local arrow=value:sub(-3)=="  v" and "  ▾ " or ""
    local main=arrow=="" and value or value:sub(1,-4)
    local text=S.fit(main,size-2-vim.fn.strdisplaywidth(arrow),true)..arrow
    if d.focus==id then
        control(id,S.fit(label,n,true).."  "..text,fn,style,1,n+3+size)
    else
        row[1]={"  "..S.fit(label,n,true),"IdeLabel"}
        control(id,text,fn,style,1,n+3+size)
    end
    d.fields[id]={col=n+3,size=size,value=value}
    if browse then
        row[#row+1]={" "}
        control("browse/"..id,"Browse… ",browse,"IdeAccent",n+4+size,n+14+size)
        d.paths[id]=browse
    end
end
function M.text(d,id,label,value,set,path,display)
    local function input(initial) M.input(d,initial or value,set) end
    d.text[id]=input
    local browse
    if path then
        browse=function(complete)
            require("core.project.browser").choose(path.root,value,path.kind,function(file)
                if not d.closed then set(file) d.render() end
            end,complete)
        end
    end
    M.field(d,id,label,display or (value=="" and "Not set" or value),input,nil,browse)
    d.fields[id].value=value
end
function M.scope(d,draft)
    local label=draft.shared and "Shared" or "Personal"
    local function choose()
        M.pick("Save To",{"Personal","Shared"},label,function(v) draft.shared=v=="Shared" d.render() end,
            function(v) return v.."    "..(v=="Shared" and "CMakePresets.json" or "CMakeUserPresets.json") end)
    end
    M.field(d,"scope","Save to",label..(draft.original and " (fixed)" or "  v"),not draft.original and choose or nil)
end
function M.lines(title,lines,actions,back,confirm)
    return M.page(title,"back",function(d)
        for _,line in ipairs(lines) do
            if type(line)=="table" then d:line(line[1],line[2]) else d:line(line) end
        end
        d:button("back",confirm=="discard" and "Keep Editing" or confirm and "Cancel" or "Back",function() d:close(back) end)
        for i,a in ipairs(actions or {}) do
            d:button(i,d.w<65 and a[3] or a[1],function() d:close(a[2]) end,a[4] or i==#actions and "IdePrimary" or "IdeField")
        end
    end,back,nil,true,confirm)
end
function M.openSource(file,node)
    local st=file and vim.uv.fs_lstat(file)
    if not st or st.type~="file" or vim.uv.fs_realpath(file)~=file or vim.fn.filereadable(file)~=1 then
        return M.lines("Source Unavailable",{"Open a regular preset file without symbolic links."})
    end
    local win=require("core.workspace").ensure_source()
    if win then vim.api.nvim_set_current_win(win) end
    local buf=vim.fn.bufadd(file)
    vim.cmd.buffer({args={tostring(buf)},mods={hide=true}})
    if node then
        local text=table.concat(vim.api.nvim_buf_get_lines(buf,0,-1,false),"\n")
        local ok,pos=pcall(require("core.project.preset_json").position,text,node.kind,node.values.name)
        if ok and pos then vim.api.nvim_win_set_cursor(0,pos) end
    end
end
return M
