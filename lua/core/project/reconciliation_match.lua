-- Reply IDs have already been resolved within each observation.
local N=require("core.project.reconciliation_model")
local M={}

function M.names(...)
    local set={}
    for _,map in ipairs({...}) do for name in pairs(map) do set[name]=true end end
    local names=vim.tbl_keys(set)
    table.sort(names)
    return names
end

function M.one(view,name)
    local list=view.names[name]
    if list and #list==1 then return list[1] end
end

local function hint_key(x)
    -- Same scope, type, declaration file and membership only suggest a rename.
    if not x.decl or #x.sources==0 then return end
    local id=x.identity
    return N.hash({id.project,id.directory,id.type,x.decl.file,x.sources,x.headers})
end

function M.index(view)
    local out={}
    for _,x in ipairs(view.targets) do
        local k=hint_key(x)
        if k then
            out[k]=out[k] or {}
            table.insert(out[k],x.name)
        end
    end
    return out
end

function M.history(old,new,name,hints)
    local a,b=M.one(old,name),M.one(new,name)
    if (old.names[name] and not a) or (new.names[name] and not b) then return "ambiguous" end
    if a and not b then
        local candidates=hints[hint_key(a)]
        if candidates then
            N.check(#candidates<=16,"resource_limit")
            return #candidates==1 and "candidate" or "ambiguous",candidates
        end
    end
    if not a or not b then return "unmatched" end
    if a.type~=b.type or a.identity.imported~=b.identity.imported or a.identity.abstract~=b.identity.abstract
        or a.identity.symbolic~=b.identity.symbolic then return "incompatible" end
    if not vim.deep_equal(a.identity,b.identity) then return "candidate" end
    if a.decl or b.decl then
        if not a.decl or not b.decl or a.decl.file~=b.decl.file or a.decl.command~=b.decl.command then
            return "candidate"
        end
    end
    return "high"
end

function M.common(managed,view,name)
    local m=managed.targets[name]
    local x=M.one(view,name)
    if view.names[name] and not x then return "ambiguous" end
    if not m or not x then return "unmatched" end
    if m.type~=x.type or x.identity.imported or x.identity.abstract or x.identity.symbolic then
        return "incompatible"
    end
    if not x.root or x.identity.project~=managed.name then return "candidate" end
    return "high"
end

return M
