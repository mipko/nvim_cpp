local M={}
local Plan=require("core.project.preset_plan")
local U=require("core.project.preset_pages")
local Store=require("core.project.preset_store")
local Manager=require("core.project.preset_manager")
local JSON=require("core.project.preset_json")

local function pretty(v,level)
    if type(v)~="table" or not next(v) then return JSON.encode(v) end
    local items={}
    local list=vim.islist(v)
    local keys=vim.tbl_keys(v)
    table.sort(keys)
    for _,key in ipairs(keys) do
        local label=list and "" or JSON.encode(key)..": "
        table.insert(items,level.."  "..label..pretty(v[key],level.."  "))
    end
    return (list and "[" or "{").."\n"..table.concat(items,",\n").."\n"..level..(list and "]" or "}")
end
function M.json(value)
    if Plan.secrets(value) then return U.lines("View JSON",{"Sensitive values hidden. Inspect the source locally."}) end
    U.lines("View JSON",vim.split(pretty(value,""),"\n"))
end

local function exact(t,mode)
    local before,after=t.before or "",t.bytes
    local file=vim.fs.basename(t.file)
    local diff=(vim.text and vim.text.diff or vim.diff)(before,after,{result_type="unified",ctxlen=3})
    local data={"--- "..(t.before and "a/"..file or "/dev/null").."\n+++ b/"..file.."\n"..diff,before,after}
    U.page("Preset Changes","back",function(d)
        d:line(({"Unified diff","Original bytes","Proposed bytes"})[mode].."   "..file,"IdeAccent")
        if t.masked then d:line("Sensitive values hidden. Inspect the source locally.","IdeWarn")
        else
            for _,v in ipairs(vim.split(data[mode],"\n",{plain=true})) do
                local hl=mode==1 and ({["+"]="IdeOk",["-"]="IdeError",["@"]="IdeAccent"})[v:sub(1,1)]
                local first=#d.rows+1
                d:line(v:gsub("\\","\\\\"):gsub("%c",function(c) return ("\\x%02X"):format(c:byte()) end),hl)
                for i=first+1,#d.rows do
                    local span=d.rows[i][1]
                    span[1]="| "..span[1]:sub(3)
                end
            end
            if data[mode]:sub(-1)~="\n" then d:line("[No final newline]","IdeLabel") end
        end
        d:button("back","Back",function() d:close() end)
        d:button("next",({"Original","Proposed","Diff"})[mode],function()
            mode=mode%3+1 d.top=1 d.render()
        end)
    end,nil,nil,true)
end

local function result(t)
    local g,why,code=Store.apply(t)
    local ctx=t.context
    if g or code=="recovery" then ctx.saved(t,g) end
    if not g then
        local title=code=="recovery" and "Preset Recovery Required" or code=="rolled_back" and "Preset Changes Rolled Back"
            or why:find("Unsaved") and "Unsaved Preset File" or "Review No Longer Current"
        return U.lines(title,{{why,"IdeWarn"},vim.fs.basename(t.file),code=="recovery" and "Preserve the files and journal."
            or code=="rolled_back" and "Original contents restored." or "No planned changes were applied."},
            code=="recovery" and {{"Inspect Recovery",vim.cmd.ProjectRecover}} or {{"Reopen Manager",Manager.open}})
    end
    if t.intent=="activate" then
        local fresh=require("core.cmake").preset_context()
        fresh.tab=vim.api.nvim_get_current_tabpage()
        if fresh.project==ctx.project and fresh.tab==ctx.tab then return Manager.launch(fresh,g,t.name,t) end
        return U.lines("Preset Saved",{"Workspace changed. Reopen the manager to configure."})
    end
    Manager.open(t)
end

function M.open(g,ctx,d,form,preview,upgrade)
    local ok,t=pcall(Plan.prepare,g,ctx,vim.tbl_extend("force",d,{upgrade=upgrade==true}))
    if not ok then
        local why=tostring(t):gsub("^.-%.lua:%d+: ","")
        local actions={}
        local title=why:find("Shared presets") and "Shared Preset Needs Shared References"
            or why:find("[Dd]irectory conflict") and "Build Directory Conflict"
            or why:find("no longer current") and "Review No Longer Current"
            or why:find("Unsaved") and "Unsaved Preset File" or "Check Your Preset"
        if why:find("requires schema") then
            actions={{"Review Upgrade",function() M.open(g,ctx,d,form,preview,true) end}}
        elseif d.shared and not d.original and why:find("Shared presets") then
            actions={{"Keep Personal",function() d.shared=false form.render() end}}
        end
        return U.lines(title,{{why,"IdeError"},"No files changed."},actions,d.home)
    end
    local scope=d.shared and "Shared" or "Personal"
    local verb=t.remove and "Delete" or d.original and "Save" or "Create"
    if t.intent=="activate" then verb=verb.." & Activate" end
    local lines={{t.name.."    "..scope,"IdeAccent"},verb.."    "..vim.fs.basename(t.file),
        "Preset type     "..t.kind.."   /   Schema "..t.version}
    if t.kind=="configure" and not t.remove then
        local dir=t.builds[1] and t.builds[1].dir
        if dir and not Plan.secrets(dir) then table.insert(lines,"Build folder    "..(vim.fs.relpath(g.root,dir) or dir)) end
        local cfg=t.configuration or require("core.project.preset_options").get(d.value,"CMAKE_BUILD_TYPE")
        local options=require("core.project.preset_options")
        local pair=options.pair(d.value)
        local std=options.get(d.value,"CMAKE_CXX_STANDARD")
        table.insert(lines,{"Requested settings","IdeAccent"})
        table.insert(lines,"Compiler        "..(pair and pair.label:gsub("   .*","")
            or (options.get(d.value,"CMAKE_C_COMPILER") or options.get(d.value,"CMAKE_CXX_COMPILER"))
            and "Custom" or "Project default / inherited"))
        local draft=vim.tbl_extend("force",g.sets.configure,{[t.name]={values=d.value,file=t.file,
            dir=vim.fs.dirname(t.file),version=t.version}})
        local resolved,s=pcall(require("core.project.presets").resolve,g.root,draft,t.name)
        if resolved and not t.masked then
            for _,lang in ipairs({"C","CXX"}) do
                local key="CMAKE_"..lang.."_COMPILER"
                local owner=s.compilerOrigins[key]
                if owner then
                    local raw=options.get(draft[owner].values,key)
                    local path=type(raw)=="string" and raw or nil
                    local source=owner~=t.name and "Inherited from "..owner or "Local"
                    local value=path and not Plan.secrets(path) and path or path and "********" or "(unset)"
                    table.insert(lines,(lang=="C" and "C" or "C++").."   "..source.."   "..value)
                end
            end
        end
        if t.builds[1] and t.builds[1].clear then
            table.insert(lines,{"Unused local driver cleared. Verify, then use Fresh to reset the cache.","IdeLabel"})
        end
        if cfg or std then table.insert(lines,"Configuration   "..tostring(cfg or "Default")..(std and " / C++"..tostring(std) or "")) end
        if d.value.generator then table.insert(lines,"Generator       "..d.value.generator) end
    end
    if #t.companions>0 then table.insert(lines,"Matching        "..table.concat(t.companions," + ").."   "..t.name) end
    if t.upgrade then table.insert(lines,{"Upgrade schema "..t.upgrade.." to "..t.version..". Older CMake may reject this file.","IdeWarn"}) end
    if t.shared then
        table.insert(lines,{"Project-wide file. Check local paths before sharing.","IdeWarn"})
    elseif d.notice then table.insert(lines,{d.notice,"IdeLabel"}) end
    if t.masked then table.insert(lines,{"Sensitive fields hidden. Check the original locally.","IdeWarn"}) end
    if t.impact then table.insert(lines,{"Selected configuration needs verification after saving.","IdeWarn"}) end
    for _,n in ipairs(d.original and d.original.users or {}) do table.insert(lines,"Used by "..n.kind.." "..n.values.name) end
    table.insert(lines,t.remove and "Source, cache and build directories will be kept."
        or t.intent=="activate" and "Save, then configure this preset. No build." or "Save only. No configure or build.")
    local function commit()
        if not vim.deep_equal(t.proposal,d.value) or t.shared~=d.shared or (t.intent=="activate")~=(d.activate==true) then
            return U.lines("Review No Longer Current",{"Draft changed. Review again."})
        end
        if form then form:close(function() result(t) end) else result(t) end
    end
    if not preview and not (t.shared or d.original or t.upgrade or t.masked or (d.notice or ""):find("Already tracked")) then
        return commit()
    end
    U.page(preview and "Preview Preset" or t.remove and "Delete Preset?" or t.shared and "Confirm Shared Change" or "Confirm Preset Change",
        "back",function(w)
            for _,v in ipairs(lines) do
                if type(v)=="table" then w:line(v[1],v[2]) else w:line(v) end
            end
            w:button("back",preview and "Back" or "Cancel",function() w:close() end)
            w:button("diff","Changes…",function() exact(t,1) end)
            if preview then
                w:button("json","View JSON",function() M.json(t.proposal) end)
                w:button("exact","Exact File",function() exact(t,3) end)
            else
                w:button("confirm",verb,function() w:close(commit) end,t.remove and "IdeDanger" or "IdePrimary")
            end
        end,d.home,nil,true,not preview)
end
return M
