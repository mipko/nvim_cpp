-- F4 reads the current draft and memory snapshots; no probes from paint.
local S=require("core.project.surface")
local api=vim.api
local width=vim.fn.strdisplaywidth
local M={}
function M.scope(d)
    local f,v=d.spec,d.values
    local p=f.context
    local ok,path=pcall(require("core.project.presets").path,f.root,v.dir)
    local ctx={root=f.root,identity=p.identity,preset=v.preset,dir=ok and path or nil,
        configuration=f.pending and f.pending.configuration or f.cfg or f.base.configuration}
    local drivers=require("core.project.compiler_identity").visible(p)
    local hash=p.ready and p.settings and p.settings.hash or drivers and drivers.hash
    local same=(p.ready or drivers) and p.dir==ctx.dir and p.preset==v.preset and not f.pending and not f.conflict
        and (f.base.direct or hash==f.base.hash) and (not ctx.configuration or ctx.configuration==p.configuration)
        and (f.bound and not p.variant or p.variant and f.original and vim.deep_equal(v,f.original))
    return ctx,same and drivers or nil,same and p.ready
end
function M.details(d)
    local f,v=d.spec,d.values
    local ctx,drivers=M.scope(d)
    require("core.project.preset_pages").page("Configuration details","back",function(w)
        w:detail("Preset",f.label,"IdeAccent")
        if f.label~=v.preset then w:detail("Name",v.preset) end
        w:detail("Build tree",ctx.dir or "Unavailable")
        w:detail("Generator",drivers and drivers.generator or f.base.generator or "Default")
        w:detail("Configuration",ctx.configuration or "Default")
        w:line(f.bound and (f.base.direct and "Existing build directory" or "Original preset build directory")
            or "Independent build directory. Original preset stays intact.","IdeLabel")
        if drivers then
            for _,line in ipairs(drivers.details) do
                local label=vim.trim(line:sub(1,16))
                local driver=label:match(" driver$")
                if driver then w:gap() end
                w:detail(label,line:sub(17),driver and "IdeAccent" or nil)
            end
        else
            w:gap()
            w:line("Requested / pending verification","IdeWarn")
            local function path(label,value) if value and value~="" then w:detail(label,value) end end
            if v.compiler=="custom" then
                path("C",v.c) path("C++",v.cxx) path("Toolchain",v.file)
            elseif f.request then path("C",f.requestC) path("C++",f.request)
            else
                path("C",f.base.cCompiler) path("C++",f.base.compilerPath) path("Toolchain",f.base.toolchain)
            end
        end
        if d.error or f.conflict then w:line(d.error or f.conflict,"IdeWarn") end
        w:gap()
        w:line("F4 shortcuts","IdeAccent")
        w:line("m Manage   n New   b Build & Test   o Output   r Fresh")
        w:line("Enter Select   F3 Browse   Ctrl+S Configure   Esc Back")
        w:button("back","Back",function() w:close() end)
    end,nil,nil,true)
end

function M.draw(d)
    local f,v=d.spec,d.values
    local ctx,drivers=M.scope(d)
    local w=require("core.project.sheet").width(80)
    local body,footer,order={},{},{}
    local narrow=w<64
    local spacious=vim.o.lines>=28
    local left=narrow and 15 or 20
    local focusRow,cursor
    local function row()
        local r={hits={},used=0}
        body[#body+1]=r
        return r
    end
    local function span(r,text,hl)
        table.insert(r,{text,hl})
        r.used=r.used+width(text)
    end
    local function pad(r,x) span(r,string.rep(" ",math.max(0,x-r.used))) end
    local function control(r,id,text,style,endcol)
        local active=id==d.focus
        local pos=r.used
        if id~="fixed" and id~="details" and not id:match("^browse") then order[#order+1]=id end
        if active then focusRow=#body cursor=pos end
        local size=endcol-pos-2
        span(r,active and "> " or "  ",active and "IdeAccent" or nil)
        if active and d.editing then d.field={col=pos+1,size=size+2} end
        span(r,S.fit(text,size,true),id=="submit" and f.invalidCustom and "IdeMuted" or active and id=="submit" and "IdePrimary"
            or active and "IdeFocus" or style)
        table.insert(r.hits,{pos+1,r.used,id})
    end
    local function label(text)
        local r=row()
        span(r,"  "..S.fit(text,left-3,true),"IdeLabel")
        return r
    end
    local function field(id,k,text,tag,browse)
        local r=label(k)
        local tagWidth=tag and width(tag) or 0
        control(r,id,text,"IdeField",w-2-tagWidth)
        if browse then control(r,"browse"..id,"Browse…","IdeField",w-2)
        elseif tag then span(r,tag,"IdeAccent") r.hits[1][2]=w end
    end
    local multiple=#f.options>1
    field(multiple and "preset" or "fixed",narrow and "Preset" or "CMake preset",f.label,
        multiple and "  ▾ " or f.note~="" and (narrow and "  Only preset" or "  Only available preset") or nil)
    local selected
    for _,o in ipairs(f.choices) do if o.value==v.compiler then selected=o.label end end
    if v.compiler=="default" and f.bound and not f.base.direct then selected="Preset default" end
    field("compiler","Compiler",selected or "Unavailable","  ▾ ")
    local driver=drivers and (drivers.CXX or drivers.C)
    local r=label(drivers and drivers.C and drivers.CXX and drivers.main.name=="Mixed" and "C / C++" or
        (drivers and not drivers.CXX or not drivers and (v.compiler=="custom" and v.c~="" and v.cxx==""
            or v.compiler=="default" and f.base.cCompiler and not f.base.compilerPath)) and "C driver" or "C++ driver")
    local value=drivers and drivers.main.label or "Pending"
    local path=driver and drivers.main.path or not drivers and (f.request or f.base.compilerPath or f.base.cCompiler)
    pad(r,left+1)
    span(r,S.fit(value,w-left-4),drivers and "IdeOk" or "IdeWarn")
    if path and path~="" and w-r.used>10 then
        local part=S.fit(path,w-r.used-5)
        pad(r,w-3-width(part)) span(r,part,"IdeLabel")
    end
    if v.compiler=="custom" then
        local file=v.mode=="file"
        local function input(k,title) field(k,title,v[k]~="" and v[k] or "Absolute path","          ",true) end
        if file then input("file","Toolchain") else input("c","C") input("cxx","C++") end
        control(label("Custom"),"mode",file and "Use Compiler pair" or "Use Toolchain file","IdeField",w-2)
    end
    field(f.bound and "details" or "dir",narrow and "Build tree" or "Build directory",
        v.dir~="" and v.dir..(f.bound and "/" or "") or "Unavailable",f.base.direct and "  Existing tree" or f.bound and "  Preset directory" or "          ",not f.bound)
    r=label("Generator")
    pad(r,left+1)
    local cfg=drivers and f.context.configuration or ctx.configuration
    local generator=drivers and drivers.generator or f.base.generator or "Default"
    local right=(narrow and "Config  " or "Configuration    ")..(cfg and cfg~="" and cfg or "Default")
    local col=math.max(left+9,w-3-width(right))
    span(r,S.fit(generator,col-r.used-2))
    pad(r,col) span(r,S.fit(right,w-col-2),"IdeLabel")
    local function group(title)
        if spacious then row() end
        local line=row()
        span(line,"  "..title.." ","IdeAccent")
        span(line,string.rep("─",w-line.used-2),"IdeMuted")
    end
    local function action(id,text,summary,hl)
        local line=row()
        local n=w-7-width(text)
        local info=S.fit(summary,n)
        local full=text..string.rep(" ",math.max(1,n+1-width(info)))..info.."  ›"
        control(line,id,full,hl,w-1)
    end
    if f.manage then
        group("Presets")
        r=row()
        control(r,"manage","m  Manage Presets…","IdeStrong",math.floor(w*.51))
        control(r,"new","n  New Preset…","IdeStrong",w-2)
        action("recipes","b  Build & Test…",f.recipes or "Target: "..(f.context.target or "all"))
        group("Configure")
        local log=require("core.configure_output")
        local a=log.latest(ctx)
        action("output","o  Configure Output",(not narrow and a and "Last run   " or "")..log.result(a))
        action("fresh","r  Reconfigure (Fresh)…",narrow and "Reset cache" or "Reset cache and configure","IdeWarn")
    end
    if f.warn then span(row(),"  "..S.fit("Build/test preset options may differ. Review before configuring.",w-4),"IdeWarn") end
    local bodyCount=#body
    local err=d.error or f.conflict
    if err then
        local first=vim.fn.strcharpart(err,0,w-4)
        span(row(),"  "..S.fit(first,w-4),"IdeWarn")
        if #first<#err then span(row(),"  "..S.fit(err:sub(#first+1),w-4),"IdeWarn") end
    end
    local divider=row()
    if spacious then row() end
    local buttons=row()
    control(buttons,"advanced",narrow and "Other configs…" or "Other configurations…","IdeField",math.min(27,w-28))
    pad(buttons,w-26)
    control(buttons,"cancel","Cancel","IdeField",w-16)
    pad(buttons,w-14)
    control(buttons,"submit",f.review and "Review" or "Configure",f.invalidCustom and "IdeMuted" or "IdeAccent",w-2)
    if spacious then row() end
    local hint=d.editing and "Enter Accept   Tab Next   Esc Restore" or narrow and "Tab Move Enter Select Ctrl+S Configure Esc Back ?"
        or "Tab Move   Enter Select   Ctrl+S Configure   Esc Back   ? Details"
    span(row(),"  "..S.fit(hint,w-3),"IdeAccent")
    for i=bodyCount+1,#body do footer[#footer+1]=body[i] end
    local cfgWin=S.geometry(f.title,w,#body,60)
    local project=S.fit(f.project,w-width(f.title)-8)
    cfgWin.title={{" "..f.title.." ","IdeTitle"},{string.rep(" ",w-width(f.title)-width(project)-6)..project.." ","IdeLabel"}}
    local count=cfgWin.height-#footer
    local offset=math.min(d.offset,math.max(0,bodyCount-count))
    if focusRow and focusRow<=bodyCount then offset=math.max(0,math.min(focusRow-1,math.max(offset,focusRow-count))) end
    if bodyCount>count then
        span(divider,"  More "..(offset==0 and "below" or offset+count==bodyCount and "above" or "above/below").."   Tab / Shift+Tab","IdeAccent")
    else vim.list_extend(divider,S.rule(w)) end
    local rows={}
    for i=1,count do rows[i]=body[i+offset] end
    vim.list_extend(rows,footer)
    d.order,d.offset,d.hits=order,offset,{}
    for i,line in ipairs(rows) do d.hits[i]=line.hits end
    d.row=focusRow and (focusRow>bodyCount and focusRow-bodyCount+count or focusRow-offset) or 1
    if api.nvim_win_get_config(d.win).hide then cfgWin.hide=true end
    api.nvim_win_set_config(d.win,cfgWin)
    S.paint(d.buf,rows)
    local line=api.nvim_buf_get_lines(d.buf,d.row-1,d.row,false)[1]
    api.nvim_win_set_cursor(d.win,{d.row,math.max(0,vim.fn.byteidx(line,cursor or 0))})
    api.nvim_win_call(d.win,function() vim.fn.winrestview({topline=1,leftcol=0}) end)
end
return M
