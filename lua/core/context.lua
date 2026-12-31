-- IDE actions supply their own mapping descriptions (also consumed by
-- Which-Key). For existing panels read the live bindings, including aliases.
local M={}
local api=vim.api
local actions={}
local function always() return true end
local function keyname(key)
    return ({["<CR>"]="Enter",["<Del>"]="Delete",["<Insert>"]="Ins",["<Space>"]="Space"})[key]
        or key:gsub("^<C%-(.+)>$",function(c) return "Ctrl+"..c:upper() end):gsub("^<(.*)>$","%1")
end
function M.bind(buf,panel,entries)
    local seen={}
    for _,a in ipairs(entries) do
        a.panel,a.modes=panel,{"n"}
        a.category=a.category or panel
        a.description=a.description or a.title
        a.available=a.available or always
        for _,key in ipairs(a.keys) do
            local code=vim.keycode(key)
            assert(not seen[code],"Duplicate "..panel.." binding "..key)
            seen[code]=a.id
            vim.keymap.set("n",key,function()
                if api.nvim_get_current_buf()~=buf then return end
                if a.available() then return a.run() end
                require("core.project.dialog").notify(a.reason or "Unavailable here")
            end,{buffer=buf,silent=true,nowait=true,desc=a.title})
        end
    end
    if not actions[buf] then
        api.nvim_create_autocmd("BufWipeout",{buffer=buf,once=true,callback=function() actions[buf]=nil end})
    end
    actions[buf]=entries
end

function M.footer(buf)
    local parts={}
    for _,a in ipairs(actions[buf] or {}) do
        if a.footer then
            table.insert(parts,(a.keys[1]=="<Del>" and "Del" or a.keys[1]).." "..a.footer)
        end
    end
    return {table.concat(parts,"  ",1,2),table.concat(parts,"  ",3,4)}
end

local names={cpp_project="Project Structure",cpp_runtime="Runtime Output",cpp_build="Build Output",
    qf="Diagnostics / Quickfix",["dap-repl"]="Debug Console",dapui_watches="Watch Variables",
    dapui_scopes="Locals",dapui_memory="Memory Inspection",dapui_stacks="Call Stack",
    dapui_breakpoints="Breakpoints",dapui_console="Debug Console"}
local function identity()
    if vim.w.cpp_dialog or vim.w.project_review then
        local t=api.nvim_win_get_config(0).title
        return vim.b.cpp_help_title or (type(t)=="table" and t[1] and vim.trim(t[1][1])) or "Dialog",true
    end
    if vim.b.cpp_panel then return vim.b.cpp_panel end
    if names[vim.bo.filetype] then return names[vim.bo.filetype] end
    if vim.bo.buftype=="" then return "Source Code" end
    return vim.bo.filetype~="" and vim.bo.filetype or "Panel"
end
local function mapping(k)
    local m=vim.fn.maparg(k,"n",false,true)
    if next(m) and (m.rhs or ""):lower()~="<nop>" then return m end
end
local function source()
    return vim.bo.buftype=="" and not vim.w.cpp_editor_parent and not vim.b.cpp_panel
        and api.nvim_win_get_config(0).relative=="" and vim.fn.getcmdwintype()==""
        and identity()=="Source Code"
end

local function active(action)
    local m=mapping(action.key)
    return m and m.callback==action.run
end

-- Normal mappings remain global. The Insert mappings and context help
-- share these same callbacks, including dynamic debugger behaviour.
local function_keys={}
function M.function_key(n,run,description)
    local key="<F"..n..">"
    local action={key=key,run=run,description=description}
    function_keys[n]=action
    vim.keymap.set("n",key,run,{silent=true,desc=description})
    function action.insert()
        if not source() or not active(action) or vim.fn.mode():sub(1,1)~="i" then return key end
        -- Cancel provisional native completion. Escape must finish (including
        -- InsertLeave hooks) before opening a dialog or inspecting the source.
        local cancel=vim.fn.pumvisible()==1 and "<C-e>" or ""
        return cancel..("<Esc><Cmd>lua require('core.context').dispatch(%d,%d,%d)<CR>")
            :format(n,api.nvim_get_current_buf(),api.nvim_get_current_win())
    end
end

function M.dispatch(n,buf,win)
    local action=function_keys[n]
    if vim.fn.mode()=="n" and api.nvim_get_current_buf()==buf and api.nvim_get_current_win()==win
        and source() and action and active(action) then
        return action.run()
    end
end

-- Non-recursive fallback keeps native Alt behaviour outside a source view.
local function arrows()
    if not source() or vim.wo.previewwindow then return end
    require("core.pane_focus").attach()
    for key,direction in pairs({["<M-Left>"]=-1,["<M-Right>"]=1}) do
        for _,mode in ipairs({"n","i"}) do
            if not next(vim.fn.maparg(key,mode,false,true)) then
                local desc=(direction==1 and "Next" or "Previous").." Open File"
                vim.keymap.set(mode,key,function()
                    local current=vim.fn.mode(1)
                    local session=require("core.project.session")
                    if not source() or vim.wo.previewwindow or current~="n" and current:sub(1,1)~="i"
                        or session.active and not session.allows(session.active.root) then return key end
                    return ("<Cmd>lua require('core.files').cycle(%d,true)<CR>"):format(direction)
                end,{buffer=0,expr=true,silent=true,desc=desc})
            end
        end
    end
end

local function attach_insert()
    if not source() then return end
    for _,action in pairs(function_keys) do
        if vim.fn.maparg(action.key,"i")=="" and active(action) then
            vim.keymap.set("i",action.key,action.insert,
                {buffer=0,expr=true,silent=true,desc=action.description})
        end
    end
end

local dialog_keys={
    {"<Tab>","Next control"},{"<S-Tab>","Previous control"},{"<Up>","Move up"},{"<Down>","Move down"},
    {"<Left>","Move left"},{"<Right>","Move right"},{"<CR>","Activate focused control"},
    {"<Space>","Select or toggle"},{"<PageUp>","Page up"},{"<PageDown>","Page down"},
    {"/","Search"},{"<C-u>","Clear search"},{"[","Previous page"},{"]","Next page"},
    {"<Esc>","Cancel or go back"},{"<C-q>","Close dialog"}}
local function debug_action()
    local dap=package.loaded.dap
    local session=dap and dap.session and dap.session()
    if session then return session.stopped_thread_id and "Continue debugging" or "Debugger already running" end
    return "Build and start debugging"
end

-- The locked dap-ui canvas binds every configured key to every buffer.
-- Only actions with a renderer callback can do anything in that element.
-- Keep the actual key or alias from the live mapping, never assume defaults.
local canvas_actions={
    dapui_stacks={open="Jump to selected frame",toggle="Toggle subtle frames"},
    dapui_breakpoints={open="Go to breakpoint",remove="Remove breakpoint",toggle="Enable or disable breakpoint"},
}

function M.describe()
    local panel,modal=identity()
    local buf=api.nvim_get_current_buf()
    local rows,seen={},{}
    local category
    local function add(group,key,label)
        if group~=category then
            rows[#rows+1]={section=group}
            category=group
        end
        rows[#rows+1]={key=key,text=label}
    end
    local function mapped(group,key,label)
        local m=mapping(key)
        if m and not (m.desc or ""):match("^which%-key%-trigger") and not seen[vim.keycode(key)] and (not modal or m.buffer==1) then
            seen[vim.keycode(key)]=true
            if label or m.desc then add(group,keyname(key),label or m.desc) end
        end
    end
    for _,a in ipairs(actions[buf] or {}) do
        local keys={}
        for _,key in ipairs(a.keys) do
            local m=mapping(key)
            if m and m.desc==a.title and m.buffer==1 then
                keys[#keys+1]=keyname(key)
                seen[vim.keycode(key)]=true
            end
        end
        if #keys>0 and a.visible~=false then
            add(a.category,table.concat(keys," / "),a.available() and a.description or a.reason or "Unavailable")
        end
    end
    if modal then
        local group="Dialog navigation"
        for _,item in ipairs(dialog_keys) do
            local m=mapping(item[1])
            mapped(group,item[1],m and m.desc or item[2])
        end
        if vim.b.cpp_picker then mapped(group,"j","Next choice") mapped(group,"k","Previous choice") end
        if panel=="Build Configuration" then
            mapped(group,"<C-s>","Configure")
            mapped(group,"?","Configuration details")
            for key,text in pairs({m="Manage Presets",n="New Preset",b="Build & Test",o="Configure Output",r="Review Fresh cache reset"}) do
                mapped(group,key,text)
            end
        end
        for _,key in ipairs({"j","k","K","q","?","[","]","h","t","c","g","a","u","r"}) do
            local m=mapping(key)
            if m and m.desc and not m.desc:match("^which%-key%-trigger") then mapped(group,key,m.desc) end
        end
        return panel,rows
    elseif panel=="Source Code" then
        if vim.fn.exists(":NvimCppOpenFiles")==2 then
            for _,side in ipairs({"Left","Right"}) do
                local key="<M-"..side..">"
                local n,i=mapping(key),vim.fn.maparg(key,"i",false,true)
                local desc=(side=="Left" and "Previous" or "Next").." Open File"
                if n and n.desc==desc and i.desc==desc then
                    add("Open documents","Alt+"..side,desc.." (Normal & Insert)")
                else
                    local which=n and n.desc==desc and "Insert" or i.desc==desc and "Normal" or "Normal & Insert"
                    add("Open documents","Alt+"..side,"Other mapping or unavailable in "..which)
                end
            end
            mapped("Open documents","<F2>")
            mapped("Open documents","<C-S-f>")
            add("Open documents",":NvimCppOpenFiles","Switch, save or close a file")
            add("Open documents",":NvimCppAbout","IDE version and GitHub")
            mapped("Open documents","<leader>jo","Open project · review unsaved files before switching")
        end
        local editor=source()
        for n=1,12 do
            local action=function_keys[n]
            if action and active(action) then
                local insert=vim.fn.maparg(action.key,"i",false,true)
                local both=editor and (not next(insert) or insert.callback==action.insert)
                local group=both and "Function keys (Normal / Insert)" or "Function keys (Normal)"
                mapped(group,action.key,n==5 and debug_action() or nil)
            end
        end
        for _,k in ipairs({"<leader>jp","<leader>jP","<leader>jv","<leader>jh","<leader>bt","<leader>js","<leader>dx"}) do
            local m=mapping(k)
            if m and m.desc then add("Project and debugger",k:gsub("<leader>","Space "),m.desc) end
        end
    elseif not actions[buf] then
        local group=panel=="Watch Variables" and "Watch expressions" or panel=="Memory Inspection" and "Memory navigation" or panel
        local localmaps=api.nvim_buf_get_keymap(buf,"n")
        local priority={["+"]=1,["<Del>"]=2,["<CR>"]=3,i=4,["<C-J>"]=5,["<C-K>"]=6}
        table.sort(localmaps,function(a,b)
            local x,y=priority[a.lhs] or 10,priority[b.lhs] or 10
            if x~=y then return x<y end
            return a.lhs<b.lhs
        end)
        local labels,list={},{}
        local canvas=canvas_actions[vim.bo.filetype]
        for _,m in ipairs(localmaps) do
            local desc=m.desc
            if canvas then desc=canvas[desc] end
            if desc and not desc:match("^which%-key%-trigger") and m.lhs~="?" and not m.lhs:find("Mouse")
                and not m.lhs:find("<Plug>") and m.rhs~="<Nop>" then
                if not labels[desc] then labels[desc]={} list[#list+1]=desc end
                table.insert(labels[desc],keyname(m.lhs))
            end
        end
        for _,desc in ipairs(list) do add(group,table.concat(labels[desc]," / "),desc) end
        if vim.bo.buftype=="quickfix" and not mapping("<CR>") then add(group,"Enter","Open diagnostic") end
        mapped(group,"?","Context help")
    end
    local group="Workspace navigation"
    local panes=require("core.pane_focus")
    local extra=source() and vim.bo.modifiable and not vim.bo.readonly and "i" or vim.bo.buftype=="terminal" and "t"
    local both=extra=="i" and "Normal & Insert" or extra=="t" and "Normal & Terminal" or "Normal"
    local dirs={"Left","Right","Up","Down"}
    local labels,all={},true
    for _,dir in ipairs(dirs) do
        local normal=panes.bound(dir,"n")
        local second=extra and panes.bound(dir,extra)
        if normal and (not extra or second) then labels[dir]=both
        else
            all=false
            local available=normal and "Normal only" or second and (extra=="i" and "Insert only" or "Terminal only")
            labels[dir]=available and available.." (Other mapping)" or "Other mapping or unavailable"
        end
    end
    if all then add(group,"Alt+Shift+Arrows","Focus pane ("..both..")")
    else
        for _,dir in ipairs(dirs) do add(group,"Alt+Shift+"..dir,labels[dir]) end
    end
    mapped(group,"<C-q>",vim.t.cpp_dock==api.nvim_get_current_win() and "Project Structure stays pinned" or "Close active panel")
    mapped(group,"<F1>","Context help")
    if panel=="Source Code" and not mapping("?") then add("Editor","?","Search backward (native Neovim)") end
    if vim.bo.buftype=="terminal" then
        add("Terminal input","Ctrl-\\ Ctrl-N","Enter navigation mode. Job input belongs to the program.")
    end
    return panel,rows
end

local help
function M.show()
    if help and api.nvim_win_is_valid(help.win) then
        if api.nvim_get_current_win()==help.win then help:close() end
        return
    end
    local name,rows=M.describe()
    local origin=api.nvim_get_current_win()
    local tab=api.nvim_get_current_tabpage()
    local function restore()
        help=nil
        if tab==api.nvim_get_current_tabpage() and not api.nvim_win_is_valid(origin) then
            require("core.workspace").focus()
        end
    end
    help=require("core.project.sheet").open({title="Help - "..name,focus="close",help=true,z=170,width=84,
        cancel=restore,draw=function(d)
            if not d.compact then d:line("Shortcuts available in this panel","IdeLabel") end
            for _,r in ipairs(rows) do
                if r.section then d:gap() d:line(r.section,"IdeAccent") d:gap()
                else
                    local pad=d.compact and 16 or 21
                    local n=vim.fn.strdisplaywidth(r.key)
                    if n<pad and vim.fn.strdisplaywidth(r.text)+pad<=d.w-4 then
                        table.insert(d.rows,{{"  "..r.key..string.rep(" ",pad-n),"IdeOk"},{r.text}})
                    else d:line(r.key.."   "..r.text) end
                end
            end
            d:button("close","Close",function() d:close() end)
            d.hint="Up/Down Scroll   F1 / Esc / q Close"
        end})
    api.nvim_create_autocmd("WinClosed",{pattern=tostring(help.win),once=true,callback=function()
        if help and not api.nvim_win_is_valid(origin) then vim.schedule(restore) end
    end})
end

function M.attach(buf,name)
    if name then vim.b[buf].cpp_panel=name end
    vim.keymap.set("n","?",M.show,{buffer=buf,desc="Context help",silent=true,nowait=true})
end

function M.setup()
    M.function_key(1,M.show,"Context help")
    local group=api.nvim_create_augroup("CppSourceKeys",{clear=true})
    api.nvim_create_autocmd("InsertEnter",{group=group,callback=attach_insert})
    api.nvim_create_autocmd("BufEnter",{group=group,callback=arrows})
    arrows()
    api.nvim_create_autocmd({"FileType","BufWinEnter","WinEnter"},{
        group=api.nvim_create_augroup("CppPanelHelp",{clear=true}),callback=function(e)
            local b=e.buf
            if names[vim.bo[b].filetype] or vim.bo[b].filetype:match("^dapui_") then
                if not actions[b] then M.attach(b) end
            end
        end})
end
return M
