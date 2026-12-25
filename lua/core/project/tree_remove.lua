-- Removal of a declaration and transfer of a physical item require
-- separate decisions. Never derive permission to do one from the other.
local M={}
local api,uv=vim.api,vim.uv
local ui=require("core.project.dialog")
local sheet=require("core.project.sheet")
local impact=require("core.project.tree_impact")
local C=require("core.cmake")
local V=require("core.project.navigation_model")
local E=require("core.execution")
local remove=require("core.project.remove")
local function cancel(d)
    d:button("cancel","Cancel",function() d:close() end)
end

local function apply(c,a,plan,physical)
    if a then impact.recheck(c,a)
    else
        c.check()
        assert(V.current(c.view),"Target selection changed. Review again.")
    end
    local transfer=physical and impact.transfer(c,a) or nil
    local permit
    if plan then
        local guard=require("core.project").mutation_ready
        assert(guard())
        local tx=require("core.project.transactions")
        assert(tx.check_update(c.root,c.m,{}))
        local preset=c.ctx.preset or c.m.default_preset
        permit=C.begin_mutation(c.root,preset,physical and "Remove reviewed registrations and move to recovery" or "Remove managed registrations")
        assert(c.guard())
        if physical then
            assert(require("core.project.baseline").native(c.root),"Review external declarations before deleting.")
        end
        local updated,why=tx.update(c.root,c.m,plan.project,{},function(root)
            local ok=require("core.project.items").probe_configure(root,preset,permit)
            assert(guard())
            return ok
        end,permit,transfer)
        if not updated then
            error(tostring(why).." Verify with F4 before retrying."..(transfer and transfer.path and uv.fs_lstat(transfer.path)
                and (" Check recovery: "..transfer.path) or ""),0)
        end
    elseif transfer then
        if c.m then assert(require("core.project").mutation_ready()) end
        impact.plain(c,a,transfer)
    else error("No registration selected.") end

    if transfer then
        -- No force. A save hook or another tab may have changed a buffer.
        for b,name in pairs(a.buffers) do
            if api.nvim_buf_is_valid(b) and api.nvim_buf_get_name(b)==name and not vim.bo[b].modified then
                local ok,why=pcall(function()
                    local replacement
                    for _,w in ipairs(vim.fn.win_findbuf(b)) do
                        replacement=replacement or api.nvim_create_buf(true,false)
                        api.nvim_win_set_buf(w,replacement)
                    end
                    if api.nvim_buf_is_valid(b) then api.nvim_buf_delete(b,{force=false}) end
                end)
                if not ok then ui.notify("Deleted. Buffer retained: "..tostring(why),vim.log.levels.WARN) end
            end
        end
        ui.notify("Removed from disk. Recovery: "..transfer.path)
    end
    local function refreshed()
        local now=V.prepare(true)
        if plan then
            assert(now.record and vim.deep_equal(now.manifest,plan.project),"Verify managed declarations.")
            for _,path in ipairs(plan.explicit_files) do
                local f=now.files[c.root.."/"..path]
                if f and next(f.observed) then
                    ui.notify("Detached managed registration. Still observed in "..table.concat(vim.tbl_keys(f.observed),", "),vim.log.levels.WARN)
                end
            end
            for _,t in ipairs(now.targets) do
                assert(not plan.removed_targets[t.name],"A target of this name remains in CMake. Review declarations.")
            end
        end
        c.refresh()
        if transfer then sheet.message("Deletion complete",{"Verified recovery location",transfer.path,
            plan and "Reviewed managed registrations removed." or "CMake files unchanged. Reconfigure before building."})
        else ui.notify("Removed from the managed configuration. Files preserved.") end
    end
    if permit then C.refresh_mutation(c.root,permit,plan.removed_targets,refreshed)
    else
        local ok,why=pcall(refreshed)
        if not ok then ui.notify("Deletion committed. Refresh with r. "..tostring(why).." Recovery: "..transfer.path,vim.log.levels.WARN) end
    end
end

local function save(c,a)
    sheet.open({title="Unsaved Changes",focus="cancel",draw=function(d)
        d:line(("%d modified file(s) would be affected."):format(#a.dirty),"IdeWarn")
        d:gap()
        for _,entry in ipairs(a.dirty) do d:line("M  "..entry.name:sub(#c.root+2)) end
        d:gap() d:line("Save before continuing or cancel to keep editing. Changes will never be discarded.")
        d:gap() d:line("Saving returns to review. Nothing will be deleted.","IdeOk")
        cancel(d)
        d:button("save","Save & Review",function() d:close(function()
            impact.recheck(c,a)
            for _,entry in ipairs(a.dirty) do
                E.write(entry,function(writing)
                    return E.root(writing)==c.root and api.nvim_get_current_tabpage()==c.tab
                        and E.identity(c.root)==c.view.identity and C.can_switch_project()
                end)
            end
            local st=assert(uv.fs_lstat(c.path))
            if not a.directory then c.node.identity=require("core.project.observation_io").identity(st) end
            c.check()
            M.open(c)
        end) end,"IdePrimary")
    end})
end

local function confirm(c,a,plan)
    impact.recheck(c,a)
    if #a.dirty>0 then return save(c,a) end
    local dir=a.directory
    local title=dir and "Delete Directory" or "Delete File"
    sheet.open({title=title,focus="cancel",width=dir and 84 or 80,warning=dir and "Delete folder and all contents" or "Remove this file from disk",draw=function(d)
        d:line(dir and "! Review recursive deletion" or "! Physical file deletion","IdeError")
        d:gap() d:line((dir and "Directory: " or "")..a.rel..(dir and "/" or ""),"IdeStrong")
        if dir then
            d:line("Files and subdirectories    "..(#a.rows-1))
            d:line("Registered managed files    "..vim.tbl_count(a.files))
        end
        d:line("Affected targets: "..(a.targets~="" and a.targets or "None known"),"IdeValue")
        d:line("Git tracked: "..a.tracked.."    Modified buffers: 0","IdeLabel")
        if dir then d:line("Protected paths: 0","IdeLabel") end
        d:gap()
        if plan then d:line("Managed registrations will also be removed.","IdeWarn")
        elseif not c.m or a.external then d:line("External CMake stays unchanged. Builds may break.","IdeWarn") end
        d:line(dir and "The directory and all listed contents will be moved." or "Only this file will be moved.","IdeWarn")
        d:line("Private recovery move required. No backup yet.","IdeLabel")
        if dir then
            d:button("details","Details",function()
                local lines=vim.list_extend({"All entries, including the selected directory"},a.details)
                sheet.message("Deletion details",lines)
            end)
        end
        cancel(d)
        local label=dir and (#a.rows>1 and ("Delete "..a.count.." Items") or "Delete Directory") or "Delete File"
        d:button("delete",label,function()
            d:close(function() apply(c,a,plan,true) end)
        end,"IdeDanger")
    end})
end

local function permissions(c,a)
    local plan,why
    if c.reason then why=c.reason
    elseif c.node.target and not require("core.project.model").find_target(c.m,c.node.target.name) then
        why="This target has no managed registration."
    elseif c.node.target or next(a.files) then
        local request=c.node.target and {targets={[c.node.target.name]=true}} or {files=a.files}
        local ok,result=pcall(remove.plan,c.m,request)
        if not ok then why=tostring(result):gsub("^.-:%d+: ","")
        elseif #result.links>0 then why="Resolve dependent links first: "..table.concat(result.links,", ")
        elseif not c.view.record or c.view.invalid then why="Verify the project with F4 before removing registrations."
        else plan=result end
    else why="No managed registration for this item." end
    local blocked
    if a then
        local parent=vim.fn.stdpath("state")
        while parent~="/" and not uv.fs_stat(parent) do parent=vim.fs.dirname(parent) end
        if uv.fs_stat(parent).dev~=uv.fs_lstat(c.path).dev then
            blocked="Safe recovery requires project and IDE state on the same filesystem."
        elseif c.m and not c.view.record then blocked="Configure with F4 to verify managed registrations first."
        elseif c.m and (c.reason or next(a.files) and not plan) then blocked=why
        elseif c.m and (a.external or not require("core.project.baseline").native(c.root)) then
            blocked="External declarations require manual review. Detach safely first."
        elseif c.view.recovery or c.view.registryIssue or c.view.metadataChanged then
            blocked="Unresolved project changes. Review before deletion."
        elseif a.external and not c.view.record then blocked="Verify registrations before deletion."
        end
    end
    return plan,why,blocked
end

function M.open(c)
    c.check()
    local target=c.node.target
    local a
    if not target then
        local ok,result=pcall(impact.review,c)
        if not ok then
            return sheet.message("Remove Project Item",{"! Cannot safely remove this item.",(tostring(result):gsub("^.-%.lua:%d+: ","")),"No changes made."})
        end
        a=result
    end
    local plan,why,blocked=permissions(c,a)
    local choice=1
    local function radio() return a and plan and not a.directory end
    local function move(d,delta)
        if radio() then if not blocked then choice=3-choice end d.focus="choice"
        else d.top=math.max(1,d.top+delta) end
    end
    sheet.open({title="Remove Project Item",width=82,focus=radio() and "choice" or "cancel",
        move=move,draw=function(d)
            if target then
                d:line("Target: "..target.name.." ("..target.type..")","IdeAccent")
                d:gap()
                if plan then
                    d:line("Remove this managed target. Source files will stay on disk.")
                    for _,file in ipairs(plan.orphaned) do d:line("Keep  "..file) end
                    for _,file in ipairs(plan.shared) do d:line("Shared  "..file) end
                    if plan.disable_tests then d:line("Disable managed tests.","IdeWarn") end
                    if plan.disable_benchmarks then d:line("Disable managed benchmarks.","IdeWarn") end
                else d:line("! "..why,"IdeWarn") end
            else
                d:line((a.directory and "Directory: " or "File: ")..a.rel,"IdeAccent")
                if a.targets~="" then d:line("Affected targets: "..a.targets,"IdeLabel") end
                d:gap()
                if radio() then
                    d:control("choice",function() d.focus="action" d.render() end)
                    d:line((choice==1 and "(*) " or "( ) ").."Remove from project","IdeAccent",choice==1 and d.focus=="choice")
                    d:line("    Remove all listed managed registrations. Keep the file.")
                    d:gap()
                    d:line((choice==2 and "(*) " or "( ) ").."Delete from disk",blocked and "IdeMuted" or "IdeStrong",
                        choice==2 and d.focus=="choice")
                    d:line("    Remove registrations and delete the physical file.")
                    d:gap() d:line("Physical deletion requires a further confirmation.","IdeWarn")
                    d.hint="Up/Down Select  Tab Move  Enter OK  Esc Cancel"
                else
                    d:line("Remove from project     Unavailable","IdeMuted")
                    d:line("! "..(a.directory and "Folders have no standalone registration." or why),"IdeWarn")
                    d:gap()
                    if not c.m or a.external then
                        d:line("External CMake controls target membership. Deleting files can break builds.")
                        d:line("Original CMake files will not be changed.","IdeOk")
                    end
                    d:line(blocked and "Delete from disk     Unavailable" or "Delete from disk     [Review impact >]",blocked and "IdeMuted" or "IdeValue")
                end
                if blocked then d:line("! "..blocked,"IdeError") end
            end
            local physical=a and (not radio() or choice==2)
            cancel(d)
            d:button("action",physical and (radio() and "Review deletion" or "Review impact") or "Remove",function()
                d:close(function()
                    if physical then confirm(c,a,plan) else apply(c,a,plan,false) end
                end)
            end,"IdePrimary",physical and blocked or not physical and not plan)
        end})
end
return M
