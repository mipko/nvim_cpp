local M = {}

local api = vim.api

-- Only one active dialog at a time.
local active = nil

-- Keep normal UI messages on one line. Retain full diagnostics for :messages.
function M.notify(message,level,opts)
    if vim.in_fast_event() then
        return vim.schedule(function() M.notify(message,level,opts) end)
    end
    if #api.nvim_list_uis()==0 then return vim.notify(message,level,opts) end
    local full=tostring(message):gsub("^.-%.lua:%d+: ","")
    local text=vim.fn.strtrans(vim.trim(full:gsub("%s+"," ")))
    if vim.g.cpp_ascii then text=text:gsub("•","*") end
    local width=math.max(12,vim.o.columns-24)
    if vim.fn.strdisplaywidth(text)>width then
        vim.cmd({cmd="echomsg",args={vim.fn.string(text)},mods={silent=true}})
        text=vim.fn.strcharpart(text,0,width-1)
        while vim.fn.strdisplaywidth(text)>width-1 do
            text=vim.fn.strcharpart(text,0,vim.fn.strchars(text)-1)
        end
        text=text.."…"
    end
    local hl=level==vim.log.levels.ERROR and "ErrorMsg" or level==vim.log.levels.WARN and "WarningMsg" or "Normal"
    api.nvim_echo({{text,hl}},true,{id="cpp-ide"})
end

local function notify(message, level)
    M.notify(message, level or vim.log.levels.INFO, {
        title = "Project Manager",
    })
end

local function valid_win(win)
    return win and api.nvim_win_is_valid(win)
end

local function map(buf, mode, lhs, rhs)
    vim.keymap.set(mode, lhs, rhs, {
        buffer = buf,
        silent = true,
        nowait = true,
    })
end

local function new_buffer()
    local buf = api.nvim_create_buf(false, true)

    vim.bo[buf].buftype = "nofile"
    vim.bo[buf].bufhidden = "wipe"
    vim.bo[buf].swapfile = false
    vim.bo[buf].buflisted = false
    vim.bo[buf].undolevels = -1

    return buf
end

local S=require("core.project.surface")
local width=vim.fn.strdisplaywidth

-- Modal surfaces consume workspace and operation keys even during inline edits.
local function modal(buf,mode)
    for _,k in ipairs({"<C-q>","<C-Left>","<C-Right>","<C-Up>","<C-Down>","<C-w>",
        "<F4>","<F5>","<F6>","<F7>","<F8>","<C-s>"}) do map(buf,mode,k,function() end) end
end

-- Inline editing shares the parent field's screen position, including on resize.
local function edit(d,row,col,size,initial,accept,live,step,options)
    local b=new_buffer()
    api.nvim_buf_set_lines(b,0,-1,false,{initial})
    local function config()
        if d.field then
            row,col,size=d.row,d.field.col+1,d.field.size-2
        end
        return {relative="win",win=d.win,row=row-1,col=col,height=1,
            width=math.max(1,math.min(size,api.nvim_win_get_width(d.win)-col-2)),
            style="minimal",zindex=110}
    end
    local win=api.nvim_open_win(b,true,config())
    d.editor=win
    vim.w[win].cpp_editor_parent=d.win
    S.style(win)
    vim.wo[win].winhighlight="Normal:IdeFocus,NormalNC:IdeFocus"
    api.nvim_win_set_cursor(win,{1,#initial})
    vim.b[b].cpp_help_title="Edit field"
    require("core.pane_focus").shield_field()
    local function finish(ok,delta)
        if d.editor~=win then return end
        d.editor,d.field=nil,nil
        local lines=api.nvim_buf_get_lines(b,0,-1,false)
        vim.cmd.stopinsert()
        if valid_win(win) then api.nvim_win_close(win,true) end
        if valid_win(d.win) then
            api.nvim_set_current_win(d.win)
            accept(ok and #lines==1 and lines[1] or nil,delta)
        end
    end
    map(b,{"n","i"},"<CR>",function() finish(true) end)
    for _,key in ipairs({"<Esc>","<C-c>"}) do map(b,{"n","i"},key,function() finish(false) end) end
    if options then
        modal(b,{"n","i"})
        if options.path then
            for _,key in ipairs({"<F2>","<C-Space>","<F3>"}) do
                map(b,{"n","i"},key,function() finish(true,key=="<F3>" and "browse" or "complete") end)
            end
        end
        if options.help then map(b,{"n","i"},"<F1>",function() finish(true,"help") end) end
        map(b,{"n","i"},"<C-q>",function() finish(false) end)
        for key,delta in pairs({["<Tab>"]=1,["<S-Tab>"]=-1,["<C-s>"]=0}) do
            map(b,{"i","n"},key,function() finish(true,delta) end)
        end
        map(b,{"i","n"},"<LeftMouse>",function()
            local m=vim.fn.getmousepos()
            if m.winid==win then
                api.nvim_win_set_cursor(win,{1,math.max(0,m.column-1)})
            elseif m.winid==d.win then
                finish(true,"mouse")
                if options.click then options.click(m) end
            end
        end)
    end
    if live then
        api.nvim_create_autocmd({"TextChangedI","TextChanged"},{buffer=b,callback=function()
            if d.editor==win then live(api.nvim_buf_get_lines(b,0,1,false)[1]) end
        end})
        for key,delta in pairs({["<Down>"]=1,["<Up>"]=-1,["<Tab>"]=1,["<S-Tab>"]=-1}) do
            if step then map(b,{"i","n"},key,function() step(delta) end) end
        end
    end
    api.nvim_create_autocmd("VimResized",{buffer=b,callback=function()
        if valid_win(d.win) and valid_win(win) then api.nvim_win_set_config(win,config()) end
    end})
    api.nvim_create_autocmd("WinClosed",{pattern=tostring(win),once=true,callback=function()
        if d.editor==win then d.editor=nil end
    end})
    vim.cmd("startinsert!")
end

local function popup(title,w,h,done,z,preset)
    local origin=api.nvim_get_current_win()
    local d={buf=new_buffer()}
    vim.b[d.buf].cpp_help_title=title
    d.win=api.nvim_open_win(d.buf,true,S.geometry(title,w,h,z or 90))
    S.style(d.win)
    local hidden=preset and vim.w[origin].cpp_dialog and api.nvim_win_get_config(origin).relative~=""
    if hidden then api.nvim_win_set_config(origin,{hide=true}) end
    local finished=false
    local function finish(value,index)
        if finished then return end
        finished=true
        if api.nvim_get_current_win()~=d.win or not valid_win(origin) then value,index=nil,nil end
        if valid_win(d.editor) then api.nvim_win_close(d.editor,true) end
        if hidden and valid_win(origin) then api.nvim_win_set_config(origin,{hide=false}) end
        if valid_win(d.win) then api.nvim_win_close(d.win,true) end
        if valid_win(origin) and api.nvim_get_current_tabpage()==api.nvim_win_get_tabpage(origin) then
            api.nvim_set_current_win(origin)
        end
        done(value,index)
    end
    api.nvim_create_autocmd("WinClosed",{pattern=tostring(d.win),once=true,callback=function()
        if not finished then vim.schedule(function() finish() end) end
    end})
    map(d.buf,"n","<C-q>",function() finish() end)
    return d,finish
end

M.popup=popup
M.edit=edit

-- A single-field form with optional inline choices. Submission can complete
-- asynchronously. Only the originating form can accept its result.
function M.compact(spec)
    local text=spec.initial or ""
    local fields=spec.choices or {}
    local at,problem,pending=0,nil,false
    local w,h=72,9+#(spec.info or {})+#fields
    local d,finish=popup(spec.title,w,h,spec.done or function() end)
    local function draw()
        if not valid_win(d.win) then return end
        local g=S.geometry(spec.title,w,h,90)
        api.nvim_win_set_config(d.win,g)
        local n=g.width-4
        local rows={{}}
        for _,item in ipairs(spec.info or {}) do
            rows[#rows+1]={{"  "..string.format("%-15s",item[1]),"IdeLabel"},{S.fit(item[2],n-15)}}
        end
        d.row=#rows+1
        rows[d.row]={{"  "..string.format("%-15s",spec.label),"IdeLabel"},{S.fit(text,n-15,true),"IdeField"}}
        for i,f in ipairs(fields) do
            rows[#rows+1]={{"  "..string.format("%-15s",f.label),"IdeLabel"},
                {S.fit("< "..f[f.index].." >",n-15,true),at==i and "IdeFocus" or "IdeField"}}
        end
        rows[#rows+1]={{"  "..S.fit(problem and ("! "..problem) or spec.note,n),problem and "IdeError" or "IdeLabel"}}
        while #rows<h-4 do rows[#rows+1]={} end
        local btn=pending and " Applying... " or " "..spec.action.." "
        rows[#rows+1]={{"  "},{at==#fields+1 and "> Cancel " or "  Cancel ",at==#fields+1 and "IdeFocus" or "IdeField"},
            {string.rep(" ",math.max(1,n-9-#btn))},{btn,at==#fields+2 and "IdeFocus" or "IdePrimary"}}
        rows[#rows+1]=S.rule(g.width)
        rows[#rows+1]={{"  Tab Focus   "..(#fields>0 and "Left/Right Choose   " or "").."Enter Apply   Esc Cancel","IdeMuted"}}
        S.paint(d.buf,rows)
    end
    local focus
    local function apply()
        if pending or not valid_win(d.win) or api.nvim_get_current_win()~=d.win then return end
        pending=true
        draw()
        spec.submit(text,function(err,value)
            if not valid_win(d.win) then return end
            if not err then return finish(value or text) end
            problem,pending=err,false
            vim.schedule(function()
                if api.nvim_get_current_win()==d.win then focus(0) else finish() end
            end)
        end)
    end
    focus=function(i)
        if pending then return end
        at=i%(#fields+3)
        draw()
        if at~=0 then return end
        edit(d,d.row,17,51,text,function(value)
            if not value then return finish() end
            text=value
            apply()
        end,function(value) if value~=text then problem=nil end text=value draw() end,function(delta)
            local editor=d.editor
            text=api.nvim_buf_get_lines(0,0,1,false)[1]
            d.editor=nil
            vim.cmd.stopinsert()
            api.nvim_win_close(editor,true)
            api.nvim_set_current_win(d.win)
            focus(delta)
        end)
    end
    for key,delta in pairs({["<Tab>"]=1,["<Down>"]=1,["<S-Tab>"]=-1,["<Up>"]=-1}) do
        map(d.buf,"n",key,function() focus(at+delta) end)
    end
    for key,delta in pairs({["<Left>"]=-1,["<Right>"]=1}) do
        map(d.buf,"n",key,function()
            local field=fields[at]
            if field and not pending then field.index=(field.index-1+delta)%#field+1 draw() end
        end)
    end
    map(d.buf,"n","<CR>",function()
        if at==#fields+1 and not pending then finish() else apply() end
    end)
    map(d.buf,"n","<Esc>",function() if not pending then finish() end end)
    api.nvim_create_autocmd("VimResized",{buffer=d.buf,callback=draw})
    api.nvim_create_autocmd("TabLeave",{buffer=d.buf,callback=function() vim.schedule(finish) end})
    focus(0)
    return function() finish() end
end

-- Compact decision/preview, with a scrolling body and a fixed action row.
-- A decision always returns to its originating window before dispatch.
function M.review(spec,done)
    local choices=spec.choices or {}
    local actions=spec.actions or {"Continue"}
    local lines=spec.lines or {}
    local item,button,scroll=1,spec.focus or (#choices==0 and 1 or 0),0
    local d,finish=popup(spec.title,80,12,done)
    local hit={}
    if spec.decision then modal(d.buf,"n") end
    local function draw()
        if not valid_win(d.win) then return end
        local w=math.min(spec.decision and 90 or 82,vim.o.columns-6)
        local body={}
        local function row(text,hl)
            text=vim.fn.strtrans(tostring(text or ""))
            while width(text)>w-6 do
                local n=w-6
                while width(vim.fn.strcharpart(text,0,n))>w-6 do n=n-1 end
                if spec.decision then
                    local part=vim.fn.strcharpart(text,0,n)
                    local prefix=part:match("^(.*%s)%S*$")
                    if prefix and width(prefix)>n/2 then n=vim.fn.strchars(prefix) end
                end
                body[#body+1]={{"   "..vim.fn.strcharpart(text,0,n),hl}}
                text=vim.fn.strcharpart(text,n)
            end
            body[#body+1]={{"   "..text,hl}}
        end
        if spec.project then row(spec.project,"IdeAccent") end
        if spec.root and vim.o.lines>26 then row(vim.fn.fnamemodify(spec.root,":~"),"IdeLabel") end
        if spec.project then body[#body+1]=S.rule(w) end
        for _,l in ipairs(lines) do
            if type(l)=="table" then row(l[1],l[2]) else row(l) end
        end
        local choiceRows={}
        for i,c in ipairs(choices) do
            choiceRows[i]=#body+1
            local selected=i==item and button==0
            row((i==item and "> " or "  ")..c[1],c.disabled and "IdeMuted" or selected and "IdeOk" or "IdeAccent")
            body[#body].focus=selected
            if c[2] then row("  "..c[2],"IdeLabel") body[#body].focus=selected end
        end
        local cfg=S.geometry(spec.title,w,#body+5,90)
        api.nvim_win_set_config(d.win,cfg)
        local count=math.max(1,cfg.height-5)
        scroll=math.max(0,math.min(scroll,#body-count))
        if button==0 and choiceRows[item] then
            local pos=choiceRows[item]
            scroll=math.max(0,math.min(pos-1,math.max(scroll,math.min(#body,pos+1)-count)))
        end
        local rows={{}}
        for i=scroll+1,math.min(scroll+count,#body) do rows[#rows+1]=body[i] end
        local buttons={{"  "}}
        local remaining=w-4
        for i,label in ipairs(actions) do
            local text=" "..S.fit(label,math.floor(remaining/(#actions-i+1))-3).." "
            if spec.decision then text=(i==button and "> " or "  ")..label.." " end
            if i==#actions and #actions>1 then
                table.insert(buttons,{string.rep(" ",math.max(0,remaining-width(text)))})
                remaining=width(text)
            end
            local hl=(i==button or button==0 and i==#actions) and
                (label=="Restore CMake Files" and "IdeDanger" or "IdePrimary") or "IdeField"
            if spec.decision then hl=i==button and "IdeFocus" or i==#actions and "IdePrimary" or "IdeField" end
            hit[i]={#rows+2,w-remaining-1,w-remaining-2+width(text)}
            table.insert(buttons,{text,hl})
            table.insert(buttons,{" "})
            remaining=remaining-width(text)-1
        end
        rows[#rows+1]={}
        rows[#rows+1]=buttons
        rows[#rows+1]=S.rule(w)
        local help=spec.help
        if spec.decision then
            help=#body>count and "Tab Action  Enter Activate  Esc Back  Up/Down Scroll"
                or "Tab / Shift+Tab Select action    Enter Activate    Esc Back"
            if width(help)>w-6 then help="Tab Move  Enter Activate  Esc Back  ^/v Scroll" end
        end
        rows[#rows+1]={{"   "..S.fit(help or "↑↓ Select    Tab Actions    Enter Continue    Esc Cancel",w-6),"IdeLabel"}}
        S.paint(d.buf,rows)
        api.nvim_win_set_cursor(d.win,{button==0 and choiceRows[item]-scroll+1 or #rows-2,2})
    end
    if spec.decision then
        map(d.buf,"n","<LeftMouse>",function()
            local m=vim.fn.getmousepos()
            if m.winid~=d.win then return end
            for i,pos in ipairs(hit) do
                if pos[1]==m.line and m.wincol>=pos[2] and m.wincol<=pos[3] then return finish(actions[i],item) end
            end
        end)
        for k,delta in pairs({["<ScrollWheelUp>"]=-1,["<ScrollWheelDown>"]=1}) do
            map(d.buf,"n",k,function() scroll=scroll+delta draw() end)
        end
    end
    for _,key in ipairs({"<Esc>","q","<C-q>"}) do map(d.buf,"n",key,function() finish() end) end
    for key,delta in pairs({["<Up>"]=-1,k=-1,["<Down>"]=1,j=1,["<PageDown>"]=6,["<PageUp>"]=-6}) do
        map(d.buf,"n",key,function()
            if #choices>0 then item=math.max(1,math.min(#choices,item+delta)) button=0
            else scroll=scroll+delta end
            draw()
        end)
    end
    for key,delta in pairs({["<Tab>"]=1,["<S-Tab>"]=-1,["<Left>"]=-1,["<Right>"]=1}) do
        map(d.buf,"n",key,function()
            local start=#choices>0 and 0 or 1
            button=start+(button-start+delta)%(#actions-start+1)
            draw()
        end)
    end
    map(d.buf,"n","<CR>",function()
        if button==0 and choices[item].disabled then return end
        finish(button==0 and choices[item][1] or actions[button],item)
    end)
    api.nvim_create_autocmd("VimResized",{buffer=d.buf,callback=draw})
    draw()
    return function() if valid_win(d.win) then finish() end end
end

function M.input(opts,done)
    local title=opts.prompt or "Input"
    local d,finish=popup(title,66,4,done)
    local function draw()
        local cfg=S.geometry(title,66,4,90)
        api.nvim_win_set_config(d.win,cfg)
        S.paint(d.buf,{{},{},S.rule(cfg.width),{{"   Enter Apply    Esc Cancel","IdeLabel"}}})
    end
    draw()
    api.nvim_create_autocmd("VimResized",{buffer=d.buf,callback=draw})
    edit(d,2,3,60,opts.default or "",finish)
end

function M.select(items,opts,done)
    opts=opts or {}
    if #items==0 then return done(nil,nil) end
    local labels,index={},1
    for i,item in ipairs(items) do
        labels[i]=vim.fn.strtrans(tostring((opts.format_item or tostring)(item)))
        if item==opts.active then index=i end
    end
    local title=(opts.prompt or "Select"):gsub(":%s*$","")
    local draft=opts.draft
    local height=opts.registration and math.max(17,math.min(26,#items+12)) or draft and math.min(18,math.max(10,2*#items))+10 or math.min(16,#items)+8+(opts.preview and 2 or 0)
    local d,finish=popup(title,72,height,done,nil,draft)
    vim.b[d.buf].cpp_picker=true
    if draft or opts.tree then modal(d.buf,"n") end
    local matches,query,offset,count,stride={},"",0,0,1
    local function filter(text)
        matches={}
        if query~=text then query,index=text,1 end
        for i,label in ipairs(labels) do
            if (label.." "..(type(items[i])=="string" and items[i] or "")):lower():find(query:lower(),1,true) then matches[#matches+1]=i end
        end
    end
    local function render(delta)
        if not valid_win(d.win) then return end
        local cfg=S.geometry(title,opts.tree and require("core.project.sheet").width(opts.registration and 82 or 76) or draft and 88 or opts.preview and 82 or 72,height,90)
        local w=cfg.width
        stride=draft and cfg.height>=20 and #items<=9 and 2 or 1
        count=math.max(1,math.floor((cfg.height-8-((draft or opts.preview) and 2 or 0))/stride))
        api.nvim_win_set_config(d.win,cfg)
        index=math.max(1,math.min(#matches,index+(delta or 0)))
        offset=math.max(0,math.min(index-1,math.max(offset,index-count),#matches-count))
        local rows={{{"   "..S.fit(opts.subtitle,w-6),"IdeLabel"}},{},
            {{"  "},{" / "..S.fit(query~="" and query or (opts.tree and "Search targets" or "Filter options"),w-7,true),"IdeField"}},{}}
        if draft then
            rows[1]={{"   "..(w>=75 and "Select a preset, then press Enter to return to Build Configuration."
                or "Select a preset to return to the form."),"IdeLabel"}}
            rows[3]={{"  "},{" / "..S.fit(query~="" and query or "Search presets",w-7,true),"IdeField"}}
        end
        if opts.registration then
            rows[4]={{"    "..S.fit("Name",w-42,true).."  Type            Registration control","IdeLabel"}}
        end
        for j=offset+1,offset+count do
            local i=matches[j]
            local row={}
            if i then
                local current=items[i]==opts.active
                local detail=opts.detail and opts.detail(items[i]) or ""
                if opts.registration then
                    local t=items[i]
                    local tone=t.enabled and "IdeStrong" or "IdeMuted"
                    row={{"  "..(j==index and "> " or "  "),"IdeAccent"},
                        {S.fit(t.name,w-42,true),tone},{"  "..S.fit(t.kind,14,true),tone},
                        {"  "..S.fit(t.status..(current and " *" or ""),20),tone},focus=j==index}
                elseif opts.tree then
                    local t=items[i]
                    local size=math.floor((w-23)/2)
                    row={{"  "..(j==index and "> " or "  "),"IdeAccent"},
                        {S.fit(t.name,size,true),j==index and "IdeStrong" or "IdeLabel"},
                        {"  "..S.fit(t.type,13,true),"IdeLabel"},{"  "..S.fit(t.path,size),"IdeLabel"},focus=j==index}
                elseif draft then
                    local n=math.floor((w-19)/2)
                    row={{"  "..(j==index and "> " or "  "),"IdeAccent"},
                        {S.fit(labels[i],n,true),j==index and "IdeStrong" or nil},
                        {" "..S.fit(detail,w-18-n,true),"IdeLabel"},
                        {current and "Selected" or j==index and "Enter" or "",current and "IdeAccent" or "IdeOk"},
                        focus=j==index}
                else
                    local activeLabel=current and "   ✓ Active" or ""
                    detail=S.fit(detail,math.floor(w/3))
                    row={{"   "..(current and "✓  " or j==index and "›  " or "   "),current and "IdeOk" or "IdeAccent"},
                        {S.fit(labels[i],w-10-width(detail)-width(activeLabel),true),current and "IdeOk" or j==index and "IdeAccent" or nil},
                        {" "..detail,"IdeLabel"},{activeLabel,"IdeOk"},focus=j==index}
                end
            elseif j==1 then row={{"   No matches   / Edit filter   Ctrl-U Clear","IdeMuted"}} end
            rows[#rows+1]=row
            if stride==2 then rows[#rows+1]={} end
        end
        if draft then
            local item=matches[index]
            local pos=("%d / %d"):format(item and index or 0,#matches)
            rows[#rows+1]={{"   "..S.fit(item and "Focused preset   "..items[item] or "No matches   Ctrl-U Clear",w-7-width(pos),true),"IdeStrong"},{pos,"IdeLabel"}}
            rows[#rows+1]={{"   "..(w>=68 and "This changes the form only. It does not configure or build."
                or "Changes the form only. No configure or build."),"IdeLabel"}}
            rows[#rows+1]={}
            rows[#rows+1]=S.rule(w)
            rows[#rows+1]={{"   Up/Down Move    / Search   Enter Select   Esc Back","IdeLabel"}}
            rows[#rows+1]=opts.manager and {{"   m  Manage Presets...","IdeAccent"}} or {}
        else
            if opts.preview then
                local a,b="",""
                if matches[index] then a,b=opts.preview(items[matches[index]]) end
                rows[#rows+1]={{"   "..S.fit(a,w-6),"IdeAccent"}}
                rows[#rows+1]={{"   "..S.fit(b,w-6),"IdeLabel"}}
            end
            rows[#rows+1]={{#matches>count and ("   %d / %d"):format(index,#matches) or "","IdeMuted"}}
            rows[#rows+1]=S.rule(w)
            rows[#rows+1]={{opts.tree and "  j/k Move  / Search  K Info  Enter Select  Esc Back" or "   ↑↓ or j/k  Move      Enter  "..(opts.action or "Select").."      Esc  Cancel","IdeLabel"}}
            rows[#rows+1]={}
        end
        S.paint(d.buf,rows)
        api.nvim_win_set_cursor(d.win,{5+(index-offset-1)*stride,2})
        api.nvim_win_call(d.win,function() vim.fn.winrestview({topline=1,leftcol=0}) end)
    end
    local function choose()
        local i=matches[index]
        if i and opts.registration and not items[i].enabled then
            return M.notify(items[i].reason,vim.log.levels.WARN)
        end
        if i then finish(items[i],i) end
    end
    local function click(m)
        if m.winid~=d.win then return end
        local row=1+(m.line-5)/stride
        if row>=1 and row<=count and matches[row+offset] then
            index=row+offset
            choose()
        end
    end
    local function search()
        edit(d,3,5,draft and 84 or 60,query,function(text,delta)
            if text==nil then return finish() end
            filter(text)
            render()
            if delta==nil then choose() end
        end,function(text) filter(text) render() end,render,draft and {click=click})
    end
    if opts.tree then
        vim.keymap.set("n","K",function()
            local t=items[matches[index]]
            if t then require("core.project.sheet").message("Target details",
                {t.name,t.kind or t.type,t.path,t.status,not t.enabled and t.reason or nil}) end
        end,{buffer=d.buf,desc="Show full target and location"})
    end
    if opts.manager then map(d.buf,"n","m",function() finish(nil,"manage") end) end
    map(d.buf,"n","/",search)
    for key,delta in pairs({j=1,k=-1,["<Up>"]=-1,["<Down>"]=1,["<ScrollWheelUp>"]=-1,
        ["<ScrollWheelDown>"]=1,["<Tab>"]=1,["<S-Tab>"]=-1,gg=-#items,G=#items,["<Home>"]=-#items,["<End>"]=#items}) do
        map(d.buf,"n",key,function() render(delta) end)
    end
    map(d.buf,"n","<C-u>",function() filter("") render() end)
    map(d.buf,"n","<CR>",choose)
    for _,key in ipairs({"<Esc>","<C-c>","q","<C-q>"}) do map(d.buf,"n",key,function() finish() end) end
    for _,key in ipairs({"<LeftMouse>","<2-LeftMouse>"}) do
        map(d.buf,"n",key,function()
            local m=vim.fn.getmousepos()
            if m.winid~=d.win then return end
            if m.line==3 then return search() end
            if opts.manager and m.line==10+stride*count then return finish(nil,"manage") end
            if draft then return click(m) end
            if m.line>4 and m.line<=api.nvim_win_get_height(d.win)-4 and matches[m.line-4+offset] then
                index=m.line-4+offset
                render()
                if key=="<2-LeftMouse>" then choose() end
            end
        end)
    end
    api.nvim_create_autocmd("VimResized",{buffer=d.buf,callback=function() render() end})
    filter("")
    render()
end

local function option_value(option)
    if type(option) == "table" then
        return option.value
    end

    return option
end

local function option_label(option)
    if type(option) == "table" then
        return tostring(option.label or option.value)
    end

    return tostring(option)
end

local function option_index(field, value)
    for i, option in ipairs(field.options or {}) do
        if option_value(option) == value then
            return i
        end
    end

    return 1
end

local function get(x,v)
    if type(x)=="function" then return x(v) end
    return x
end

local function controls(d)
    local list={}
    for _,field in ipairs(d.spec.fields) do
        if not field.visible or field.visible(d.values) then
            local f=vim.tbl_extend("force",field,{})
            f.label=get(f.label,d.values)
            f.options=get(f.options,d.values)
            if f.type=="list" then
                local q=d.filters[f.name] or ""
                if q~="" then
                    f.options=vim.tbl_filter(function(item)
                        return option_label(item):lower():find(q:lower(),1,true)~=nil
                    end,f.options)
                end
                f.index=math.max(1,math.min(#f.options,d.indices[f.name] or 1))
                d.indices[f.name]=f.index
            end
            list[#list+1]=f
        end
    end
    list[#list+1]={name="@submit"}
    list[#list+1]={name="@cancel"}
    return list
end

local function close(d,ok)
    if d.closed then return end
    d.closed=true
    if active==d then active=d.parent end
    if d.parent and valid_win(d.parent.win) then api.nvim_win_set_config(d.parent.win,{hide=false}) end
    if valid_win(d.editor) then api.nvim_win_close(d.editor,true) end
    if valid_win(d.win) then api.nvim_win_close(d.win,true) end
    if valid_win(d.origin) and api.nvim_get_current_tabpage()==api.nvim_win_get_tabpage(d.origin) then
        api.nvim_set_current_win(d.origin)
    end
    if not ok and d.spec.on_cancel then d.spec.on_cancel() end
end

function M.close() if active then close(active) end end
function M.active() return active and valid_win(active.win) end

function M.open(spec)
    if M.active() and not spec.nested then
        return api.nvim_set_current_win(active.editor or active.win)
    end
    local v={}
    local d={origin=api.nvim_get_current_win(),origin_buf=api.nvim_get_current_buf(),cwd=vim.fn.getcwd(),parent=active,values=v,spec=spec,buf=new_buffer(),
        indices={},filters={},offset=0,focus=spec.focus or spec.fields[1].name}
    for _,f in ipairs(spec.fields) do
        local value=f.default
        if value==nil then
            if f.type=="checkbox" then value=false
            elseif f.type=="list" then value={}
            elseif type(f.options)=="table" then value=option_value(f.options[1])
            else value="" end
        end
        v[f.name]=value
    end
    vim.b[d.buf].cpp_help_title=get(spec.title,v)
    local z=spec.nested and 80 or 60
    d.win=api.nvim_open_win(d.buf,true,S.geometry(get(spec.title,v),80,10,z))
    if d.parent then api.nvim_win_set_config(d.parent.win,{hide=true}) end
    active=d
    S.style(d.win)

    if spec.present then
        modal(d.buf,"n")
        api.nvim_create_autocmd("WinClosed",{pattern=tostring(d.win),once=true,callback=function()
            if not d.closed then vim.schedule(function() close(d) end) end
        end})
        local function valid()
            return active==d and not d.closed and valid_win(d.origin) and valid_win(d.win)
                and api.nvim_win_get_buf(d.origin)==d.origin_buf and vim.fn.getcwd()==d.cwd
                and api.nvim_get_current_win()==d.win and api.nvim_get_current_tabpage()==api.nvim_win_get_tabpage(d.origin)
        end
        spec.present(d,valid,close,edit)
        return d
    end

    local function render()
        if d.closed or not valid_win(d.win) then return end
        local w=math.min(spec.width or 82,vim.o.columns-4)
        local body,focusRow={},1
        d.controls=controls(d)
        if not vim.iter(d.controls):any(function(f) return f.name==d.focus end) then d.focus=d.controls[1].name end
        local function line(row,f,selected)
            row.field=f
            if f and d.focus==f.name and selected~=false then
                row.focus=true
                focusRow=#body+1
            end
            body[#body+1]=row
        end
        local function note(text,hl)
            line({{"   "..S.fit(text,w-6),hl or "IdeLabel"}})
        end
        if spec.subtitle then note(get(spec.subtitle,v)) end
        for _,text in ipairs(spec.summary or {}) do note(text) end
        for _,f in ipairs(d.controls) do
            local value=v[f.name]
            if f.type then
                if f.type~="checkbox" or f.group then line({}) end
                if f.group then note(f.group) end
                local label=f.label
                if f.type=="checkbox" then
                    line({{"   "},{value and "[✓] " or "[ ] ",value and "IdeOk" or "IdeMuted"},
                        {S.fit(label,w-10)}},f)
                elseif f.type=="action" then
                    line({{"   "},{"  "..label.."  ","IdeField"}},f)
                elseif f.type=="radio" then
                    note(label)
                    local row={{"   "}}
                    local used=3
                    for i,option in ipairs(f.options) do
                        local selected=option_value(option)==value
                        local text=(selected and "● " or "○ ")..option_label(option).."   "
                        if (f.vertical or used+width(text)>w-2) and used>3 then
                            line(row,f,row.selected==true)
                            row,used={{"   "}},3
                        end
                        row[#row+1]={S.fit(text,w-5),selected and "IdeAccent" or "IdeLabel"}
                        row.choices=row.choices or {}
                        used=used+width(text)
                        table.insert(row.choices,{i,used})
                        if selected then row.selected=true end
                    end
                    line(row,f,row.selected==true)
                elseif f.type=="list" then
                    local query=d.filters[f.name]
                    note(label..(query and query~="" and "   / "..query or ""))
                    local n=math.min(f.height or 8,math.max(3,vim.o.lines-19),math.max(3,#f.options))
                    local start=math.max(1,math.min(f.index-math.floor(n/2),#f.options-n+1))
                    for i=start,start+n-1 do
                        local item=f.options[i]
                        local checked=item and value[option_value(item)]
                        local prefix=f.single and "  " or (checked and "[✓] " or "[ ] ")
                        local text=item and prefix..option_label(item) or (i==1 and (f.empty or "No matches") or "")
                        line({{"   "},{S.fit(text,w-6,true),checked and "IdeOk" or item and "IdeField" or "IdeMuted"},
                            item=i},f,i==f.index)
                    end
                else
                    local action=f.type=="directory" and " Browse " or f.type=="select" and " Choose " or ""
                    local stacked=w<78 or vim.o.lines>=36 or width(label)>21
                    if stacked then note(label) end
                    f.col=stacked and 3 or 25
                    f.size=w-f.col-3-(action=="" and 0 or width(action)+2)
                    if d.field and d.field.name==f.name then d.field=f end
                    local text=value
                    if f.type=="select" then
                        local option=f.options[option_index(f,value)]
                        text=option and option_value(option)==value and option_label(option) or ""
                    end
                    local placeholder=text==""
                    if placeholder then text=get(f.placeholder,v) or "—" end
                    line({{"   "..(stacked and "" or S.fit(label,22,true)),"IdeLabel"},
                        {" "..S.fit(text,f.size-2,true).." ",d.focus==f.name and "IdeFocus" or placeholder and "IdePlaceholder" or "IdeField"},
                        {"  "},{action,action:find("Remove") and "IdeDanger" or "IdePrimary"}},f)
                end
                if f.hint then note(get(f.hint,v),"IdeLabel") end
            end
        end
        if spec.preview then
            line({})
            for _,text in ipairs(spec.preview(v) or {}) do note(text,spec.preview_hl or "IdeLabel") end
        end
        local cfg=S.geometry(get(spec.title,v),w,#body+5,z)
        api.nvim_win_set_config(d.win,cfg)
        local n=cfg.height-4
        if d.focus:sub(1,1)=="@" then focusRow=#body end
        d.offset=math.max(0,math.min(#body-n,focusRow-1,math.max(d.offset,focusRow-n+1)))
        local rows={}
        for i=d.offset+1,d.offset+n do rows[#rows+1]=body[i] or {} end
        rows[#rows+1]={{"   "..S.fit(d.error or (#body>n and "↕  More fields" or ""),w-6),d.error and "IdeError" or "IdeMuted"}}
        rows[#rows+1]=S.rule(w)
        local action="  "..get(spec.submit_label or "Apply",v).."  "
        local hint=get(spec.hint,v) or "Tab Next   Esc Cancel"
        if width(hint)>w-width(action)-21 then hint="Tab Next   Esc Cancel" end
        rows[#rows+1]={{"   "..S.fit(hint,w-width(action)-21,true),"IdeLabel"},
            {"  Cancel  ",d.focus=="@cancel" and "IdeFocus" or "IdeField"},{"  "},{action,action:find("Remove") and "IdeDanger" or "IdePrimary"}}
        rows[#rows+1]={}
        d.rows=rows
        d.row=d.focus:sub(1,1)=="@" and #rows-1 or focusRow-d.offset
        S.paint(d.buf,rows)
        local column=d.focus=="@submit" and w-width(action)-5 or d.focus=="@cancel" and w-width(action)-17 or 1
        api.nvim_win_set_cursor(d.win,{d.row,math.max(0,column)})
        api.nvim_win_call(d.win,function() vim.fn.winrestview({topline=1,leftcol=0}) end)
    end

    local function changed(name,errorText)
        d.error=errorText
        if spec.on_change then spec.on_change(v,name,render,d) end
        render()
    end
    local function current()
        for i,f in ipairs(d.controls) do if f.name==d.focus then return f,i end end
        return d.controls[1],1
    end
    local function step(delta,tab)
        local f,i=current()
        if not tab and f.type=="list" then
            d.indices[f.name]=math.max(1,math.min(#f.options,f.index+delta))
        else d.focus=d.controls[(i-1+delta)%#d.controls+1].name end
        render()
    end
    local function submit()
        if d.closed or active~=d then return end
        if not valid_win(d.origin) or api.nvim_win_get_buf(d.origin)~=d.origin_buf or vim.fn.getcwd()~=d.cwd
            or api.nvim_get_current_win()~=d.win or api.nvim_get_current_tabpage()~=api.nvim_win_get_tabpage(d.origin) then
            d.error="Workspace changed. Reopen the form."
            return render()
        end
        local values=vim.deepcopy(v)
        for _,f in ipairs(d.controls) do
            if f.required and vim.trim(tostring(v[f.name] or ""))=="" then
                d.focus,d.error=f.name,f.label.." is required"
                return render()
            end
        end
        if spec.validate then
            local ok,message=pcall(api.nvim_win_call,d.origin,function() return spec.validate(values) end)
            if not ok or message then d.error=tostring(message):gsub("^.-%.lua:%d+: ","") return render() end
        end
        if not valid_win(d.origin) or api.nvim_win_get_buf(d.origin)~=d.origin_buf or vim.fn.getcwd()~=d.cwd then
            return close(d)
        end
        close(d,true)
        local ok,err=pcall(spec.on_submit,values)
        if not ok then notify(tostring(err),vim.log.levels.ERROR) end
    end
    local function cycle(delta)
        local f=current()
        if f.type=="radio" or f.type=="select" then
            if #f.options==0 then return end
            v[f.name]=option_value(f.options[(option_index(f,v[f.name])-1+delta)%#f.options+1])
            changed(f.name)
        end
    end
    local function browse(f)
        local root=get(f.root,v)
        require("core.project.browser").open({
            start=root and vim.fs.joinpath(root,v[f.name]) or v[f.name],root=root,
            new_directory_default=get(f.new_directory_default,v),
            on_select=function(path,created)
                if active~=d or not valid_win(d.win) then return end
                v[f.name]=root and (vim.fs.relpath(root,path) or ".") or path
                if f.selected then f.selected(v,created) end
                changed(f.name)
            end,
        })
    end
    local function activate(key)
        local f=current()
        local name=f.name
        if key=="e" and f.type~="input" and f.type~="directory" then return end
        if key=="<Space>" and f.type~="checkbox" and f.type~="list" and f.type~="radio" then return end
        if name=="@submit" then return submit() end
        if name=="@cancel" then return close(d) end
        if f.type=="checkbox" then v[name]=not v[name] changed(name)
        elseif f.type=="radio" and f.arrows and key=="<CR>" then return submit()
        elseif f.type=="radio" then cycle(1)
        elseif f.type=="action" then d.error=f.run(v,d) render()
        elseif f.type=="select" then
            if #f.options==0 then d.error="No available choices" return render() end
            vim.ui.select(f.options,{prompt=f.prompt or f.label,format_item=option_label,active=f.options[option_index(f,v[name])]},
                function(option)
                    if option and active==d then v[name]=option_value(option) changed(name) end
                end)
        elseif f.type=="list" then
            local item=f.options[f.index]
            if not item then return end
            local id=option_value(item)
            if f.enter then d.error=f.enter(id,v,d) render()
            else v[name][id]=not v[name][id] changed(name) end
        elseif f.type=="directory" and key~="e" then browse(f)
        else
            d.field=f
            edit(d,d.row,f.col+1,f.size-2,v[name],function(text)
                if not text then d.quick=nil end
                if text then
                    v[name]=text
                    changed(name)
                    if f.accept then d.error=f.accept(v,d) render() end
                end
            end)
        end
    end
    local function bind(key,fn) map(d.buf,"n",key,fn) end
    bind("<Tab>",function() step(1,true) end)
    bind("<S-Tab>",function() step(-1,true) end)
    for key,delta in pairs({j=1,k=-1,["<Up>"]=-1,["<Down>"]=1,["<ScrollWheelUp>"]=-1,["<ScrollWheelDown>"]=1}) do
        bind(key,function()
            if current().arrows then cycle(delta) else step(delta) end
        end)
    end
    bind("<Left>",function() cycle(-1) end)
    bind("<Right>",function() cycle(1) end)
    bind("i",function() activate("e") end)
    for _,key in ipairs({"<CR>","<Space>","e"}) do bind(key,function() activate(key) end) end
    bind("b",function() local f=current() if f.type=="directory" then browse(f) end end)
    bind("/",function()
        local f=current()
        if f.type~="list" then return end
        local old=d.filters[f.name] or ""
        local function filter(q) d.filters[f.name]=q or old d.indices[f.name]=1 render() end
        edit(d,math.max(1,d.row-math.min(f.index,math.ceil((f.height or 8)/2))),4,50,old,filter,filter,function(delta) step(delta) end)
    end)
    bind("<C-s>",submit)
    bind("<PageDown>",function() d.focus="@submit" render() end)
    bind("<PageUp>",function() d.focus=d.controls[1].name render() end)
    for _,key in ipairs({"<Esc>","q","<C-c>","<C-q>"}) do bind(key,function() close(d) end) end
    bind("<LeftMouse>",function()
        local m=vim.fn.getmousepos()
        if m.winid~=d.win then return end
        local row=d.rows[m.line]
        if m.line==#d.rows-1 then
            local w=api.nvim_win_get_width(d.win)-width(get(spec.submit_label or "Apply",v))-9
            if m.wincol>=w then submit() elseif m.wincol>=w-12 then close(d) end
        elseif row and row.field then
            local f=row.field
            d.focus=f.name
            if row.choices then
                for _,c in ipairs(row.choices) do
                    if m.wincol<=c[2] then v[f.name]=option_value(f.options[c[1]]) break end
                end
                return changed(f.name)
            end
            if row.item then d.indices[f.name]=row.item end
            render()
            activate(f.type=="directory" and m.wincol<f.col+f.size and "e" or "")
        end
    end)
    for key,fn in pairs(spec.keys or {}) do
        bind(key,function() fn(v,d,render,activate,submit) end)
    end
    api.nvim_create_autocmd("WinClosed",{pattern=tostring(d.win),once=true,callback=function()
        if not d.closed then vim.schedule(function() close(d) end) end
    end})
    api.nvim_create_autocmd("VimResized",{buffer=d.buf,callback=render})
    changed()
    return d
end

function M.setup()
    vim.ui.select,vim.ui.input=M.select,M.input
end

return M
