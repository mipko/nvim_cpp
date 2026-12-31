# Shortcut reference

Normal mode unless stated. **Space** is the leader. Each sequence in the second column starts with Space. Cases are significant. Pause after the group key to see Which-Key. **Space f k** searches mappings.

In **F4**, use **n** for a new preset, **m** for the [manager](WORKSTATION.md#cmake-preset-manager), **b** for build and test choices, **o** for Configure Output, **r** for Fresh and **?** for details. **Ctrl+S** configures in F4 and saves in the preset editor. **Space j P** opens the manager directly.

| Task | After Space |
|---|---|
| Editor | **w** save, **q** quit, **o** File Explorer float, **e** diagnostic details |
| Telescope | **ff** files, **fg** grep, **fb** buffers, **fo** recent files, **fs** document symbols, **fw** workspace symbols, **fr** references, **fd** diagnostics, **fh** help, **fk** keymaps, **fc** commits |
| clangd | **rn** rename, **ca** code action, **cf** asynchronous LSP format, **ih** inlay hints |
| Build | **bs** save before execution, **bp** preset, **bc** configure, **bt** build target, **bb** build, **br** build and run, **be** CTest, **bk** clean, **bl** forget launch, **bq** diagnostics |
| Runtime | **bo** show or hide output, **bx** stop running program |
| Quality | **at** clang-tidy current file, **aT** project database, **af** format source, **ac** check formatting, **ae** LSP diagnostics, **aq** Quickfix |
| Sanitizers | **aa** clang-asan-ubsan, **au** clang-ubsan, **as** clang-tsan, **ad** configure clang-debug |
| Debug | **dD** restart with build, **dc** start or continue, **db** breakpoint, **dB** conditional breakpoint, **dC** clear breakpoints, **dp** pause, **dr** run to cursor, **dx** terminate |
| Step and inspect | **ds** into, **do** over, **df** out, **du** scopes and watches, **dS** stack and breakpoints, **dwa** add watch, **dww** focus watches, **dmm** memory, **de** evaluate, **dh** hover, **dq** REPL |
| Machine code | **dl** disassembly and registers, **dR** refresh, **di** instruction into, **dn** instruction over |
| Performance | **pa** Intel assembly, **pi** LLVM IR, **pv** vectorization, **po** optimization, **pm** LLVM-MCA on a visual selection, **pb** Google Benchmark, **ps** perf stat, **pr** record and report, **pq** output |
| Project files | **jn** new, **ja** add, **ji** import files or directory, **jI** copy whole project, **jr** logical removal, **jd** dialog demo |
| Project review | **jp** Project Status (when free), **jA** convert an existing CMake project, **js** compare or update, **jS** manage subprojects |
| Navigation | **jo** open or switch projects, **jv** structure, **jh** switch header/source |

| Direct keys | Action |
|---|---|
| F1 | Context help. In Source Code, F1 and F4–F12 also work in Insert mode and return to Normal mode |
| F2 | Open Files in Normal mode. Also `:NvimCppOpenFiles` or Ctrl+Shift+F where delivered |
| Alt+Left/Right | Cycle open files in Normal or Insert mode. Ctrl+Left/Right retains Insert word motion |
| F4, F5, F6, F7, F8 | Build Configuration, debug or continue, build and run, build, tests |
| F9, F10, F11, F12 | Toggle breakpoint, step over, step into, step out |
| K, gd, gD, gi, gr, gy | Hover, definition, declaration, implementation, references, type definition on attached buffers |
| Ctrl+Space in insert mode | Blink completion. Use Ctrl+n / Ctrl+p to choose, Ctrl+y to accept |
| [d, ]d | Previous or next diagnostic |
| H, L, Ctrl+h/j/k/l | Previous buffer, next buffer, move to adjacent window |
| Alt+Shift+Arrows, Ctrl+Q | Move between panes, hide focused panel or leave current source view |
| -, q | Browse parent with Oil. In a runtime or performance panel q hides the panel |

In Project Structure use **a** or **+** to add an item, **d** to create a directory, **D** to toggle dependency edges, **Delete** to review removal and **r** to refresh. **?** opens panel help. In source it starts backward search. Leave terminal job input with **Ctrl-\ Ctrl-N** before using panel help.

Use **Ctrl+W** then **h**, **j**, **k** or **l** for directional navigation on consoles that intercept Alt+Shift+Arrows. In the project tree **Enter** opens the selected file or toggles a directory. In Watches **Enter** edits a paused value, **o** expands and **i** opens the Memory Inspector.

See the [workstation guide](WORKSTATION.md) and [debugger controls](DEBUGGER.md).
