-- Shared confirmation, execution setting and stop screens. The file list
-- scrolls independently so that neither action can leave the viewport.
local dialog=require("core.project.dialog")
local S=require("core.project.surface")
local api=vim.api
local M={}
local questions={
    build={"building the selected target","building"},
    run={"building and running","building and running"},
    debug={"building and starting the debugger","starting the debugger"},
    test={"building and running tests","running tests"},
}

local function wrap(text,n)
    local lines={}
    for _,s in ipairs(vim.split(vim.fn.strtrans((text:gsub("\n"," "))), " ",{plain=true})) do
        local i=#lines
        if i>0 and vim.fn.strdisplaywidth(lines[i].." "..s)<=n then lines[i]=lines[i].." "..s
        else
            while vim.fn.strdisplaywidth(s)>n do
                local part=vim.fn.strcharpart(s,0,n)
                while vim.fn.strdisplaywidth(part)>n do part=vim.fn.strcharpart(part,0,vim.fn.strchars(part)-1) end
                lines[#lines+1]=part
                s=s:sub(#part+1)
            end
            lines[#lines+1]=s
        end
    end
    return lines
end

function M.open(spec,done)
    local files,setting=spec.files,spec.setting
    local failure=not files and not setting
    local title=spec.title or (setting and "Save Before Execution" or "Unsaved Changes")
    local tree=package.loaded["core.project.structure"]
    if tree then tree.redraw() end
    local d,finish=dialog.popup(title,54,10,done)
    local focus,checked,first,offset="primary",spec.checked or false,1,0
    local controls,limit,page,long
    local cursor=1
    local function draw()
        if not api.nvim_win_is_valid(d.win) then return end
        local compact=vim.o.columns<96 or vim.o.lines<28
        local w=math.max(16,math.min(vim.o.columns-4,compact and 52 or failure and 68 or 72))
        local n=w-4
        local rows={}
        local function line(s,hl)
            rows[#rows+1]={{"  "..S.fit(s or "",n),hl}}
        end
        local function paragraph(s,hl)
            for _,part in ipairs(wrap(s,n)) do line(part,hl) end
        end
        rows[1]={{S.fit("  "..title,w,true),"IdeBar"}}
        local tight=vim.o.lines<21
        if not tight then line() end
        long=false
        if files then
            local count=#files
            local question=questions[spec.kind]
            line(count..(count==1 and " file has" or " files have").." unsaved changes.","IdeStrong")
            paragraph(compact and ("Save before "..question[2].."?")
                or ("Save "..(count==1 and "it" or "them").." before "..question[1].."?"))
            if not tight then line() end
            local col=n-(compact and 10 or 13)
            if not compact then
                rows[#rows+1]={{"  "..S.fit(" FILE",col,true)..S.fit("STATUS",n-col,true),"IdeField"}}
            end
            page=math.max(1,math.min(count,compact and 4 or 6,vim.o.lines-#rows-(compact and 12 or 14)))
            limit=count-page+1
            cursor=math.max(1,math.min(cursor,count))
            first=math.max(1,math.min(first,limit,cursor))
            first=math.max(first,cursor-page+1)
            for _,f in ipairs(files) do
                if vim.fn.strdisplaywidth(vim.fn.strtrans(f.label))>col-2 then long=true break end
            end
            for i=first,first+page-1 do
                local label=files[i].label
                local selected=focus=="list" and i==cursor
                local prefix=selected and ">" or compact and "" or " "
                local text=selected and vim.fn.strcharpart(vim.fn.strtrans(label),offset,math.max(1,col-2)) or label
                local thumb=limit>1 and math.floor((first-1)*(page-1)/(limit-1))==i-first
                rows[#rows+1]={{"  "},{S.fit(prefix..text,col-1,true).." ",selected and "IdeFocus" or nil},
                    {S.fit("Modified",n-col-1,true),"IdeWarn"},{limit>1 and (thumb and "#" or ":") or " ","IdeLabel"}}
            end
            if limit>1 or long then
                local text=("Showing %d-%d of %d files"):format(first,first+page-1,count)
                line(text..(long and "   Left/Right Path" or ""),"IdeLabel")
            end
            if not tight then line() end
        elseif setting then
            paragraph("Automatically save changed project files before Build, Run, Debug and Test. This does not suppress save or build errors.")
            line()
        else
            local details={}
            for _,part in ipairs(spec.details) do
                for _,s in ipairs(wrap(part[1],n)) do details[#details+1]={s,part[2]} end
            end
            page=math.max(1,math.min(#details,vim.o.lines-#rows-10,9))
            limit=#details-page+1
            first=math.max(1,math.min(first,limit))
            for i=first,first+page-1 do line(unpack(details[i])) end
            if limit>1 then line(("Up/Down  %d-%d of %d"):format(first,first+page-1,#details),"IdeLabel") end
        end
        controls={}
        if not setting and (limit>1 or long) then controls[1]="list" end
        if focus=="list" and #controls==0 then focus="primary" end
        if not failure then
            controls[#controls+1]="check"
            local label=setting and "Automatically save without asking" or "Don't ask again"
            rows[#rows+1]={{focus=="check" and " >" or "  "},{checked and "[x]" or "[ ]",checked and "IdeOk" or "IdeLabel"},
                {" "..S.fit(label,n-4),focus=="check" and "IdeFocus" or nil}}
            if files then
                if compact then line("    Auto-save before build/run/debug/test.","IdeLabel")
                else
                    line("    Automatically save modified project files before","IdeLabel")
                    line("    Build, Run, Debug and Test.","IdeLabel")
                end
            end
        end
        vim.list_extend(controls,{"secondary","primary"})
        if not tight then line() end
        if not compact then line() end
        local a,b=spec.view or "Cancel",files and "Save All" or setting and "Apply" or "Close"
        local function button(name,key)
            return {(focus==key and "> " or "  ")..name.."  ",key=="primary" and "IdePrimary" or focus==key and "IdeFocus" or "IdeField"}
        end
        rows[#rows+1]={{string.rep(" ",math.max(0,w-12-#a-#b))},button(a,"secondary"),{"  "},button(b,"primary")}
        if not tight then rows[#rows+1]=S.rule(w) end
        local footer=failure and "Tab Focus  Enter Select  Esc Close"
            or not compact and controls[1]=="list" and "Tab Focus  Space Toggle  Up/Down List  Enter OK  Esc Cancel"
            or "Tab Focus  Space Toggle  Enter "..(compact and "OK" or setting and "Apply" or "Confirm").."  Esc Cancel"
        line(#footer<=n and footer or "Tab  Space  Enter  Esc","IdeLabel")
        local cfg=S.geometry(title,w,#rows,90)
        cfg.title=""
        api.nvim_win_set_config(d.win,cfg)
        S.paint(d.buf,rows)
        api.nvim_win_set_cursor(d.win,{1,0})
    end
    local function bind(key,fn)
        vim.keymap.set("n",key,fn,{buffer=d.buf,nowait=true,silent=true})
    end
    for _,key in ipairs({"<Esc>","<C-q>","<C-c>","q"}) do bind(key,function() finish() end) end
    for key,delta in pairs({["<Tab>"]=1,["<S-Tab>"]=-1}) do
        bind(key,function()
            local i=vim.fn.index(controls,focus)
            focus=controls[(i+delta)%#controls+1]
            offset=0
            draw()
        end)
    end
    bind("<Space>",function() if focus=="check" then checked=not checked draw() end end)
    for key,step in pairs({["<Up>"]=-1,["<Down>"]=1,["<PageUp>"]=-2,["<PageDown>"]=2}) do
        bind(key,function()
            if focus=="list" or failure then
                local delta=step*(math.abs(step)==2 and page/2 or 1)
                if files then cursor=cursor+delta else first=first+delta end
                offset=0
                draw()
            end
        end)
    end
    for key,delta in pairs({["<Left>"]=-10,["<Right>"]=10}) do
        bind(key,function()
            if focus=="list" and long then
                offset=math.max(0,math.min(offset+delta,vim.fn.strchars(vim.fn.strtrans(files[cursor].label))-1))
                draw()
            end
        end)
    end
    bind("<CR>",function()
        if focus=="primary" then finish(not failure,checked)
        elseif focus=="secondary" then finish(failure,checked) end
    end)
    for _,key in ipairs({"<F4>","<F5>","<F6>","<F7>","<F8>","<F9>","<F10>","<F11>","<F12>","<C-w>","<C-s>","i","a","o","v"}) do
        bind(key,"<Nop>")
    end
    local resize=api.nvim_create_autocmd("VimResized",{callback=draw})
    api.nvim_create_autocmd("WinClosed",{pattern=tostring(d.win),once=true,
        callback=function() api.nvim_del_autocmd(resize) end})
    draw()
end
return M
