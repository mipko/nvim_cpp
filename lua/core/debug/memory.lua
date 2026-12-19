local api=vim.api
local C=require("core.debug.context")
local B=require("core.debug.bytes")
local R=require("core.debug.reader")
local D=require("core.debug.dock")
local S=require("core.project.surface")
local dialog=require("core.project.dialog")
local M={}
local history,pos,seq={},0,0
local snapshot,problem,loading
local format,override,height=1
local stride=16
local function window() return D.win("Memory") end
local function valid(c,id) return seq==id and C.live(c) and window()~=nil end
local function allowed(c)
    if not c then return end
    if not c.session.capabilities.supportsReadMemoryRequest then
        dialog.review({title="Memory Inspection",lines={{"! This debug adapter does not provide memory reads.","IdeWarn"},
            "You can continue debugging and use Watches normally.","No memory has been read."},actions={"Close"}},function() end)
        return
    end
    if not C.width or c.session.config.type~="lldb-dap" then
        C.notify("Cannot determine local LLDB target address width")
        return
    end
    return true
end
local function title(loc)
    if not loc then return "No location" end
    return (loc.expr or "Address").." | "..loc.kind.." | "..(loc.pin and "Pinned address" or "Following expression")
end
local function order()
    return override or C.endian
end
local function byteorder()
    return (order() or "Unknown")..(override and " (override)" or " (target)")
end

function M.draw()
    local w=window()
    if not w then return end
    local width,h=api.nvim_win_get_width(w),api.nvim_win_get_height(w)-1
    local narrow=width<88
    local loc=history[pos]
    local live=C.live(C.current)
    local snap=snapshot
    local status=not C.session and "No active session" or not live and "Running - last paused snapshot"
        or loading and "Loading..." or problem and "Stale" or "Paused"
    local out={}
    local function line(s,group) out[#out+1]={{" "..S.fit(s,width-1),group}} end
    local fmt=format==1 and (narrow and "HEX" or "HEX + ASCII") or B.formats[format]
    local tail=" | "..status.." | "..fmt
    line(S.fit(title(loc),math.max(6,width-1-#tail))..tail,live and "IdeLabel" or "IdeWarn")
    local cursor=1
    if problem then
        if not snap and loc and loc.addr then line("Last address "..loc.addr,"IdeAccent") end
        line("! "..problem,"IdeError")
        if not snap then line("r Retry   g Address   Ctrl+Q Hide","IdeLabel") end
    end
    if snap and loc then
        local muted=not live or problem or loading
        local addr=snap.addr
        local range=snap.start.." - "..B.add(snap.start,snap.count-1)
        local detail=(muted and "Last " or "Anchor ")..addr
        if width>=74 then detail=detail.."   Range "..range else detail=detail.."   "..snap.count.." bytes" end
        line(detail,"IdeAccent")
        if format>2 then line(byteorder().."  |  "..B.sizes[format].."-byte units from range start","IdeLabel") end
        if not muted and (snap.warn or snap.changed>0) then
            local suffix=snap.changed==1 and " byte changed" or " bytes changed"
            line((snap.warn or "")..(snap.changed>0 and " * "..snap.changed..suffix or ""),"IdeWarn")
        end
        local typed=format>1
        stride=typed and B.sizes[format] or width>=#addr+70 and 16 or width>=#addr+36 and 8 or 4
        local ascii=not typed and width>=#addr+5+stride*4
        local rawWidth=stride*3+1
        local hdr=string.format("%-"..(#addr+1).."s"," ADDRESS")
        if typed then
            hdr=hdr..string.format("%-"..math.max(10,rawWidth).."s"," RAW").." VALUE"
            if width>=85 then hdr=hdr.."                    HEX" end
        else
            for j=0,stride-1 do hdr=hdr..string.format(" %02X",j) end
            if ascii then hdr=hdr.."  ASCII" end
        end
        line(hdr,"IdeLabel")
        local count=math.max(1,h-#out-(narrow and 2 or 1))
        local selected=math.max(0,math.min(snap.count-1,snap.selection))
        local row=math.floor(selected/stride)
        local top=math.max(0,math.min(row-math.floor(count/2),math.ceil(snap.count/stride)-count))
        for r=top,math.min(top+count-1,math.ceil(snap.count/stride)-1) do
            local first=r*stride
            local anchor=first<=-snap.offset and -snap.offset<first+stride
            local spans={{(anchor and ">" or " ")..(row==r and ":" or " ")..B.add(snap.start,first),
                muted and "IdeMuted" or anchor and "IdeAnchor" or "IdeAccent"},focus=row==r and "IdeInspectionRow"}
            if row==r then cursor=#out+1 end
            local chars={}
            for j=first+1,first+stride do
                local b=snap.bytes[j]
                local change=snap.changes[j] and not muted
                local here=j-1==selected
                local marker=change and "*" or here and "|" or " "
                spans[#spans+1]={marker..(b and string.format("%02X",b) or "??"),
                    muted and "IdeMuted" or change and "IdeChanged" or not b and "IdeWarn" or
                    here and "IdePrimary" or j-1==-snap.offset and "IdeAnchor" or nil}
                chars[#chars+1]=not b and "?" or b>=32 and b<=126 and string.char(b) or "."
            end
            if ascii then spans[#spans+1]={"  "..table.concat(chars),muted and "IdeMuted" or "IdeLabel"} end
            if typed then
                local value,hex=B.value(snap.bytes,first+1,format,order())
                local gap=math.max(2,11-rawWidth)
                if width<#addr+2+stride*3+gap+#value then
                    -- Narrow typed view keeps the exact number. HEX exposes raw bytes.
                    spans={spans[1]}
                end
                spans[#spans+1]={string.rep(" ",gap)..value,muted and "IdeMuted" or "IdeValue"}
                if width>=#addr+2+stride*3+gap+26+#(hex or "") and hex then
                    spans[#spans+1]={string.rep(" ",math.max(1,25-#value))..hex,"IdeLabel"}
                end
            end
            out[#out+1]=spans
        end
    elseif not problem then
        line(loc and "Waiting for current bytes" or "Inspect a variable or press g for an address","IdeMuted")
    end
    local hist=string.format("History %d/%d",pos,#history)
    while #out<h-(narrow and 2 or 1) do out[#out+1]={} end
    if narrow then
        line(hist.."  ^K Older  ^J Newer","IdeLabel")
        line("g Addr  f Format  [ ] Page  ? Help","IdeLabel")
    else line(hist.."  Ctrl+k Older  Ctrl+j Newer   g Address   [ ] Page   f Format   ? Help","IdeLabel") end
    S.paint(D.buffer("Memory"),out)
    api.nvim_win_set_cursor(w,{cursor,0})
    api.nvim_win_call(w,function() vim.fn.winrestview({topline=1,leftcol=0}) end)
end
local function open()
    if not window() then
        D.clear_bottom()
        if vim.o.columns<100 then D.hide("Watches") D.hide("Scopes") end
        D.bottom(math.min(height or 16,math.floor(vim.o.lines*.48)))
        api.nvim_win_set_buf(0,D.buffer("Memory"))
        D.style(api.nvim_get_current_win(),"Memory Inspector")
        vim.wo.winfixheight=true
    else api.nvim_set_current_win(window()) end
    M.draw()
end

-- Only explicit variable paths are formed here. LLDB's pointer variable
-- memoryReference identifies storage. Pointee requires a separate typed
-- numeric cast, never extraction from a pretty-printed pointer summary.
local function resolve(c,loc,cb)
    if loc.pin then return cb(nil,loc.addr) end
    if loc.scope~=c.scope then return cb("Location is out of scope") end
    local expr=loc.expr
    local target=loc.kind=="Pointee"
    local value=target and "("..expr..")" or "&("..expr..")"
    C.evaluate(c,"(unsigned long long)("..value..")",function(err,r)
        if err then return cb("No addressable storage: "..err) end
        local addr=B.address(r.result,C.width)
        if not addr then return cb("Cannot resolve address") end
        if target and addr:match("^0x0+$") then return cb("Null pointer. Select pointer storage instead.") end
        cb(nil,addr)
    end)
end
local active,queued
local function dispatch(c,id,loc,resolved)
    if not valid(c,id) then return end
    if active then queued=function() dispatch(c,id,loc,resolved) end return end
    local token={}
    active=token
    local function finish(bytes,why,snap)
        if active~=token then return end
        active=nil
        if valid(c,id) then
            loading=false
            if bytes then
                snap.bytes=bytes
                snap.warn=why
                snap.changes,snap.changed=R.diff(snapshot,snap)
                snapshot=snap
            else problem=why end
            M.draw()
        end
        local nextread=queued
        queued=nil
        if nextread then nextread() end
    end
    local function read(err,addr)
        if not valid(c,id) or err then return finish(nil,err) end
        if loc.addr~=addr and not loc.forward then loc.offset=nil loc.selection=nil end
        loc.addr=addr
        local off=loc.offset
        if not off then
            off=loc.forward and 0 or -loc.count/2-tonumber(addr:sub(-1),16)
            if not B.add(addr,off) then off=0 end
            if not B.add(addr,off+loc.count-1) then
                if loc.forward then return finish(nil,"Range exceeds target address space") end
                off=1-loc.count
            end
            loc.offset=off
        end
        local start=B.add(addr,off)
        if not start then return finish(nil,"Address out of range") end
        local snap={location=loc.key,scope=c.scope,addr=addr,start=start,offset=off,count=loc.count,
            selection=loc.selection or math.max(0,-off)}
        R.read(function(args,cb)
            if not valid(c,id) then return finish() end
            C.request(c,"readMemory",args,cb)
        end,start,loc.count,-off,function(data,why) finish(data,why,snap) end)
    end
    if resolved then read(nil,resolved) else resolve(c,loc,read) end
end
local function refresh(resolved)
    seq=seq+1
    local id,c,loc=seq,C.current,history[pos]
    problem,loading=nil,false
    if not window() then return end
    if loc and C.live(c) and c.session.capabilities.supportsReadMemoryRequest then
        loading=true
        vim.defer_fn(function() dispatch(c,id,loc,resolved) end,55)
    end
    M.draw()
end
function M.refresh() refresh() end
function M.invalidate(ended)
    seq=seq+1
    active,queued,problem,loading=nil,nil,nil,nil
    if ended then
        history,pos,snapshot,override={},0,nil,nil
        S.paint(D.buffer("Memory"),{})
    end
    M.draw()
end
local function navigate(c,loc)
    local win=api.nvim_get_current_win()
    local buf=api.nvim_get_current_buf()
    local cursor=api.nvim_win_get_cursor(win)
    local function current()
        return api.nvim_get_current_win()==win and api.nvim_get_current_buf()==buf
            and vim.deep_equal(api.nvim_win_get_cursor(win),cursor)
    end
    seq=seq+1
    local id=seq
    resolve(c,loc,function(err,addr)
        if not C.live(c) or id~=seq then return end
        if not current() then loading=false M.draw() return end
        if err then loading=false M.draw() return C.notify(err) end
        loc.addr=addr
        loc.key=table.concat({loc.scope or "",loc.kind,loc.expr or addr},"|")
        loc.count=loc.count or (history[pos] or {}).count or 256
        pos=R.insert(history,loc)
        snapshot=nil
        open()
        refresh(addr)
    end)
end
function M.inspect(expr,kind)
    local c=C.get()
    if not allowed(c) then return end
    if not expr or not require("core.debug.preferences").path(expr) then return C.notify("Select an addressable variable, member or array element") end
    local source=api.nvim_get_current_win()
    local buf=api.nvim_get_current_buf()
    local cursor=api.nvim_win_get_cursor(source)
    seq=seq+1
    local id=seq
    C.evaluate(c,expr,function(err,r)
        if api.nvim_get_current_win()~=source or api.nvim_get_current_buf()~=buf
            or not vim.deep_equal(api.nvim_win_get_cursor(source),cursor) then return end
        if id~=seq then return end
        if err then return C.notify("Cannot evaluate: "..err) end
        local pointer=(r.type or ""):find("%*%s*[%a%s]*$")~=nil
        if kind=="Pointee" and not pointer then return C.notify("Select a pointer to inspect its target") end
        local function choose(k)
            if C.live(c) and seq==id then navigate(c,{expr=expr,scope=c.scope,kind=k}) end
        end
        if kind or not pointer then return choose(kind or "Storage") end
        for i=#history,1,-1 do
            local v=history[i]
            if v.expr==expr and v.scope==c.scope then return choose(v.kind) end
        end
        dialog.review({title="Inspect Memory",project="Expression   "..expr,lines={"Type         "..r.type,""},
            choices={{"Pointer target ("..expr..")","Inspect the address stored in the pointer."},
                {"Pointer storage (&"..expr..")","Inspect the bytes of the pointer variable itself."}},
            actions={"Cancel","Inspect"},help="Up/Down Select    Enter Inspect    Esc Cancel"},
            function(value,i) if value and value~="Cancel" then choose(i==1 and "Pointee" or "Storage") end end)
    end)
end
function M.address(initial)
    local c=C.get()
    if not allowed(c) then return end
    local view={label="View",index=1,"Around address","From address"}
    local count={label="Bytes",index=3,"64","128","256","512","1024"}
    dialog.compact({title="Go to Memory Address",label="Address",initial=initial or "",
        choices={view,count},note="Enter a hexadecimal or decimal address.",action="Inspect",
        submit=function(s,done)
            local addr,why=B.address(s,C.width)
            if addr and view.index==2 and not B.add(addr,tonumber(count[count.index])-1) then
                return done("Range exceeds target address space")
            end
            done(why,addr)
        end,done=function(addr)
            if addr and C.live(c) then navigate(c,{addr=addr,pin=true,kind="Raw",forward=view.index==2,count=tonumber(count[count.index])}) end
        end})
end
function M.format()
    if not window() then return C.notify("Open Memory Inspector first") end
    dialog.select(B.formats,{prompt="Memory Format",active=B.formats[format],subtitle="Same bytes   |   Byte order: "..byteorder()},function(_,i)
        if i then format=i M.draw() end
    end)
end
function M.toggle()
    if not C.available() then return end
    if window() then D.hide("Memory") else open() M.refresh() end
end
local function travel(delta)
    if not history[pos+delta] then return C.notify(delta<0 and "No older location" or "No newer location") end
    pos=pos+delta
    snapshot=nil
    M.refresh()
end
local function page(delta)
    local loc=history[pos]
    if not loc or not loc.offset or not C.get() then return end
    local offset=loc.offset+delta*loc.count
    if delta==0 then offset=nil end
    if offset and not (B.add(loc.addr,offset) and B.add(loc.addr,offset+loc.count-1)) then
        return C.notify("End of address space")
    end
    loc.offset,loc.selection=offset,delta~=0 and 0 or nil
    M.refresh()
end
function M.setup()
    local function bind(keys,fn,label) D.bind("Memory",keys,fn,label) end
    bind({"g"},function() M.address() end,"Go to address")
    bind({"f"},M.format,"Memory Format")
    bind({"b"},function()
        local target="Target ("..(C.endian or "unknown")..")"
        dialog.select({target,"Little","Big"},{prompt="Byte Order",active=override or target},function(s)
            if s then override=s~=target and s or nil M.draw() end
        end)
    end,"Byte order")
    bind({"r"},M.refresh,"Refresh memory")
    bind({"<Home>"},function() page(0) end,"Return to anchor")
    bind({"p"},function()
        local loc=history[pos]
        if not loc or not C.get() then return end
        if not loc.expr then return C.notify("Raw address is pinned") end
        loc.pin=not loc.pin
        M.refresh()
    end,"Pin or follow expression")
    bind({"y"},function()
        if snapshot then
            vim.fn.setreg('"',B.add(snapshot.start,snapshot.selection))
            C.notify("Selected address copied to unnamed register")
        end
    end,"Copy selected address")
    for _,delta in ipairs({-1,1}) do
        local key=delta==1 and "]" or "["
        bind({key},function() page(delta) end,"Move one page")
        bind({key.."b",delta==1 and "<C-j>" or "<C-k>"},function() travel(delta) end,delta==1 and "Newer location" or "Older location")
    end
    for key,dir in pairs({j=1,k=-1,h=-1,l=1,["<Down>"]=1,["<Up>"]=-1}) do
        bind({key},function()
            if not snapshot or loading then return end
            local step=(key=="h" or key=="l") and 1 or stride
            snapshot.selection=math.max(0,math.min(snapshot.count-1,snapshot.selection+dir*step))
            history[pos].selection=snapshot.selection
            M.draw()
        end,"Move selection")
    end
    bind({"?"},function()
        dialog.review({title="Memory Inspector",lines={title(history[pos]),
            snapshot and snapshot.start.." - "..B.add(snapshot.start,snapshot.count-1) or "No snapshot",
            "Ctrl+k / [b Older     Ctrl+j / ]b Newer","[ / ] Page    j/k Row   h/l Byte   Home Anchor",
            "g Address   f Format   b Byte order   r Refresh","p Pin or follow   y Copy address   Ctrl+Q Hide",
            "> Anchor row    : Selected row   | Byte   * Changed   ?? Unavailable"},actions={"Close"},help="Enter or Esc Close"},function() end)
    end,"Memory keys")
    api.nvim_create_autocmd("BufWinLeave",{buffer=D.buffer("Memory"),callback=function()
        if window() then height=api.nvim_win_get_height(window()) end
        seq=seq+1
        queued=nil
    end})
end
return M
