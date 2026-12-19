local io=require("core.project.observation_io")
local directory=require("core.project.configuration").directory
local identity=require("core.execution").identity
local M={}
local function read(p)
    local dir=directory(false)
    if not dir then return end
    local data,why,st=io.read(dir,dir.."/"..p.file,65536,true)
    assert(data or why=="missing")
    if data then
        p.rev=io.stamp(st)..":"..vim.fn.sha256(data)
        return vim.json.decode(data)
    end
end
-- Persist only simple symbolic paths. Calls, address literals and arbitrary
-- expressions are deliberately confined to the current debugger lifetime.
function M.path(s)
    if type(s)~="string" or #s>512 then return false end
    local rest=s:gsub("^[%a_][%w_]*","",1)
    if rest==s then return false end
    while rest~="" do
        local nextpart=rest:gsub("^%.[%a_][%w_]*","",1):gsub("^%[%d+%]","",1)
            :gsub("^%[%a[%w_]*%]","",1):gsub("^%->[%a_][%w_]*","",1)
        if nextpart==rest then return false end
        rest=nextpart
    end
    return true
end
function M.load(root)
    local p={root=root,id=identity(root),rev=false,file=vim.fn.sha256(root)..".watches.json",list={}}
    local ok,data=pcall(read,p)
    if not ok then p.blocked=true
    elseif data then
        if type(data)~="table" or data.id~=p.id or not vim.islist(data.list) or #data.list>100 then p.blocked=true
        else
            for _,s in ipairs(data.list) do
                if not M.path(s) then p.blocked=true p.list={} break end
                p.list[#p.list+1]={expression=s}
            end
        end
    end
    return p
end
function M.save(p)
    local ok=pcall(function()
        assert(not p.blocked and p.id)
        local list={}
        for _,r in ipairs(p.list) do
            if M.path(r.expression) then list[#list+1]=r.expression end
        end
        local data=vim.json.encode({id=p.id,list=list})
        local dir=directory(true)
        io.replace(dir,p.file,data,p.rev,65536,assert,function()
            assert(directory(false)==dir and p.id==identity(p.root))
        end)
        local raw,_,st=io.read(dir,dir.."/"..p.file,65536,true)
        assert(raw==data)
        p.rev=io.stamp(st)..":"..vim.fn.sha256(raw)
    end)
    if not ok then require("core.project.dialog").notify("Watch preferences changed or unavailable. Kept in this session.") end
end
return M
