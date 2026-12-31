-- The same document sheet, hit testing and focus conventions as Open Files.
local M={}
local api,fn=vim.api,vim.fn
local UI=require("core.open_files")
local S=require("core.project.surface")
local function fit(s,n)
    if vim.g.cpp_ascii then s=s:gsub("·","-"):gsub("—","-") end
    return require("core.statusline").fit(fn.strtrans(s),n,vim.g.cpp_ascii)
end
local function pad(s,n)
    local t=fit(s,n)
    return t..string.rep(" ",math.max(0,n-fn.strdisplaywidth(t)))
end
local function row(s,hl) return {{"  "..s,hl}} end
local function plural(n) return n==1 and " file" or " files" end
local function small() return vim.o.columns<54 or vim.o.lines-vim.o.cmdheight<16 end

function M.blocked(name,reason)
    if small() or #api.nvim_list_uis()==0 or vim.w.cpp_dialog then return require("core.project.dialog").notify(reason) end
    local what=reason:find("debug") and "debugging" or reason:find("running") and "running"
        or reason:find("busy") and ((require("core.cmake").presentation() or {}).activity or ""):lower()
    if what=="" then what=nil end
    local d=UI.popup("Project switch blocked",60,13,1)
    vim.w[d.win].cpp_amber=true
    function d.draw()
        local n=d.geometry()
        local rows={{},row(fit(what and name.." is "..what.."." or reason,n-4),"IdeStrong"),{},
            row(fit(what=="building" and "Wait for the build to finish or stop it first."
                or "Finish the current operation before switching.",n-4)),{},
            row("The current project remains open.","IdeLabel"),{},S.rule(n),{}}
        d.buttons(rows,n,{"Close"})
        rows[12]=row("Enter / Esc Close","IdeLabel")
        rows[11]={}
        S.paint(d.buf,rows)
    end
    d.step=function() end
    d.enter=d.close
    d.draw()
end

function M.show(t,review)
    if small() then t.cancel() return require("core.project.dialog").notify("Enlarge the terminal and select the project again.") end
    local list=t.dirty
    local dirty=#list>0
    local title=review and "Review Changes" or dirty and "Unsaved changes" or "Switch Project"
    local pos,first,discard=t.problem or 1,1,0
    local buttons,transfer
    local d=UI.popup(title,review and 80 or dirty and 76 or 66,review and 23 or dirty and 23 or 17,
        review and 0 or 1,nil,function() if not transfer then t.cancel() end end)
    if dirty and not review then vim.w[d.win].cpp_amber=true end
    local a,b=t.source.root,t.target.root
    local old,new=vim.fs.basename(a),t.target.name
    local label=old.." → "..new
    local function folder(x)
        local path=vim.fs.dirname(x.name)
        if x.name=="" then return "(unsaved)" end
        if path==a then return "./" end
        if vim.startswith(path,a.."/") then return path:sub(#a+2).."/" end
        return fn.fnamemodify(path,":~").."/"
    end
    local function detail()
        local paths={"Current project",a,"Open project",b}
        if list[pos] then vim.list_extend(paths,{"File",list[pos].name}) end
        require("core.project.sheet").message("Switch details",paths)
    end
    local function names(rows,n)
        for _,p in ipairs({{"Current project",old,a},{"Open project",new,b}}) do
            rows[#rows+1]={{"  "..pad(p[1],17),"IdeLabel"},{fit(p[2],n-21),"IdeStrong"}}
            rows[#rows+1]=row(string.rep(" ",17)..fit(fn.fnamemodify(p[3],":~"),n-21),"IdeLabel")
            rows[#rows+1]={}
        end
    end
    function d.draw()
        if small() then d.close() return require("core.project.dialog").notify("Enlarge the terminal and select the project again.") end
        local badge=review and (#list.." modified"..plural(#list)) or dirty and (#t.docs.." open"..plural(#t.docs))
        if badge and vim.o.columns<70 then
            badge=review and (#list.." dirty") or (#t.docs.." open")
        end
        local n,h=d.geometry(nil,nil,badge)
        local wide=h>=20 and n>=66
        local compact=n<64
        d.compact=compact
        local rows={}
        local function line(s,hl) rows[#rows+1]=s and row(fit(s,n-4),hl) or {} end
        local function rule() rows[#rows+1]=S.rule(n) end
        local hint="Tab Move   Enter Select   Esc Cancel"
        if h>=16 then line() end
        if review or not wide and dirty or not dirty and (h<16 or n<60) then
            line(label,"IdeStrong")
            if old==new then line(fn.fnamemodify(a,":~").." → "..fn.fnamemodify(b,":~"),"IdeLabel") end
        else names(rows,n) end
        if not dirty then
            buttons={"Cancel","Switch Project"}
            line() rule() line()
            line("Close the current project and open "..new.."?")
            line(#t.docs.." open"..plural(#t.docs).." · No unsaved changes","IdeLabel")
            if t.message then line(t.message,"IdeError") end
        else
            if review then
                buttons=compact and {"Back","Save","Discard","Apply & Switch"} or
                    {"Back","Mark Save","Mark Discard","Apply & Switch"}
                hint=compact and "j/k Move  s Save  d Discard  Esc Back" or
                    "↑↓ Move   s Save   d Discard   Tab Actions   Esc Back"
                line(wide and "Decisions apply only when you switch." or "Decisions apply only on switch.","IdeLabel")
            else
                buttons=compact and {"Cancel","Review","Save & Switch"} or {"Cancel","Review Changes","Save All & Switch"}
                line(wide and "Save changes before switching to "..new.."?" or "Save changes before switching?")
                if h>=16 then line() end
                line(#list.." modified"..plural(#list),"IdeWarn")
            end
            local file=math.floor((n-6)*.42)
            local dir=n-file-(review and 16 or 7)
            if wide then line() end
            if review and h>=16 then
                rows[#rows+1]={{"    "..pad("FILE",file)..pad("FOLDER",dir).."DECISION","IdeLabel"}}
                if wide then line() end
            end
            local room=h-#rows-(review and (wide and 10 or 7) or (t.message and 7 or 5))
            d.page=math.max(1,math.min(room,wide and 7 or 5))
            first=math.max(1,math.min(first,pos,#list-d.page+1))
            first=math.max(first,pos-d.page+1)
            d.start=#rows+1
            for i=first,math.min(#list,first+d.page-1) do
                local x=list[i]
                local r={{review and pos==i and "> ● " or "  ● ","IdeWarn"},{pad(x.file,file),i==pos and review and "IdeStrong" or nil},
                    {pad(folder(x),dir),"IdeLabel"}}
                if review then
                    r[#r+1]={x.discard and "Discard" or "Save",x.discard and "IdeError" or "IdeOk"}
                    if i==pos then r.focus=d.focus==0 and "IdeFocus" or "IdeQuiet" end
                end
                rows[#rows+1]=r
            end
            local count=#list>d.page and ("   %d/%d"):format(pos,#list) or ""
            if review then
                if wide then line() end
                local x=list[pos]
                line(fit(x.name=="" and x.file or fn.fnamemodify(x.name,":~"),n-5-#count)..count,"IdeLabel")
                if wide then line() end
                line((#list-discard).." to save · "..discard.." to discard","IdeWarn")
                if wide then line("Only explicitly marked changes will be discarded.","IdeLabel") end
            elseif t.message then
                line(t.message,"IdeError")
                line((t.saved>0 and t.saved.." saved. " or "").."Project not changed. Unsaved changes kept.","IdeWarn")
            elseif count~="" then line((#list-d.page).." more · Review to see all","IdeLabel") end
        end
        if #rows<h-5 then line() end
        if #rows<h-3 then rule() end
        while #rows<h-3 do line() end
        d.buttons(rows,n,buttons)
        if #rows<h-1 then line() end
        line(hint..(n>=65 and "   ? Paths" or "  ? Path"),"IdeLabel")
        S.paint(d.buf,rows)
    end
    local function nextview(flag)
        transfer=true
        d.close()
        M.show(t,flag)
    end
    local function mark(drop)
        local x=list[pos]
        if x.discard~=drop then discard=discard+(drop and 1 or -1) x.discard=drop end
        d.focus=0
        d.draw()
    end
    local function apply(i)
        while list[i] do
            local x=list[i]
            if not x.discard and x.name=="" then
                return UI.save_as(d,function(path)
                    if not path then return d.close() end
                    x.path=path
                    apply(i+1)
                end)
            end
            i=i+1
        end
        transfer=true
        d.close()
        t.apply()
    end
    function d.enter(i)
        if i==0 then return end
        if review then
            if i==1 then
                for _,x in ipairs(list) do x.discard=false end
                return nextview(false)
            end
            if i<4 then return mark(i==3) end
        elseif i==1 then return d.close()
        elseif dirty and i==2 then return nextview(true) end
        apply(1)
    end
    function d.step(delta)
        local low=review and 0 or 1
        d.focus=low+(d.focus-low+delta)%(#buttons+1-low)
        d.draw()
    end
    d.bind("?",detail)
    if review then
        d.bind("<Esc>",function() d.enter(1) end)
        d.bind("d",function() mark(true) end)
        d.bind("s",function() mark(false) end)
        local function move(i)
            pos=math.max(1,math.min(i,#list))
            d.focus=0
            d.draw()
        end
        for k,delta in pairs({j=1,k=-1,["<Down>"]=1,["<Up>"]=-1,["<Home>"]=-#list,["<End>"]=#list}) do
            d.bind(k,function() move(pos+delta) end)
        end
        d.bind("<PageUp>",function() move(pos-d.page) end)
        d.bind("<PageDown>",function() move(pos+d.page) end)
        d.mouse=function(y) if y>=d.start and y<d.start+d.page then move(first+y-d.start) end end
    else d.bind("d",detail) end
    d.draw()
end
return M
