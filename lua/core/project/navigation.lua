local M={}
local api,uv=vim.api,vim.uv
local engine=require("core.cmake")
local E=require("core.execution")
local V=require("core.project.navigation_model")
local browser=require("core.project.browser")
local serial,activating=0,false
local session=require("core.project.session")

function M.warn(msg)
    require("core.project.dialog").notify(tostring(msg),vim.log.levels.WARN,{title="Project navigation"})
end

function M.code_window()
    local win=api.nvim_get_current_win()
    assert(vim.bo.buftype=="" and api.nvim_win_get_config(win).relative==""
        and not vim.wo.previewwindow and not vim.wo.winfixbuf,"Use a regular code window")
    assert(not vim.o.autochdir,"Disable autochdir before project navigation")
    return win
end

function M.ready()
    M.code_window()
    assert(not browser.active() and not require("core.project.dialog").active()
        and not require("core.project.synchronization").preparing(),"Finish the project dialog first")
    for _,w in ipairs(api.nvim_list_wins()) do
        assert(not vim.w[w].project_review,"Finish the project review or recovery first")
    end
end

-- Keep ordinary edit/jumplist semantics while explicitly hiding dirty buffers.
function M.edit(path,identity)
    M.code_window()
    assert(identity and V.regular(path)==identity,"Missing, replaced or unsafe file")
    assert(vim.bo.bufhidden=="" or vim.bo.bufhidden=="hide","Cannot safely hide this buffer")
    vim.cmd("hide edit "..vim.fn.fnameescape(path))
    assert(api.nvim_buf_get_name(0)==path and V.regular(path)==identity,"Navigation interrupted")
end

local function effective(tab,win)
    return vim.fn.getcwd(api.nvim_win_get_number(win),api.nvim_tabpage_get_number(tab))
end

local function lookup(v)
    local ambient
    for _,tab in ipairs(api.nvim_list_tabpages()) do
        local tag=vim.t[tab].cpp_open_root
        local win=api.nvim_tabpage_get_win(tab)
        local cwd=effective(tab,win)
        if tag and tag.path==v.root then
            assert(tag.identity==v.identity,"Opened project directory replaced. Review the old tab first.")
            assert(cwd==v.root,"Project tab has a different local directory. Restore its cwd first.")
            return tab
        elseif not tag and cwd==v.root and vim.bo[api.nvim_win_get_buf(win)].buftype=="" then
            ambient=tab
        end
    end
    return ambient
end

local function enter(v)
    M.ready()
    local origin=api.nvim_get_current_win()
    local tab=lookup(v)
    local created
    activating=true
    local ok,result=pcall(function()
        if tab then
            api.nvim_set_current_tabpage(tab)
            M.code_window()
        else
            vim.cmd("hide tabnew")
            created=api.nvim_get_current_tabpage()
            vim.cmd("tcd "..vim.fn.fnameescape(v.root))
        end
        assert(vim.fn.getcwd()==v.root and uv.cwd()==v.root and E.identity(v.root)==v.identity,
            "Wrong tab directory or replaced project")
        if created or (api.nvim_buf_get_name(0)=="" and not vim.bo.modified
            and api.nvim_buf_line_count(0)==1 and api.nvim_get_current_line()=="") then
            M.edit(v.root.."/CMakeLists.txt",v.entry)
        end
        local actual=V.describe(v.root)
        assert(api.nvim_get_current_tabpage()==(created or tab) and V.root()==v.root
            and actual.identity==v.identity and actual.entry==v.entry,"Project changed while opening")
        local ctx=V.context(v.root,true)
        assert(ctx.root==v.root,
            "Workspace could not be bound to the selected project")
        V.summary(actual,ctx)
        if api.nvim_get_current_win()~=origin then require("core.project.ownership").invalidate() end
        if not session.active then session.begin(v.root,v.identity) end
        return actual
    end)
    activating=false
    if not ok then
        if created and api.nvim_tabpage_is_valid(created) and api.nvim_get_current_tabpage()==created
            and #api.nvim_tabpage_list_wins(created)==1 and not vim.bo.modified then
            pcall(vim.cmd.tabclose)
        end
        if api.nvim_win_is_valid(origin) then api.nvim_set_current_win(origin) end
        error(result,0)
    end
    require("core.project.dialog").notify("Opened "..result.name)
    return result
end

local function selected(path)
    local full=vim.fn.fnamemodify(path,":p")
    return V.describe(assert(uv.fs_realpath(full),"Project directory unavailable"))
end

local function choose(v,after)
    return require("core.project.switch").request(v,nil,enter,after)
end

local function open(path,after)
    assert(not session.ticket and not session.staging and not activating,"Finish the active project switch first.")
    M.ready()
    serial=serial+1
    if path and path~="" then return choose(selected(path),after) end
    local tag,win,cwd,buf=serial,api.nvim_get_current_win(),vim.fn.getcwd(),api.nvim_get_current_buf()
    local id,epoch=E.identity(cwd),session.active
    local answered=false
    local function current()
        return serial==tag and epoch==session.active and api.nvim_get_current_win()==win and api.nvim_get_current_buf()==buf
            and vim.fn.getcwd()==cwd and E.identity(cwd)==id
    end
    browser.open({readonly=true,start=cwd,on_cancel=function()
        if tag==serial then serial=serial+1 end
    end,on_select=function(dir)
        if not current() then return M.warn("Expired project selection") end
        if answered then return end
        answered=true
        local v=selected(dir)
        if not current() then return M.warn("Expired project selection") end
        serial=serial+1
        choose(v)
    end})
    return true
end

function M.open(path,after)
    local ok,result,err=pcall(open,path,after)
    if ok then return result,err end
    M.warn(result)
    return nil,tostring(result)
end

function M.setup()
    local function command(name,key,label,fn,opts)
        if vim.fn.exists(":"..name)~=0 then return end
        api.nvim_create_user_command(name,fn,opts or {})
        if vim.fn.maparg(key,"n")=="" then
            vim.keymap.set("n",key,"<cmd>"..name.."<CR>",{silent=true,desc=label})
        end
    end
    command("ProjectOpen","<leader>jo","Open Project",function(o) M.open(o.args) end,
        {nargs="?",complete="dir"})
    command("ProjectStructure","<leader>jv","Project Structure",function()
        require("core.project.structure").open()
    end)
    command("ProjectSwitchHeaderSource","<leader>jh","Switch Header / Source",function()
        require("core.project.counterpart").switch()
    end)
    local group=api.nvim_create_augroup("ProjectNavigation",{clear=true})
    session.setup(group)
    api.nvim_create_autocmd({"DirChanged","TabLeave","VimLeavePre"},{group=group,callback=function()
        serial=serial+1
    end})
    api.nvim_create_autocmd("TabEnter",{group=group,callback=function()
        if not activating and not session.staging then
            require("core.project.ownership").invalidate()
            engine.navigation_context(E.root(),true)
        end
    end})
end
return M
