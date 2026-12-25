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

function M.open(p,catalog,done,advanced,back)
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
    local initial=options[1].value
    for _,option in ipairs(options) do
        if not entries[option.value].problem then initial=option.value break end
    end
    if entries[p.preset] and not entries[p.preset].problem and (not p.variant or current) then initial=p.preset end
    local form={title="Build Configuration",review=back~=nil,on_cancel=back,project=p.name,root=root,choices=choices,options=options,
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
                for _,key in ipairs({"c","cxx"}) do
                    form.invalid=key
                    assert(v[key]:sub(1,1)=="/" and vim.fn.executable(v[key])==1 and not v[key]:find("[;%c]"),
                        "Enter an absolute "..(key=="c" and "C" or "C++").." executable path without flags.")
                    choice[key]=v[key]
                end
            end
        end
        local r=tools.choice(drivers[v.compiler],choice,root)
        if not localBuild then r.base=v.preset end
        return r
    end
    local function effective(v)
        local s=assert(entries[v.preset],"Select an available preset")
        local sibling=tools.sibling(catalog,s,drivers[v.compiler],native)
        return sibling or s,not localBuild and (v.compiler=="default" or sibling~=nil)
    end
    function form.on_change(v,name)
        if name=="dir" then return end
        if name=="preset" then v.compiler="default" end
        local s,bound=effective(v)
        v.preset=s.name
        form.base,form.bound,form.label=s,bound,localBuild and s.label or label(s)
        form.note=#options>1 and "[Choose preset >]" or localBuild and "" or "Only available preset"
        form.conflict=s.problem or bound and not s.dir and "No preset directory. Use Other build configurations."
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
        form.invalid="compiler"
        if form.conflict then error(form.conflict,0) end
        if bound then
            assert(s.dir==P.path(root,v.dir),"Use the original preset directory.")
            if drivers[v.compiler] then
                assert(require("core.project.baseline").native(root),"Native declarations changed. Reopen F4.")
            end
            s=vim.deepcopy(s)
            s.nativeSwitch=drivers[v.compiler]~=nil
        else
            local r=recipe(v)
            form.invalid="dir"
            s=tools.variant(root,catalog,s,r,P.path(root,v.dir))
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
        local function pick()
            if #options==1 then return end
            vim.ui.select(catalog.names,{prompt="Choose CMake Preset",draft=true,active=v.preset,
                format_item=function(id) return entries[id].label end,
                detail=function(id) return entries[id].label~=id and id or "" end},function(id)
                if not valid() then return end
                d.focus="preset"
                if id and id~=v.preset then v.preset=id change("preset") else render() end
            end)
        end
        local function enter()
            if not valid() then return end
            local name=d.focus
            if name=="preset" then return pick() end
            if name=="compiler" then return end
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
    end
    return ui.open(form)
end
return M
