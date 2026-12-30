-- Display-only configure metadata. Classify each sanitized, complete line once.
local M={}
local api=vim.api
local S=require("core.project.surface")
local marks=api.nvim_create_namespace("ConfigureDiagnostics")
local footer=api.nvim_create_namespace("ConfigureFooter")
local width=vim.fn.strdisplaywidth

function M.classify(line,block)
    if line:sub(1,6)=="CMake " then
        local kind,rest=line:match("^CMake ([A-Za-z ]+)(.*)")
        if kind then
            local base,location=kind:match("^(.-) (at .*)$")
            if not base then base,location=kind:match("^(.-) (in .*)$") end
            kind=vim.trim(base or kind)
            if location or rest:match("^%(") or rest:match("^:") then
                if kind=="Warning" or kind=="Deprecation Warning" then return "w" end
                if kind=="Error" or kind=="Deprecation Error" or kind=="Internal Error" then return "e" end
            end
        end
    end
    if block and (line:match("^%s") or line:match("^Call Stack %(most recent call first%):")) then return block end
end

-- The style string contains one byte per stored line, including blank lines.
-- End marks are left-gravitating so a later ordinary append stays neutral.
local function decorate(buf,styles,offset)
    local i=1
    while true do
        local first=styles:find("[we]",i)
        if not first then return end
        local code=styles:sub(first,first)
        local _,last=styles:find("^"..code.."+",first)
        api.nvim_buf_set_extmark(buf,marks,offset+first-1,0,{
            end_row=offset+last,end_col=0,end_right_gravity=false,
            hl_group=code=="w" and "IdeWarn" or "IdeError",priority=80})
        i=last+1
    end
end

function M.body(viewer,a,text)
    local b=viewer.buf
    local styles=""
    if a and not a.evicted then
        styles=a.headStyle..(a.truncated and ".." or "")..a.tailStyle
    end
    local extend=a and not a.evicted and viewer.rendered==a.id and viewer.cut==a.cut
        and viewer.truncated==a.truncated and not (a.truncated and #a.head~=viewer.head)
    local first=extend and viewer.rows+1 or 0
    local rows={}
    if extend then
        text=text:sub(viewer.size+1)
        styles=styles:sub(viewer.rows+1)
    else
        api.nvim_buf_clear_namespace(b,marks,0,-1)
        rows[1]=a and not a.evicted and a.command or text
        if not a or a.evicted then text="" end
    end
    for s in text:gmatch("([^\n]*)\n") do rows[#rows+1]=s end
    rows[#rows+1]=" " -- reserved footer anchor, outside the transcript
    vim.bo[b].modifiable=true
    api.nvim_buf_set_lines(b,first,-1,false,rows)
    vim.bo[b].modifiable=false
    if not extend then
        api.nvim_buf_set_extmark(b,marks,0,0,{end_row=1,end_col=0,end_right_gravity=false,hl_group="IdeAccent"})
    end
    decorate(b,styles,math.max(1,first))
    viewer.rendered=a and a.id
    viewer.rows=first+#rows-2
    viewer.size=(extend and viewer.size or 0)+#text
    viewer.cut=a and a.cut
    viewer.truncated=a and a.truncated
    viewer.head=a and #a.head
end

local compact={["Verification failed"]="Verify failed",["Failed to start"]="No start",["Running"]="Run"}
function M.header(w,a,state)
    local n=api.nvim_win_get_width(w)
    local color=not a and "IdeLabel" or not a.final and "IdeWarn" or a.state=="Exit 0" and "IdeOk" or "IdeError"
    if a and width(state)+2>n then state=state:gsub("^"..a.state,compact[a.state] or a.state):gsub("  "," ") end
    if a and width(state)>n then
        state=state:gsub("^Failed exit ","Exit "):gsub("^Verify failed","Unverified"):gsub(" s$","s")
    end
    local room=n-width(state)-2
    local title=room>=33 and " CONFIGURE OUTPUT" or room>=21 and " CONFIGURE" or room>=4 and " CFG" or ""
    local mode=a and (a.fresh and "Fresh" or room<21 and "Config" or "Configure") or ""
    if room-width(title)<width(mode)+3 then mode="" end
    local left=title
    local space=room-width(title)-(mode~="" and width(mode)+3 or 0)-3
    if a and space>=3 then left=left.." | %#IdeAccent#"..S.fit(a.preset,space):gsub("%%","%%%%") end
    if mode~="" then left=left.." %#IdeTitle#| "..(a.fresh and "%#IdeWarn#" or "")..mode end
    vim.wo[w].winbar="%#IdeTitle#"..left.."%=%#"..color.."#"..state..(width(state)<n and " " or "")
end

function M.footer(viewer)
    local w,b=viewer.win,viewer.buf
    local info=vim.fn.getwininfo(w)[1]
    local n=api.nvim_win_get_width(w)-info.textoff
    local i,count=viewer.index,viewer.count
    local right=(viewer.lost and "* " or "")..i.." / "..count
    if viewer.follow and viewer.a and not viewer.a.evicted and i==count then right=right.."  Follow" end
    local hint=n>=76 and " [ ] History   / Search   y Copy   d Details   q Hide" or " [] / y d q"
    if #right+#hint+2>n then hint=" q" end
    if #right+#hint+1>n then right=right:gsub(" ",""):gsub("Follow"," F") end
    local value=hint..string.rep(" ",math.max(1,n-#hint-#right-1))..right.." "
    -- Reserve the bottom visible row even while reading earlier messages.
    -- Window columns, unlike a buffer overlay, do not move with leftcol.
    local row=math.min(api.nvim_buf_line_count(b),info.topline+info.height-1)
    if row==viewer.line and value==viewer.footer then return end
    viewer.line,viewer.footer=row,value
    api.nvim_buf_set_extmark(b,footer,row-1,0,{id=1,virt_text={{value,"IdeLabel"}},virt_text_win_col=0,priority=160})
end
return M
