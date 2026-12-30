local M={}
local config=require("core.project.configuration")
local P=require("core.project.presets")
local ui=require("core.project.dialog")
local uv=vim.uv
local function warn(err) ui.notify(tostring(err),vim.log.levels.WARN) end

local function create(p,done,review,back)
    local options={{label="Use CMake default",value=""}}
    local ok,generators=pcall(P.generators,p.root)
    if not ok then return warn(generators) end
    local tools={Ninja="ninja",["Ninja Multi-Config"]="ninja",["Unix Makefiles"]="make",
        FASTBuild="fbuild",["Watcom WMake"]="wmake",["Green Hills MULTI"]="gbuild"}
    for _,g in ipairs(generators) do
        local tool=tools[g.name]
        local label=g.name
        if tool and vim.fn.executable(tool)==0 then label=label.."  ("..tool.." missing)" end
        table.insert(options,{label=label,value=g.name})
    end
    local function spec(v)
        local dir=P.path(p.root,v.dir)
        config.check_path(dir)
        assert(v.name~="" and not v.name:find("%c"),"Enter a configuration name")
        local args={}
        if v.generator~="" then vim.list_extend(args,{"-G",v.generator}) end
        local multi=(v.generator~="" and v.generator or vim.env.CMAKE_GENERATOR)=="Ninja Multi-Config"
        if v.config~="" and not multi then table.insert(args,"-DCMAKE_BUILD_TYPE="..v.config) end
        assert(v.compiler=="" or v.toolchain=="","Use a compiler or a toolchain file, not both")
        if v.compiler~="" then table.insert(args,"-DCMAKE_CXX_COMPILER="..v.compiler) end
        if v.toolchain~="" then table.insert(args,"-DCMAKE_TOOLCHAIN_FILE="..P.path(p.root,v.toolchain)) end
        for var in v.vars:gmatch("[^,]+") do
            var=vim.trim(var)
            assert(var:match("^[%w_]+[:%w_]*="),"Enter NAME=value pairs separated by commas")
            table.insert(args,"-D"..var)
        end
        return {name=v.name,label=v.name,new=true,tree=true,dir=dir,args=args,chosen=require("core.project.compiler_identity").selection(v.compiler),
            generator=v.generator~="" and v.generator or nil,compilerPath=v.compiler~="" and v.compiler or nil,
            toolchain=v.toolchain~="" and P.path(p.root,v.toolchain) or nil,
            selected=multi and v.config~="" and v.config or nil}
    end
    ui.open({title="Create Build Configuration",on_cancel=back,subtitle=p.name.."   •   "..p.root,
        summary={"Separate build tree. CMake and preset files stay unchanged.","Blank options use CMake defaults."},
        fields={{type="input",name="name",label="Name",default="Local",required=true},
            {type="directory",name="dir",label="Build directory",default=p.root.."/out/ide",required=true},
            {type="select",name="generator",label="Generator",prompt="Select CMake Generator",options=options},
            {type="input",name="config",label="Configuration"},
            {type="input",name="compiler",label="C++ compiler"},
            {type="input",name="toolchain",label="Toolchain file"},
            {type="input",name="vars",label="Cache variables (A=1,B=2)"}},
        validate=function(v) spec(v) end,submit_label=review and "Review Configuration" or "Configure Project",
        on_submit=function(v) done(spec(v)) end})
end

function M.paths(p,done,review,reason,leave,back)
    local choices,trees={},{}
    local function try(dir)
        if trees[dir] or not uv.fs_lstat(dir.."/CMakeCache.txt") then return end
        local ok,s=pcall(config.tree,p.root,dir)
        if not ok then return end
        trees[dir]=s
        table.insert(choices,{dir,s.generator.."   "..(s.configuration or "Choose configuration")})
    end
    if p.dir then try(p.dir) end
    for _,base in ipairs({p.root,p.root.."/out",p.root.."/build"}) do
        if uv.fs_realpath(base)==base then
            local scan=uv.fs_scandir(base)
            if scan then for _=1,128 do
                local name,kind=uv.fs_scandir_next(scan)
                if not name then break end
                if kind=="directory" then try(base.."/"..name) end
            end end
        end
    end
    local found=#choices>0
    table.insert(choices,{"Create a build configuration","Use CMake directly. Keep existing files."})
    table.insert(choices,{"Browse for an existing build directory"})
    if reason then table.insert(choices,{"View preset errors"}) end
    if not review and not leave then table.insert(choices,{"Manage Presets..."}) end
    table.insert(choices,{review and "Open without conversion" or "Cancel"})
    local function attach(dir)
        local ok,s=pcall(config.tree,p.root,dir)
        if not ok then return warn(s) end
        s.attach=true
        done(s)
    end
    ui.review({title=found and "Select Build Configuration" or "Configure Existing CMake Project",
        project=p.name,root=p.root,lines={{reason and vim.fn.strcharpart(tostring(reason):gsub("^.-%.lua:%d+: ",""),0,124)
            or found and "Existing build directories" or "No available configure presets. Choose how to configure.","IdeWarn"},""},
        choices=choices},function(action,i)
        if not action then if back and not leave then back() end return end
        local c=choices[i][1]
        if c=="Cancel" or leave and not leave() then return end
        if c=="Open without conversion" then if back then back() end return end
        if c=="Manage Presets..." then return require("core.project.preset_manager").open() end
        if trees[c] then return attach(c) end
        if c:match("^Create") then return create(p,done,review,back) end
        if c:match("^Browse") then return require("core.project.browser").open({start=p.root,readonly=true,on_select=attach,on_cancel=back}) end
        if c=="View preset errors" then
            ui.review({title="Preset Errors",lines=vim.split(reason,"\n"),actions={"Back"}},function() M.paths(p,done,review,reason,nil,back) end)
        end
    end)
end

function M.choose(p,done,review,compiler)
    local ok,c=pcall(config.catalog,p.root)
    if compiler and ok and not c.reason then
        return require("core.project.compiler_dialog").open(p,c,done,function(leave) M.paths(p,done,nil,nil,leave) end,nil,type(compiler)=="string" and compiler or nil)
    end
    if not ok or #c.names==0 then return M.paths(p,done,review,not ok and tostring(c) or c.reason) end
    local delivered=false
    vim.ui.select(c.names,{prompt="Select CMake Preset",active=p.preset,subtitle=p.name,
        action=review and "Select" or "Configure",format_item=function(id) return c.entries[id].label end,
        detail=function(id) return c.entries[id].label~=id and id or "" end,
        preview=function(id)
            local s=c.entries[id]
            return table.concat({s.generator or "CMake default",s.configuration or "Project default",
                s.compilerPath or "Default compiler"},"   •   "),s.dir or s.problem or "Build directory unavailable"
        end},function(id)
        if delivered or not id then return end
        delivered=true
        local s=c.entries[id]
        if not s then return warn("Unknown preset") end
        if not s.dir then return M.paths(p,done,review,s.problem or "No preset build directory") end
        done(s)
    end)
end

function M.configurations(s,result,active,done)
    local names={}
    for _,g in ipairs(result.configurations) do names[#names+1]=g.name end
    vim.ui.select(names,{prompt="Select Build Configuration",subtitle=s.name.." / "..result.generator.name,
        preview=function() return s.dir,"Build, test, run and debug use this configuration." end,
        active=active,action="Activate"},done)
end

function M.cross(p)
    ui.review({title="Run Target Unavailable",project=p.name,
        lines={{"Cross-compiled target","IdeWarn"},"No host emulator or remote debugger is configured.",
            "Build remains available.",p.settings.generator.." / "..p.configuration,p.dir},
        actions={"Close","Choose configuration"}},function(a)
        if a=="Choose configuration" then require("core.cmake").select_preset() end
    end)
end
return M
