# Debugging C++ in Neovim

Choose a Debug preset with **F4**. Set a breakpoint with **F9** and launch with **F5**. At a stop, use **F10** to step over, **F11** to enter a function, **F12** to return or **F5** to continue. The equivalent Space shortcuts are **d o**, **d s**, **d f** and **d c**. **Space d x** terminates the session. Optimized code can omit variables or change where a breakpoint lands.

New sessions use [Save Before Execution](WORKSTATION.md#save-before-execution). A paused **F5** and stepping keep the current program. **Space d D**, `:DebugRestart` and the REPL restart button wait for any required saves, stop the old session and build again. Canceling before saving leaves the old session intact. A later configuration or build failure leaves the debugger stopped. Breakpoints and project Watches remain available for the next launch.

Each new launch opens Runtime Output for the program’s stdout and stderr. The debugger console keeps LLDB messages. Use **Space b o** to toggle output, or **Ctrl+Q** to hide the focused pane for this session. In Project Structure, **Enter** or a double click opens a file in the central editor. **Enter** on a folder toggles it. Switching files keeps unsaved buffers.

## Inspect a variable

Place the cursor on an identifier, or select a single expression visually. Press **Space d w a**, check the expression, then press **Enter**. Scopes also offers **a** on a variable. Use **Space d w w** to focus Watches. On compact terminals, **Space d u** opens Scopes and Watches together. **Space d S** switches to Stack and Breakpoints. Selecting a stack frame changes which variables are in scope.

| In Watches | Action |
| --- | --- |
| **+**, **a**, **Insert** | Add an expression. **Esc** cancels. |
| **j/k**, arrows, **gg/G** | Select a row, first row or last row. |
| **o** or **za** | Expand or collapse a node. Expand **More** for the next page. |
| **e** | Change a root expression. |
| **Del** or **d** | Remove one root from the list. |
| **Enter** | Open Edit Value for a supported paused variable. |
| **i** or **m** | Inspect memory for this variable. |
| **r**, **?** | Refresh values or see details and shortcuts. |
| **Ctrl+Q** | Hide the pane and focus the editor. |

**Space d w e** and **Space d w d** operate on a selected watch. From the editor they first focus the list. In Scopes, **Enter** expands, **e** opens Edit Value and **i/m** inspect memory. **Space d e** and **Space d h** still evaluate and hover. **Space d q** opens the debugger console.

LLDB evaluates watches in the selected paused frame. Calls, overloaded operators and other C++ expressions can have side effects. Only add expressions you intend to evaluate repeatedly. Simple paths such as `index`, `record.value` and `buffer[64]` can return in later sessions for this project. The private preferences directory stores those expressions separately from build choices. Raw addresses and more complex expressions are session-only. The panel accepts up to 100 expressions of 512 bytes each.

### Changing a paused value

Use **Enter** on the exact row. Check the variable, type and current value, replace the New value field (**Ctrl+U** clears it), then press **Enter** to apply. This can change what your program does next. Source files stay unchanged. Cancel with **Esc**. Use **e** instead to change the expression you follow.

The IDE rechecks the selected frame and variable, submits the assignment, then evaluates the original expression again before reporting success. Watches, Scopes and the read-only Memory Inspector refresh from the debugger. For example, try `record.value`, `items[1]` or `*ptr`. LLDB may require a unique writable local at the pointer’s address. A confirmed readback describes the current stop. Already evaluated arguments and optimized machine code can still use an earlier value. Use debug symbols, disable optimization and break before the expression is evaluated.

The adapter must support the operation. Use literal decimal or hexadecimal integers, decimal floating-point numbers, Boolean literals, simple numeric char values or a valid typed pointer value. Complex types, const, computed or unavailable values and ambiguous containers are declined. Expand the parent to select a concrete child if needed. On rejection, correct the entry or cancel. If an update is unconfirmed, check the current state before making another change. A frame change or resume invalidates the form.

## Memory Inspector

**i** in Watches or Scopes opens the same bottom pane each time. For a pointer, select its target or its own storage. A later inspection of that pointer reuses your choice in the same scope. Use these global commands to choose explicitly.

| After Space d | Action |
| --- | --- |
| **m v** | Variable storage, including pointer storage |
| **m p** | Pointer target |
| **m a** | Go to a hexadecimal or decimal address |
| **m m** | Show or hide Memory Inspector |
| **m f**, **m r** | Choose a format or refresh visible memory |

In the inspector, **g** takes an address. Use **Tab**, **Shift+Tab** and **Left/Right** to choose a centered range or a range starting there and 64, 128, 256, 512 or 1024 bytes. **Enter** inspects. The default is 256 bytes. Addresses use the debug target's width. The displayed range includes both endpoints. In compact mode **?** shows the range and keys.

- **j/k** move by row, **h/l** by byte. **[** and **]** move by the configured byte count. **Home** returns to the anchor page. **y** copies the selected address to the unnamed register.
- **Ctrl+K** goes older and **Ctrl+J** newer. **[b** and **]b** work when the terminal intercepts those keys. History holds ten recent locations for this session. Revisit does not reorder them. Explicit reinspection moves an entry to newest.
- **p** pins a symbolic location to its current address or follows the expression again. Raw addresses are always pinned. An out-of-scope expression waits for its matching frame. History and addresses expire with the session.
- **f** chooses hex with ASCII, binary, signed or unsigned integers, Float32 or Float64. **b** selects target byte order or a labeled override. Typed units start at the beginning of the displayed range. Use **From address** to start at a specific unaligned byte. On a narrow screen switch to hex to see all raw bytes.
- **r** retries a paused read. **Alt+Shift+Arrows** change panes and **Ctrl+Q** hides the active pane. Resize with normal split commands. On smaller screens Memory can hide the optional right column.

The **>** marker identifies the anchor row, **:** the selected row, **|** the selected byte and **\*** a change. A changed selected byte shows its star. The anchor highlights a single byte. Nearby memory can include other objects and padding. **??** means unavailable, **.** means nonprintable ASCII. The running snapshot is stale. The viewer never writes memory.

The inspector supports local LLDB-DAP launches with an identifiable ELF width and the read-memory capability. Symbolic inspection uses addressable identifiers, member paths and simple subscripts. A temporary, register-only value or optimized-out variable may have no address. A null pointer has no target. You can still inspect the pointer's storage. A failed read leaves debugging available.

## Low-level views

**Space d l** toggles Registers and Intel Disassembly. **Space d R** refreshes them, **Space d i** steps into an instruction and **Space d n** steps over. Use **i** on a register containing an exact hexadecimal value to prefill the address form. These views use the stopped thread's top frame. Memory, low-level output and the console share the bottom area. Switching views preserves the session. Use the focused pane's title and native split edges to locate focus.

[Watches screenshot](screenshots/debugger.png) · [Memory Inspector address dialog](screenshots/memory.png)
