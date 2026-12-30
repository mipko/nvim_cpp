-- A scrolling body for dialog.popup. Controls belong to the body or the
-- pinned action row, never to the editor behind the dialog.
local M={}
local api=vim.api
local ui=require("core.project.dialog")
local S=require("core.project.surface")
local width=vim.fn.strdisplaywidth

function M.width(n)
    local dock=vim.t.cpp_dock
    if vim.o.columns>=100 and dock and api.nvim_win_is_valid(dock) then
        local room=vim.o.columns-api.nvim_win_get_width(dock)-5
        if room>=52 then n=math.min(n,room) end
    end
    return math.min(n,vim.o.columns-4)
end

local function chunks(text,n,emit,words)
    for _,line in ipairs(vim.split(vim.fn.strtrans(text),"\n",{plain=true})) do
        while width(line)>n do
            local k=n
            while k>1 and width(vim.fn.strcharpart(line,0,k))>n do k=k-1 end
            local prefix=vim.fn.strcharpart(line,0,k)
            -- Prefer component boundaries for preset paths. Keep the separator
            -- in the first part so exact byte and diff views stay lossless.
            local split=prefix:match(words and "^.*()[ /]" or "^.*() ")
            if split and (split>n/2 or words and split>1) then prefix=prefix:sub(1,split) end
            emit(prefix)
            line=line:sub(#prefix+1)
        end
        emit(line)
    end
end

function M.open(spec)
    local z=spec.z or 84
    local d,finish=ui.popup(spec.title,M.width(spec.width or 80),10,function(action)
        if action then
            local ok,err=pcall(action)
            if not ok then ui.notify(err,vim.log.levels.ERROR) end
        elseif spec.cancel then spec.cancel() end
    end,z,spec.preset)
    d.focus,d.top=spec.focus,1
    local function here() return api.nvim_get_current_win()==d.win and not d.closed end
    function d:close(fn)
        if not here() then return end
        self.closed=true
        finish(fn)
    end
    function d:line(text,hl,focus)
        local first=true
        chunks(text or "",self.w-4,function(part)
            local prefix=focus and first and "> " or "  "
            first=false
            self.rows[#self.rows+1]={{prefix..part,hl},focus=focus}
            if focus and not self.at then self.at=#self.rows end
        end,spec.preset)
    end
    -- Keep wrapped paths aligned under the value, including on resize.
    function d:detail(key,value,hl)
        local prefix=("%-16s"):format(key)
        chunks(value,self.w-20,function(part)
            self:line(prefix..part,hl)
            prefix=string.rep(" ",16)
        end,true)
    end
    function d:gap()
        if not self.compact then self:line() end
    end
    function d:control(id,action)
        assert(not self.actions[id],id)
        self.actions[id]=action
        self.order[#self.order+1]=id
    end
    -- A single-line field can participate in the same focus and mouse
    -- model as the pinned actions. Coordinates are rendered cells.
    function d:option(id,text,action,style)
        self:control(id,action)
        local selected=self.focus==id
        self:line(S.fit(text,self.w-4,true),selected and "IdeFocus" or style or "IdeField",selected)
        self.rows[#self.rows].id=id
    end
    function d:button(id,label,fn,style,disabled)
        if not disabled then self:control(id,fn) end
        local selected=id==self.focus and not disabled
        if spec.preset then
            local danger=style=="IdeDanger"
            local hl=spec.amber and id=="fresh" and (selected and "IdeAmber" or "IdeWarn") or disabled and "IdeMuted" or danger and (selected and "IdeDanger" or "IdeError")
                or selected and "IdePrimary" or style=="IdePrimary" and "IdeAccent" or "IdeField"
            table.insert(self.buttons,{(selected and "> " or "  ")..label.." ",hl,id=id})
            return
        end
        local str=(selected and "> " or "  ")..label.."  "
        table.insert(self.buttons,{str,disabled and "IdeMuted" or selected and "IdeFocus" or style or "IdeField",id=id})
    end
    local function draw(scroll)
        if d.closed or not api.nvim_win_is_valid(d.win) then return end
        d.w=M.width(spec.width or 80)
        d.compact=spec.preset or vim.o.lines<27 or d.w<65
        d.rows,d.buttons,d.order,d.actions,d.at={},{},{},{},nil
        d:gap()
        d.fields,d.text,d.paths,d.resize={},{},{},false
        if spec.minimum and (d.w<spec.minimum or vim.o.lines<14) then
            d:line("Enlarge the terminal to continue.","IdeWarn")
            d.resize=true
            d:button("close","Close",function() d:close() end)
            d.hint="Esc Close"
        else spec.draw(d) end
        d:gap()
        local footer=(d.compact and 3 or 5)+(spec.warning and 1 or 0)
        local bars,used={{}},0
        for _,b in ipairs(d.buttons) do
            local n=width(b[1])+1
            if spec.preset and used+n>d.w-1 and used>0 then
                bars[#bars+1]={} used=0 footer=footer+1
            end
            table.insert(bars[#bars],b)
            used=used+n
            bars[#bars].size=used
        end
        local title=spec.title
        if spec.preset and d.project and width(title)+width(d.project)<d.w-8 then
            title=title..string.rep(" ",d.w-width(title)-width(d.project)-5)..d.project
        end
        local cfg=S.geometry(title,d.w,#d.rows+footer,z)
        if spec.preset and api.nvim_win_get_config(d.win).hide then cfg.hide=true end
        if spec.amber then
            vim.w[d.win].cpp_amber=true
            vim.wo[d.win].winhighlight="Normal:IdePanel,NormalNC:IdePanel,FloatBorder:IdeWarn,FloatTitle:IdeWarn"
            cfg.title={{" "..spec.title.." ","IdeWarn"},{title:sub(#spec.title+1),"IdeLabel"}}
        end
        api.nvim_win_set_config(d.win,cfg)
        local count=math.max(1,cfg.height-footer)
        d.page=count
        if not scroll and d.at then d.top=math.min(d.at,math.max(d.top,d.at-count+1)) end
        d.top=math.max(1,math.min(#d.rows-count+1,d.top))
        local rows={}
        for i=d.top,d.top+count-1 do rows[#rows+1]=d.rows[i] or {} end
        if #d.rows>count then
            rows[#rows+1]={{("  %d-%d / %d   PgUp/PgDn  More %s"):format(d.top,d.top+count-1,#d.rows,
                d.top==1 and "below" or d.top+count>#d.rows and "above" or "above/below"),"IdeAccent"}}
        else rows[#rows+1]=S.rule(d.w) end
        if spec.warning then rows[#rows+1]={{"  "..spec.warning,"IdeError"}} end

        d.hits={}
        for i,row in ipairs(rows) do
            for _,h in ipairs(row.hits or {}) do h.row=i table.insert(d.hits,h) end
            if row.id then d.hits[#d.hits+1]={row=i,start=1,stop=d.w,id=row.id} end
        end
        for _,buttons in ipairs(bars) do
            local bar={{string.rep(" ",math.max(0,d.w-1-(buttons.size or 0)))}}
            local x=width(bar[1][1])+1
            for _,b in ipairs(buttons) do
                d.hits[#d.hits+1]={row=#rows+1,start=x,stop=x+width(b[1]),id=b.id}
                x=x+width(b[1])+1
                bar[#bar+1]=b bar[#bar+1]={" "}
            end
            rows[#rows+1]=bar
        end
        if not d.compact then rows[#rows+1]={} end
        rows[#rows+1]={{"  "..S.fit(d.hint or "Tab Move   Enter Activate   Esc Cancel",d.w-3),"IdeLabel"}}
        if not d.compact then rows[#rows+1]={} end
        S.paint(d.buf,rows)
        d.row=d.at and d.at-d.top+1 or 1
        local cursor={1,0}
        if spec.preset then
            for _,h in ipairs(d.hits) do
                if h.id==d.focus or rows[h.row].focusId==d.focus then
                    local line=api.nvim_buf_get_lines(d.buf,h.row-1,h.row,false)[1]
                    cursor={h.row,math.max(0,vim.fn.byteidx(line,h.start-1))}
                end
            end
            d.field=d.fields[d.focus]
        end
        api.nvim_win_set_cursor(d.win,cursor)
        if d.editor and api.nvim_win_is_valid(d.editor) then
            api.nvim_win_set_config(d.editor,{relative="win",win=d.win,row=math.max(0,d.row-1),col=d.field and d.field.col+1 or 2,height=1,width=d.field and d.field.size-2 or d.w-4})
        end
    end
    d.render=draw
    local function step(delta)
        if spec.preset and (d.resize or #d.order==0) then return end
        local pos=1
        for i,id in ipairs(d.order) do if id==d.focus then pos=i end end
        d.focus=d.order[(pos-1+delta)%#d.order+1]
        draw()
    end
    function d:input(id,value,set)
        self:line(S.fit(value,self.w-4,true),"IdeField",self.focus==id)
        self:control(id,function()
            ui.edit(d,d.row,2,d.w-4,value,function(text,delta)
                set(text or value)
                draw()
                if type(delta)=="number" and delta~=0 then step(delta) end
                if delta=="help" then require("core.context").show() end
            end,function(text) set(text) draw() end,nil,{help=true})
        end)
    end
    local function bind(k,desc,fn)
        vim.keymap.set("n",k,function() if here() then fn() end end,
            {buffer=d.buf,nowait=true,silent=true,desc=desc})
    end
    for _,k in ipairs({"<Esc>","<C-q>","q","<C-c>"}) do bind(k,"Close",function() d:close() end) end
    for k,delta in pairs({["<Tab>"]=1,["<S-Tab>"]=-1,["<Left>"]=-1,["<Right>"]=1}) do
        bind(k,"Move focus",function() step(delta) end)
    end
    for k,delta in pairs({j=1,k=-1,["<Down>"]=1,["<Up>"]=-1,["<PageDown>"]=1,["<PageUp>"]=-1}) do
        local page=k:find("Page")
        bind(k,page and "Scroll a page" or spec.move and "Move selection" or "Scroll",function()
            if spec.preset and spec.move then
                local count=page and math.max(1,d.page-1) or 1
                for _=1,count do spec.move(d,delta) end
                draw()
            elseif not page and spec.move then spec.move(d,delta) draw()
            else d.top=d.top+delta*(page and math.max(1,d.page-1) or 1) draw(true) end
        end)
    end
    local function enter()
        if d.actions[d.focus] then d.actions[d.focus]() end
    end
    bind("<CR>","Activate focused control",enter)
    bind("<Space>","Activate focused control",enter)
    if spec.help then bind("<F1>","Close help",function() d:close() end) end
    -- Stop native edits, operator prefixes and workspace actions leaking
    -- through a help sheet or a destructive confirmation.
    for _,k in ipairs({"<C-w>","<C-s>","<C-Down>","<C-Up>","<C-Left>","<C-Right>",
        "i","a","d","x","o","r","g","/","<Del>","<F2>","<F3>","<F4>","<F5>","<F6>","<F7>","<F8>","<F9>","<F10>","<F11>","<F12>"}) do
        vim.keymap.set("n",k,"<Nop>",{buffer=d.buf,nowait=true})
    end
    if spec.controls then
        spec.controls(d,bind)
        -- A pointer changes focus only unless the sheet opts into activation.
        -- Repeated clicks must not start native Visual selection over the
        -- confirmation. Enter remains the only activation after a click.
        for count=2,4 do
            bind("<"..count.."-LeftMouse>","Keep button focus",function() end)
        end
        function d.click(m)
            -- winrow/wincol include the border. Button ranges are measured
            -- in rendered buffer cells, while column is a 1-based byte offset.
            if m.winid~=d.win or m.line<1 or m.column<1 then return end
            local row=api.nvim_buf_get_lines(d.buf,m.line-1,m.line,false)[1]
            if not row then return end
            local col=width(row:sub(1,m.column-1))+1
            for _,h in ipairs(d.hits) do
                if h.row==m.line and col>=h.start and col<h.stop and d.actions[h.id] then
                    if spec.preset and tostring(h.id):match("^item%d+$") then return d.actions[h.id]() end
                    d.focus=h.id
                    draw()
                    if spec.activate and spec.activate(h.id) then enter() end
                    return
                end
            end
        end
        bind("<LeftMouse>","Focus button",function() d.click(vim.fn.getmousepos()) end)
    end
    api.nvim_create_autocmd("VimResized",{buffer=d.buf,callback=function() draw() end})
    draw()
    if spec.edit then enter() end
    return d
end

function M.message(title,lines)
    return M.open({title=title,focus="close",z=125,draw=function(d)
        for _,line in ipairs(lines) do d:line(line) end
        d:button("close","Close",function() d:close() end)
        d.hint="Up/Down Scroll   Enter / Esc Close"
    end})
end
return M
