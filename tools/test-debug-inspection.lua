local T=dofile("tools/test-env.lua")
local B=require("core.debug.bytes")
local R=require("core.debug.reader")
T.group("target-width addresses and signed offsets stay exact",function()
    local last=B.address("18446744073709551615",16)
    assert(last=="0xffffffffffffffff" and not B.add(last,1))
    assert(B.add(last,-256)=="0xfffffffffffffeff")
    assert(B.address("9007199254740993",16)=="0x0020000000000001")
    assert(B.address("4294967295",8)=="0xffffffff" and not B.address("4294967296",8))
    assert(not B.address("18446744073709551616",16))
    assert(not B.add("0x00000000",-1))
    for _,s in ipairs({""," -1","0x","-42","+2","0xAB;quit","0xa b","3.4","3e3"}) do assert(not B.address(s,16)) end
end)
T.group("typed integers, binary, floating point and unreadable values",function()
    local function decode(hex,f,e)
        local t={}
        for pair in hex:gmatch("..") do t[#t+1]=tonumber(pair,16) end
        return B.value(t,1,f,e or "Big")
    end
    assert(decode("82",2)=="10000010")
    for i,v in ipairs({"255","65535","4294967295","18446744073709551615"}) do
        local h=string.rep("ff",2^(i-1))
        assert(decode(h,i*2+1)==v and decode(h,i*2+2)=="-1")
    end
    assert(decode("8000000000000000",10)=="-9223372036854775808")
    assert(decode("78563412",7,"Little")=="305419896")
    assert(decode("0000a03f",11,"Little")=="1.25")
    assert(decode("c004000000000000",12)=="-2.5")
    assert(decode("7fc00000",11):lower():find("nan"))
    assert(decode("ffffffffffffffff",12)=="NaN")
    assert(decode("0000000000000001",12)=="4.9406564584124654e-324")
    assert(decode("7ff0000000000000",12):lower():find("inf"))
    assert(tonumber((decode("00000001",11)))>0)
    assert(decode("0000",7)=="unavailable" and B.value({[2]=3},1,5,"Little")=="unavailable")
    assert(B.value({},1,5,nil)=="Choose byte order")
end)
T.group("typed assignment rejects executable, overflow and read-only values",function()
    local function ok(s,t) return B.literal(s,t,16) end
    assert(ok("-9223372036854775808","int64_t") and not ok("9223372036854775808","int64_t"))
    assert(ok("18446744073709551615","uint64_t") and not ok("18446744073709551616","uint64_t"))
    assert(ok("0xffffffffffffffff","uint8_t *") and not ok("-1","uint32_t"))
    assert(ok("true","bool") and not ok("2","bool"))
    assert(ok("-2.5e1","float") and not ok("1e99","float"))
    assert(not ok("99","const int") and not ok("1","Record"))
    for _,s in ipairs({"x=1","1+1","1;quit","012","zero()","++x","0x1p2"}) do assert(not ok(s,"int")) end
end)
T.group("bounded reads, partial recovery, holes and malformed adapter data",function()
    local start="0x00100000"
    local function invalid(body) assert(not B.decode(body,start,4)) end
    invalid({address=start,data="!!!?"})
    invalid({address=start,data="YQ==" ,unreadableBytes=4})
    invalid({address=start,data="YQ==" ,unreadableBytes=-1})
    invalid({address=start,data="YWJjZA"})
    invalid({address=start,data=vim.base64.encode("abcdef")})
    invalid({address=B.add(start,1),data="AAAA"})
    local n=0
    R.read(function(req,cb)
        n=n+1
        assert(req.count<=64 and req.offset==0)
        if n==1 then return cb("unmapped") end
        if n==2 then
            assert(req.memoryReference==B.add(start,32))
            return cb(nil,{address=req.memoryReference,data="YQ==",unreadableBytes=3})
        end
        cb(nil,{address=req.memoryReference,data="Yg=="})
    end,start,64,32,function(b,warn)
        assert(warn and not b[1] and b[33]==97 and not b[34] and b[37]==98)
    end)
    assert(n==3)
    R.read(error,start,4097,0,function(data,err) assert(err and not data) end)
    R.read(error,"0xfffffffe",4,0,function(data,err) assert(err and not data) end)
end)
T.group("location identity, history capacity and overlap-only changes",function()
    local h={}
    for i=1,11 do R.insert(h,{key=i}) end
    assert(#h==10 and h[1].key==2)
    assert(R.insert(h,{key=5})==10 and h[10].key==5 and h[4].key==6)
    local old={location="a",scope="s",addr="0x10000000",bytes={1,2,3},offset=-1}
    local new={location="a",scope="s",addr=old.addr,bytes={2,5,9},offset=0}
    local diff,n=R.diff(old,new)
    assert(n==1 and diff[2] and not diff[1] and not diff[3])
    for _,field in ipairs({"location","scope","addr"}) do
        new[field]="different"
        assert(select(2,R.diff(old,new))==0)
        new[field]=old[field]
    end
end)
T.group("discard callbacks after frame, stop, tab or session changes",function(dir,mock)
    local cb,delivered
    local s={current_frame={id=1},stopped_thread_id=3,threads={},config={cwd=dir},
        request_with_timeout=function(_,_,_,_,f) cb=f end}
    local active=s
    mock(package.loaded,"dap",{session=function() return active end})
    local C=require("core.debug.context")
    C.bind(s)
    local c=C.select(s)
    local function send() C.evaluate(c,"x",function() delivered=true end) end
    send() s.current_frame={id=1} cb(nil,{}) assert(not delivered)
    s.current_frame=c.frame
    send() active={} cb(nil,{}) assert(not delivered)
    active=s
    send() C.tab=-1 cb(nil,{}) assert(not delivered)
    C.tab=vim.api.nvim_get_current_tabpage()
    send() C.select(s) cb(nil,{}) assert(not delivered)
    c=C.current
    send() cb(nil,{}) assert(delivered)
end)
T.group("private watches exclude raw addresses, compound expressions and other projects",function(dir)
    local P=require("core.debug.preferences")
    local pref=P.load(dir)
    pref.list={{expression="record.value"},{expression="samples[2]"},{expression="0x1234"},{expression="f()"}}
    P.save(pref)
    local restored=P.load(dir).list
    assert(#restored==2 and restored[1].expression=="record.value")
    vim.fn.mkdir(dir.."/other")
    assert(#P.load(dir.."/other").list==0)
end)
T.group("assignment readback matches literal and retains 64-bit precision",function()
    assert(B.matches("99","99","int",16) and not B.matches("99","42","int",16))
    assert(B.matches("0x63","99","int",16))
    assert(B.matches("1","true","bool",16) and not B.matches("0","true","bool",16))
    assert(not B.matches("99","99","const int",16))
    assert(not B.matches("9007199254740993","9007199254740992","uint64_t",16))
end)
T.finish(8)
