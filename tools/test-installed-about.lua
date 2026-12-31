-- Run via the isolated installed launcher with the separately verified manifest.
local a=vim.api
local expected=vim.json.decode(table.concat(vim.fn.readfile(assert(vim.env.IDE_EXPECT_MANIFEST)),"\n"))
local info=require("core.filebar").metadata()
assert(info.commit==expected.commit and info.version=="v"..expected.version:gsub("%+.*",""))
assert(info.channel==(expected.version:find("+",1,true) and "Private candidate"
    or expected.version:find("-rc.",1,true) and "Pre-release" or "Stable"))
local w=a.nvim_get_current_win()
vim.cmd.NvimCppAbout()
assert(vim.b.cpp_help_title=="About")
local text=table.concat(a.nvim_buf_get_lines(0,0,-1,false),"\n")
for _,s in ipairs({info.version,info.channel,expected.commit:sub(1,12),"MIT","https://github.com/mipko/nvim_cpp"}) do
    assert(text:find(s,1,true),text)
end
vim.fn.maparg("<CR>","n",false,true).callback()
assert(a.nvim_get_current_win()==w)
print("PASS INST-ABOUT installed metadata, runtime dialog and Close",expected.version,info.commit)
