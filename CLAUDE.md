# OpenRig app: notes for agents

Tasks are in the `justfile` (`just build`, `just test`, `just lint`). Decisions and the `OPENRIG_DEBUG_*` launch hooks are recorded in `PLAN.md`.

On Amp's cloud Mac (a Mac satellite), run `.agents/mac-setup` after `mac_sidecar start`. It installs just, xcodegen, tmux and the `rig` CLI, and starts a daemon on `127.0.0.1:7433`, so New Rig, Resolve and the other daemon screens work. Nobody else uses that Mac, but the steps below still apply.

## Wording

When the app shows a person something an agent wants from them, call it a "decision", as openrig.dev does, not an "ask". The daemon and its docs say "ask"; leave wire values such as the relay's `"ask"` kind and the daemon's own names as they are. "Asks you" as a verb is fine. Apply this where it reads naturally; don't twist a sentence to avoid the word.

## Checking the UI without disturbing the person

The person uses this laptop while you work. Never take the pointer, the keyboard or focus. The snippets below were run as written on macOS 27 (2026-11-20) with another app in front, and focus did not move.

**Do not** use `just run`, plain `open`, `osascript ... activate`, computer-use clicks or typing, full-screen `screencapture`, or XCUITest. Each one steals focus or the pointer.

### 1. Launch your own copy in the background

```bash
: "${OPENRIG_BUILD_ROOT:?set it to ~/Library/Caches/openrig-app/seats/<your member id>}"
just build -skipPackagePluginValidation OPENRIG_ID_SUFFIX=.agent
APP="$OPENRIG_BUILD_ROOT/DerivedData/Build/Products/Debug/OpenRig.app"
[ "$(defaults read "$APP/Contents/Info" CFBundleIdentifier)" = dev.openrig.OpenRig.agent ] || { echo "not the .agent build" >&2; exit 1; }
BIN="OpenRig.app/Contents/MacOS/OpenRig"
before=$(pgrep -f "$BIN")
open -g -n --env OPENRIG_DEBUG_OPEN=kernel/queue --env OPENRIG_DEBUG_SIZE=900x600 "$APP" \
    --args -menuBarItem NO -bannerKinds '()'
# Your pid is the one that was not running before.
n=0; until PID=$(pgrep -f "$BIN" | grep -vxF "${before:-none}" | head -1) && [ -n "$PID" ]; do
    n=$((n + 1)); [ "$n" -gt 30 ] && break; sleep 1
done
```

- `-g` keeps the app behind the person's windows. `-n` starts a new copy.
- `OPENRIG_ID_SUFFIX=.agent` gives your copy its own bundle id and settings (`dev.openrig.OpenRig.agent`). The person's copy uses `dev.openrig.OpenRig`: never write to it.
- The `.agent` Debug build keeps relay secrets and the operator token in memory, never in the Keychain: its ad-hoc signature changes each build, so a Keychain read would ask the person on their screen. It starts with no token, and paired phones have no key until paired again in that copy.
- `OPENRIG_BUILD_ROOT` is your own build folder, so you never launch or overwrite the person's build. The justfile and `APP` both read it. `just --set build_root` does not set it.
- `-menuBarItem NO` keeps your copy out of the person's menu bar. `-bannerKinds '()'` stops it posting banners. A new bundle id would otherwise ask for notification permission on the person's screen.
- `-bannerKinds '()'` also silences `OPENRIG_DEBUG_BANNERS` and `OPENRIG_DEBUG_PROMPT_AFTER`. Leave it out only to test banners. That copy then asks for notification permission on the person's screen, so ask the lead first.
- A copy may already be running. It is the person's: do not drive, relaunch or quit it.
- Set the state you need with `OPENRIG_DEBUG_*` hooks at launch, not with clicks.
- When done, `kill "$PID"`. Never `pkill` or `killall` OpenRig.

### 2. Capture the window by ID

A capture by window ID shows the window even when other windows cover it.

```bash
wid() {  # prints "<window id> <title>" for each of your copy's windows
    PID=$PID swift - <<'EOF'
import CoreGraphics
import Foundation
let pid = Int(ProcessInfo.processInfo.environment["PID"]!)!
for w in CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]
where w[kCGWindowOwnerPID as String] as? Int == pid && w[kCGWindowLayer as String] as? Int == 0 {
    print(w[kCGWindowNumber as String]!, w[kCGWindowName as String] ?? "")
}
EOF
}
# The hooks apply a few seconds after the window appears: wait for the title they produce.
n=0; until wid | grep -q " kernel"; do n=$((n + 1)); [ "$n" -gt 30 ] && break; sleep 1; done
WID=$(wid | head -1 | cut -d' ' -f1)
screencapture -x -o -l "$WID" <scratchpad>/shot.png
```

### 3. Press controls through accessibility

`AXPress` goes to the control itself. The pointer does not move and the app stays in the background.

```bash
P="tell application \"System Events\" to tell (first process whose unix id is $PID)"
osascript -e "$P to get entire contents of window 1"   # find the control
# The view tabs, in ViewMode order. System Events can't read their names, only their help ("Terminals (⌘3)").
TAB="button 3 of group 2 of splitter group 1 of group 1 of splitter group 1 of group 1 of window 1"   # Terminals
# A press right after launch did not always show: press until the tab reports it is selected, then capture.
n=0; until [ "$(osascript -e "$P to get value of attribute \"AXSelected\" of $TAB" 2>/dev/null)" = true ]; do
    n=$((n + 1)); [ "$n" -gt 15 ] && break
    osascript -e "$P to perform action \"AXPress\" of $TAB" >/dev/null; sleep 1
done
```

Address the process by pid, never by name: the person's copy has the same name. For the full tree, use `OPENRIG_DEBUG_AX=<file>`.

### What this cannot check

Real pointer, keyboard and focus behaviour: typing into a tile (Type mode), Tab order by real key presses, drag, hover. Do not fall back to taking the pointer. Say what is unverified and ask the person, who can test it or lend the screen.

## Diagnosing a crash or a spin

Read the logs before reproducing anything. Every build, the person's included, writes what a layout loop needs to the unified log, so the trail is usually there already.

1. **The exception.** The crash report leaves its text out; the system log keeps it, with AppKit's layout-pass trace: `/usr/bin/log show --start "<time>" --end "<time>" --predicate 'process == "OpenRig"'`. Use the full path: `log` is a zsh builtin. Compare the stack with a known bug's before calling them the same.
2. **The app's own log** (`AppLog`, `App/Shell/AppLog.swift`), soon after the crash, as info lines are not kept long:
   `/usr/bin/log show --start "<time>" --info --style compact --predicate 'subsystem == "dev.openrig.app"'`. Add `AND processID == <pid>` for one copy.
   - `layout` `[detail 920.0] sidebar 200 detail 920 inspector 320 true min 860 max 780`: one line per pane-width change, with the window's minimum width (`min`) and the inspector's maximum (`max`).
   - `layout` `banners 920x86`: the status-banner strip above the current view.
   - `layout` `subtitle …`: the toolbar subtitle.
   - `actions` `<key> running`, `succeeded: …`, `failed: …`: each command a control ran through `ActionStore`. Lookups that call the CLI directly aren't logged. The key and text read `<private>` in Release builds; a Debug build shows them.
3. **Read the loop.** A layout loop is a short cycle of widths repeating every few frames (920 → 1040 → 1360 → 920). Panes that add up to more than the window mean something inside the growing pane asks for more room than the split view gives it. A view whose size changes on each turn of the cycle (`banners 1040x86`, then `720x112`) is the one feeding it. The last non-width line before the first cycle is the trigger: a command's result, a subtitle, a banner appearing.
4. **Known cause.** Wrapping text in the detail column, or in its `safeAreaInset`, can set the split view's minimum size; `BannerSlot` (`ContentView.swift`) says how, and is the fix. When you add a view whose size can change with the window, log its size to `AppLog.layout`.
5. **Reproduce only if the log doesn't name the trigger,** in your own copy (above), driving it through accessibility, e.g. `osascript -e "$P to perform action \"AXPress\" of (first button of toolbar 1 of window 1 whose description is \"Start Rig\")"`. Starting or stopping the person's rigs needs their go-ahead first.
   - A background copy never drives the Touch Bar, so it survives some loops that abort the person's copy, but not all: a failed start's banner aborted one. Watch its CPU (`ps -o %cpu= -p "$PID"`) and take a `sample "$PID" 3` while it is high.
   - Resize without the pointer: `osascript -e "$P to set size of window 1 to {900, 600}"`. `OPENRIG_DEBUG_WIDTHS=<file>` also writes the width lines to a file in Debug builds.
