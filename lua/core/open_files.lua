-- Native document picker, its close confirmation and the build information
-- sheet share the existing modal lifecycle, inline editor and palette.
local M={}
local api,fn=vim.api,vim.fn
local ui=require("core.project.dialog")
local S=require("core.project.surface")
local files=require("core.files")
local actions=require("core.file_actions")
local bar=require("core.filebar")
local width=fn.strdisplaywidth
local spaces=function(n) return string.rep(" ",math.max(0,n)) end
local function fit(s,n) return require("core.statusline").fit(s,n,vim.g.cpp_ascii) end
local function enough() return vim.o.columns>=48 and vim.o.lines-vim.o.cmdheight>=15 end
local function valid(d) return d and api.nvim_win_is_valid(d.win) end
local current
local function popup(title,w,h,focus,parent,done)
    local d,finish
    d,finish=ui.popup(title,w,h,function()
        if valid(d.child) then d.child.close() end
        if parent then parent.child=nil
        else
            current,files.changed=nil,nil
            if d.resume then actions.resume(d.resume) end
        end
        if done and (not parent or valid(parent)) then done() end
    end,parent and 100 or 90)
    local restore=finish
    finish=function() actions.browsing(restore) end
    vim.w[d.win].cpp_file_dialog=true
    d.close,d.focus=finish,focus
    if parent then parent.child=d else current=d end
    function d.bind(key,callback,description)
        vim.keymap.set("n",key,function()
            if not valid(d) or api.nvim_get_current_win()~=d.win then return end
            if valid(d.child) then return api.nvim_set_current_win(d.child.win) end
            callback()
        end,{buffer=d.buf,silent=true,nowait=true,desc=description})
    end
    function d.geometry(W,H,badge)
        local g=S.geometry(title,W or w,H or h,parent and 100 or 90)
        local border=vim.w[d.win].cpp_amber and "IdeWarn" or "IdeFileBorder"
        g.col=math.floor((vim.o.columns-g.width-2)/2)
        if badge then
            local gap=g.width-width(title..badge)-6
            g.title={{" "..title.." ",border},{string.rep(vim.g.cpp_ascii and "-" or "─",gap),border},
                {" "..badge.." ","IdeLabel"}}
        end
        api.nvim_win_set_config(d.win,g)
        return g.width,g.height
    end
    function d.buttons(rows,n,labels,disabled)
        local pad=n>=50 and 2 or 1
        if d.compact then pad=1 end
        local x=n-2-(#labels-1)*2-#labels*2*pad
        for _,s in ipairs(labels) do x=x-width(s) end
        local row={{spaces(x)}}
        d.hits,d.buttonRow={},#rows+1
        for i,label in ipairs(labels) do
            local text=spaces(pad)..label..spaces(pad)
            local tone=d.focus==i and "IdeFileActive" or label:find("Discard") and "IdeError" or "IdeField"
            if disabled and disabled[i] then
                tone="IdeMuted"
                if vim.g.cpp_ascii then text=spaces(pad-1).."("..label..")"..spaces(pad-1) end
            end
            row[#row+1]={text,tone}
            row[#row+1]={"  "}
            d.hits[i]={x+1,x+width(text)}
            x=x+width(text)+2
        end
        rows[#rows+1]=row
    end
    function d.click(m)
        if m.winid~=d.win then return end
        if m.line==d.buttonRow then
            for i,hit in ipairs(d.hits) do
                if m.wincol>=hit[1] and m.wincol<=hit[2] then return d.enter(i) end
            end
        elseif d.mouse then d.mouse(m.line,m.wincol) end
    end
    for _,key in ipairs({"<F2>","<F3>","<F4>","<F5>","<F6>","<F7>","<F8>","<F9>","<F10>","<F11>","<F12>",
        "<C-w>","<C-Left>","<C-Right>","<C-Up>","<C-Down>","<C-S-f>","<C-s>","<Del>"}) do d.bind(key,function() end) end
    for _,k in ipairs({"<Esc>","<C-c>","<C-q>"}) do d.bind(k,finish) end
    d.bind("<LeftMouse>",function() d.click(fn.getmousepos()) end)
    d.bind("<CR>",function() d.enter(d.focus) end)
    for key,step in pairs({["<Tab>"]=1,["<S-Tab>"]=-1}) do
        d.bind(key,function()
            if d.step then return d.step(step) end
            d.focus=(d.focus-1+step)%3+1
            d.draw()
        end)
    end
    local resize=api.nvim_create_autocmd("VimResized",{callback=function()
        if not valid(d) then return end
        if enough() then d.draw()
        else finish() ui.notify("Enlarge the terminal to reopen "..title) end
    end})
    api.nvim_create_autocmd("BufWipeout",{buffer=d.buf,once=true,callback=function()
        api.nvim_del_autocmd(resize)
    end})
    return d
end

M.popup=popup
function M.save_as(d,accept)
    local child=popup("Save As",56,7,1,d,d.draw)
    function child.draw()
        local n=child.geometry()
        child.row,child.field=3,{col=1,size=n-2}
        S.paint(child.buf,{{},{{"  New file path","IdeLabel"}},{{"  "},{spaces(n-4),"IdeField"}},
            {},S.rule(n),{{"  Enter Save    Esc Cancel","IdeLabel"}}})
    end
    child.enter=child.close
    child.draw()
    ui.edit(child,3,2,child.field.size-2,"",function(path)
        child.close()
        if valid(d) then accept(path) end
    end,nil,nil,{})
    d.draw()
end

local url="https://github.com/mipko/nvim_cpp"
local opening
local function about()
    local info=bar.metadata()
    local d=popup("About",56,22,3)
    local v,os=vim.version(),vim.uv.os_uname()
    local commit=info.commit and info.commit:sub(1,12) or "Unavailable"
    local fields={{"Build commit",commit},{"Editor engine",("Neovim %d.%d.%d"):format(v.major,v.minor,v.patch)},
        {"Platform",os.sysname.." "..os.machine},{"License","MIT"}}
    function d.draw()
        local n,h=d.geometry()
        local rows={}
        local function center(text,hl)
            rows[#rows+1]={{spaces(math.floor((n-width(text))/2))},{text,hl}}
        end
        local function gap(k) if h>=k then rows[#rows+1]={} end end
        gap(17)
        center("Neovim C++ IDE","IdeAccent")
        center(fit(info.version,n-2),"IdeOk")
        if info.channel then center(info.channel,"IdeLabel") end
        gap(19)
        if h>=15 then rows[#rows+1]=S.rule(n) end
        gap(21)
        for _,pair in ipairs(fields) do
            rows[#rows+1]={{"   "..S.fit(pair[1],17,true),"IdeLabel"},{fit(pair[2],n-22),"IdeStrong"}}
        end
        gap(22)
        if h>=16 then rows[#rows+1]=S.rule(n) end
        gap(23)
        if h>=14 then rows[#rows+1]={{"   GitHub","IdeLabel"}} end
        d.link=#rows+1
        rows[d.link]={{"   "},{url,"IdeAccent"}}
        while #rows<h-4 do rows[#rows+1]={} end
        if h>=13 then rows[#rows+1]=S.rule(n) end
        d.buttons(rows,n,{"Copy URL","Open GitHub","Close"})
        gap(18)
        rows[#rows+1]={{"  Tab Move  Enter Select  Esc Close"..(n>=52 and "  y Copy ID" or ""),"IdeLabel"}}
        S.paint(d.buf,rows)
    end
    function d.enter(i)
        if i==3 then return d.close() end
        if i==1 then return require("core.clipboard").copy(url) end
        if opening and not opening:is_closing() then return ui.notify("GitHub request pending") end
        local ok,proc=pcall(vim.ui.open,url)
        if not ok or not proc then return ui.notify("No URL opener available. Use Copy URL.") end
        opening=proc
        vim.defer_fn(function()
            if proc:is_closing() and proc:wait(0).code~=0 then ui.notify("Could not open GitHub. Use Copy URL.") end
        end,800)
    end
    function d.mouse(row,col)
        if row==d.link and col>3 and col<=3+#url then d.enter(2) end
    end
    if info.commit then d.bind("y",function() require("core.clipboard").copy(info.commit) end,"Copy full build commit") end
    d.draw()
end

local function list(header)
    files.flush()
    local source=header and header.win or bar.source()
    local dir=vim.fn.getcwd().."/"
    local d=popup("Open Files",82,23,0)
    local matches,query,pos,first,revision,modified={},"",1,1,nil,0
    local message
    local function selection() return matches[pos] end
    local function refresh(value)
        if revision==files.revision and value==query then return end
        local keep=selection()
        if not revision and source then keep=files.by[api.nvim_win_get_buf(source)] end
        matches,query,modified,revision={},value,0,files.revision
        local needle=fn.tolower(query)
        for _,item in ipairs(files.list) do
            if item.dirty then modified=modified+1 end
            if needle=="" or item.search:find(needle,1,true) then
                matches[#matches+1]=item
                if keep and keep.buf==item.buf then pos=#matches end
            end
        end
        pos=math.max(1,math.min(#matches,pos))
    end
    local function problem(err)
        message=fn.strtrans(tostring(err):gsub("^.-%.lua:%d+: ",""):match("^[^\n]+"))
        ui.notify(message,vim.log.levels.WARN)
    end
    function d.draw()
        if not valid(d) or not enough() then return end
        refresh(query)
        local badge=("%d files %s %d modified"):format(#files.list,vim.g.cpp_ascii and "|" or "·",modified)
        local small=vim.o.columns<74 or vim.o.lines<23
        local full=vim.o.columns>=96 and vim.o.lines>=30
        local n,h=d.geometry(full and 82 or small and 54 or 72,full and 23 or small and 14 or 18,badge)
        local rows={}
        if full then rows[1]={} end
        d.row=#rows+1
        rows[d.row]={{"  "},{" / "..S.fit(query~="" and query or "Filter by filename or path",n-7,true),
            query=="" and "IdePlaceholder" or "IdeField"}}
        if d.field then
            d.field.size=n-5
            if d.editor and api.nvim_win_is_valid(d.editor) then
                api.nvim_win_set_config(d.editor,{relative="win",win=d.win,row=d.row-1,col=5,width=n-7,height=1})
            end
        end
        local col=math.floor((n-9)*.52)
        if full then
            rows[#rows+1]={{"  "},{S.fit("   All files in this IDE session",n-4,true),"IdePlaceholder"}}
            rows[#rows+1]={}
            rows[#rows+1]={{"    "..S.fit("FILE",col+3,true).."FOLDER","IdeLabel"}}
        elseif h>=13 then rows[#rows+1]={} end
        d.start=#rows+1
        d.count=math.min(full and 9 or small and 6 or 8,h-#rows-5)
        first=math.max(1,math.min(first,#matches-d.count+1))
        first=math.max(pos-d.count+1,math.min(first,pos))
        for i=first,first+d.count-1 do
            local item=matches[i]
            local row={}
            if item then
                local folder=item.folder
                if vim.startswith(folder,dir) then folder=folder:sub(#dir+1) end
                local active=source and api.nvim_win_is_valid(source) and item.buf==api.nvim_win_get_buf(source)
                local selected=i==pos and d.focus==0 and not d.child
                local normal=selected and "IdeFocus" or nil
                local name=S.fit(item.file,col,true)
                local directory=fit(folder=="" and "./" or folder,n-col-9)
                row={{"  ",normal},{active and "› " or "  ",selected and "IdeFileCurrent" or "IdeAccent"},
                    {name,normal or active and "IdeAccent" or nil},
                    {item.dirty and " ● " or "   ",selected and "IdeFileRowDirty" or "IdeWarn"},
                    {directory..spaces(n-col-9-width(directory)),normal or "IdeLabel"}}
            elseif #matches==0 and i==1 then
                row={{#files.list==0 and "    No open files" or "    No matching files","IdeMuted"}}
            end
            rows[#rows+1]=row
        end
        local count=#matches
        local range=count==0 and "0" or first..(vim.g.cpp_ascii and "-" or "–")..math.min(first+d.count-1,count).." of "..count
        if query~="" then range=range.." results" end
        range=range..(first>1 and " ↑" or "")..(first+d.count<=count and " ↓" or "")
        local note=message or (selection() and "d Full path" or "")
        local room=n-width(range)-4
        rows[#rows+1]={{"  "},{S.fit(note,room,true),message and "IdeError" or "IdeMuted"},{range,"IdeLabel"}}
        while #rows<h-(full and 6 or 4) do rows[#rows+1]={} end
        rows[#rows+1]=S.rule(n)
        if full then rows[#rows+1]={} end
        local locked=not selection()
        d.buttons(rows,n,{small and "Close" or "Close File","Save","Open"},
            {locked,locked or not selection().dirty,locked})
        while #rows<h-1 do rows[#rows+1]={} end
        local hint=small and "j/k Move  Enter Open  / Filter  Esc Back" or "↑↓ Move   Enter Open   Del Close   Ctrl+S Save   / Filter   Esc Back"
        if #files.list==0 then hint="Esc Back"
        elseif d.focus==-1 then hint="Type to filter  Enter / Esc Back to list"
        elseif d.focus~=0 then hint="Tab Move   Enter Select   Esc Back" end
        rows[#rows+1]={{"  "..hint,"IdeLabel"}}
        S.paint(d.buf,rows)
    end
    local function run(item,ticket,op,path)
        local ok,err=pcall(function()
            if op~="discard" and ticket.dirty then
                item=actions.save(item,ticket,path)
                ticket=actions.ticket(item)
            end
            if op~="save" then actions.close(item,ticket,op=="discard") end
        end)
        if not ok then problem(err) end
        files.flush()
        d.draw()
    end
    local function save(item,ticket,op)
        if item.name~="" then return run(item,ticket,op) end
        M.save_as(d,function(path) if path then run(item,ticket,op,path) end end)
    end
    local function confirm(item,ticket)
        local child=popup("Unsaved changes",50,10,1,d,d.draw)
        vim.w[child.win].cpp_amber=true
        function child.draw()
            local n=child.geometry()
            local folder=item.folder
            if vim.startswith(folder,dir) then folder=folder:sub(#dir+1) end
            local rows={{},{{"  "..fit(item.file,n-4),"IdeStrong"}},{{"  "..fit(folder=="" and "./" or folder,n-4),"IdeLabel"}},
                {},{{"  Save changes before closing?"}},{},S.rule(n)}
            child.buttons(rows,n,{"Cancel","Discard","Save & Close"})
            rows[9]={}
            rows[10]={{"  Esc Cancel   Tab Move   Enter Select","IdeLabel"}}
            S.paint(child.buf,rows)
        end
        function child.enter(i)
            child.close()
            if not valid(d) then return end
            if i==2 then run(item,ticket,"discard")
            elseif i==3 then save(item,ticket,"close") end
        end
        child.draw()
        d.draw()
    end
    local function move(delta)
        message,d.focus=nil,0
        pos=math.max(1,math.min(#matches,pos+delta))
        d.draw()
    end
    function d.enter(i)
        local item=selection()
        if not item then return end
        files.flush()
        message,d.focus=nil,0
        if item~=selection() or not files.valid(item) then
            problem("Document changed. Select it again.")
        elseif i==0 or i==3 then
            local why=actions.open(item,function() d.resume=nil d.close() end,d.resume,header)
            if why then problem(why) end
        else
            local ticket=actions.ticket(item)
            if i==1 then
                if ticket.dirty then return confirm(item,ticket) end
                return run(item,ticket,"close")
            elseif ticket.dirty then return save(item,ticket,"save") end
        end
        d.draw()
    end
    local function filter()
        if #files.list==0 or d.editor then return end
        message,d.focus=nil,-1
        d.field={col=4,size=api.nvim_win_get_width(d.win)-5}
        d.draw()
        ui.edit(d,d.row,5,d.field.size-2,query,function(value,step)
            if value then refresh(value) end
            d.focus=step==-1 and 3 or 0
            if step==0 and selection() then return d.enter(2) end
            d.draw()
        end,function(s) refresh(s) d.draw() end,nil,{click=d.click})
    end
    function d.step(step)
        if #files.list==0 then return end
        local nextfocus=d.focus+step
        if nextfocus==-1 or nextfocus==4 then return filter() end
        if not selection() then return filter() end
        if nextfocus==2 and not selection().dirty then nextfocus=nextfocus+step end
        d.focus=nextfocus
        d.draw()
    end
    function d.mouse(line)
        if line==d.row then return filter() end
        local index=first+line-d.start
        if line>=d.start and line<d.start+d.count and matches[index] then move(index-pos) end
    end
    for key,delta in pairs({j=1,k=-1,["<Down>"]=1,["<Up>"]=-1,["<ScrollWheelUp>"]=-3,["<ScrollWheelDown>"]=3}) do
        d.bind(key,function() move(delta) end,delta>0 and "Next file" or "Previous file")
    end
    d.bind("<PageDown>",function() move(d.count) end)
    d.bind("<PageUp>",function() move(-d.count) end)
    d.bind("<Home>",function() move(1-pos) end)
    d.bind("<End>",function() move(#matches-pos) end)
    d.bind("/",filter,"Filter files")
    d.bind("<C-s>",function() if d.focus==0 then d.enter(2) end end,"Save file")
    d.bind("<Del>",function() if d.focus==0 then d.enter(1) end end,"Close file")
    d.bind("d",function()
        if selection() then require("core.project.sheet").message("File path",{selection().path}) end
    end,"Show full path")
    files.changed=function() if revision~=files.revision then d.draw() end end
    d.draw()
end

function M.show(kind,origin,header)
    local here=api.nvim_get_current_win()
    local mode=api.nvim_get_mode().mode
    if mode~="n" and not (header and mode=="nt") then return end
    if vim.bo.buftype=="prompt" or api.nvim_win_get_config(here).relative~="" then return end
    for _,w in ipairs(api.nvim_tabpage_list_wins(0)) do
        if vim.w[w].cpp_dialog or vim.w[w].project_review then return end
    end
    if valid(current) then return end
    if not enough() then return ui.notify("Enlarge terminal for "..kind) end
    if kind=="About" then about() else list(header) end
    if current then current.resume=origin return true end
end
return M
