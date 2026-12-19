local T=dofile("tools/test-ownership-env.lua")
local uv=vim.uv
local function pair(dir,mock,trace)
    local h=T.work(dir,mock,trace,"enable_testing()\nadd_test(NAME smoke COMMAND Sample)\n")
    h.configure()
    local first=h.accept()
    h.configure("clang-release")
    local ok,err=pcall(h.c.begin_mutation,h.root,h.preset,"Edit")
    assert(not ok and tostring(err):find("independent") and not h.request().approved,tostring(err))
    h.accept()
    assert(h.store.load(first.context).current.id==first.id)
    return h,first
end

T.group("independent Debug Release and sanitizer approval, switch, build and run",function(dir,mock,trace)
    local h,first=pair(dir,mock,trace)
    h.configure("clang-ubsan")
    assert(not h.request().approved)
    h.accept()
    for _,preset in ipairs({"clang-debug","clang-ubsan","clang-release"}) do
        h.configure(preset)
        h.synced()
    end
    assert(vim.tbl_count(h.store.load(first.context).contexts)==3)
    for _,args in ipairs({{"cmake","--build","--preset",h.preset},{"ctest","--test-dir",h.exact.build_dir},
        {h.exact.build_dir.."/Sample"}}) do
        local r=T.system(args,{cwd=h.root,text=true}):wait()
        assert(r.code==0,r.stderr)
        if args[1]=="ctest" then assert(r.stdout:find("smoke") and r.stdout:find("100%% tests passed")) end
    end
    local reviewed=h.store.load(first.context).current
    assert(reviewed.parent==first.id)
    h.add("change")
    h.synced()
    assert(h.store.load(first.context).pending[first.key])
    h.configure("clang-debug")
    h.synced()
    assert(h.approval().parent==reviewed.id)
    T.write(dir.."/loose/x.cpp","int x;")
    h.manager.import_files()
    local opts={source=dir.."/loose",sources=true,directory="src",mode="single",destination="existing",target="Sample"}
    T.select_files(h.form,opts,{"x.cpp"})
    assert(not h.form.validate(opts))
    h.form.on_submit(opts)
    h.wait()
    h.synced()
    h.remove("x.cpp")
    h.synced()
    h.configure("clang-release")
    h.synced()
    assert(T.read(h.root.."/src/x.cpp")=="int x;")
end)

T.group("v1 migration only on write and preserved historical pair after failed migration",function(dir,mock,trace)
    local h=T.work(dir,mock,trace)
    h.configure()
    local old=h.accept()
    h.add("extra")
    local current=h.approval()
    assert(current.parent==old.id)
    local payload=vim.json.encode({current=current,previous=old})
    local bytes=vim.json.encode({schema=1,payload=payload,checksum=vim.fn.sha256(payload)})
    T.write(h.path(),bytes)
    assert(h.store.load(h.exact).legacy and T.read(h.path())==bytes)
    h.configure()
    local v=h.request()
    local rename,hit=uv.fs_rename,false
    mock(uv,"fs_rename",function(a,b)
        if b==h.path() then hit=true return nil end
        return rename(a,b)
    end)
    T.failure("rename_failed",h.o.decide(v,"approve"))
    assert(hit and T.read(h.path())==bytes)
    uv.fs_rename=rename
    h.accept()
    local saved=h.store.load(h.exact)
    assert(saved.schema==2 and saved.migration.current.bytes==current.bytes and saved.migration.previous.id==old.id)
    local slots={}
    for i=1,12 do slots[tostring(i)]={} end
    local ok,err=pcall(h.store.encode,{contexts=slots},current)
    assert(not ok and err.code=="context_limit" and h.store.load(h.exact).schema==2)
end)

T.group("missing peer and shared metadata drift refuse managed authority",function(dir,mock,trace)
    local h,first=pair(dir,mock,trace)
    local raw=T.read(h.manifest)
    T.write(h.manifest,raw.." ")
    assert(not h.request().approved and not pcall(h.c.begin_mutation,h.root,h.preset,"drift"))
    T.write(h.manifest,raw)
    local peer=T.file(first.context)
    assert(uv.fs_rename(peer,dir.."/backup"))
    local view=h.request()
    assert(not view.approved and table.concat(view.reasons):find("Missing recorded peer"))
    assert(not pcall(h.c.begin_mutation,h.root,h.preset,"blocked") and T.read(h.manifest)==raw)
end)
T.finish(3)
