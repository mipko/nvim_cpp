-- Preserve untouched JSON tokens, including vendor data, number spellings and
-- whitespace. Neovim decodes values. Spans are half-open byte offsets.
local M={}
local function object(x) return type(x)=="table" and not vim.islist(x) end
local function encode(x)
    if type(x)~="table" then return vim.json.encode(x) end
    if not object(x) then
        local items={}
        for _,item in ipairs(x) do items[#items+1]=encode(item) end
        return "["..table.concat(items,", ").."]"
    end
    local fields={}
    local keys=vim.tbl_keys(x)
    table.sort(keys)
    for _,key in ipairs(keys) do
        fields[#fields+1]=vim.json.encode(key)..": "..encode(x[key])
    end
    return "{"..table.concat(fields,", ").."}"
end
M.encode=encode
local function index(bytes)
    local i=1
    local function skip() i=bytes:find("%S",i) or #bytes+1 end
    local function quoted()
        local start=i
        assert(bytes:sub(i,i)=='"')
        i=i+1
        while true do
            i=assert(bytes:find('["\\]',i))
            if bytes:sub(i,i)=='"' then i=i+1 return bytes:sub(start,i-1) end
            i=i+2
        end
    end
    local function parse()
        skip()
        local node={first=i,items={}}
        local t=bytes:sub(i,i)
        if t=="{" or t=="[" then
            i=i+1 skip()
            while not bytes:sub(i,i):find("[]}]") do
                local from,key=i,#node.items+1
                if t=="{" then
                    key=vim.json.decode(quoted())
                    skip() assert(bytes:sub(i,i)==":") i=i+1
                end
                local child=parse()
                child.key,child.from=key,from
                table.insert(node.items,child)
                skip()
                if bytes:sub(i,i)~="," then break end
                i=i+1 skip()
            end
            i=i+1
        elseif t=='"' then quoted()
        else i=assert(bytes:find("[,%s%]}]",i)) end
        node.last=i
        return node
    end
    return parse()
end

-- Locate the actual definition, even with same-name companions in a
-- one-line file. Offsets refer to current buffer bytes, never a saved draft.
function M.position(text,kind,name)
    for _,array in ipairs(index(text).items) do
        if array.key==kind.."Presets" then
            for _,objectNode in ipairs(array.items) do
                for _,field in ipairs(objectNode.items) do
                    if field.key=="name" and vim.json.decode(text:sub(field.first,field.last-1))==name then
                        local prefix=text:sub(1,field.from-1)
                        local _,lines=prefix:gsub("\n","")
                        return {lines+1,#prefix:match("[^\n]*$")}
                    end
                end
            end
        end
    end
end

function M.patch(bytes,before,after)
    local bom=bytes:match("^\239\187\191") or ""
    bytes=bytes:sub(#bom+1)
    local function render(node,a,b)
        local raw=bytes:sub(node.first,node.last-1)
        if vim.deep_equal(a,b) and object(a)==object(b) then return raw end
        if type(a)~="table" or type(b)~="table" or object(a)~=object(b) then return encode(b) end
        local last,items,seen=node.first+1,{},{}
        local pos=1
        local function add(space,text)
            if #items==0 then space=space:gsub("^,","") elseif space:sub(1,1)~="," then space=","..space end
            items[#items+1]=space..text
        end
        for i,sub in ipairs(node.items) do
            local k=sub.key
            local v=b[k]
            if not object(a) and #b<#a then
                v=b[pos]
                if not vim.deep_equal(a[i],v) then v=nil end
            end
            if v~=nil then
                add(bytes:sub(last,sub.from-1),bytes:sub(sub.from,sub.first-1)..render(sub,a[k],v))
                seen[k]=true
                pos=pos+1
            end
            last=sub.last
        end
        local space=raw:find("\n") and (raw:find("\r\n") and "\r\n" or "\n") or " "
        if #space>0 and space~=" " then
            local indent=raw:match("\n([ \t]*)%S") or ""
            space=space..indent
        end
        if object(b) then
            local keys=vim.tbl_keys(b) table.sort(keys)
            for _,k in ipairs(keys) do
                if not seen[k] then add(space,vim.json.encode(k)..": "..encode(b[k])) end
            end
        else
            for j=pos,#b do add(space,encode(b[j])) end
        end
        return raw:sub(1,1)..table.concat(items)..bytes:sub(last,node.last-1)
    end
    local root=index(bytes)
    local out=bytes:sub(1,root.first-1)..render(root,before,after)..bytes:sub(root.last)
    assert(vim.deep_equal(require("core.project.configuration").decode(out),after),"Cannot safely preserve preset fields")
    return bom..out
end
return M
