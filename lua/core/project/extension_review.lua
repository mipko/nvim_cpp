-- The UI consumes a prepared extension ticket. It never reads a replacement
-- for a reviewed file, runs a probe itself or grants ownership.
local M={}
local api=vim.api
local sheet=require("core.project.sheet")
local ui=require("core.project.dialog")
local A=require("core.project.adoption")
local engine=require("core.cmake")
local E=require("core.execution")

local function escaped(line)
    -- A literal backslash is doubled, so escaped controls and real text
    -- remain distinguishable. In ASCII mode preserve Unicode as byte escapes.
    local pattern=vim.g.cpp_ascii and "[%c\\\128-\255]" or "[%c\\]"
    return (line:gsub(pattern,function(c)
        if c=="\\" then return "\\\\" end
        return ("\\x%02X"):format(c:byte())
    end))
end

-- Split once per file, not once per scroll event. Each record corresponds
-- to one physical line. Byte counts distinguish even an empty file from LF.
function M.contents(edit,full)
    local rows={}
    local function add(s,hl) rows[#rows+1]={s,hl} end
    local function body(bytes,prefix,style)
        local first=1
        while first<=#bytes do
            local last=bytes:find("\n",first,true)
            local s=bytes:sub(first,last and last-1 or -1)
            local hl=style
            if not prefix then
                local sign=s:sub(1,1)
                hl=sign=="+" and "IdeOk" or sign=="-" and "IdeError" or sign=="@" and "IdeAccent" or nil
            end
            add((prefix or "")..escaped(s),hl)
            if not last then break end
            first=last+1
        end
    end
    local function raw(label,bytes,sign,style)
        add(label.." ("..#bytes.." bytes)","IdeLabel")
        body(bytes,sign,style)
        add("Final newline: "..(bytes:sub(-1)=="\n" and "present" or "absent"),"IdeLabel")
    end
    if edit.original and not full then
        add("--- "..edit.path,"IdeLabel")
        add("+++ "..edit.path.." (planned)","IdeLabel")
        body(vim.text.diff(edit.original,edit.content,{result_type="unified",ctxlen=3}))
    else
        if edit.original then raw("Original",edit.original,"-","IdeError") end
        raw("Complete proposed contents",edit.content,"+","IdeOk")
    end
    return rows
end

local function verb(e)
    if not e.original then return "CREATE" end
    return e.original==e.content and "PRESERVE" or "MODIFY"
end

local function result(p,again,status,reason,metrics)
    local tab=api.nvim_get_current_tabpage()
    local committed=status:match("^committed")~=nil
    local ok=status=="committed_review_required"
    local stale=status=="preconditions_changed" or status=="stale" or status=="retry_failed"
    local cancelled=status=="cancelled" or status=="denied"
    local checked,pending=pcall(require("core.project.journal").pending,p.root)
    local uncertain=not checked or pending or status=="rollback_incomplete"
    local rolled=not uncertain and (status=="probe_failed" or status=="source_failed")
    local ctx=engine.project_context()
    local state=uncertain and "Verification needed" or ok and "Review needed"
        or committed and "Verification needed" or cancelled and "Cancelled" or "Failed"
    if metrics and metrics.epoch and (uncertain or not stale) then engine.review_result(p.root,metrics.epoch,state,reason) end
    local title,lines,actions
    if uncertain then
        title="Project Recovery Required"
        lines={{committed and "Changes were committed. Verification incomplete." or "Could not confirm rollback.","IdeError"},
            {"Preserve the project and inspect the recovery journal.","IdeWarn"}}
        actions={{"Inspect Project Recovery",vim.cmd.ProjectRecover}}
    elseif ok then
        title="Managed Target Added"
        lines={{"Reviewed changes committed","IdeOk"},{"Verified configuration: "..p.preset},{"New executable: "..p.model.main_target,"IdeAccent"},
            {"Existing targets remain external."},{"! Declaration approval still required","IdeWarn"},
            {"Managed editing is not authorized. Review generated declarations separately."}}
        actions={{"Review Declarations...",vim.cmd.ProjectReviewDeclarations}}
    elseif committed then
        title="Changes Committed - Review Required"
        lines={{"Changes were committed. Verification incomplete.","IdeWarn"},
            {"Managed editing remains blocked. Check the configuration and declarations before continuing."}}
        actions={{"Review Project / Recover...",vim.cmd.ProjectSync}}
    elseif stale then
        local verified,why=engine.verify_review(p.root,p.identity,p.preset)
        if verified then
            title="Review No Longer Current"
            lines={{"The proposed changes are no longer current.","IdeWarn"},{"No planned changes were applied."},
                {"Your current configuration remains verified.","IdeOk"},{"Review the proposed changes again."}}
            actions={{"Review Again",function() again(true) end}}
        elseif verified==false then
            title="Project Verification Required"
            lines={{status=="retry_failed" and "Configuration could not be verified." or "Project configuration or files have changed.","IdeWarn"},
                {"No planned changes were applied."},{"Verify the configuration before reviewing changes."}}
            reason=reason and reason~=why and (why.."\n"..reason) or why
            local inspected,issue=A.inspect(p.root,p.preset)
            local function retry()
                local current=engine.project_context()
                local v,err=A.inspect(p.root,p.preset)
                if not current or current.preset~=p.preset or current.busy or current.tree or current.variant
                    or not v or v.identity~=p.identity or not v.configure then
                    return ui.notify(err or "Project changed. Check the selection in F4.")
                end
                if inspected.listStamp~=v.listStamp or inspected.presetStamp~=v.presetStamp then
                    return ui.notify("Files changed again. Check the configuration in F4.")
                end
                local manager=package.loaded["core.project"] or require("core.project.init")
                local allowed,problem=manager.mutation_ready()
                if not allowed then return ui.notify(problem) end
                local epoch=current.epoch
                engine.refresh_project(p.root,p.preset,nil,nil,function(outcome,detail)
                    if api.nvim_get_current_tabpage()~=tab or E.root()~=p.root or E.identity(p.root)~=p.identity then return end
                    local live=engine.project_context()
                    if not live or live.busy or live.preset~=p.preset then return end
                    if live.epoch==epoch and outcome~="completed" then return ui.notify(detail or outcome) end
                    if live.epoch~=epoch+1 then return end
                    if outcome=="completed" and engine.verify_review(p.root,p.identity,p.preset) then
                        return again(true)
                    end
                    result(p,again,"retry_failed",detail or outcome)
                end)
            end
            if inspected and inspected.configure then
                actions={{"Configure & Review Again",retry}}
            else
                lines[#lines+1]={"Check compatibility in F4 before continuing.","IdeWarn"}
                reason=reason.."\n"..(issue or inspected.reason)
                actions={}
            end
        else
            title="Review No Longer Current"
            lines={{why,"IdeWarn"},{"No planned changes were applied."},{"Check the selection and reopen ProjectExtend."}}
            actions={}
        end
    else
        title="Managed Target Not Added"
        local label=status=="denied" and "Operation denied" or cancelled and "Operation cancelled"
            or status=="probe_failed" and "Validation failed before commit." or "Source update failed before commit."
        lines={{label,cancelled and "IdeWarn" or "IdeError"},
            {rolled and "Planned writes rolled back." or "No extension was committed.","IdeOk"}}
        actions={{"Review Again",again}}
    end
    local function valid()
        return tab==api.nvim_get_current_tabpage() and ctx and ctx.root==p.root and E.root()==p.root and E.identity(p.root)==p.identity
            and engine.project_context().epoch==ctx.epoch
    end
    local show
    local function details()
        sheet.open({title="Verification Details",focus="back",minimum=46,cancel=show,draw=function(d)
            d:line(p.root,"IdeAccent")
            for _,s in ipairs(vim.split(tostring(reason or status),"\n",{plain=true})) do d:line(s) end
            d:button("back","Back",function() d:close(show) end)
            d.hint="j/k Scroll   PgUp/PgDn Page   Esc Back"
        end})
    end
    if reason and not ok then
        table.insert(actions,1,{status=="probe_failed" and "View Configure Output" or "View Verification Details",details})
    end
    if committed and engine.status_outputs().diagnostics and not ok then
        local id=engine.status_outputs().diagnostics
        actions[#actions+1]={"Show Configure Output",function()
            if engine.status_outputs().diagnostics==id then require("core.build_output").quickfix() end
        end}
    end
    show=function()
        if not valid() then return ui.notify("Project changed. Inspect the original project before continuing.") end
        sheet.open({title=title,width=76,minimum=46,focus="done",draw=function(d)
            for i,row in ipairs(lines) do
                if i%2==1 then d:gap() end
                d:line(row[1],row[2])
            end
            if reason and not ok and not stale then
                d:line(require("core.project.surface").fit(tostring(reason):match("[^\n]+"),d.w-4),"IdeLabel")
            end
            d:gap()
            d:button("done",ok and "Done" or stale and "Cancel" or "Close",function() d:close() end)
            for i,row in ipairs(actions) do
                local function run()
                    d:close(function()
                        if valid() then row[2]() else ui.notify("Project changed. Reopen the review.") end
                    end)
                end
                if #actions==1 then d:button(i,row[1],run)
                else d:line(row[1],"IdeStrong",d.focus==i) d:control(i,run) end
            end
            d.hint="Tab Move    Enter Activate    Esc Close"
        end})
    end
    show()
end

function M.open(p,again)
    local tab,win=api.nvim_get_current_tabpage(),api.nvim_get_current_win()
    local cancelled,applied=false,false
    local selection,creates,modifies=1,0,0
    for i,e in ipairs(p.files) do
        if e.path=="CMakeLists.txt" then selection=i end
        if verb(e)=="CREATE" then creates=creates+1 elseif verb(e)=="MODIFY" then modifies=modifies+1 end
    end
    local targets=vim.tbl_keys(p.external)
    table.sort(targets)
    local function cancel()
        if applied then return end
        cancelled=true
        A.dismiss(p)
    end
    local function here()
        return tab==api.nvim_get_current_tabpage() and win==api.nvim_get_current_win()
            and E.root()==p.root and E.identity(p.root)==p.identity
    end
    local function checked(fn)
        return function()
            if applied or cancelled then return end
            if not here() then
                cancel()
                engine.project_context()
                return ui.notify("Project changed. Reopen ProjectExtend.")
            end
            local valid,why=A.current(p)
            if not valid then
                cancel()
                return result(p,again,"stale",why)
            end
            fn()
        end
    end
    local function apply()
        applied=true
        local finished,progress=false,nil
        local function done(status,why,metrics)
            if finished then return end
            finished=true
            if progress and api.nvim_win_is_valid(progress.win) then
                if api.nvim_get_current_win()==progress.win then progress:close()
                else api.nvim_win_close(progress.win,true) end
            end
            if not here() then
                vim.api.nvim_echo({{"ProjectExtend "..p.model.main_target.." - "..status.." "..tostring(why or "")}},true,{verbose=true})
                return
            end
            result(p,again,status,why,metrics)
        end
        -- The temporary probe is synchronous. Show its real phase before
        -- entering the engine. Only the following refresh is asynchronous.
        progress=sheet.open({title="Verifying Managed Target",focus="hide",draw=function(d)
            d:line("Validating "..p.model.main_target.." / "..p.preset,"IdeAccent")
            d:line("Checking project commands and target registrations.")
            d:line("The transaction cannot be interrupted safely.","IdeWarn")
            d:button("hide","Hide Progress",function() d:close() end)
            d.hint="Esc Hide"
        end})
        vim.cmd.redraw()
        api.nvim_win_call(win,function() A.decide(p,true,function(...)
            local args={...}
            vim.schedule(function() done(unpack(args,1,3)) end)
        end) end)
    end
    local summary,exact,confirm
    local function controls(d,bind)
        bind("q","Cancel review",function() d:close(cancel) end)
        bind("a","Review confirmation",function()
            if d.w>=46 and vim.o.lines>=14 then d:close(checked(confirm)) end
        end)
    end
    confirm=function()
        sheet.open({title="Apply Reviewed Changes?",minimum=46,width=74,focus="back",cancel=cancel,
            controls=function(d,bind)
                bind("<Esc>","Back to summary",function() d:close(checked(summary)) end)
            end,draw=function(d)
                d:line(("Create %d files  |  Modify %d file%s"):format(creates,modifies,modifies==1 and "" or "s"),"IdeAccent")
                d:gap()
                d:line("CMakeLists.txt receives the reviewed include hook.","IdeWarn")
                d:line("Existing target registrations stay external.","IdeOk")
                d:gap()
                d:line("Validation runs project CMake commands.","IdeWarn")
                d:line("Failure before commit triggers rollback or recovery.")
                d:line("Separate declaration approval is required.","IdeWarn")
                d:button("back","Back",function() d:close(checked(summary)) end)
                d:button("apply","Apply Changes",function() d:close(checked(apply)) end,"IdePrimary")
                d.hint="Tab Move   Enter Activate   Esc Back   q Cancel"
            end})
    end
    exact=function(full)
        local e=p.files[selection]
        local rows=M.contents(e,full)
        local function change(delta)
            selection=(selection-1+delta)%#p.files+1
            exact()
        end
        sheet.open({title="Exact CMake Changes",minimum=46,width=90,focus="back",cancel=cancel,
            controls=function(d,bind)
                controls(d,bind)
                bind("<Esc>","Back to summary",function() d:close(checked(summary)) end)
                for key,delta in pairs({["["]=-1,["]"]=1}) do
                    bind(key,delta>0 and "Next file" or "Previous file",function()
                        d:close(checked(function() change(delta) end))
                    end)
                end
            end,draw=function(d)
                d:line(("%d / %d   %s   %s"):format(selection,#p.files,verb(e),e.path),"IdeAccent")
                if e.original and not full then d:line("Unified diff   |   Existing targets preserved","IdeLabel") end
                d:gap()
                for _,row in ipairs(rows) do d:line(row[1],row[2]) end
                d:gap()
                d:line("Escapes: \\\\ backslash, \\xHH byte.","IdeLabel")
                if not d.compact then
                    d:button("prev","Prev File",function() d:close(checked(function() change(-1) end)) end)
                    d:button("next","Next File",function() d:close(checked(function() change(1) end)) end)
                end
                if e.original then
                    d:button("full",full and "Unified Diff" or "Full Contents",function()
                        d:close(checked(function() exact(not full) end))
                    end)
                end
                d:button("back","Back",function() d:close(checked(summary)) end)
                d.hint=d.compact and "j/k Scroll  [ ] Files  Tab  Esc Back  q Cancel" or
                    "j/k Scroll  [ ] Files  PgUp/PgDn Page  Tab Actions  Esc Back  q Cancel"
            end})
    end
    summary=function()
        sheet.open({title="Review Managed Target",minimum=46,width=88,focus="file",cancel=cancel,controls=controls,
            move=function(d,delta)
                selection=(selection-1+delta)%#p.files+1
                d.focus="file"
            end,draw=function(d)
                d:line(p.model.name.." / "..p.preset.." / "..p.context.configuration,"IdeAccent")
                d:line("New executable: "..p.model.main_target,"IdeStrong")
                d:gap()
                d:line("Existing targets stay external: "..table.concat(targets,", "),"IdeOk")
                d:gap()
                d:line("Changes to make ("..#p.files..")","IdeAccent")
                for i,e in ipairs(p.files) do
                    local focused=d.focus=="file" and i==selection
                    local action=verb(e)
                    d:line(("%-8s %s"):format(action,e.path),focused and "IdeStrong" or action=="CREATE" and "IdeOk" or "IdeWarn",focused)
                end
                local function view() d:close(checked(exact)) end
                d:control("file",view)
                d:gap()
                d:line("Only this configuration is verified. All builds include the new executable.","IdeLabel")
                if p.soleLaunch then d:line("Run with all will launch the new sole executable.","IdeWarn") end
                d:line("! Verification may execute project CMake commands.","IdeWarn")
                d:line("! Separate declaration approval is required.","IdeWarn")
                d:button("cancel","Cancel",function() d:close() end)
                d:button("view","View Changes",view)
                d:button("confirm",d.compact and "Apply..." or "Apply Changes...",function() d:close(checked(confirm)) end,"IdePrimary")
                d.hint=d.compact and "Tab Actions  j/k Files  Enter View  Esc Cancel" or
                    "Tab Actions   Up/Down Files   Enter View/Activate   Esc Cancel   F1 Help"
            end})
    end
    summary()
end
return M
