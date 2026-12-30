-- Field-level draft operations. Explicit false, zero, empty, inherited and
-- masked values must stay distinct through every editor transition.
local M={}
local Pages=require("core.project.preset_pages")
local Plan=require("core.project.preset_plan")
local Sheet={message=Pages.lines}
local JSON=require("core.project.preset_json")
local function list(v)
    if type(v)=="string" then return {v} end
    return vim.deepcopy(v or {})
end
local function show(v)
    if v==nil then return "(inherit / default)" end
    if v==vim.NIL then return "(unset)" end
    if type(v)=="table" then return JSON.encode(v) end
    if v=="" then return '""' end
    return tostring(v)
end
M.show=show

function M.set(value,key,v)
    local parts=vim.split(key,".",{plain=true})
    local function put(obj,i)
        local k=parts[i]
        if i==#parts then obj[k]=v return end
        local child=obj[k] or vim.empty_dict()
        put(child,i+1)
        obj[k]=next(child) and child or nil
    end
    put(value,1)
end
function M.get(value,key)
    for k in key:gmatch("[^.]+") do
        if type(value)~="table" then return nil end
        value=value[k]
    end
    return value
end
local function names(g,draft,kind)
    local ids={}
    for name,n in pairs(g.sets[kind]) do
        if n~=draft.original and not (draft.shared and n.origin=="Personal") then table.insert(ids,name) end
    end
    table.sort(ids)
    return ids
end
function M.pickRef(g,draft,d,key)
    Pages.pick("Choose Configure Preset",names(g,draft,"configure"),draft.value[key],function(name)
        local n=g.sets.configure[name]
        if not n.available or n.values.hidden then return Sheet.message("Preset Unavailable",{"Choose an available configure preset."}) end
        draft.value[key]=name d.render()
    end,function(id)
        local n=g.sets.configure[id]
        return id.."    "..n.origin..(n.available and "" or "  Unavailable")
    end)
end
function M.ordered(g,draft,key,back)
    local array=list(draft.value[key])
    local parents=key=="inherits"
    local function change(d,i,text)
        if text~="" then array[i]=text d.focus=i end
        d.render()
    end
    local function add(d)
        if parents then
            Pages.pick("Choose Parent",names(g,draft,draft.kind),nil,function(id)
                if not vim.tbl_contains(array,id) then change(d,#array+1,id) end
            end,function(id) return id.."   "..g.sets[draft.kind][id].origin end)
        else
            d.focus="add" d.render()
            Pages.input(d,"",function(v) change(d,#array+1,v) end)
        end
    end
    Pages.page(parents and "Choose Inheritance" or "Ordered "..key,#array>0 and 1 or "add",function(d)
        d:line(parents and "Ordered parents (earlier takes precedence)" or "One argument per entry","IdeAccent")
        for i,text in ipairs(array) do
            local n=parents and g.sets[draft.kind][text]
            d:option(i,i..". "..text..(n and "   "..n.origin or ""),function()
                if not parents then Pages.input(d,text,function(v) change(d,i,v) end) end
            end)
        end
        d:option("add","+ Add...",function() add(d) end)
        d:line("Del Remove   Ctrl+Up/Down Reorder","IdeLabel")
        d:button("cancel","Cancel",function() d:close(back) end)
        d:button("apply","Apply to Draft",function()
            draft.value[key]=#array>0 and array or nil
            d:close(back)
        end,"IdePrimary")
    end,back,function(d,bind)
        bind("+","Add",function() add(d) end)
        bind("<Del>","Remove",function()
            if type(d.focus)=="number" then table.remove(array,d.focus) d.focus="add" d.render() end
        end)
        for k,delta in pairs({["<C-Up>"]=-1,["<C-Down>"]=1}) do
            bind(k,"Reorder",function()
                local i=d.focus
                if type(i)=="number" and array[i+delta] then
                    array[i],array[i+delta]=array[i+delta],array[i] d.focus=i+delta d.render()
                end
            end)
        end
    end)
end

local function sources(g,draft,k)
    local vars,seen={},{}
    local function walk(x,origin)
        if seen[x] then return end
        seen[x]=true
        for name,v in pairs(x[k] or {}) do
            if not vars[name] then vars[name]={value=v,origin=origin} end
        end
        for _,name in ipairs(list(x.inherits)) do
            local n=g.sets[draft.kind][name]
            if n then walk(n.values,name) end
        end
    end
    walk(draft.value,"Local")
    return vars
end
local function entry(draft,k,key,row,back)
    local cache=k=="cacheVariables"
    local original
    if row then original=row.value end
    local name=key or ""
    local typ=type(original)=="table" and original.type or type(original)=="boolean" and "boolean" or "string"
    local raw=original
    if type(raw)=="table" then raw=raw.value end
    local mode=raw==vim.NIL and "Unset" or "Set"
    local v=(raw==vim.NIL or raw==nil) and "" or tostring(raw)
    local reveal=false
    local protected=Plan.sensitive(name) or Plan.secrets(v)
    local function apply(d)
        if name=="" or name:find("%c") or not cache and name:find("=",1,true) then return Sheet.message("Check name",{"Use a valid variable name."}) end
        local vars=draft.value[k] or vim.empty_dict()
        if key~=name and vars[name]~=nil then return Sheet.message("Check name",{"Variable already exists."}) end
        local result
        if mode=="Unset" then result=vim.NIL
        elseif mode=="Set" then
            result=v
            if typ=="boolean" then
                if v~="true" and v~="false" then return Sheet.message("Check value",{"Use true or false."}) end
                result=v=="true"
            elseif typ~="string" then
                result=type(original)=="table" and vim.deepcopy(original) or {}
                result.type,result.value=typ,v
                if type(raw)=="boolean" and (v=="true" or v=="false") then result.value=v=="true" end
            end
        end
        if key then vars[key]=nil end
        vars[name]=result
        draft.value[k]=next(vars) and vars or nil
        d:close(back)
    end
    Pages.page(cache and "Edit Cache Variable" or "Edit Environment Variable","name",function(d)
        d:line(draft.value.name,"IdeAccent")
        Pages.text(d,"name","Name",name,function(s) name=s end)
        if cache then
            Pages.field(d,"type","Type",typ,function()
                Pages.pick("Variable Type",{"string","boolean","STRING","BOOL","PATH","FILEPATH","INTERNAL"},typ,function(s) typ=s d.render() end)
            end)
        end
        Pages.field(d,"mode","Mode",mode,function()
            Pages.pick("Override",{"Set","Inherit","Unset"},mode,function(s) mode=s d.render() end)
        end)
        local hidden=(protected or Plan.sensitive(name) or Plan.secrets(v)) and not reveal
        if hidden then Pages.field(d,"value","Value","********")
        else
            local path=(typ=="PATH" or typ=="FILEPATH") and {root=draft.root,kind=typ=="PATH" and "directory" or "file"}
            Pages.text(d,"value","Value",v,function(s) v=s end,path)
        end
        if hidden or reveal then d:option("reveal",hidden and "Reveal locally" or "Hide value",function() reveal=not reveal d.render() end) end
        d:line("Inherit removes the override. Unset masks an inherited value.","IdeLabel")
        d:button("cancel","Cancel",function() d:close(back) end)
        d:button("apply","Apply to Draft",function() apply(d) end,"IdePrimary")
    end,back)
end
function M.variables(g,draft,k,d,back)
    local cache=k=="cacheVariables"
    local vars=sources(g,draft,k)
    local names=vim.tbl_keys(vars) table.sort(names)
    d:line("Name                 Value / origin","IdeAccent")
    if tostring(d.focus):match("^var/") then d.selected=d.focus:sub(5) end
    if not vars[d.selected] then d.selected=names[1] end
    local function edit(key)
        entry(draft,k,key,vars[key],function() d.render() end)
    end
    for _,id in ipairs(names) do
        local x=vars[id]
        local text=(Plan.sensitive(id) or Plan.secrets(x.value)) and "********" or show(x.value)
        if cache and type(x.value)=="table" then text=(x.value.type or "typed").."   "..(text=="********" and text or show(x.value.value)) end
        Pages.field(d,"var/"..id,(d.selected==id and "* " or "")..id,text.."   "..x.origin,function() edit(id) end)
    end
    d:button("add","Add…",function() edit() end,"IdeAccent")
    local localVars=draft.value[k]
    d:button("remove","Remove",function() d.edit(true) end,"IdeError",not (localVars and localVars[d.selected]~=nil))
    d.edit=function(remove)
        local key=tostring(d.focus):match("^var/(.+)") or d.selected
        if not remove then return edit(d.focus~="add" and key or nil) end
        if localVars and key then localVars[key]=nil if not next(localVars) then draft.value[k]=nil end d.focus="add" d.render() end
    end
    d:line(#names==0 and "No variables. Choose Add to set a value." or "Enter edits a row. Remove clears a local override.","IdeLabel")
end
return M
