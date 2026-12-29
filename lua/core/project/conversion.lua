-- Presentation for ProjectAdopt entered from a tree destination. Only the
-- integration engine may execute CMake or publish conversion metadata.
local M={}
local sheet=require("core.project.sheet")
local B=require("core.project.baseline")
local J=require("core.project.journal")
local C=require("core.project.configuration")
local UI=require("core.project.dialog")
local function message(e)
    if type(e)=="table" then return e.message or e.code or "Verification unavailable." end
    return (tostring(e):gsub("^.-%.lua:%d+: ",""))
end

local function result(c,v,s,status,reason,prior)
    local _,_,code=vim.uv.fs_lstat(c.root.."/.project.json")
    local exists=code~="ENOENT"
    local committed=v.journal and v.journal.committed
    local checked,pending=pcall(J.pending,c.root)
    local recovery=not checked or pending
    local success=false
    if status=="completed" and committed and not recovery then
        local ok,after=pcall(B.inspect,c.root)
        success=ok and after.external and after.base and after.base.name==s.name and after.base.dir==s.dir
        if not success then reason=ok and "Check the saved baseline with ProjectSync." or after end
    end
    local engine=require("core.cmake")
    local ctx=engine.project_context()
    if ctx and ctx.root==c.root and ctx.epoch==v.operation then
        local state
        if committed and not success or recovery then state="Verification needed"
        elseif not success then state=status=="cancelled" and "Cancelled" or "Failed" end
        engine.review_result(c.root,v.operation,state,reason)
    end
    local output={message(reason or "No additional diagnostics.")}
    local list=vim.fn.getqflist({id=0,items=0})
    if list.id~=prior then
        for i,item in ipairs(list.items) do
            if i>500 then output[#output+1]="See the quickfix list for remaining output." break end
            if item.text~="" then output[#output+1]=item.text end
        end
    end
    local function show()
        local actions={}
        local function add(title,run) actions[#actions+1]={title,run} end
        if not recovery then add("Return to Add Project Item",c.back) end
        if success then
            add("Review CMake Targets...",function() c.again(true) end)
        else
            add("View configure output",function()
                sheet.open({title="Conversion details",focus="back",cancel=show,draw=function(d)
                    for _,line in ipairs(output) do d:line(line) end
                    d:button("back","Back",function() d:close(show) end)
                    d.hint="Up/Down Scroll   Enter / Esc Back"
                end})
            end)
            if recovery then add("Inspect Project Recovery",function() vim.cmd.ProjectRecover() end)
            elseif not exists and not committed then
                add("Choose another configuration",function() c.again("choose") end)
            else add("Review synchronization",function() require("core.project.integration").open() end) end
        end
        sheet.open({title=success and "Project Integration Complete" or "CMake Conversion Not Completed",
            width=84,focus=1,move=function(d,delta) d.focus=(d.focus-1+delta)%#actions+1 end,draw=function(d)
                if success then
                    d:line("IDE project metadata enabled.","IdeOk")
                    d:gap() d:line(v.name.."   |   Configuration verified: "..s.name,"IdeAccent")
                    d:gap() d:line("Target ownership","IdeLabel")
                    d:line("Existing CMake targets remain externally managed.","IdeWarn")
                    d:gap() d:line("You can now use IDE synchronization. Creating files is available.")
                    d:gap() d:line("No existing CMake registration was taken over.","IdeLabel")
                    d:gap() d:line("Choose what to do next","IdeAccent")
                else
                    d:line("!  "..(committed and "Conversion needs verification." or "Configuration did not complete."),"IdeError")
                    d:gap()
                    if recovery then
                        if committed then d:line("Metadata written. Commit verification incomplete.","IdeWarn") end
                        d:line("Recovery required. Preserve the files and inspect ProjectRecover.","IdeWarn")
                    elseif committed then d:line("IDE metadata committed. Verify the project before editing.","IdeWarn")
                    elseif exists then d:line("Check existing metadata and permissions before continuing.","IdeWarn")
                    else d:line("No IDE metadata was committed.","IdeLabel") end
                    d:gap() d:line("Build configuration: "..s.name,"IdeAccent")
                    d:gap() d:line(output[1])
                    d:gap()
                    if not recovery then d:line("Creating ordinary files is still available.","IdeOk") end
                end
                d:gap()
                for i,row in ipairs(actions) do
                    d:line(row[1],"IdeStrong",d.focus==i)
                    d:control(i,function() d:close(function() c.origin() row[2]() end) end)
                end
                d.hint="Up/Down Move   Enter Select   Esc Close"
            end})
    end
    show()
end

function M.open(c,v,initial,choose_first,run)
    local intro,review,choose
    local function failure(s,why)
        result(c,v,s or {name="Unavailable"},"failed",why,vim.fn.getqflist({id=0}).id)
    end
    local function confirm(s)
        local prior=vim.fn.getqflist({id=0}).id
        local flow={}
        function flow.guard() c.origin() c.unchanged() end
        function flow.finish(status,reason)
            if flow.finished then return end
            flow.finished=true
            result(c,v,s,status,reason,prior)
        end
        local ok,err=pcall(function()
            c.check()
            B.recheck(v)
            run(s,flow)
        end)
        if not ok then flow.finish("failed",err) end
    end
    choose=function()
        local ok,err=pcall(function()
            c.check()
            local p={root=c.root,name=v.name,preset=c.ctx.preset,dir=c.ctx.dir}
            p.variant=initial and initial.variant
            local available,catalog=pcall(C.catalog,c.root)
            if not available or catalog.reason then
                local reason=available and catalog.reason or message(catalog)
                return require("core.project.build_setup").paths(p,review,true,reason,nil,intro)
            end
            require("core.project.compiler_dialog").open(p,catalog,review,function(leave)
                require("core.project.build_setup").paths(p,review,true,nil,leave,intro)
            end,intro)
        end)
        if not ok then failure(nil,err) end
    end
    review=function(s)
        if not s or not s.dir or s.problem then return choose() end
        local variant=s.variant or {}
        local generator=s.generator
        local driver=variant.cxx or s.compilerPath
        local toolchain=variant.file or s.toolchain
        local safe,why=pcall(C.check_path,s.dir)
        if not safe then return failure(s,why) end
        if vim.uv.fs_lstat(s.dir.."/CMakeCache.txt") then
            local ok,cache=pcall(C.cache,c.root,s.dir)
            if not ok then return failure(s,cache) end
            if cache then
                driver=driver or cache.CMAKE_CXX_COMPILER
                generator=generator or cache.CMAKE_GENERATOR
                toolchain=toolchain or cache.CMAKE_TOOLCHAIN_FILE
            end
        end
        sheet.open({title="Review CMake Conversion",width=84,focus="back",cancel=intro,draw=function(d)
            d:line("Build configuration","IdeAccent") d:gap()
            d:line((s.tree and not variant.base and "Build tree      " or "Preset          ")..s.name)
            d:line("Compiler        "..(driver or "Project default"))
            if toolchain then d:line("Toolchain       "..toolchain) end
            d:line("Generator       "..(generator or "CMake default"))
            if s.selected or s.configuration then d:line("Configuration   "..(s.selected or s.configuration)) end
            local relative=vim.fs.relpath(c.root,s.dir)
            d:line("Build output    "..(relative and vim.fs.basename(c.root).."/"..relative.."/" or s.dir))
            d:gap() d:line("[ Choose configuration > ]","IdeAccent",d.focus=="choose")
            d:control("choose",function() d:close(choose) end)
            d:gap() d:line("Changes to the project","IdeAccent")
            d:line(".project.json   Create verified IDE metadata","IdeOk")
            d:line("Private state   Save verified baseline for synchronization","IdeLabel")
            d:line("CMake files and existing source bytes remain unchanged.","IdeOk")
            d:gap() d:line("Configure may execute the project's own CMake commands.","IdeWarn")
            d:button("back","Back",function() d:close(intro) end)
            d:button("convert","Convert Project",function() d:close(function() confirm(s) end) end,"IdePrimary")
            d.hint="Tab Move   Enter Activate   Esc Back"
        end})
    end
    intro=function()
        sheet.open({title="Convert CMake Project",width=80,focus="back",cancel=c.back,draw=function(d)
            d:line(v.name.."  |  Existing CMake project","IdeAccent")
            d:gap() d:line("Enable IDE project metadata and synchronization.")
            d:gap() d:line("The original CMake files and existing sources stay unchanged.","IdeOk")
            d:gap() d:line("CMake target ownership is separate.","IdeWarn")
            d:line("Existing targets may remain controlled by CMake. Review supported target-management actions after conversion.")
            d:gap() d:line("You can still create files without conversion.","IdeLabel")
            d:button("back","Cancel",function() d:close(c.back) end)
            d:button("review","Review Configuration",function()
                d:close(function() review(initial) end)
            end,"IdePrimary")
            d.hint="Tab Move   Enter Activate   Esc Back"
        end})
    end
    if choose_first then choose() else intro() end
end
return M
