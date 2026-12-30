-- F4 owns a draft. Only the explicit final action can hand it to the engine.
local M={}
local tools=require("core.project.compilers")
local P=require("core.project.presets")
local ui=require("core.project.dialog")
local view=require("core.project.compiler_view")
local api=vim.api

local function label(s)
    return s.label==s.name and s.name or s.label.." ("..s.name..")"
end

local function warning(s,compiler,done)
    local lines={{"Independent build and test configuration","IdeWarn"},"",
        {label(s).."  +  "..compiler,"IdeStrong"},"",
        "CMake keeps the configure preset. Direct builds and tests in this separate",
        "directory skip the following preset options.",""}
    for _,name in ipairs(s.bypass) do lines[#lines+1]={name,"IdeAccent"} end
    vim.list_extend(lines,{"",{"Target lists, parallelism, test filters and build/test environment may differ.","IdeLabel"},
        "",{"The IDE leaves original CMake files and the preset build directory intact.","IdeOk"},
        "Project CMake code can still have side effects.","",
        "Use Project default to keep the original build and test presets."})
    ui.review({title="Review compiler configuration",decision=true,lines=lines,
        actions={"Back","Use project default","Continue"},focus=1},done)
end

function M.open(p,catalog,done,advanced,back,initialChoice)
    require("core.project.compiler_identity").reconcile(p)
    local root,entries=p.root,catalog.entries
    local native=require("core.project.baseline").native(root)
    local options,drivers={},{}
    local choices={{value="default",label="Project default"}}
    local current=p.variant
    if current then
        local ok=pcall(function() tools.inspect(root,tools.restore(p,catalog)) end)
        if not ok then current=nil end
    end
    local selected="default"
    for _,pair in ipairs(tools.discover()) do
        local id=pair.cxx
        drivers[id]=pair
        choices[#choices+1]={value=id,label=pair.label}
        if current and current.family==pair.family and current.c==pair.c and current.cxx==pair.cxx then
            selected=id
        end
    end
    choices[#choices+1]={value="custom",label="Custom compiler / toolchain"}
    local custom=current and (current.family=="Custom" or current.family=="Toolchain")
    if custom then selected="custom" end
    for _,name in ipairs(catalog.names) do
        options[#options+1]={value=name,label=entries[name].label}
    end
    local localBuild=#options==0
    if localBuild then
        options[1]={value="Local",label="No preset (CMake defaults)"}
        entries.Local={name="Local",label=options[1].label,hash=catalog.hash,
            fixedEnvironment=vim.env.CC or vim.env.CXX,toolchain=vim.env.CMAKE_TOOLCHAIN_FILE}
    end
    local direct=p.tree and not p.variant and p.dir and p.preset and not entries[p.preset]
    if direct then
        local s={name=p.preset,label="Direct: "..p.preset,dir=p.dir,tree=true,direct=true,
            hash=p.settings and p.settings.hash,generator=p.cache and p.cache.CMAKE_GENERATOR,configuration=p.configuration}
        entries[p.preset]=s
        options[#options+1]={value=p.preset,label=s.label}
    end
    local initial=options[1].value
    for _,option in ipairs(options) do
        if not entries[option.value].problem then initial=option.value break end
    end
    if entries[p.preset] and not entries[p.preset].problem and (not p.variant or current) then initial=p.preset end
    if initialChoice and entries[initialChoice] then initial,selected=initialChoice,"default" end
    local form={context=p,title="Build Configuration",review=back~=nil,on_cancel=back,project=p.name,root=root,choices=choices,options=options,
        focus=#options>1 and "preset" or "compiler",fields={
            {name="preset",options=options,default=initial},{name="compiler",options=choices,default=selected},
            {name="mode",default=custom and current.file and "file" or "pair"},
            {name="c",default=custom and current.c or ""},{name="cxx",default=custom and current.cxx or ""},
            {name="file",default=custom and current.file or ""},{name="dir"}}}
    local function recipe(v)
        local choice={compiler=v.compiler,c="",cxx="",file=""}
        if v.compiler=="custom" then
            if v.mode=="file" then
                form.invalid="file"
                assert(v.file:sub(1,1)=="/","Enter an absolute toolchain file path.")
                choice.file=v.file
            else
                form.invalid="c"
                assert(v.c~="" or v.cxx~="","Enter an absolute C executable or C++ executable path.")
                for _,key in ipairs({"c","cxx"}) do
                    if v[key]~="" then
                        form.invalid=key
                        assert(v[key]:sub(1,1)=="/" and vim.fn.executable(v[key])==1 and not v[key]:find("[;%c]"),
                            "Enter an absolute "..(key=="c" and "C" or "C++").." executable path without flags.")
                        choice[key]=v[key]
                    end
                end
            end
        end
        local r=tools.choice(drivers[v.compiler],choice,root)
        if not localBuild then r.base=v.preset end
        return r
    end
    local function effective(v)
        local s=assert(entries[v.preset],"Select an available preset")
        if s.direct then return s,true end
        local sibling=tools.sibling(catalog,s,drivers[v.compiler],native)
        return sibling or s,not localBuild and (v.compiler=="default" or sibling~=nil)
    end
    function form.on_change(v,name)
        if name=="dir" then return end
        if name=="preset" then v.compiler="default" end
        local s,bound=effective(v)
        v.preset=s.name
        form.base,form.bound,form.label=s,bound,localBuild and s.label or label(s)
        form.manage=not back and "Manage Presets..." or nil
        if name=="preset" or name=="compiler" then form.pending=nil end
        form.requestC=drivers[v.compiler] and drivers[v.compiler].c
        form.request=drivers[v.compiler] and drivers[v.compiler].cxx or v.compiler=="custom" and (v.mode=="file" and v.file or v.cxx~="" and v.cxx or v.c)
        form.cfg,form.recipes=nil,nil
        if bound and not back then
            local R=require("core.project.preset_recipes")
            form.cfg=s.name==p.preset and p.configuration or s.configuration
            local r=form.pending or R.get(p,s,form.cfg)
            if r or #(s.build or {})+#(s.test or {})>0 then
                local function title(k) return not r and "Auto" or r[k]=="" and "IDE default" or r[k] end
                local build,test=title("build"),title("test")
                form.recipes=(build==test and build or "Build: "..build.."   Test: "..test).."   •   Target: "..R.scope(s,form.cfg,p.target,r)
            end
        end
        form.note=#options>1 and "[Choose preset >]" or localBuild and "" or "Only available preset"
        form.conflict=s.direct and v.compiler~="default" and "Use Other configurations for a new direct compiler." or s.problem or bound and not s.dir and "No preset directory. Use Other build configurations."
            or not bound and v.compiler~="default" and (s.compilerPath or s.cCompiler or s.fixedEnvironment or s.toolchain)
            and "Compiler or toolchain pinned. Use Project default or another preset." or nil
        form.warn=not bound and not form.conflict and #tools.associations(s)>0
        local ok,r=pcall(recipe,v)
        form.invalidCustom=v.compiler=="custom" and (not ok or form.conflict)
        local dir
        if not name and current and (selected~="default" or current.family=="Default" and localBuild) then
            dir=p.dir
        elseif bound then dir=s.dir
        elseif ok and not form.conflict then dir=tools.directory(root,s,r) end
        v.dir=dir and (vim.fs.relpath(root,dir) or dir) or ""
    end
    local submitted
    function form.validate(v)
        submitted=nil
        local s,bound=effective(v)
        assert(v.compiler=="default" or v.compiler=="custom" or drivers[v.compiler],"Compiler unavailable. Select a driver.")
        form.invalid="compiler"
        if form.conflict then error(form.conflict,0) end
        if s.direct then
            local tree=require("core.project.configuration").tree(root,s.dir,s.name)
            assert(not p.cache or p.cache.digest==tree.hash,"Cache changed. Use Other configurations.")
            submitted=tree
            submitted.draft=tools.inspect(root,tree)
            return
        end
        if bound then
            assert(s.dir==P.path(root,v.dir),"Use the original preset directory.")
            if drivers[v.compiler] then
                assert(require("core.project.baseline").native(root),"Native declarations changed. Reopen F4.")
            end
            s=vim.deepcopy(s)
            s.pendingRecipe=form.pending
            if s.pendingRecipe then s.selected=s.pendingRecipe.configuration end
            s.nativeSwitch=drivers[v.compiler]~=nil
        else
            local r=recipe(v)
            form.invalid="dir"
            s=tools.variant(root,catalog,s,r,P.path(root,v.dir))
        end
        if v.compiler=="custom" and v.mode=="pair" then
            s.chosen=require("core.project.compiler_identity").selection(v.c,v.cxx)
        end
        s.draft=tools.inspect(root,s)
        submitted=s
    end
    function form.on_submit(v,finish,reset)
        local s=submitted
        submitted=nil
        if not s then return end
        local used=false
        local function decide(action)
            if used then return end
            used=true
            if action~="Continue" then
                if reset then reset(action=="Use project default") end
                return
            end
            if finish then return finish(s) end
            tools.accept(root,s)
            done(s)
        end
        if s.bypass and #s.bypass>0 then
            local pair=drivers[v.compiler]
            warning(s,pair and pair.label or s.variant.family,decide)
        else decide("Continue") end
    end
    function form.present(d,valid,close,edit)
        local v=d.values
        local render,change,click
        local function fail(msg)
            d.error=tostring(msg):gsub("^.-%.lua:%d+: ","")
            d.focus=form.invalid or d.focus
            render()
        end
        local function move(delta)
            local fields=d.order
            for i,name in ipairs(fields) do
                if name==d.focus then d.focus=fields[(i-1+delta)%#fields+1] break end
            end
            render()
        end
        local function submit()
            if not valid() then return end
            local draft=vim.deepcopy(v)
            local ok,err=pcall(form.validate,draft)
            if not ok then return fail(err) end
            form.on_submit(draft,function(s)
                if not valid() or not vim.deep_equal(v,draft) then return end
                local accepted,msg=pcall(tools.accept,root,s)
                if not accepted then return fail(msg) end
                close(d,true)
                done(s)
            end,function(default)
                if not valid() then return end
                if default then v.compiler="default" d.focus="compiler" change("compiler") end
            end)
        end
        local function manage(create)
            if not valid() or not form.manage then return end
            close(d,true)
            require("core.project.preset_manager").open(create==true)
        end
        local function associations()
            if not form.bound then return end
            require("core.project.preset_manager").associations(p,form.base,form.cfg,form.pending,function(r)
                if not valid() then return end
                form.pending=r
                local dir=v.dir
                change("recipes")
                v.dir=dir
                render()
            end)
        end
        local function pick()
            if #options==1 then return end
            local names=vim.tbl_map(function(o) return o.value end,options)
            vim.ui.select(names,{prompt="Choose CMake Preset",draft=true,manager=form.manage,active=v.preset,
                format_item=function(id) return entries[id].label end,
                detail=function(id) return entries[id].label~=id and id or "" end},function(id,action)
                if action=="manage" then return manage() end
                if not valid() then return end
                d.focus="preset"
                if id and id~=v.preset then v.preset=id change("preset") else render() end
            end)
        end
        local pages=require("core.project.preset_pages")
        local cmake=require("core.cmake")
        local function chooser()
            local _,active,same=view.scope(d)
            local once,paths={},{}
            -- Consent is only for the displayed invocations of the verified
            -- active configuration. Never take a command from a cache row.
            if same and active then
                for _,lang in ipairs({"C","CXX"}) do
                    local driver=active[lang]
                    local path=driver and driver.path
                    if path and not driver.args and driver.requested==path and not once[path]
                        and not path:find("%c") and vim.fn.strtrans(path)==path then
                        once[path]=require("core.project.compiler_identity").stamp(path)
                        if once[path] then paths[#paths+1]=path end
                    end
                end
            end
            pages.page("Compiler",v.compiler,function(w)
                for _,o in ipairs(choices) do
                    local label=o.value=="default" and not localBuild and "Preset default" or o.label
                    local driver=active and (active.CXX or active.C)
                    if driver and driver.version and driver.path==o.value then label=driver.label.."   "..driver.path end
                    w:option(o.value,(o.value==v.compiler and "(*) " or "( ) ")..label,function()
                        w:close(function()
                            if valid() and o.value~=v.compiler then v.compiler=o.value change("compiler") end
                        end)
                    end)
                end
                w:button("back","Cancel",function() w:close() end)
                for _,path in ipairs(paths) do w:detail("Refresh runs",path.." --version","IdeWarn") end
                w:button("refresh","Refresh",function()
                    if d.closed or not api.nvim_win_is_valid(d.win) or not api.nvim_win_call(d.win,valid) then return end
                    local pairs=require("core.project.preset_options").drivers(true)
                    if same and active then cmake.refresh_compiler(active,next(once) and once or nil) end
                    while #choices>2 do table.remove(choices,2) end
                    drivers={}
                    for _,pair in ipairs(pairs) do
                        drivers[pair.cxx]=pair
                        table.insert(choices,#choices,{value=pair.cxx,label=pair.label})
                    end
                    w.render()
                end)
            end)
        end
        local function browse(name)
            if name~="dir" and name~="c" and name~="cxx" and name~="file" then return end
            d.focus=name
            require("core.project.browser").choose(root,v[name],name=="dir" and "directory" or name=="file" and "file" or "compiler",
                function(file) if valid() then v[name]=file change(name) end end)
        end
        local function output()
            local ctx=view.scope(d)
            api.nvim_win_set_config(d.win,{hide=true})
            api.nvim_set_current_win(d.origin)
            require("core.configure_output").open(ctx,false,function()
                if d.closed or not api.nvim_win_is_valid(d.win) then return end
                api.nvim_win_set_config(d.win,{hide=false})
                api.nvim_set_current_win(d.win)
                if valid() then render() else close(d) end
            end)
        end
        local function fresh()
            local _,_,same=view.scope(d)
            if not same then return pages.lines("Fresh Unavailable",{"Apply and verify this configuration first. Use ordinary Configure."}) end
            cmake.reconfigure_fresh(p,function()
                if valid() and select(3,view.scope(d)) then close(d,true) return true end
            end)
        end
        local function enter()
            if not valid() then return end
            local name=d.focus
            if name=="manage" or name=="new" then return manage(name=="new") end
            if name=="recipes" then
                if form.bound and not form.base.direct then return associations() end
                return pages.lines("Build & Test",{"Independent tree: direct build and test.","Target: "..(p.target or "all")})
            end
            if name=="output" then return output() end
            if name=="fresh" then return fresh() end
            if name=="preset" then return pick() end
            if name=="compiler" then return chooser() end
            if name=="submit" then return submit() end
            if name=="cancel" then return close(d) end
            if name=="advanced" then
                return advanced(function() if valid() then close(d,true) return true end end)
            end
            if name=="mode" then v.mode=v.mode=="pair" and "file" or "pair" return change(name) end
            d.editing=true
            render()
            edit(d,d.row,0,1,v[name],function(text,delta)
                d.editing=nil
                if not valid() then return end
                if text then
                    v[name]=text
                    change(name)
                    local ok,err=pcall(function()
                        if name=="dir" then form.validate(v) submitted=nil
                        elseif name=="file" then recipe(v)
                        else
                            assert(text:sub(1,1)=="/" and vim.fn.executable(text)==1 and not text:find("[;%c]"),
                                "Enter an absolute executable path without flags.")
                        end
                    end)
                    if not ok then form.invalid=name return fail(err) end
                end
                move(type(delta)=="number" and delta or 0)
            end,nil,nil,{click=function(m) if not d.error then click(m) end end})
        end
        render=function()
            if not d.closed and api.nvim_win_is_valid(d.win) then view.draw(d) end
        end
        change=function(name)
            d.error=nil
            form.on_change(v,name)
            render()
        end
        click=function(m)
            if not valid() or m.winid~=d.win then return end
            for _,hit in ipairs(d.hits[m.line] or {}) do
                if m.wincol>=hit[1] and m.wincol<=hit[2] then
                    if hit[3]=="fixed" then return end
                    if hit[3]=="details" then return view.details(d) end
                    if hit[3]:match("^browse") then return browse(hit[3]:sub(7)) end
                    d.focus=hit[3]
                    if hit[4] then v.compiler=hit[4] return change("compiler") end
                    render()
                    return enter()
                end
            end
        end
        local function bind(k,fn)
            vim.keymap.set("n",k,function() if valid() then fn() end end,{buffer=d.buf,silent=true,nowait=true})
        end
        for _,k in ipairs({"<CR>","<Space>"}) do bind(k,enter) end
        for _,k in ipairs({"<Esc>","<C-c>","q","<C-q>"}) do
            vim.keymap.set("n",k,function()
                if not d.closed and api.nvim_get_current_win()==d.win then close(d) end
            end,{buffer=d.buf,silent=true,nowait=true})
        end
        bind("<C-s>",submit)
        bind("m",manage)
        bind("n",function() manage(true) end)
        for k,id in pairs({b="recipes",o="output",r="fresh"}) do
            bind(k,function()
                if not form.manage then return end
                if id=="output" then return output() end
                if id=="fresh" then return fresh() end
                d.focus=id render() enter()
            end)
        end
        bind("<F3>",function() browse(d.focus) end)
        bind("<Tab>",function() move(1) end)
        bind("<S-Tab>",function() move(-1) end)
        bind("<LeftMouse>",function() click(vim.fn.getmousepos()) end)
        bind("?",function() view.details(d) end)
        for k,delta in pairs({["<Down>"]=1,["<Up>"]=-1,["<ScrollWheelUp>"]=-1,["<ScrollWheelDown>"]=1}) do
            bind(k,function()
                if d.focus~="compiler" then return move(delta) end
                for i,item in ipairs(choices) do
                    if item.value==v.compiler then
                        v.compiler=choices[(i-1+delta)%#choices+1].value
                        return change("compiler")
                    end
                end
            end)
        end
        api.nvim_create_autocmd("VimResized",{buffer=d.buf,callback=render})
        change()
        form.original=vim.deepcopy(v)
    end
    return ui.open(form)
end
return M
