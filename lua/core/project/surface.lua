-- Cell-based layout for dialogs, explorer and output bars.
local M = {}
local api = vim.api
local width = vim.fn.strdisplaywidth
local ns = api.nvim_create_namespace("IdeSurface")

if not require("core.terminal").cap then require("core.terminal").apply() end

function M.style(win)
    vim.w[win].cpp_dialog=api.nvim_win_get_config(win).relative~=""
    if vim.w[win].cpp_dialog then require("core.context").attach(api.nvim_win_get_buf(win)) end
    vim.wo[win].winhighlight="Normal:IdePanel,NormalNC:IdePanel,FloatBorder:IdeTitle,FloatTitle:IdeTitle,CursorLine:IdeFocus"
    vim.wo[win].winbar=""
    vim.wo[win].wrap=false
    vim.wo[win].scrolloff=0
    vim.wo[win].sidescrolloff=0
    vim.wo[win].list=false
    vim.wo[win].spell=false
    vim.wo[win].cursorline=false
end

function M.fit(text,n,pad)
    text=vim.fn.strtrans(tostring(text or ""))
    if n<1 then return "" end
    if width(text)>n then
        local k=math.floor((n-1)/2)
        local a=vim.fn.strcharpart(text,0,k)
        local b=vim.fn.strcharpart(text,math.max(0,vim.fn.strchars(text)-(n-k-1)))
        while width(a)>k do a=vim.fn.strcharpart(a,0,vim.fn.strchars(a)-1) end
        while width(b)>n-k-1 do b=vim.fn.strcharpart(b,1) end
        text=a.."…"..b
    end
    return text..(pad and string.rep(" ",n-width(text)) or "")
end

function M.geometry(title,w,h,z)
    w=math.min(w,vim.o.columns-4)
    h=math.min(h,vim.o.lines-vim.o.cmdheight-4)
    local tree=vim.t.cpp_dock
    local left=tree and api.nvim_win_is_valid(tree) and api.nvim_win_get_width(tree)+1 or 0
    if left+w+4>vim.o.columns then left=0 end
    return {relative="editor",style="minimal",border=vim.g.cpp_ascii and {"+","-","+","|","+","-","+","|"} or "rounded",zindex=z or 65,
        width=w,height=h,row=math.floor((vim.o.lines-h-3)/2),col=math.floor((vim.o.columns+left-w-2)/2),
        title=" "..M.fit(title,w-4).." ",title_pos="left"}
end

-- Rows contain a sequence of {text, highlight} spans. Extmark columns are bytes.
local ascii={["›"]=">",["●"]="*",["○"]="o",["↕"]=":",["←"]="<",["×"]="x",["▾"]="v",["▸"]=">",["•"]="*",["↑"]="^",["↓"]="v",["─"]="-",["…"]="~",["→"]=">",["✓"]="x"}
function M.paint(buf,rows)
    local lines,marks={},{}
    for i,row in ipairs(rows) do
        local text=""
        for _,span in ipairs(row) do
            local s=span[1]
            if vim.g.cpp_ascii then s=s:gsub("[\194-\244][\128-\191]*",ascii) end
            if span[2] and #s>0 then
                marks[#marks+1]={i-1,#text,{end_col=#text+#s,hl_group=span[2]}}
            end
            text=text..s
        end
        lines[i]=text
        if row.focus then
            -- Inspection rows need to retain change and byte foregrounds.
            local hl=type(row.focus)=="string" and row.focus or "IdeFocus"
            marks[#marks+1]={i-1,0,{line_hl_group=hl,priority=50}}
        end
    end
    vim.bo[buf].modifiable=true
    api.nvim_buf_set_lines(buf,0,-1,false,lines)
    vim.bo[buf].modifiable=false
    api.nvim_buf_clear_namespace(buf,ns,0,-1)
    for _,mark in ipairs(marks) do api.nvim_buf_set_extmark(buf,ns,unpack(mark)) end
end

function M.rule(w)
    return {{"  "..string.rep("─",math.max(1,w-4)),"IdeMuted"}}
end

return M
