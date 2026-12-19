local B=require("core.debug.bytes")
local M={}
-- Read a single bounded range. If a mapping boundary hides the anchor,
-- retry starting at the anchor. At most one further read past a known hole.
function M.read(request,start,count,anchor,complete)
    if count<1 or count>4096 or count%1~=0 or not B.add(start,count-1) then
        return complete(nil,"Range outside target address space")
    end
    local bytes,attempts,received={},0,0
    local function chunk(pos)
        attempts=attempts+1
        local addr=B.add(start,pos)
        request({memoryReference=addr,offset=0,count=count-pos},function(err,r)
            local data,skip
            if not err then
                data,skip=B.decode(r,addr,count-pos)
                if not data then return complete(nil,skip) end
                for i=1,#data do bytes[pos+i]=data:byte(i) end
                received=received+#data
                local nextpos=pos+#data+skip
                if skip>0 and nextpos<count and attempts<3 then return chunk(nextpos) end
            end
            if attempts<3 and anchor>pos and anchor<count and not bytes[anchor+1]
                and not (err or ""):find("timed out") then return chunk(anchor) end
            if received==0 then return complete(nil,err or "No readable bytes at this location") end
            complete(bytes,received<count and "Partial read. ?? unavailable" or nil)
        end)
    end
    chunk(0)
end

function M.diff(old,current)
    local changes,n={},0
    if old and old.location==current.location and old.scope==current.scope and old.addr==current.addr then
        for i,b in pairs(current.bytes) do
            local prev=old.bytes[i+current.offset-old.offset]
            if prev and prev~=b then changes[i]=true n=n+1 end
        end
    end
    return changes,n
end
function M.insert(history,loc)
    for i,v in ipairs(history) do
        if v.key==loc.key then table.remove(history,i) break end
    end
    history[#history+1]=loc
    if #history>10 then table.remove(history,1) end
    return #history
end
return M
