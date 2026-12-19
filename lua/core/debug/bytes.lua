-- Addresses are canonical target-width hex strings. Only individual digits
-- and bounded offsets ever become Lua numbers.
local M={}
local function convert(s,from,to)
    local digits={0}
    for ch in s:gmatch(".") do
        local carry=tonumber(ch,from)
        for j,v in ipairs(digits) do
            local x=v*from+carry
            digits[j],carry=x%to,math.floor(x/to)
        end
        while carry>0 do
            digits[#digits+1],carry=carry%to,math.floor(carry/to)
        end
    end
    local out={}
    for i=#digits,1,-1 do out[#out+1]=string.format("%x",digits[i]) end
    return table.concat(out)
end

function M.address(s,width)
    if type(s)~="string" or #s>64 or not width then return nil,"Expected a target address" end
    local hex=s:match("^0[xX](%x+)$")
    if s:match("^%d+$") then hex=convert(s,10,16) end
    if not hex then return nil,"Enter decimal digits or 0x followed by hex digits." end
    hex=hex:lower():gsub("^0+","")
    if #hex>width then return nil,"Address exceeds "..width*4 .."-bit range" end
    return "0x"..string.rep("0",width-#hex)..hex
end

function M.add(addr,n)
    if not addr or n%1~=0 or math.abs(n)>2147483647 then return end
    local out={}
    for i=#addr,3,-1 do
        n=n+tonumber(addr:sub(i,i),16)
        out[i-2],n=string.format("%x",n%16),math.floor(n/16)
    end
    if n==0 then return "0x"..table.concat(out) end
end

function M.target(config)
    local path=config.program
    if config.request~="launch" or type(path)~="string" or (vim.uv.fs_stat(path) or {}).type~="file" then return end
    local fd=vim.uv.fs_open(path,"r",0)
    if not fd then return end
    local id=vim.uv.fs_read(fd,6,0)
    vim.uv.fs_close(fd)
    if id and id:sub(1,4)=="\127ELF" then
        return ({8,16})[id:byte(5)],({"Little","Big"})[id:byte(6)]
    end
end

function M.decode(body,start,count)
    if type(body)~="table" or count<1 or count>4096 or M.address(body.address,#start-2)~=start then
        return nil,"Unexpected memory range"
    end
    local data,skip=body.data,body.unreadableBytes
    if data==nil then data="" end
    if skip==nil then skip=0 end
    if type(data)~="string" or #data>math.ceil(count/3)*4 or type(skip)~="number" or skip%1~=0 or skip<0 then
        return nil,"Invalid memory payload"
    end
    local ok,raw=pcall(vim.base64.decode,data)
    if not ok or not raw or vim.base64.encode(raw)~=data or #raw+skip>count then
        return nil,"Malformed memory response"
    end
    return raw,skip
end

M.formats={"Hexadecimal + ASCII","Binary (8-bit)","Unsigned 8-bit","Signed 8-bit","Unsigned 16-bit",
    "Signed 16-bit","Unsigned 32-bit","Signed 32-bit","Unsigned 64-bit","Signed 64-bit","Float32","Float64"}
M.sizes={1,1,1,1,2,2,4,4,8,8,4,8}
function M.value(bytes,i,format,order)
    local n=M.sizes[format]
    if n>1 and not order then return "Choose byte order" end
    local digits={}
    for j=1,n do
        local b=bytes[i+(order=="Little" and n-j or j-1)]
        if not b then return "unavailable" end
        digits[j]=string.format("%02x",b)
    end
    local h=table.concat(digits)
    local value
    if format==2 then
        local bits=convert(h,16,2)
        value=string.rep("0",8-#bits)..bits
    elseif format>=11 then
        -- Decode IEEE-754 without ever loading an arbitrary NaN payload
        -- into a LuaJIT number (some bit patterns represent boxed objects).
        local high=tonumber(h:sub(1,3),16)
        local sign=high>=2048 and "-" or ""
        local bias=n==4 and 127 or 1023
        local exponent=(high%2048)/(n==4 and 8 or 1)
        local fraction=(tonumber(h:sub(4),16)/16^(#h-3))/(n==4 and 8 or 1)
        fraction=fraction+(exponent-math.floor(exponent))
        exponent=math.floor(exponent)
        if exponent==bias*2+1 then value=fraction==0 and sign.."Inf" or "NaN"
        else
            local x=math.ldexp((exponent==0 and 0 or 1)+fraction,math.max(1,exponent)-bias)
            value=sign..string.format(n==4 and "%.9g" or "%.17g",x)
        end
    elseif format%2==0 and h:sub(1,1)>="8" then
        local inv=h:gsub(".",function(c) return string.format("%x",15-tonumber(c,16)) end)
        value="-"..convert(M.add("0x"..inv,1):sub(3),16,10)
    else value=convert(h,16,10) end
    return value,"0x"..h:upper()
end

-- Only literal values can reach an assignment request. Keep the submitted
-- integer string intact, including uint64_t values above 2^53.
function M.kind(t,width)
    if not t or t:match("%f[%w]const%f[%W]") or t:find("%[") then return end
    t=t:gsub("^std::","")
    if t:match("%*$") then return "pointer",width and width*4 end
    if t=="float" or t=="double" or t=="bool" or t=="char" then return t end
    local stripped=t:gsub("^unsigned ",""):gsub("^signed ","")
    local bits=tonumber(t:match("^u?int(%d+)_t$")) or
        ({char=8,short=16,int=32,["long long"]=64,["long"]=width and width*4})[stripped]
    if bits and (bits==8 or bits==16 or bits==32 or bits==64) then
        return t:match("^u") and "unsigned" or "signed",bits
    end
end

function M.literal(s,t,width)
    local kind,bits=M.kind(t,width)
    if #s>80 or not kind then return end
    if kind=="bool" then return s=="true" or s=="false" or s=="1" or s=="0" end
    if kind=="float" or kind=="double" then
        local x=tonumber(s)
        local mantissa=s:match("^(.-)[eE][+-]?%d+$") or s
        if not x or not (mantissa:match("^[+-]?%d+%.?%d*$") or mantissa:match("^[+-]?%.%d+$")) then return end
        if x==0 and mantissa:find("[1-9]") then return end
        if kind=="float" then x=tonumber(require("ffi").new("float",x)) end
        return math.abs(x)<math.huge and (x~=0 or not mantissa:find("[1-9]"))
    end
    if kind=="char" then return s:match("^%d+$") and tonumber(s)<=127 end
    local neg=s:sub(1,1)=="-"
    if neg and kind~="signed" or not bits then return end
    local raw=s:gsub("^-","")
    if raw:match("^0%d") then return end -- ambiguous octal
    local v=M.address(raw,bits/4)
    if not v then return end
    if kind~="signed" then return true end
    local min="0x8"..string.rep("0",bits/4-1)
    return v<min or (neg and v==min)
end
-- Compare the debugger's own evaluation to the requested literal. Keep
-- integer values exact even when a Lua double cannot represent them.
function M.matches(input,value,t,width)
    if type(value)~="string" or not M.literal(input,t,width) then return false end
    if input==value then return true end
    local kind,bits=M.kind(t,width)
    if kind=="bool" then
        return (input=="1" and value=="true") or (input=="0" and value=="false")
    elseif kind=="char" then
        return value=="'"..string.char(tonumber(input)).."'"
    elseif kind=="double" or kind=="float" then
        local a,b=tonumber(input),tonumber(value)
        if not b then return false end
        if kind=="float" then
            local ffi=require("ffi")
            a,b=tonumber(ffi.new("float",a)),tonumber(ffi.new("float",b))
        end
        return a==b
    end
    if input:sub(1,1)~=value:sub(1,1) and (input:sub(1,1)=="-" or value:sub(1,1)=="-") then return false end
    local a=M.address((input:gsub("^-","")),bits/4)
    return a~=nil and a==M.address((value:gsub("^-","")),bits/4)
end
return M
