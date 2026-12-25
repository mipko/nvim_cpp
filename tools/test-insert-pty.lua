-- Real xterm input from test-insert-pty.py in a disposable installation.
local root=assert(vim.env.INSERT_FIXTURE)
local api=vim.api
local function log(msg)
    vim.fn.writefile(vim.split(msg,"\n"),root.."/trace","a")
end
local function body()
    return table.concat(api.nvim_buf_get_lines(0,0,-1,false),"\n")
end
local function pause(ms) coroutine.yield(ms) end
local function until_true(check,msg)
    for _=1,300 do
        if check() then return end
        pause(100)
    end
    error(msg)
end
local function send(bytes)
    vim.fn.writefile({bytes},root.."/next","b")
    assert(vim.uv.fs_rename(root.."/next",root.."/keys"))
    pause(220)
end
local esc="\27"
local keys={[1]="OP",[4]="OS",[5]="[15~",[6]="[17~",[7]="[18~",[8]="[19~",
    [9]="[20~",[10]="[21~",[11]="[23~",[12]="[24~"}
local function test()
    local c=require("core.cmake")
    local dap=require("dap")
    local bp=require("dap.breakpoints")
    local file=root.."/main.cpp"
    local exe=root.."/out/demo"
    assert(require("core.project.navigation").open(root))
    pause(650)
    if vim.w.cpp_dialog then send(esc) end
    vim.cmd.edit(file)
    pause(600)
    if vim.w.cpp_dialog then send(esc) end
    local b=api.nvim_get_current_buf()
    local w=vim.t.cpp_center
    local function editor()
        assert(api.nvim_get_current_win()==w and api.nvim_get_current_buf()==b and api.nvim_buf_get_name(b)==file)
        assert(vim.fn.mode()=="n",vim.fn.mode())
    end
    local leaves=0
    api.nvim_create_autocmd("InsertLeave",{buffer=b,callback=function() leaves=leaves+1 end})
    local function press(n,start)
        editor()
        local count=leaves
        send(start or "i")
        assert(vim.fn.mode()=="i")
        if n==9 then
            local cmp=require("blink.cmp")
            if not cmp.is_visible() then cmp.show() end
            until_true(cmp.is_visible,"Blink completion missing")
        end
        send(esc..keys[n])
        assert(leaves==count+1 and vim.fn.mode()=="n","F"..n.." mode "..vim.fn.mode())
        log("F"..n.." left Insert once")
    end
    local function wait()
        until_true(function() return not c.project_context().busy end,"operation timed out")
        pause(350)
        assert(c.project_context().ready)
    end
    for n=1,12 do
        local m=vim.fn.maparg("<F"..n..">","n",false,true)
        assert((m.callback~=nil)==(keys[n]~=nil))
    end
    press(1)
    assert(body():find("Normal / Insert",1,true))
    send(esc)
    press(4)
    assert(vim.b.cpp_help_title=="Build Configuration")
    send(esc)
    assert(not vim.uv.fs_stat(root.."/out"))
    press(4)
    send("\19") -- Ctrl+S
    wait()
    api.nvim_win_set_cursor(w,{10,0})
    press(9,"A // copy_va")
    editor()
    assert(api.nvim_get_current_line():match("// copy_va$") and not require("blink.cmp").is_visible())
    assert(#bp.get(b)[b]==1 and bp.get(b)[b][1].line==10)
    log("Blink dismissed, prefix preserved, one breakpoint at line 10")
    local function save(n,start)
        press(n,start)
        assert(body():find("Save All") and vim.bo[b].modified)
        send("\r")
        wait()
        assert(not vim.bo[b].modified)
    end
    for _,n in ipairs({5,6,7}) do
        press(n)
        assert(body():find("Save All"))
        send(esc)
        editor()
        assert(vim.bo.modified and not vim.uv.fs_stat(exe) and not vim.fn.readfile(file)[10]:find("//"))
        assert(not dap.session() and not vim.uv.fs_stat(root.."/ran"))
    end
    save(7)
    assert(vim.fn.executable(exe)==1 and vim.fn.readfile(file)[10]:match("// copy_va$"))
    local stops,starts,exits=0,0,0
    dap.listeners.before.launch.insert_test=function() starts=starts+1 end
    dap.listeners.after.event_stopped.insert_test=function() stops=stops+1 end
    dap.listeners.after.event_exited.insert_test=function(_,e) if e.exitCode==0 then exits=exits+1 end end
    local function frame(idx,line,other)
        until_true(function() return stops>=idx and dap.session() and dap.session().current_frame end,"no frame")
        pause(500)
        local f=dap.session().current_frame
        log("stop "..stops.." at "..f.name.." line "..f.line)
        assert(stops==idx and f.source.path==file and (f.line==line or f.line==other) and dap.session().config.program==exe)
        editor()
    end
    local function value(kind)
        local s=dap.session()
        local result
        s:request("evaluate",{frameId=s.current_frame.id,expression="value",context="watch"},
            function(err,r) result=r or err end)
        until_true(function() return result end,"no variable")
        assert(result.type==kind and result.result=="10",vim.inspect(result))
        log("LLDB value = 10, type "..kind)
    end
    press(5)
    frame(1,10)
    value("const int")
    send(" dx")
    until_true(function() return not dap.session() end,"debugger still active")
    pause(600)
    require("core.workspace").focus()
    api.nvim_win_set_cursor(w,{9,4})
    save(5,'"_caw') -- remove const and following space, still in Insert
    frame(2,10)
    value("int")
    press(11) frame(3,4)
    press(10) frame(4,5)
    press(12) frame(5,10,11) -- return site or following line, depending on line tables
    local prev=exits
    press(5)
    until_true(function() return exits==prev+1 and not dap.session() end,"continue failed")
    pause(550)
    assert(starts==2)
    require("core.workspace").focus()
    local function runs() return vim.fn.readfile(root.."/ran") end
    assert(vim.deep_equal(runs(),{"10"}))
    save(6,"A // run")
    until_true(function() return #runs()==2 end,"run failed")
    press(8)
    wait()
    local results=vim.fn.readfile(root.."/out/Testing/Temporary/LastTest.log")
    assert(vim.tbl_contains(results,"Test Passed."))
    log("F8 CTest passed")
    local function digest() return vim.fn.system({"sha256sum",exe}) end
    local old=digest()
    for _,n in ipairs({6,5,7}) do
        save(n,"Go#error insert_failure")
        assert(body():find("Build Failed") and body():find("previous executable"))
        assert(vim.inspect(vim.fn.getqflist()):find("insert_failure"))
        assert(starts==2 and not dap.session() and #runs()==2 and digest()==old)
        send(esc)
        editor()
        log("F"..n.." failure retained diagnostics, no stale launch")
    end
end
local task=coroutine.create(test)
local function resume()
    local ok,ms=coroutine.resume(task)
    if not ok then
        log(debug.traceback(task,tostring(ms)).."\n"..body():sub(1,600).."\n"..vim.fn.execute("messages"):sub(-600))
        vim.cmd("cquit 1")
    elseif coroutine.status(task)=="dead" then
        log("PASS")
        vim.cmd("qa!")
    else vim.defer_fn(resume,ms) end
end
vim.schedule(resume)
