-- Recipe selection is private and optional. An absent record retains the
-- pre-manager automatic association. Empty names explicitly mean direct CLI.
local M={}
local function key(s,cfg) return vim.fn.sha256(vim.json.encode({s.name,cfg or ""})) end
local kinds={"build","test"}
function M.validate(records)
    if records==nil then return end
    assert(type(records)=="table" and vim.tbl_count(records)<=32,"Invalid recipe selection")
    for k,r in pairs(records) do
        for _,f in ipairs({"preset","configuration","build","test","binding"}) do
            assert(type(r[f])=="string" and #r[f]<=512 and not r[f]:find("%c"),"Invalid recipe field")
        end
        assert(type(r.override)=="boolean" and k==key({name=r.preset},r.configuration),"Invalid recipe context")
    end
    return records
end
function M.get(p,s,cfg) return p.recipes and p.recipes[key(s,cfg)] end
function M.find(s,k,id,cfg)
    for _,item in ipairs(s[k] or {}) do
        if item.name==id and (not item.configuration or item.configuration==cfg) then return item end
    end
end
function M.choice(s,cfg,r)
    local record={preset=s.name,configuration=cfg or "",override=r.override==true}
    local parts={s.source or "",s.dir,s.definition or ""}
    for _,k in ipairs(kinds) do
        local id=r[k] or ""
        record[k]=id
        if id~="" then
            local item=assert(M.find(s,k,id,cfg),"Unavailable "..k.." preset. Review associations in F4.")
            table.insert(parts,item.source)
            table.insert(parts,item.definition)
        end
    end
    record.binding=vim.fn.sha256(vim.json.encode(parts))
    return record
end
function M.remember(p,s,cfg,r)
    local records=vim.deepcopy(p.recipes or {})
    records[key(s,cfg)]=M.choice(s,cfg,r)
    p.recipes=M.validate(records)
end
function M.apply(p,s,cfg)
    s.recipe,s.recipeError=nil,nil
    if s.tree or s.variant then return end
    local r=M.get(p,s,cfg)
    if not r then return end
    local ok,check=pcall(M.choice,s,cfg,r)
    if not ok or check.binding~=r.binding then
        s.recipeError="Saved build or test preset changed. Review associations in F4."
        s.buildPreset,s.testPreset=nil,nil
        return
    end
    s.recipe=r
    for _,k in ipairs(kinds) do s[k.."Preset"]=r[k]~="" and r[k] or nil end
end
-- This is display evidence only. The launch choice stays independent.
function M.scope(s,cfg,target,r)
    if not s then return target end
    r=r or s.recipe
    if s.recipeError then return "Check preset" end
    if not r or r.override or not r.build or r.build=="" then return target end
    local item=M.find(s,"build",r.build,cfg)
    if not item then return "Preset targets" end
    local t=item.targets
    if type(t)=="table" then
        if #t>1 then return #t.." targets" end
        t=t[1]
    end
    if not t or t=="" then return "Default" end
    if t:find("[$;]") then return "Preset targets" end
    return t
end
function M.targets(p,target)
    local s=p.settings
    assert(not s.recipeError,s.recipeError)
    if target=="clean" or not s.recipe or s.recipe.override or not s.buildPreset then return target end
    local item=assert(M.find(s,"build",s.buildPreset,p.configuration))
    if p.operation.kind=="run" or p.operation.kind=="debug" then
        local targets=type(item.targets)=="string" and {item.targets} or item.targets or {}
        assert(target and target~="all" and vim.tbl_contains(targets,target),
            "Preset does not explicitly build the executable. Choose target override in F4.")
    end
    return nil
end
return M
