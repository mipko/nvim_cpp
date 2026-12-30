local M={}
local Plan=require("core.project.preset_plan")
local Recipes=require("core.project.preset_recipes")
local Pages=require("core.project.preset_pages")
local S=require("core.project.surface")
local C=require("core.cmake")
local Sheet=require("core.project.sheet")
local function launch(ctx,g,name,saved)
    local ok,why=pcall(Plan.check,g,ctx)
    if not ok then return Sheet.message("Review No Longer Current",{tostring(why)}) end
    local p=ctx.project
    local s=g.entries[name]
    local good,reason=pcall(function()
        assert(s and not s.problem and s.dir,"Choose a preset with a separate binary directory.")
        return require("core.project.compilers").inspect(g.root,s)
    end)
    if not s then return Pages.lines("Preset Unavailable",{name,"Check conditions and availability in CMake."},{},M.open) end
    if not good then
        return Pages.lines("Build Directory Conflict",{tostring(reason),"Keep the current cache. Derive a preset with a new directory."},
            {{"Choose New Directory",function() require("core.project.preset_editor").clone(ctx,g,g.sets.configure[name],M.open) end,"Derive..."}},M.open)
    end
    local spec=vim.deepcopy(s)
    spec.draft=reason
    spec.chosen=saved and saved.chosen
    if saved and #saved.companions>0 then
        spec.selected=saved.configuration
        spec.pendingRecipe={build=name,test=name,override=true}
        local valid=pcall(Recipes.choice,s,spec.selected or s.configuration,spec.pendingRecipe)
        if not valid then return Pages.lines("Preset Saved",{"Check matching presets in F4."},{},M.open) end
    elseif saved then
        spec.selected=saved.configuration
        local cfg=spec.selected or s.configuration or (p.preset==name and p.configuration)
        local prior=Recipes.get(p,s,cfg)
        if prior then
            -- An impact-reviewed edit may change this configure definition,
            -- never rebind a separately changed build/test recipe.
            local previous=saved.graph.entries[name]
            local valid,bound=pcall(Recipes.choice,previous,cfg,prior)
            if not valid or bound.binding~=prior.binding or not pcall(Recipes.choice,s,cfg,prior) then
                return Pages.lines("Preset Saved",{"Review the changed recipes in F4 before configuring."},{},M.open)
            end
            spec.pendingRecipe=vim.deepcopy(prior)
        end
    end
    C.use_preset(name,false,nil,function(state,why)
        if vim.api.nvim_get_current_tabpage()~=ctx.tab or require("core.execution").root()~=g.root then return end
        if state=="completed" then return end
        local fresh=C.preset_context()
        fresh.tab=ctx.tab
        if fresh.project~=p then return end
        local reason=tostring(why or p.last_issue or "Check build output and toolchain settings.")
        if Plan.secrets(reason) then reason="Inspect diagnostics locally." end
        local id=p.last_configure
        Pages.lines(state=="cancelled" and "Configure Cancelled" or saved and "Preset saved. Configure failed." or "Configuration Unavailable",
            {{name.."    "..vim.fs.basename(g.sets.configure[name].file),"IdeAccent"},
                {S.fit(reason:gsub("%s+"," "),100),"IdeWarn"},"Retry configures the saved definition."},
            {{"View Output",function()
                local log=require("core.configure_output")
                log.open({root=p.root,preset=name,dir=s.dir},false,nil,log.find(p.root,id))
             end,"Output"},
             {"Edit Preset",function() require("core.project.preset_editor").edit(fresh,g,g.sets.configure[name],M.open) end,"Edit"},
             {"Retry",function() launch(fresh,g,name,saved) end}},M.open)
    end,p.root,nil,spec)
end
M.launch=launch

function M.associations(p,s,cfg,pending,done)
    local prior=pending or Recipes.get(p,s,cfg)
    local choice=vim.deepcopy(prior or {build="",test="",override=false})
    local selected=pending and pending.configuration or cfg or ""
    local configs={}
    if p.multi and p.preset==s.name and p.last_discovery then
        for _,g in ipairs(p.last_discovery.configurations) do table.insert(configs,g.name) end
    end
    Pages.page("Choose Build and Test Presets","build",function(d)
        d:line(s.name.."   |   "..(s.generator or "Project default"),"IdeAccent")
        for _,k in ipairs({"build","test"}) do
            Pages.field(d,k,k=="build" and "Build preset" or "Test preset",choice[k]~="" and choice[k] or "IDE default",function()
                local names={""}
                for _,x in ipairs(s[k] or {}) do
                    if Recipes.find(s,k,x.name,selected) then table.insert(names,x.name) end
                end
                Pages.pick("Choose "..k.." preset",names,choice[k],function(n) choice[k]=n d.render() end,
                    function(n) return n=="" and "IDE default" or n end)
            end)
        end
        if #configs>0 then
            Pages.field(d,"cfg","Configuration",selected,function()
                Pages.pick("Configuration",configs,selected,function(v) selected=v choice.build="" choice.test="" d.render() end)
            end)
        else d:line("Configuration   "..(selected~="" and selected or "Choose after configure")) end
        d:gap()
        local recipe=Recipes.find(s,"build",choice.build,selected)
        local targets=recipe and recipe.targets
        d:line("Build scope","IdeAccent")
        if recipe then
            local label=type(targets)=="table" and table.concat(targets,", ") or targets or "generator default"
            d:option("scope",(choice.override and "( ) " or "(*) ").."Use preset targets: "..label,function() choice.override=false d.render() end)
            d:option("override",(choice.override and "(*) " or "( ) ").."Override with IDE target: "..(p.target or "all"),
                function() choice.override=true d.render() end)
        else d:line("Use IDE target: "..(p.target or "all")) end
        d:line("Run/debug needs the selected executable in the recipe or an explicit override.","IdeLabel")
        d:button("cancel","Back",function() d:close() end)
        d:button("ok","Use Selection",function()
            local ok,r=pcall(Recipes.choice,s,selected,choice)
            if ok then d:close(function() done(r) end) else Sheet.message("Preset unavailable",{tostring(r)}) end
        end,"IdePrimary")
    end)
end

local categories={"configure","build","test","other"}
local function title(k) return k:sub(1,1):upper()..k:sub(2) end
local function notice(root)
    local name="CMakeUserPresets.json"
    local function git(args)
        return vim.system(vim.list_extend({"git","--no-optional-locks","-c","core.fsmonitor=false"},args),
            {cwd=root,timeout=2000}):wait().code
    end
    if vim.fn.executable("git")==1 then
        if git({"ls-files","--error-unmatch","--",name})==0 then return "Already tracked by Git. Personal settings may be shared!" end
        if git({"check-ignore","--",name})==0 then return "Ignored by Git here. For your local setup." end
    end
    return "Personal files may be tracked. Consider adding the name to .gitignore."
end
M.notice=notice

function M.open(create)
    local ok,ctx=pcall(C.preset_context)
    if not ok then return Sheet.message("CMake Preset Manager",{"Open a CMake project first."}) end
    if not ctx.valid() then return Sheet.message("CMake Preset Manager",{"Finish the current operation before managing presets."}) end
    ctx.tab=vim.api.nvim_get_current_tabpage()
    local p=ctx.project
    local success,g=pcall(Plan.scan,p.root)
    if not success then
        local actions={}
        for _,share in ipairs({true,false}) do
            local file=Plan.path(p.root,share)
            if vim.uv.fs_lstat(file) then
                actions[#actions+1]={share and "Open Shared" or "Open Personal",function() Pages.openSource(file) end}
            end
        end
        return Pages.lines("Cannot Read Presets",{{"Invalid, unsafe or unsupported preset files.","IdeError"},p.root,
            "Check the schema, duplicate keys, links, includes and inheritance. No files changed."},actions)
    end
    local Editor=require("core.project.preset_editor")
    local roles=Plan.roles(p)
    local saved=type(create)=="table" and create.name and create or nil
    local tab,filter,active=1,"",nil
    if saved then
        tab=vim.fn.index(categories,saved.kind)+1
        active=not saved.remove and saved.kind.."/"..saved.name or nil
    end
    local show
    local function new()
        if tab~=4 then Editor.new(ctx,g,categories[tab],show) end
    end
    local function state(n)
        if n.values.hidden then return "Hidden template" end
        if not n.available then return "Unavailable" end
        if n.kind=="configure" and g.entries[n.values.name] and g.entries[n.values.name].problem then return "Invalid" end
        if roles[n.kind] and roles[n.kind][n.values.name] then
            if n.kind=="configure" and p.preset==n.values.name then return p.ready and not p.tree and p.settings.hash==g.hash and "Active / verified" or "Selected" end
            return "Selected"
        end
        return tab==4 and "Read only" or saved and saved.name==n.values.name and saved.kind==n.kind and "Saved" or "Available"
    end
    local function activate(n)
        if not ctx.valid() then return Sheet.message("Project changed",{"Reopen the manager when the project is idle."}) end
        local name,k=n.values.name,n.kind
        if k=="configure" then return launch(ctx,g,name) end
        local s=g.entries[p.preset]
        if not p.ready or p.tree or not s or not Recipes.find(s,k,name,p.configuration) then
            return Pages.lines("Preset Details - Unavailable",{"Configure its matching project and configuration first."},{},show)
        end
        local base=vim.deepcopy(Recipes.get(p,s,p.configuration) or {build=p.settings.buildPreset or "",test=p.settings.testPreset or ""})
        base[k]=name
        if k=="build" then base.override=false end
        local applied,why=pcall(function() Plan.check(g,ctx) ctx.choose(g,base) end)
        if not applied then return Pages.lines("Selection unavailable",{tostring(why)},{},M.open) end
        M.open()
    end
    local function change(d,delta)
        tab=(tab-1+delta)%4+1
        d.focus="tabs" filter="" active=nil d.render()
    end
    show=function()
        local selected
        local function act(d,action)
            local n=selected
            if not n then return end
            active=n.kind.."/"..n.values.name
            d:close(function()
                if tab==4 then action="details" end
                if action=="activate" and n.available and not n.values.hidden then return activate(n) end
                if action=="edit" and n.origin~="Included" then return Editor.edit(ctx,g,n,show) end
                if action=="clone" then return Editor.clone(ctx,g,n,show) end
                if action=="delete" then return Editor.delete(ctx,g,n,show) end
                Editor.details(ctx,g,n,show,state(n))
            end)
        end
        local function search(d)
            d.focus="search" d.render()
            Pages.input(d,filter,function(v) filter=v d.focus="search" end)
        end
        Pages.page("CMake Preset Manager",active or "tabs",function(d)
            local k=categories[tab]
            local labels={}
            for i,x in ipairs(categories) do labels[i]=i==tab and "["..title(x).."]" or title(x) end
            d.project=p.name or vim.fs.basename(p.root)
            if saved then
                local msg=(saved.remove and "Removed " or "Saved ")..saved.name..". "
                    ..(p.ready and "Active preset: "..p.preset or p.verification and "Verification needed." or "Not configured.")
                d:line(S.fit(msg,d.w-4),"IdeAccent")
            end
            d:option("tabs",table.concat(labels," / "),function() change(d,1) end,"IdeAccent")
            Pages.field(d,"search","/ Filter",filter=="" and "Type to search" or filter,function() search(d) end)
            d.text.search=function(c) Pages.input(d,c,function(v) filter=v end) end
            local options={}
            for _,kind in ipairs(k=="other" and {"package","workflow"} or {k}) do
                for _,n in pairs(g.sets[kind]) do
                    local label=n.values.name.." "..(n.values.displayName or "")
                    if label:lower():find(filter:lower(),1,true) then options[#options+1]=n end
                end
            end
            table.sort(options,function(a,b) return a.values.name<b.values.name end)
            selected=options[1]
            if not selected then
                d:line(filter~="" and "No matches." or "No CMake "..k.." presets found.")
                d:line("F4 local configuration remains available.","IdeLabel")
            else
                local w=math.max(9,d.w-37)
                for _,n in ipairs(options) do
                    local id=n.kind.."/"..n.values.name
                    if d.focus==id or active==id and not d.focus:find("/") then selected=n end
                end
                d:line(S.fit("Name",w,true).."    Origin      State","IdeLabel")
                for _,n in ipairs(options) do
                    local id=n.kind.."/"..n.values.name
                    local label=n.values.name..(n.values.displayName and " - "..n.values.displayName or "")
                    d:option(id,(n==selected and "* " or "  ")..S.fit(label,w,true).."  "..S.fit(n.origin,10,true).."  "..state(n),function()
                        selected=n act(d,"details")
                    end)
                end
                active=selected.kind.."/"..selected.values.name
            end
            if selected and #options>math.max(3,vim.o.lines-15) and not d.focus:find("/") then
                d.hint="Selected: "..selected.values.name.."  •  F1 Help"
            end
            if k=="other" then d:line("Read-only package and workflow definitions.","IdeWarn")
            elseif selected and selected.origin=="Included" then d:line("Included • use Clone to customize.","IdeLabel") end
            d:button("close","Close",function() d:close() end)
            if selected and k=="other" then
                d:button("details","Details",function() act(d,"details") end)
            elseif k~="other" then
                if selected then
                    d:button("clone","Clone",function() act(d,"clone") end)
                    d:button("edit","Edit",function() act(d,"edit") end,nil,selected.origin=="Included")
                    d:button("activate",k=="configure" and "Configure" or "Select",
                        function() act(d,"activate") end,nil,not selected.available or selected.values.hidden or state(selected)=="Invalid")
                end
                d:button("new",d.w<65 and "New…" or "New "..(k=="configure" and "Preset" or title(k)).."…",
                    function() d:close(new) end,"IdePrimary")
            end
        end,nil,function(d,bind)
            d.shortcuts={"Left / Right on the tab bar changes kind. / filters names.",
                "n or + New    e Edit    c Clone / Derive    Del Delete","Enter on a row opens details. Use the action button to activate."}
            for key,delta in pairs({["<Left>"]=-1,["<Right>"]=1}) do
                bind(key,"Category",function() if d.focus=="tabs" then change(d,delta) else Pages.move(d,delta) d.render() end end)
            end
            bind("/","Filter",function() search(d) end)
            for _,key in ipairs({"n","+"}) do bind(key,"New",function() if tab~=4 then d:close(new) end end) end
            for key,action in pairs({e="edit",c="clone",["<Del>"]="delete"}) do bind(key,action,function() act(d,action) end) end
        end)
    end
    if create==true then return new() end
    show()
end
return M
