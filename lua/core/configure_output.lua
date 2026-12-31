-- Configure transcripts are session data. Only the coordinator starts jobs.
local M={}
local view=require("core.configure_view")
local api=vim.api
local S=require("core.project.surface")
local plan=require("core.project.preset_plan")
local history,serial,total,lost={},0,0,false
local limit=1024*1024
local viewer={}
local now=vim.uv.hrtime
local function safe(s)
    s=s:gsub("\27%].-\7",""):gsub("\27%].-\27\\",""):gsub("\27%[[%d;:?]*[%a]","")
        :gsub("[%z\1-\8\11-\31\127]","")
    if not s:find("[:=]") and not s:find("gh[pousr]_") and not s:find("PRIVATE KEY",1,true)
        and not s:lower():find("bearer ") then return s end
    if plan.secrets(s) or s:lower():find("bearer ") then return "[redacted]" end
    for key in s:gmatch("%f[%w_%-]([%w_%-]+)%s*[:=]") do
        if plan.sensitive(key) then return "[redacted]" end
    end
    return s
end
local function command(args)
    local words={}
    local hide=false
    for _,arg in ipairs(args) do
        local word=hide and "[redacted]" or safe(arg)
        if arg:match("^%-") and arg:find("=") and plan.sensitive(arg:match("^[^=]+")) then word="[redacted]" end
        hide=arg:match("^%-") and plan.sensitive(arg) and not arg:find("=")
        words[#words+1]=word:match("^[%w_./:=+%-]+$") and word or vim.fn.shellescape(word)
    end
    return "$ "..table.concat(words," ")
end
local function visible()
    return viewer.win and api.nvim_win_is_valid(viewer.win) and api.nvim_win_get_buf(viewer.win)==viewer.buf
end
local function matches(a,ctx)
    return a.root==ctx.root and (not ctx.identity or ctx.identity==a.identity) and a.preset==ctx.preset and a.dir==ctx.dir and
        (not ctx.configuration or ctx.configuration==a.configuration)
end
function M.find(root,id)
    for _,a in ipairs(history) do if a.id==id and a.root==root then return a end end
end
function M.latest(ctx)
    for i=#history,1,-1 do if matches(history[i],ctx) then return history[i] end end
end
local function trim(a)
    local count=0
    for i=#history,1,-1 do
        local b=history[i]
        if matches(b,a) then
            count=count+1
            if count>5 then b.evict=true end
        end
    end
    while true do
        local candidate
        for i,b in ipairs(history) do
            if b.evict then candidate=i break end
            if b~=a and (not candidate or b.used<history[candidate].used) then candidate=i end
        end
        if not candidate or (not history[candidate].evict and total<=8*limit and #history<=96) then break end
        local b=table.remove(history,candidate)
        total=total-b.size
        b.head,b.tail,b.evicted,b.drivers="","",true,nil
        b.headStyle,b.tailStyle="",""
        lost=true
    end
end
local function flush(a)
    local s=table.concat(a.batch)
    local styles=table.concat(a.styles)
    a.batch,a.styles,a.bytes={},{},0
    local prev=a.size
    if #a.head<65536 then
        a.head,a.headStyle=a.head..s,a.headStyle..styles
    else
        a.tail,a.tailStyle=a.tail..s,a.tailStyle..styles
    end
    if #a.head+#a.tail>limit-4096 then
        local at=#a.head+#a.tail-limit+65536
        local cut=a.tail:find("\n",at,true) or #a.tail
        local _,n=a.tail:sub(1,cut):gsub("\n","")
        a.tail,a.tailStyle=a.tail:sub(cut+1),a.tailStyle:sub(n+1)
        a.cut=(a.cut or 0)+n
        a.truncated=true
    end
    a.size=#a.head+#a.tail
    total=total+a.size-prev
    if total>8*limit then trim(a) end
    a.changed=true
end
local function append(a,s)
    a.block=view.classify(s,a.block)
    a.styles[#a.styles+1]=a.block or "."
    a.batch[#a.batch+1]=s
    a.bytes=a.bytes+#s
    if a.bytes>=16384 then flush(a) end
end
local function feed(a,k,chunk)
    if a.ended or a.evicted then return end
    local text=a[k]..(chunk or "")
    local pos=1
    while true do
        local stop=text:find("\n",pos,true)
        if not stop and chunk then break end
        local s=text:sub(pos,stop and stop-1 or -1)
        if not a[k.."Skip"] and (#s>0 or stop) then
            if #s>32768 then append(a,"[long line omitted]\n") a.truncated=true
            else append(a,safe(s).."\n") end
        end
        a[k.."Skip"]=nil
        if not stop then pos=#text+1 break end
        pos=stop+1
    end
    a[k]=text:sub(pos)
    if #a[k]>32768 then
        if not a[k.."Skip"] then append(a,"[long line omitted]\n") end
        a[k],a[k.."Skip"],a.truncated="",true,true
    end
end
function M.text(a)
    if a.bytes>0 then flush(a) end
    return a.head..(a.truncated and "\n[output truncated]\n" or "")..a.tail
end
function M.result(a)
    if not a then return "No history" end
    local duration=((a.ended or now())-a.started)/1e9
    return ("%s  %.2f s"):format(a.state,duration)
end
local function list(root)
    local items={}
    for _,a in ipairs(history) do if a.root==root and (not viewer.identity or viewer.identity==a.identity) then items[#items+1]=a end end
    return items
end
local function details()
    local a=viewer.a
    if not a then return end
    local lines={a.when.."    "..M.result(a),"Root / cwd      "..a.root,"Build tree      "..a.dir,
        "Preset / direct "..a.preset,"Configuration   "..(a.configuration or "Unknown"),
        "Generator       "..(a.generator or "Unknown"),a.command,
        "Exit / signal   "..tostring(a.code or "-").." / "..tostring(a.signal or "-"),
        "Verification    "..(a.reason or "Pending"),"Delivery across streams is approximate."}
    vim.list_extend(lines,a.drivers or {})
    if lost then table.insert(lines,"Older session history evicted.") end
    require("core.project.preset_pages").lines("Configure Details",lines)
end
local function historyIndex(a)
    local items=list(viewer.root)
    for i,b in ipairs(items) do if a==b then return i,#items end end
    return 0,#items
end
local function draw(force)
    if not visible() then return end
    local w,b,a=viewer.win,viewer.buf,viewer.a
    if not force and api.nvim_win_get_cursor(w)[1]~=api.nvim_buf_line_count(b) then viewer.follow=false end
    view.header(w,a,a and M.result(a) or "")
    local i,count=0,0
    if a then i,count=historyIndex(a) end
    viewer.index,viewer.count,viewer.lost=i,count,lost
    if force or not a or a.changed or a.evicted or a.bytes>0 then
        local saved=not viewer.follow and not force and api.nvim_win_call(w,vim.fn.winsaveview)
        local text=not a and "No configure output for this configuration." or a.evicted and "Session history evicted."
            or M.text(a)
        view.body(viewer,a,text)
        viewer.line=nil
        if a then a.changed=false end
        if viewer.follow then
            api.nvim_win_set_cursor(w,{api.nvim_buf_line_count(b),0})
            api.nvim_win_call(w,function() vim.cmd("normal! zb") end)
        elseif saved then api.nvim_win_call(w,function() vim.fn.winrestview(saved) end) end
    end
    view.footer(viewer)
end
local function watch()
    if viewer.timer or not visible() or not viewer.a or viewer.a.final then return end
    viewer.timer=vim.defer_fn(function() viewer.timer=nil draw(false) watch() end,160)
end
local function hide()
    local origin,back=viewer.origin,viewer.back
    viewer.back=nil
    if viewer.a then viewer.a.hidden=true end
    if visible() then api.nvim_win_hide(viewer.win) end
    if origin and api.nvim_win_is_valid(origin) and api.nvim_win_get_tabpage(origin)==api.nvim_get_current_tabpage() then
        api.nvim_set_current_win(origin)
        if back then back() end
    end
end
function M.detach(root)
    if viewer.root~=root then return end
    viewer.back,viewer.a,viewer.root,viewer.rendered=nil,nil,nil,nil
    if visible() then api.nvim_win_hide(viewer.win) end
    if viewer.buf and api.nvim_buf_is_valid(viewer.buf) then S.paint(viewer.buf,{}) end
end
function M.open(ctx,auto,back,exact)
    local origin=api.nvim_get_current_win()
    local a=exact or M.latest(ctx)
    if visible() and viewer.tab~=api.nvim_get_current_tabpage() then
        if auto then return end
        api.nvim_win_hide(viewer.win)
    end
    if not viewer.buf or not api.nvim_buf_is_valid(viewer.buf) then
        local b=api.nvim_create_buf(false,true)
        viewer.buf=b
        viewer.rendered=nil
        vim.bo[b].bufhidden="hide"
        vim.bo[b].modeline=false
        vim.b[b].cpp_help_title="Configure Output"
        vim.b[b].cpp_panel="Configure Output"
        api.nvim_create_autocmd("BufWinLeave",{buffer=b,callback=function()
            if viewer.a then viewer.a.hidden=true end
            if viewer.back then
                local callback=viewer.back
                viewer.back=nil
                local session=require("core.project.session")
                local epoch=session.active
                vim.schedule(function() if epoch==session.active then callback() end end)
            end
        end})
        local function bind(k,fn,desc) vim.keymap.set("n",k,fn,{buffer=b,nowait=true,silent=true,desc=desc}) end
        bind("q",hide,"Hide configure output")
        bind("<C-q>",hide,"Hide configure output")
        bind("d",details,"Configure details")
        bind("y",function()
            local selected=viewer.a
            if not selected or selected.evicted or not visible() or viewer.win~=api.nvim_get_current_win()
                or selected.root~=viewer.root or selected.identity~=viewer.identity then return end
            require("core.clipboard").copy(selected.command.."\n"..M.text(selected))
        end,"Copy retained configure attempt")
        for key,delta in pairs({["["]=-1,["]"]=1}) do
            bind(key,function()
                local items=list(viewer.root)
                local i=viewer.a and historyIndex(viewer.a) or #items+1
                local item=items[i+delta]
                if item then
                    viewer.a,viewer.manual,viewer.follow=item,true,true
                    item.used=now()
                    draw(true) watch()
                end
            end,"Configure history")
        end
        api.nvim_create_autocmd("CursorMoved",{buffer=b,callback=function()
            if not visible() or api.nvim_get_current_win()~=viewer.win then return end
            local tail=api.nvim_win_get_cursor(0)[1]==api.nvim_buf_line_count(b)
            if tail~=viewer.follow then viewer.follow=tail view.footer(viewer) end
        end})
        api.nvim_create_autocmd("WinScrolled",{buffer=b,callback=function()
            if visible() then view.footer(viewer) end
        end})
        api.nvim_create_autocmd({"WinResized","VimResized"},{callback=function() if visible() then draw(false) end end})
    end
    if not visible() then
        require("core.workspace").bottom(12)
        viewer.win=api.nvim_get_current_win()
        api.nvim_win_set_buf(viewer.win,viewer.buf)
        S.style(viewer.win)
        api.nvim_win_set_height(viewer.win,math.min(16,math.max(5,math.floor(vim.o.lines*.42))))
        vim.wo.number=false vim.wo.relativenumber=false vim.wo.signcolumn="no"
        vim.wo.foldcolumn="0" vim.wo.scrolloff=1 vim.wo.colorcolumn=""
        vim.w.cpp_output=true
        viewer.tab=api.nvim_get_current_tabpage()
    end
    if origin~=viewer.win then viewer.origin=origin end
    viewer.identity=ctx.identity or a and a.identity
    viewer.back,viewer.root,viewer.a,viewer.follow,viewer.manual=back,ctx.root,a,true,false
    if a then a.hidden=false a.used=now() end
    draw(true) watch()
    if auto and api.nvim_win_is_valid(origin) then api.nvim_set_current_win(origin)
    else api.nvim_set_current_win(viewer.win) end
end

function M.start(op,s,args,fresh,temporary)
    serial=serial+1
    local a={root=op.root,identity=op.identity,dir=s.dir,preset=s.name,configuration=s.selected or s.configuration,
        generator=s.generator,id=serial,head="",tail="",headStyle="",tailStyle="",styles={},batch={},bytes=0,size=0,out="",err="",started=now(),used=now(),
        when=os.date("%Y-%m-%d %H:%M:%S"),tab=op.tab,state="Running",command=command(args),fresh=fresh,temporary=temporary}
    op.attempt=a
    history[#history+1]=a
    trim(a)
    if fresh or visible() and viewer.root==a.root and not viewer.manual and not temporary then M.open(a,true,nil,a) end
    return a
end
function M.reader(a,k)
    return function(err,s) if not err then feed(a,k,s) end end
end
function M.exit(a,r)
    if not a or a.ended then return end
    for k,v in pairs({out=r.stdout or "",err=r.stderr or ""}) do
        if v~="" then feed(a,k,v) end
        feed(a,k,nil)
    end
    a.code,a.signal,a.ended=r.code,r.signal,now()
    a.state="Checking"
    return M.text(a)
end
function M.finish(a,status,reason)
    if not a or a.final then return end
    local success=status=="completed"
    a.state=status=="cancelled" and "Canceled" or not a.ended and "Failed to start"
        or (a.signal or 0)~=0 and "Signal "..a.signal or a.code~=0 and "Failed exit "..tostring(a.code)
        or success and "Exit 0" or "Verification failed"
    a.reason=success and "Verified" or safe(tostring(reason or status)):sub(1,1024)
    a.final,a.ended=true,a.ended or now()
    trim(a)
    if visible() and viewer.a==a then draw(false)
    elseif not success and not a.hidden and not a.temporary and status~="cancelled"
        and a.tab==api.nvim_get_current_tabpage() and not (visible() and viewer.manual)
        and #api.nvim_list_uis()>0 and require("core.execution").root()==a.root then M.open(a,true,nil,a) end
end
return M
