-- One IDE context. An unowned native tab may outlive several projects.
-- The table itself is the epoch. No filesystem work on redraw.
local M={}
local api=vim.api
local function tab() return api.nvim_get_current_tabpage() end
function M.includes(b)
    local s=M.active
    return not s or not s.outside[b]
end
function M.allows(root)
    local s=M.active
    return not s or s.root==root and s.tabs[tab()] and not s.outside[api.nvim_get_current_buf()]
end
function M.attach(s,t)
    s.tabs[t]=true
    vim.t[t].cpp_open_root={path=s.root,identity=s.identity}
end

function M.begin(root,id,old)
    local s={root=root,identity=id,tabs={},outside={}}
    local current=api.nvim_get_current_buf()
    for _,b in ipairs(api.nvim_list_bufs()) do
        if b~=current and vim.bo[b].buftype=="" then
            local name=api.nvim_buf_get_name(b)
            if old or not vim.startswith(name,root.."/") then s.outside[b]=true end
        end
    end
    M.active=s
    M.attach(s,tab())
    local files=package.loaded["core.files"]
    if files then files.reset() end
    return s
end

function M.setup(group)
    local function on(event,fn) api.nvim_create_autocmd(event,{group=group,callback=fn}) end
    on("BufNew",function(e)
        local s=M.active
        if s and not s.tabs[tab()] then s.outside[e.buf]=true end
    end)
    on("BufWipeout",function(e)
        if M.active then M.active.outside[e.buf]=nil end
    end)
    on("TabNew",function()
        local s=M.active
        if s and not M.staging and vim.fn.getcwd()==s.root then M.attach(s,tab()) end
    end)
    on("TabClosed",function()
        local s=M.active
        if not s then return end
        vim.schedule(function()
            for t in pairs(s.tabs) do
                if not api.nvim_tabpage_is_valid(t) then s.tabs[t]=nil end
            end
        end)
    end)
    on("SessionLoadPost",function()
        local s=M.active
        if not s then
            local E=require("core.execution")
            local root=E.root()
            if not root then return end
            s=M.begin(root,E.identity(root))
        end
        -- Session files are not authority to merge independent roots.
        for _,t in ipairs(api.nvim_list_tabpages()) do
            local cwd=vim.fn.getcwd(-1,api.nvim_tabpage_get_number(t))
            if cwd==s.root then
                M.attach(s,t)
                for _,w in ipairs(api.nvim_tabpage_list_wins(t)) do
                    local b=api.nvim_win_get_buf(w)
                    if vim.startswith(api.nvim_buf_get_name(b),s.root.."/") then s.outside[b]=nil end
                end
            elseif vim.fs.root(cwd,"CMakeLists.txt") then
                s.tabs[t]=nil
                vim.t[t].cpp_open_root=nil
                for _,w in ipairs(api.nvim_tabpage_list_wins(t)) do s.outside[api.nvim_win_get_buf(w)]=true end
            end
        end
        require("core.files").reset()
    end)
end
return M
