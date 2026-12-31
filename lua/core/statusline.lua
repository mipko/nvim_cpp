-- A single display-cell budget for Lualine. The leftmost component takes
-- the snapshot for this draw. Later components consume only rendered text.
local M={}
local api=vim.api
local width=vim.fn.strdisplaywidth
local types={oil="File Explorer",cpp="C++",cxx="C++",c="C",h="Header",cmake="CMake",lua="Lua",
    cpp_project="Project Structure",cpp_build="Build Output",cpp_runtime="Runtime Output",
    dapui_watches="Watches",dapui_scopes="Variables",dapui_stacks="Call Stack",
    dapui_breakpoints="Breakpoints",dapui_memory="Memory Inspector",dapui_console="Debug Console",
    ["dap-repl"]="Debug Console",qf="Quickfix",help="Help"}
local panels={["Memory Inspection"]="Memory Inspector",["Watch Variables"]="Watches",Locals="Variables"}
local short={["File Explorer"]="Explorer",["Project Structure"]="Tree",Watches="Watch",Variables="Vars",
    ["Runtime Output"]="Runtime",["Build Output"]="Build",["Memory Inspector"]="Memory",["Call Stack"]="Stack"}

function M.label(buf)
    local panel=vim.b[buf].cpp_panel
    if panel then return panels[panel] or panel end
    local bo=vim.bo[buf]
    local ft=bo.filetype
    if types[ft] then return types[ft] end
    if bo.buftype=="terminal" then return "Terminal" end
    if ft~="" then return (vim.fn.strtrans(ft):gsub("[_-]"," "):gsub("^%l",string.upper)) end
    if bo.buftype~="" then return "Panel" end
    return api.nvim_buf_get_name(buf)=="" and "New Buffer" or "Text"
end

-- Evaluated in the window being painted. Keep the source bar's uppercase
-- filetype convention, including when Oil reuses the same editor window.
function M.header()
    if vim.bo.filetype~="oil" then return vim.fn.toupper(vim.bo.filetype) end
    local label=M.label(0)
    if api.nvim_win_get_width(0)<width(label)+6 then label=short[label] or label end
    return label:upper()
end

-- The width of a status directive is unrelated to the width of its source.
-- Budget human text first and quote percent signs only at the plugin boundary.
local function fit(text,n,ascii)
    if width(text)<=n then return text end
    local mark=ascii and "..." or "…"
    if n<width(mark)+2 then return n>0 and ">" or "" end
    local a,b="", ""
    local len=vim.fn.strchars(text,true)
    for i=0,len-1 do
        local c=vim.fn.strcharpart(text,i,1,true)
        if width(a..c)>math.floor((n-width(mark))/2) then break end
        a=a..c
    end
    for i=len-1,0,-1 do
        local c=vim.fn.strcharpart(text,i,1,true)
        if width(a..mark..c..b)>n then break end
        b=c..b
    end
    return a..mark..b
end

M.fit=fit

local function compact(words,room,ascii)
    local budgets={}
    local total=0
    for i,v in ipairs(words) do budgets[i]=width(v) total=total+budgets[i] end
    while total>room do
        local k=1
        for i,v in ipairs(budgets) do if v>budgets[k] then k=i end end
        if budgets[k]<= (ascii and 6 or 5) then return end
        budgets[k]=budgets[k]-1
        total=total-1
    end
    for i,v in ipairs(words) do words[i]=fit(v,budgets[i],ascii) end
    return words
end

function M.layout(n,x,p,ascii)
    local out={}
    local function take(k,v)
        if not v or v=="" or width(v)>n then return false end
        out[k]=v
        n=n-width(v)
        return true
    end
    local sep=ascii and "|" or "│"
    local wide,tiny=n>=100,n<48
    local mode=(n>=48 and x.mode or x.mode:sub(1,1))..(x.modified and "+" or "")
    take("mode"," "..mode.." ")
    local label=x.label
    if p then
        local state=p.activity
        if not take("activity",state) then take("activity",fit(state,n,ascii)) end
        local project=vim.fn.strtrans(p.name)
        local preset=vim.fn.strtrans(p.preset or "Configure")
        if p.tree or preset:sub(1,1)=="/" then
            preset="Tree: "..vim.fn.strtrans((p.dir or preset):match("([^/]+)/?$") or "existing")
        end
        local target=vim.fn.strtrans(p.ready and (p.effectiveTarget or p.target) or "-")
        local words={project,preset,target}
        local cursor=" "..x.cursor.." "
        if not tiny and n>=width(cursor)+16 then take("cursor",cursor) end
        local reserve=math.min(9,width(short[label] or label)+1)
        if n<32 then reserve=0 end
        local pad=wide and " " or ""
        local room=n-3-6*#pad-reserve
        local verbose={"CMake "..project,preset,"Target: "..target}
        if wide and p.ready and p.buildRecipe then
            local recipe=" / "..vim.fn.strtrans(p.buildRecipe)
            if width(table.concat(verbose)..recipe)<=room then verbose[3]=verbose[3]..recipe end
        end
        if wide and width(table.concat(verbose))<=room then words=verbose end
        if not tiny and compact(words,room,ascii) then
            for i,k in ipairs({"project","config","target"}) do
                take(k,pad..words[i]..pad)
                take(k.."End",sep)
            end
        else
            take("hub",fit(ascii and "Project..." or "Project…",n-1,ascii))
            if out.hub then take("hubEnd",sep) end
        end
        if wide and not out.hub and p.compiler then
            local suffix=p.configuration and p.configuration~="" and " / "..p.configuration or ""
            for i=1,3 do
                local text=i==1 and p.compiler or p.driver and (i==2 and p.driver.short or p.driver.name)
                if not text then break end
                local detail=" "..vim.fn.strtrans(text..suffix).." "
                if width(detail)+1+reserve<=n then take("detail",detail) take("detailEnd",sep) break end
            end
        end
    else
        take("cursor"," "..x.cursor.." ")
        take("neutral","No project")
    end
    if n>=4 then
        if not wide or width(label)+1>n then label=short[label] or label end
        take("role",sep..fit(label,n-1,ascii))
    end
    if wide then take("encoding",sep..x.encoding) end
    take("errors",x.errors)
    if n>=7 and x.file then take("file"," "..fit(x.file,math.min(35,n-2),ascii).." ") end
    if wide then
        take("git",x.git)
        take("lsp",x.lsp)
        take("progress",x.progress)
    end
    return out
end

local function editor(n)
    local buf=api.nvim_get_current_buf()
    local bo=vim.bo[buf]
    local pos=api.nvim_win_get_cursor(0)
    local ctx={mode=require("lualine.utils.mode").get_mode(),label=M.label(buf),
        cursor=pos[1]..":"..vim.fn.virtcol("."),modified=bo.modified,
        encoding=bo.fileencoding~="" and bo.fileencoding or vim.o.encoding}
    if bo.buftype=="" then
        ctx.file=vim.fn.strtrans(vim.fs.basename(api.nvim_buf_get_name(buf)))
        local counts=vim.diagnostic.count(buf)
        ctx.errors=(counts[1] and " E"..counts[1] or "")..(counts[2] and " W"..counts[2] or "")
        if n>=100 then
            local g=vim.b.gitsigns_status_dict
            if g then ctx.git=vim.fn.strtrans((" %s +%d ~%d -%d "):format(g.head or "",g.added or 0,g.changed or 0,g.removed or 0)) end
            local clients={}
            for _,c in ipairs(vim.lsp.get_clients({bufnr=buf})) do clients[#clients+1]=c.name end
            if #clients>0 then ctx.lsp=" LSP "..vim.fn.strtrans(table.concat(clients,",")).." " end
            ctx.progress=" "..math.floor(100*pos[1]/api.nvim_buf_line_count(buf)).."% "
        end
    end
    return ctx
end

local colors={Failed="red",Ready="green",["Not configured"]="label"}
function M.sections()
    local t=require("core.terminal")
    local line,paint,stamp={}
    local function component(key,fg,zone)
        local function draw()
            if key=="mode" then
                local n=vim.o.laststatus==3 and vim.o.columns or api.nvim_win_get_width(0)
                local p=require("core.cmake").presentation()
                line=M.layout(n,editor(n),p,vim.g.cpp_ascii)
                paint=p and (colors[p.activity] or "yellow") or "label"
                stamp=require("core.status_menu").stamp(p)
            end
            return ((line[key] or ""):gsub("%%","%%%%"))
        end
        local item={draw,padding=0,separator=""}
        if fg then item.color=function() return {fg=t.color(key=="activity" and paint or fg)} end end
        if zone then
            item.on_click=function(count,button,mods)
                if count==1 and button=="l" and not (mods or ""):find("%S") and line[key] then
                    require("core.status_menu").click(zone,stamp)
                end
            end
        end
        return item
    end
    local right={component("neutral","label")}
    for _,k in ipairs({"hub","project","config","detail","target","activity"}) do
        right[#right+1]=component(k,k=="detail" and "label" or "green",k~="detail" and k)
        if k~="activity" then right[#right+1]=component(k.."End","muted") end
    end
    for _,k in ipairs({"encoding","role","progress"}) do right[#right+1]=component(k,"label") end
    return {lualine_a={component("mode")},lualine_b={component("git"),component("errors","red")},
        lualine_c={component("file"),component("lsp","blue")},lualine_x=right,lualine_y={},lualine_z={component("cursor")}}
end
return M
