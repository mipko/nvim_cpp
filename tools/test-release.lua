-- Final validation regressions. Use only through the isolated runner.
local T=dofile("tools/test-ownership-env.lua")
local uv,api=vim.uv,vim.api

T.group("release F4 list output and F8 success and failure stay observable",function(dir,mock,trace)
    local h=T.work(dir,mock,trace,[[
enable_testing()
add_test(NAME result COMMAND Sample)
]],true)
    local selections=0
    mock(require("core.project.dialog"),"open",function(form)
        local options=vim.tbl_map(function(item) return item.value end,form.fields[1].options)
        assert(form.title=="Build Configuration" and vim.tbl_contains(options,"gcc-debug"))
        selections=selections+1
        local values={preset="gcc-debug",compiler="default"}
        form.on_change(values,"preset")
        form.validate(values)
        form.on_submit(values)
    end)
    mock(vim,"system",function(args,opt,cb)
        assert(opt.cwd==h.root and (args[1]=="cmake" or args[1]=="ctest"))
        return T.system(args,opt,cb)
    end)
    h.c.select_preset()
    h.wait()
    assert(selections==1 and h.c.project_context().preset=="gcc-debug",h.logs())
    h.c.test()
    h.wait()
    assert(h.logs():find("100%% tests passed") and h.logs():find("out of 1"),h.logs())
    T.write(h.root.."/main.cpp","int main(){return 7;}\n")
    h.c.test()
    h.wait()
    assert(h.logs():find("Failed: exit code 8") and h.logs():find("1 tests failed out of 1"),h.logs())
end)

T.group("release reject foreign database link and postconfigure byte changes",function(dir,mock,trace)
    local h=T.work(dir,mock,trace)
    local path=h.root.."/compile_commands.json"
    local foreign=dir.."/outside"
    T.write(foreign,"keep")
    assert(uv.fs_symlink(foreign,path))
    h.c.use_preset(h.preset,false)
    h.wait()
    assert(h.c.project_context().ready and h.logs():find("unrelated compilation database") and uv.fs_readlink(path)==foreign,h.logs())
    assert(T.read(foreign)=="keep" and uv.fs_unlink(path))
    for _,link in ipairs({"main.cpp","../absent",dir.."/absent"}) do
        assert(uv.fs_symlink(link,path))
        h.c.use_preset(h.preset,false)
        h.wait()
        assert(h.c.project_context().ready and uv.fs_readlink(path)==link and uv.fs_unlink(path),h.logs())
    end
    h.configure()
    local actual=assert(uv.fs_readlink(path))
    local data=T.read(actual)
    local before=assert(uv.fs_stat(actual))
    assert(h.c.analysis_database(h.root,actual,vim.fn.sha256(data)))
    T.write(actual,(data:gsub("main.cpp","evil.cpp",1)))
    assert(uv.fs_utime(actual,before.atime.sec,before.mtime.sec))
    assert(#data==#T.read(actual) and data~=T.read(actual))
    vim.cmd.edit(h.root.."/main.cpp")
    local calls=h.calls
    h.c.tidy(false)
    assert(h.calls==calls and h.logs():find("database changed"),h.logs())
    require("core.performance").generate("asm")
    assert(h.calls==calls and h.logs():find("database unverified"),h.logs())
end)

T.group("release switched runtime ignores late callbacks after retirement",function(dir,mock,trace)
    local h=T.work(dir,mock,trace)
    local p=h.root
    local jobs={}
    mock(vim.fn,"confirm",function(msg,_,default)
        assert(default==1 and msg:find(p,1,true))
        return 2
    end)
    mock(vim.fn,"jobstart",function(args,opt)
        assert(opt.cwd==p and vim.startswith(args[1],p.."/build/"))
        table.insert(jobs,opt)
        return 77
    end)
    mock(vim.fn,"jobwait",function() return {0} end)
    mock(vim,"system",function(args,opts,cb)
        assert(opts.cwd==p and args[1]=="cmake")
        return T.system(args,opts,cb)
    end)
    local first=api.nvim_get_current_tabpage()
    local function start(id)
        vim.cmd.edit(p.."/main.cpp")
        local origin=api.nvim_get_current_win()
        h.c.use_preset(h.preset,true)
        assert(vim.wait(20000,function() return #jobs==id end),h.logs())
        jobs[id].on_exit(77,0)
        vim.wait(20)
        assert(api.nvim_get_current_win()==origin and vim.fn.getcwd()==p)
        assert(#api.nvim_tabpage_list_wins(0)==2)
    end
    start(1)
    p=dir.."/Other"
    for _,file in ipairs({"main.cpp","app.hpp","CMakePresets.json","CMakeLists.txt",".project.json","cmake/targets.cmake"}) do
        T.write(p.."/"..file,T.read(h.root.."/"..file))
    end
    assert(require("core.project.navigation").open(p))
    assert(vim.b.cpp_help_title=="Switch Project")
    for _,k in ipairs({"<Tab>","<CR>"}) do vim.fn.maparg(k,"n",false,true).callback() end
    assert(vim.fn.getcwd()==p and not api.nvim_tabpage_is_valid(first),h.logs())
    start(2)
    jobs[1].on_exit(77,12)
    vim.wait(25)
    assert(not api.nvim_tabpage_is_valid(first) and #api.nvim_tabpage_list_wins(0)==2)
    local function passed()
        for _,w in ipairs(api.nvim_tabpage_list_wins(0)) do
            if vim.wo[w].winbar:find("RUN #2") and vim.wo[w].winbar:find("EXIT 0") then return true end
        end
    end
    assert(passed())
    assert(vim.fn.getcwd()==p)
end)
local installer=uv.cwd().."/install.sh"
T.group("release installer help dry-run and conflict preserve disposable destinations",function(dir)
    local path=dir.."/config ü/nvim"
    local function invoke(option,code,match)
        local out=T.system({"bash",installer,option},{
            cwd=dir,text=true,env={HOME=dir,XDG_CONFIG_HOME=dir.."/config ü"},
        }):wait()
        assert(out.code==code and (out.stdout..out.stderr):find(match,1,true),vim.inspect(out))
    end
    invoke("--help",0,"Usage:")
    invoke("--invalid",2,"Usage:")
    invoke("--dry-run",0,"No changes")
    assert(not uv.fs_stat(dir.."/config ü"))
    T.write(path.."/init.lua","keep")
    -- A generic nvim is preserved. Only the separate app destination conflicts.
    invoke("--dry-run",0,"Existing configuration protected")
    T.write(dir.."/config ü/nvim-cpp-ide/init.lua","keep app")
    invoke("--offline",1,"Existing configuration protected")
    assert(T.read(dir.."/config ü/nvim-cpp-ide/init.lua")=="keep app")
    assert(T.read(path.."/init.lua")=="keep")
end)
T.group("release directory defaults and explicit new directory selection",function(dir)
    local chosen
    require("core.project.browser").open({start=dir,new_directory_default="Trial",
        on_select=function(path) chosen=path end})
    local function key(k)
        api.nvim_feedkeys(api.nvim_replace_termcodes(k,true,false,true),"mx",false)
    end
    key("n")
    assert(api.nvim_get_current_line()=="Trial")
    key("<CR>")
    assert(vim.wait(1000,function() return uv.fs_stat(dir.."/Trial")~=nil end))
    key("s")
    assert(vim.wait(1000,function() return chosen==dir.."/Trial" end),tostring(chosen))
end)

T.group("release library pair directory import and retained source registration",function(dir,mock,trace)
    local h=T.work(dir,mock,trace)
    h.configure()
    h.accept()
    local function has(s)
        return T.read(h.manifest):find(s,1,true)~=nil
    end
    h.add("StaticLib","static")
    h.add("SharedLib","shared")
    h.add("extra","pair")
    assert(has("StaticLib.cpp") and has("SharedLib.hpp") and has("extra.cpp") and has("extra.hpp"),h.logs())
    h.synced()
    local original=T.read(h.root.."/extra.cpp")
    h.remove("extra.cpp")
    assert(not has("extra.cpp") and T.read(h.root.."/extra.cpp")==original,h.logs())
    local function import(path,mode,n)
        h.manager.import_files()
        local opts={source=path,sources=true,headers=true,recursive=mode=="directory",
            mode=mode,directory="src",destination="existing",target="Sample"}
        local total=T.select_files(h.form,opts,mode=="single" and {"extra.cpp"} or {})
        assert(total==n and vim.tbl_count(opts.files)==n,h.logs())
        assert(not h.form.validate(opts))
        h.form.on_submit(opts)
        h.wait()
        h.synced()
    end
    import(h.root,"single",1)
    assert(has("extra.cpp") and T.read(h.root.."/extra.cpp")==original)
    T.write(dir.."/loose/add.cpp","int add(int x){ return x+1; }")
    T.write(dir.."/loose/detail/add.hpp","int add(int);")
    import(dir.."/loose","directory",2)
    assert(has("src/detail/add.hpp") and has("src/add.cpp"))
    h.remove("SharedLib")
    assert(not has("SharedLib") and uv.fs_stat(h.root.."/SharedLib.cpp"),h.logs())
    h.synced()
    h.c.build()
    h.wait()
    assert(uv.fs_stat(h.ctx.build_dir.."/Sample"),h.logs())
end)
T.finish(6)
