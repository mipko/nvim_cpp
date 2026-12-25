-- Cell layout only. Draft validation and dispatch live in compiler_dialog.
local S=require("core.project.surface")
local api=vim.api
local width=vim.fn.strdisplaywidth
local M={}
function M.details(d)
    local f,v=d.spec,d.values
    local lines={{f.label,"IdeStrong"},"",{"Build directory","IdeAccent"}}
    local ok,path=pcall(require("core.project.presets").path,f.root,v.dir)
    lines[#lines+1]=ok and path or "Directory unavailable"
    if v.compiler=="custom" then
        if v.mode=="file" then lines[#lines+1]="Toolchain   "..v.file
        else lines[#lines+1]="C   "..v.c lines[#lines+1]="C++   "..v.cxx end
    else
        for _,o in ipairs(f.choices) do if o.value==v.compiler then lines[#lines+1]=o.label end end
    end
    if d.error or f.conflict then lines[#lines+1]={d.error or f.conflict,"IdeWarn"} end
    vim.list_extend(lines,{"",{"Build Configuration keys","IdeAccent"},
        "Tab  Change field    Up/Down  Choose compiler","Enter  Activate field    Ctrl+S  "..(f.review and "Review" or "Configure").."    Esc  Cancel"})
    require("core.project.dialog").review({title="Configuration details",lines=lines,decision=true,
        actions={"Back"}},function() end)
end

function M.draw(d)
    local f,v=d.spec,d.values
    local custom=v.compiler=="custom"
    local tree=vim.t.cpp_dock
    local avail=vim.o.columns-4
    if tree and api.nvim_win_is_valid(tree) then
        local right=avail-api.nvim_win_get_width(tree)-1
        if right>=56 then avail=right end
    end
    local cfg=S.geometry(f.title,math.min(106,avail),custom and 36 or 32,60)
    local w,h=cfg.width,cfg.height
    local n=w-4
    local small=h<23
    local tiny=h<17
    local wide=n>=76
    local space=h>=28 and (not custom or h>=32)
    local body,order={},{}
    local focusRow
    local function add(row) body[#body+1]=row end
    local function gap() if space then add({}) end end
    local function note(text,hl) add({{"  "..S.fit(text,n),hl or "IdeLabel"}}) end
    local function field(name,text,tag,selected,value,prefix)
        local focused=d.focus==name and (not value or selected)
        local bg=focused and "IdeFocus" or "IdeField"
        local mark=focused and "> " or "  "
        local row={{"  "},{mark,focused and "IdeAccent" or nil}}
        local start=4
        if prefix then
            row[#row+1]={prefix,"IdeLabel"}
            start=start+width(prefix)
        end
        local size=w-2-start-width(tag or "")
        local color=value and (selected and "IdeAccent" or "IdePanel") or bg
        row[#row+1]={S.fit(text,size,true),color}
        if tag then row[#row+1]={tag,(name=="details" or name=="fixed") and "IdeLabel" or "IdeAccent"} end
        row.focus=focused and (value and "IdeInspectionRow" or "IdeFocus")
        row.hits={{1,w,name,value}}
        if focused then
            focusRow=#body+1
            if d.editing then d.field={col=start-1,size=size+2} end
        end
        add(row)
    end
    gap()
    note((small and "Project  " or "Project         ")..f.project,"IdeStrong")
    gap()
    local multiple=#f.options>1
    if multiple then order[#order+1]="preset" end
    if not small then note("CMake preset") end
    local tag=f.note~="" and " "..f.note or ""
    if n<60 and not multiple then tag="" end
    field(multiple and "preset" or "fixed",f.label,tag,nil,nil,small and "Preset  " or nil)
    if not small then
        if multiple then note("  Enter opens the list of available presets.")
        elseif tag~="" then note("  Fixed for this project") end
    end
    if tag=="" and f.note~="" then note("  "..f.note) end
    gap()
    if not tiny or not custom then note("Compiler") end
    order[#order+1]="compiler"
    for _,o in ipairs(f.choices) do
        local chosen=o.value==v.compiler
        field("compiler",(chosen and "(*) " or "( ) ")..o.label,nil,chosen,o.value)
    end
    if not small then note(n>=58 and "  Up/Down selects a compiler. Tab moves to the next field." or "  Up/Down selects a compiler. Tab moves on.") end
    gap()
    if custom then
        local file=v.mode=="file"
        if not small then note(file and "Custom toolchain" or "Custom compiler pair") end
        local function input(key,prefix)
            order[#order+1]=key
            field(key,v[key]~="" and v[key] or "Enter an absolute path",nil,nil,nil,prefix)
        end
        if file then input("file","File   ") else input("c","C      ") input("cxx","C++    ") end
        order[#order+1]="mode"
        field("mode",file and "Use [ Compiler pair ] instead" or "Use [ Toolchain file ] instead")
        gap()
    end
    if not small then note("Build directory") end
    local path=v.dir~="" and v.dir or custom and "Enter compiler paths or a toolchain first" or "Unavailable"
    if f.bound and v.dir~="" then path=path.."/" end
    if not f.bound then order[#order+1]="dir" end
    field(f.bound and "details" or "dir",path,f.bound and " [Preset directory]" or " [Change]",nil,nil,small and "Build  " or nil)
    if not tiny then
        note(f.bound and "  Original preset build directory" or
            (n>=68 and "  Independent build directory. Existing preset build stays intact." or "  Separate build directory. Preset stays intact."))
    end
    if not small then gap() add(S.rule(w)) end
    if tiny and not custom and not f.warn then note("Original CMake files will remain unchanged.","IdeOk") end
    if not tiny then
        note("Generator  "..(f.base.generator or "Unknown").."    Configuration  "..(f.base.configuration or "Unknown"))
        gap()
        note("Original CMake files will remain unchanged.","IdeOk")
    end
    if f.warn then note(wide and "Associated build/test preset options may differ. Review before configuring."
        or "Build/test preset options may differ.","IdeWarn") end
    local errorText=d.error or f.conflict
    local footer={}
    local function foot(text,hl) footer[#footer+1]={{"  "..S.fit(text,n),hl or "IdeLabel"}} end
    if errorText then foot(errorText,"IdeWarn") end
    if not tiny then footer[#footer+1]=S.rule(w) end
    local verb=f.review and "Review" or "Configure"
    local action=({preset="open list",compiler="select",mode="switch",advanced="open",submit=verb:lower(),cancel="cancel"})[d.focus] or "edit"
    if d.editing then
        foot("Tab / Shift+Tab  Accept and move")
        foot("Enter / Ctrl+S  Accept    Esc  Restore")
    else
        foot((n>=66 and "Tab / Shift+Tab: field    Up/Down: choice    Enter: " or "Tab/S-Tab Field  Up/Down Choice  Enter ")..action)
        foot("Ctrl+S: "..verb.."    Esc: Cancel    ? Details")
        footer[#footer].hits={{39,49,"details"}}
    end
    if space then footer[#footer+1]={} end
    local buttons={{"  "},hits={}}
    local used=2
    for _,item in ipairs({{"advanced",n>=60 and "Other build configurations" or "Other configurations"},
        {"cancel","Cancel"},{"submit",verb}}) do
        local name=item[1]
        order[#order+1]=name
        local focused=name==d.focus
        local text=(focused and "> " or "  ")..item[2].." "
        local pad=name=="cancel" and w-used-2-width(text)-14 or name=="submit" and 2 or 0
        buttons[#buttons+1]={string.rep(" ",math.max(0,pad))}
        used=used+math.max(0,pad)
        local disabled=name=="submit" and f.invalidCustom
        buttons[#buttons+1]={text,disabled and "IdeMuted" or focused and "IdeFocus" or name=="submit" and "IdePrimary" or "IdeField"}
        buttons.hits[#buttons.hits+1]={used+1,used+width(text),name}
        used=used+width(text)
    end
    footer[#footer+1]=buttons
    if space then footer[#footer+1]={} end
    local count=h-#footer
    local scroll=math.max(0,math.min(d.offset,#body-count))
    if focusRow then scroll=math.max(0,math.min(focusRow-1,math.max(scroll,focusRow-count)))
    elseif #body>count then scroll=#body-count end
    d.order,d.offset,d.hits=order,scroll,{}
    local rows={}
    for i=1,count do rows[i]=body[i+scroll] or {} end
    vim.list_extend(rows,footer)
    for i,row in ipairs(rows) do d.hits[i]=row.hits end
    d.row=focusRow and focusRow-scroll or h-(space and 1 or 0)
    api.nvim_win_set_config(d.win,cfg)
    S.paint(d.buf,rows)
    api.nvim_win_set_cursor(d.win,{d.row,1})
    api.nvim_win_call(d.win,function() vim.fn.winrestview({topline=1,leftcol=0}) end)
end
return M
