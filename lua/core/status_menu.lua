-- Status actions use the same explicit entry points as their keyboard peers.
local M={}
local api=vim.api
local C=require("core.cmake")
local ui=require("core.project.dialog")
local sheet=require("core.project.sheet")

function M.stamp(p)
    return {tab=api.nvim_get_current_tabpage(),win=api.nvim_get_current_win(),buf=api.nvim_get_current_buf(),
        root=p and p.root,identity=p and p.identity,epoch=p and p.epoch,
        preset=p and p.preset,dir=p and p.dir,target=p and p.target,ready=p and p.ready,
        generation=p and p.generation,busy=p and p.busy}
end

local function blocked()
    if api.nvim_get_mode().mode~="n" or api.nvim_win_get_config(0).relative~="" then return true end
    for _,w in ipairs(api.nvim_tabpage_list_wins(0)) do
        if vim.w[w].cpp_dialog or vim.w[w].project_review then return true end
    end
end
local function current(origin)
    if blocked() then return false end
    C.project_context()
    return vim.deep_equal(origin,M.stamp(C.presentation()))
end
local function warn(reason) ui.notify(reason,vim.log.levels.WARN) end
local function stale() warn("Project or operation changed. Reopen Project Status.") end
local function integration(root)
    local bytes,why=require("core.project.observation_io").read(root,root.."/.project.json",2097152)
    if not bytes then return why=="missing" and "External CMake" or "Unknown metadata" end
    if require("core.project.metadata").external(bytes) then return "Integrated CMake" end
    if pcall(require("core.project.model").load,root) then
        if vim.uv.fs_lstat(root.."/cmake/ide-review-required") then return "Mixed CMake" end
        return "IDE managed"
    end
    return "Unknown metadata"
end

local function menu(origin,zone)
    if not current(origin) then return stale() end
    local p=C.presentation()
    local function go(k) return function() menu(origin,k) end end
    local function checked(fn)
        return function()
            if not current(origin) then return stale() end
            fn()
        end
    end
    local function guard()
        local ok,why=C.can_switch_project()
        if not ok then return why end
        if p and require("core.project.journal").pending(p.root) then return "Inspect ProjectRecover first" end
    end
    local reason=guard()
    if zone=="config" or zone=="target" then
        if not p then return stale() end
        if reason then return warn(reason) end
        if zone=="config" then return C.select_preset() end
        if not p.ready then return warn("Configure with F4 first") end
        return C.select_target()
    end
    local label=require("core.statusline").label(origin.buf)
    local function copy(d,path)
        d:close(checked(function()
            require("core.clipboard").copy(path)
        end))
    end
    if zone=="details" then
        local back=go("hub")
        return sheet.open({title="Configuration Details",width=84,minimum=44,focus="back",cancel=checked(back),draw=function(d)
            d:line("Project          "..p.name,"IdeAccent")
            d:line("Root             "..p.root)
            if not p.tree then d:line("Preset           "..(p.preset or "Not selected")) end
            d:line("Configuration    "..((p.ready or p.details) and p.configuration and p.configuration~="" and p.configuration or "Unspecified"))
            if p.details then for _,row in ipairs(p.details) do d:line(row) end
            else d:line("Compiler         "..(p.path or p.compiler or "Unverified")) end
            d:line("Generator        "..(p.generator or "Unverified"))
            d:line("Build tree       "..(p.tree and "Existing" or "Preset"))
            d:gap()
            d:line("Full build directory","IdeAccent")
            d:line(p.dir or "No build directory selected.")
            d:gap()
            d:line("Copy Path saves the build directory and requests system copy.","IdeLabel")
            d:button("root","Copy Root",function() copy(d,p.root) end)
            d:button("path","Copy Path",function() copy(d,p.dir) end,"IdeField",not p.dir)
            d:button("back","Back",function() d:close(checked(back)) end)
            d.hint="Tab Move  Enter Activate  j/k Scroll  Esc Back"
        end})
    end
    local title=zone=="project" and "Project" or zone=="activity" and "Build Status" or "Project Status"
    local actions={}
    local function add(name,fn,disabled,mutating)
        actions[#actions+1]={name,fn,disabled or mutating and reason,mutating}
    end
    local function open() add("Open Project...",vim.cmd.ProjectOpen,nil,true) end
    local function config() add("Build Configuration...    F4",go("config"),nil,true) end
    local function target()
        add("Select Build Target...    Space b t",go("target"),not p.ready and "Configure with F4 first",true)
    end
    local mode
    if not p then open()
    elseif zone=="project" then
        mode=integration(p.root)
        open()
        add("Project Synchronization...",vim.cmd.ProjectSync,nil,true)
        add("Project Structure",vim.cmd.ProjectStructure,nil,true)
        config()
    elseif zone=="activity" then
        local output=C.status_outputs()
        local function reveal(k,fn)
            return function()
                if not output[k] or output[k]~=C.status_outputs()[k] then return stale() end
                fn(output[k])
            end
        end
        add("Show Build Diagnostics",reveal("diagnostics",require("core.build_output").quickfix),
            not output.diagnostics and "No current list")
        add("Show Build Output",reveal("build",require("core.build_output").reveal),
            not output.build and "No retained output")
        add("Show Runtime Output",reveal("runtime",C.show_runtime),not output.runtime and "No active output")
    else
        if not p.ready then config() target() end
        add("Project Overview...",go("project"))
        if p.ready then config() target() end
        add("Build Status...",go("activity"))
    end
    if p and zone~="activity" then add("Manage Presets...",vim.cmd.CMakePresetManager,nil,true) end
    if p then add("Configuration Details...",go("details")) end
    sheet.open({title=title,width=74,minimum=44,focus=1,move=function(d,delta)
        d.focus=((tonumber(d.focus) or 1)-1+delta)%#actions+1
    end,draw=function(d)
        local cfg=p and (p.tree and "Existing tree" or p.preset or "No configuration")
        if not p then d:line("No project   |   "..label,"IdeLabel")
        elseif mode then
            d:line(p.name,"IdeAccent")
            d:line("Root      "..p.root)
            local verified=p.ready and p.activity~="Verification needed"
            d:line("Mode      "..mode.."  |  "..(verified and "Verified" or p.activity),verified and "IdeOk" or "IdeWarn")
            d:gap()
            d:line(cfg..(p.compiler and " / "..p.compiler or "")..(p.ready and " / "..(p.configuration or "") or ""))
            d:line("Build target: "..(p.ready and (p.effectiveTarget or p.target) or "Not verified"))
            if p.ready and p.buildRecipe then d:line("Build preset: "..p.buildRecipe.."   IDE target: "..p.target) end
            d:gap() d:line("Choose an action","IdeAccent")
        else
            local failed=p.activity=="Failed"
            local state=p.activity
            if zone=="activity" then
                if failed then state="! "..(p.action and p.action:match("^Building ") and "Build failed" or "Operation failed") end
                d:line(state,failed and "IdeError" or p.ready and "IdeOk" or "IdeWarn")
            end
            d:line(p.name.." / "..cfg.." / "..(p.ready and (p.effectiveTarget or p.target) or "-"),"IdeAccent")
            if zone=="activity" then
                if p.action then d:line((p.busy and "Current: " or "Last operation: ")..p.action,"IdeLabel") end
                if p.issue then d:line(p.issue,"IdeWarn") end
            else
                d:line(state.."  |  "..label,failed and "IdeError" or p.ready and "IdeOk" or "IdeWarn")
            end
        end
        d:gap()
        for i,row in ipairs(actions) do
            d:line(row[1]..(row[3] and " ("..row[3]..")" or ""),row[3] and "IdeMuted" or "IdeStrong",d.focus==i)
            d:control(i,function()
                if row[3] then return warn(row[3]) end
                d:close(checked(function()
                    local why=row[4] and guard()
                    if why then return warn(why) end
                    row[2]()
                end))
            end)
        end
        if zone=="activity" then d:gap() d:line("Full messages are available with :messages.","IdeLabel") end
        d:button("close","Close",function() d:close() end)
        d.hint="Up/Down or j/k Move   Enter Open   Esc Close"
    end})
end

function M.open()
    if blocked() then return end
    if vim.o.columns<48 or vim.o.lines<14 then return warn("Enlarge to 48 x 14 for Project Status.") end
    C.project_context()
    menu(M.stamp(C.presentation()),"hub")
end
function M.click(zone,origin)
    if blocked() then return end
    vim.schedule(function()
        if blocked() then return end
        if vim.o.columns<48 or vim.o.lines<14 then return M.open() end
        menu(origin,zone)
    end)
end
function M.setup()
    api.nvim_create_user_command("ProjectStatus",M.open,{force=true})
    if vim.fn.maparg("<leader>jp","n")=="" then
        vim.keymap.set("n","<leader>jp",M.open,{silent=true,desc="Project Status"})
    end
end
return M
