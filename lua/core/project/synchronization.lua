-- Project-specific read-only drill-down. The decision service owns revalidation.
local M={}
local api=vim.api
local ownership=require("core.project.ownership")
local current
local pageSize=30
local function clean(value)
    return tostring(value):gsub("[%c]"," "):sub(1,500)
end

local function contents(v)
    local rows={}
    local function add(text,detail)
        rows[#rows+1]={text=clean(text),detail=detail}
    end
    local p=v.plan
    add((v.unmanaged and "CMAKE • unmanaged session" or v.state=="STALE" and "Verification required" or v.state).."   "
        ..(p and p.metadata.name or vim.fs.basename(v.root)))
    add(v.root)
    add("Preset  "..(v.preset or "(none)").."    Configuration  "
        ..(v.context and vim.json.encode(v.context.configuration) or "(unknown)"))
    if p then
        add("Evidence  "..p.freshness.." / "..p.trackedStatus.."    BASE  "..p.baseline
            .."    Approval  "..(v.approved and "current" or v.hasPrior and "prior only" or "none"))
        if p.evidence.diverged then add("Earlier changes detected. Inspect changes with c.") end
    end
    add("Scope  Entire cmake/targets.cmake • registrations only • no physical ownership")
    for _,e in ipairs(v.composition and v.composition.children or {}) do
        add("External child  "..e.path.."  →  "..e.binary)
        for _,l in ipairs(e.links) do add("  PRIVATE  "..l.parent.." → "..l.library) end
    end
    add("Coverage incomplete • other configurations, environment and external inputs may differ")
    add("t targets   c changes   g coverage   Enter details   h summary   [ ] pages   q cancel")
    add(v.eligible and (v.renew and "a  Acknowledge compatible changes / renew" or "a  Allow edits to generated declarations")
        or "Approval unavailable • "..(v.unmanaged and "leave unmanaged mode first"
            or v.approved and "already reviewed" or "requires verified agreement"))
    if not v.standalone then
        add("r  Configure    u  "..(v.unmanaged and "Leave unmanaged mode" or "Use unmanaged mode"))
    end
    if #v.reasons>0 then add("Repair contradictions manually, then configure explicitly and review again.") end
    for _,reason in ipairs(v.reasons) do add("! "..reason) end
    if p then
        for _,kind in ipairs({"Managed","External","Conflicted","Unreviewed","Unknown"}) do
            local n=0
            for _,x in pairs(v.targets) do if x.state==kind then n=n+1 end end
            add(kind.."  "..n)
        end
        add("Review entries  "..#p.entries.."    Conflicts  "..#p.conflicts.."    Other records  "..#(v.peerLabels or {}))
    end
    return rows
end

local function targets(v)
    local list={}
    for _,name in ipairs(require("core.project.reconciliation_match").names(v.targets or {})) do
        local t=v.targets[name]
        list[#list+1]={text=clean(t.state.."  "..name),detail=name}
    end
    return list
end

local function changes(v,name)
    local list={}
    local function push(text) list[#list+1]={text=clean(text)} end
    local p=v.plan
    if not p then return list end
    if not name then
        for _,peer in ipairs(v.peerLabels or {}) do push("Other record  "..peer) end
        for _,change in ipairs(v.changes or {}) do
            if change.role~="cmake" or change.kind~="no_longer_reported" then
                push("Input  "..change.kind.."  "..change.path)
            end
        end
    end
    if name then
        local t=v.targets[name]
        push(name.."  "..t.state.."  registrations: "..t.registration)
        for _,reason in ipairs(v.reasons) do if reason:find(name,1,true) then push(reason) end end
        for _,ref in ipairs(v.incoming[name] or {}) do push("Referenced by "..ref) end
        for _,x in ipairs(p.observed) do
            if x.identity.name==name then
                push(x.identity.type.."  "..x.identity.project.." / "..x.identity.directory)
                if x.declaration then push(x.declaration.file..":"..tostring(x.declaration.line).." "..tostring(x.declaration.command)) end
                for _,s in ipairs(x.details.membership) do
                    push((s.generated and "generated " or "")..s.location.."  "..s.path)
                end
                for _,key in ipairs(vim.tbl_keys(x.relations)) do
                    for _,link in ipairs(x.relations[key]) do push(key.."  "..link) end
                end
            end
        end
    end
    for _,e in ipairs(p.entries) do
        if (name and e.entity==name) or (not name and e.review) then
            local label=e.domain.." / "..e.entity.." / "..e.field.."   "..e.classification.." • "..e.reason
            list[#list+1]={text=clean(label),detail=v.targets[e.entity] and e.entity}
            if name then
                for _,side in ipairs({"base","ours","theirs"}) do
                    local k=e[side]
                    push("  "..side.."  "..k.state.."  "..(k.value~=nil and vim.json.encode(k.value) or ""))
                end
            end
        end
    end
    return list
end

local function render(s,rows,page)
    if current~=s then return end
    s.rows=rows
    local pages=math.max(1,math.ceil(#rows/pageSize))
    s.page=math.max(1,math.min(page or 1,pages))
    local lines={}
    s.first=(s.page-1)*pageSize
    for i=s.first+1,math.min(#rows,s.first+pageSize) do lines[#lines+1]=rows[i].text end
    if #lines==0 then lines[1]="No entries in this view" end
    lines[#lines+1]=("Page %d / %d    [ ] navigate    h summary    Esc cancel"):format(s.page,pages)
    vim.bo[s.buf].modifiable=true
    api.nvim_buf_set_lines(s.buf,0,-1,false,lines)
    vim.bo[s.buf].modifiable=false
    api.nvim_win_set_cursor(s.win,{1,0})
end

local function close(s)
    if current~=s then return end
    current=nil
    if api.nvim_win_is_valid(s.win) then api.nvim_win_close(s.win,true) end
    if api.nvim_win_is_valid(s.origin) then api.nvim_set_current_win(s.origin) end
end

local function act(s,action)
    if current~=s then return end
    local v=s.view
    if action=="approve" then
        if not v.eligible then return end
    end
    close(s)
    local ok,err=ownership.decide(v,action)
    if not ok then require("core.project.dialog").notify(err.message,vim.log.levels.WARN)
    elseif action=="approve" then
        local engine=require("core.cmake")
        local state=engine.presentation()
        if state and state.activity=="Review needed" then engine.review_result(state.root,state.epoch) end
        require("core.project.dialog").notify("Reviewed generated scope recorded.")
    elseif action=="leave" then M.open() end
end

local function display(v,err)
    if not v then require("core.project.dialog").notify(err.message,vim.log.levels.WARN) return end
    local width,height=math.min(110,vim.o.columns-6),math.min(33,vim.o.lines-6)
    if width<24 or height<5 then ownership.decide(v,"cancel") return end
    local s={origin=api.nvim_get_current_win(),buf=api.nvim_create_buf(false,true),view=v}
    vim.bo[s.buf].bufhidden="wipe"
    vim.bo[s.buf].buftype="nofile"
    s.win=api.nvim_open_win(s.buf,true,{relative="editor",width=width,height=height,
        row=math.floor((vim.o.lines-height)/2)-1,col=math.floor((vim.o.columns-width)/2),
        border="rounded",title=" Project Synchronization ",title_pos="center",style="minimal"})
    vim.w[s.win].project_review=true
    require("core.project.surface").style(s.win)
    vim.wo[s.win].cursorline=true
    vim.wo[s.win].wrap=true
    current=s
    api.nvim_create_autocmd("WinClosed",{pattern=tostring(s.win),once=true,callback=function()
        if current==s then current=nil ownership.decide(v,"cancel") end
    end})
    local labels={h="Overview",t="Targets",c="Changes",g="Coverage gaps",a="Approve reviewed scope",
        u=v.unmanaged and "Leave unmanaged mode" or "Use unmanaged mode",r="Request refresh",
        ["<CR>"]="Inspect selected change",q="Cancel review"}
    local function map(key,fn)
        vim.keymap.set("n",key,function() if current==s then fn() end end,{buffer=s.buf,silent=true,desc=labels[key]})
    end
    map("<Esc>",function() act(s,"cancel") end)
    map("q",function() act(s,"cancel") end)
    map("<C-q>",function() act(s,"cancel") end)
    map("h",function() render(s,contents(v)) end)
    map("[",function() render(s,s.rows,s.page-1) end)
    map("]",function() render(s,s.rows,s.page+1) end)
    map("t",function() render(s,targets(v)) end)
    map("c",function() render(s,changes(v)) end)
    map("g",function()
        local rows={}
        for _,gap in ipairs(v.plan and v.plan.coverageGaps or {}) do rows[#rows+1]={text=clean(gap)} end
        render(s,rows)
    end)
    map("<CR>",function()
        local line=api.nvim_win_get_cursor(s.win)[1]
        local row=line<=pageSize and s.rows[s.first+line]
        if row and row.detail then render(s,changes(v,row.detail)) end
    end)
    if v.eligible then map("a",function() act(s,"approve") end) end
    if not v.standalone then
        map("u",function() act(s,v.unmanaged and "leave" or "unmanaged") end)
        map("r",function() act(s,"refresh") end)
    end
    render(s,contents(v))
end

local cancel
local preparing=false
function M.preparing() return preparing end
function M.open()
    if cancel then cancel() cancel=nil end
    if current then act(current,"cancel") end
    return display(ownership.request())
end

local function launch()
    local c=require("core.cmake").project_context()
    if not c or not c.large then return M.open() end
    if current then act(current,"cancel") end
    if cancel then cancel() end
    local win=api.nvim_get_current_win()
    preparing=true
    cancel=ownership.staged(function(view,err)
        preparing=false
        if err and err.code=="cancelled" or api.nvim_get_current_win()~=win then return end
        display(view,err)
    end)
end

function M.setup()
    if vim.fn.exists(":ProjectCancelReview")==0 then
        api.nvim_create_user_command("ProjectCancelReview",function() if cancel then cancel() end end,{})
    end
    local function review() require("core.project.integration").open() end
    api.nvim_create_user_command("ProjectReviewDeclarations",launch,{force=true})
    api.nvim_create_user_command("ProjectSync",review,{force=true})
    if vim.fn.maparg("<leader>js","n")=="" then
        vim.keymap.set("n","<leader>js",review,{silent=true,desc="Synchronize Project"})
    end
    api.nvim_create_autocmd("DirChanged",{group=api.nvim_create_augroup("ProjectReview",{clear=true}),
        callback=ownership.invalidate})
end
return M
