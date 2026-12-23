# OpenRig macOS app: design and decisions

**Status:** v1 (M0 to M6) has shipped, and so has every feature described below. This file records how the app works, and the reasons and daemon quirks the code can't show. Bisects, test runs and superseded designs are in its git history (up to `2f1fcc5`).

- What isn't done or checked: §9. Debug launch hooks: §10.
- Code comments cite the numbered gaps (§1), risks (§8) and some section names. Keep them stable.
- When a feature ships, fold its fixes into the description of how it works now. Don't add a list per review round.

## 1. Findings

Recorded on rig 0.7.11. What later versions changed is under "rig 0.8.0" and beside the feature it affects.

### What the daemon exposes
- **Local HTTP API on `http://127.0.0.1:7433`.** Port, pid and db path are in `~/.openrig/daemon.json`. `GET /healthz` returns semver, commit and event-loop health.
- **It is a Hono app.** Routes are in `daemon/dist/server.js` and `routes/*.js` of the installed `@openrig/cli`. The CLI is a thin client over it.
- **Auth.** Loopback GETs need none.
  - A "browser boundary" middleware checks Host and Origin on `/api/*`.
  - Transport and terminal routes take a bearer only if `~/.openrig/terminal-token` exists.
  - Writes record the actor from the `X-OpenRig-Session` header, which the CLI stamps from `OPENRIG_SESSION_NAME`.
- **Push.** `GET /api/events?rigId=&replay=<n>` is SSE with monotonic `id:` and `Last-Event-ID` replay.
  - Most of the volume is noise to filter: `snapshot.created` and `watchdog.evaluation_skipped`.

### JSON shapes observed
- **`/api/ps`** (same as `rig ps --json`): `rigId, name, nodeCount, runningCount, activeCount, status, lifecycleState, uptime, attentionCount, isArchived`.
- **`/api/rigs/:id/graph`**: `{nodes, edges}` in React Flow shape.
  - Pods are `type:"podGroup"`; seats are `type:"rigNode"` with `parentId`.
  - Seat `data` carries `logicalId, canonicalSessionName, model, status, binding{tmuxSession, tmuxPane}, agentActivity{state, reason, stale}, currentQitems[], needsAttention, heldReason, contextUsedPercentage` and work counts.
  - Edges are `{id, source, target, label}` with label `delegates_to` or `can_observe`.
  - Every `position` is `{0,0}`, so the daemon supplies no layout.
- **`/api/queue/list`** takes `rig, state, destinationSession, sourceSession, activeOnly, compact, handedOffFrom, updatedSince, limit`.
- **`rig queue list --json` rows** carry `qitemId, sourceSession, destinationSession, state, priority, tier, blockedOn, handedOffTo, handedOffFrom, summary, closureReason, closureTarget, closureRequiredAt, claimedAt, lastNudgeResult, resolution`. Per-item reads at `/api/queue/:id` add `chainOfRecord[]`, `body`, `waiting{blocker, liveness, nextBackstop}` and `humanQuestions`.
- **`/api/queue/:id/transitions`** is an append-only log with `actorSession` and `wake{kind, phase}`.
- **`/api/seat/status/:seat`** includes `permission_stop{state, command, origin}`, derived from Claude Code hooks.
- **`rig capture --json`** includes `inputBox` and `activity`.

### tmux
- The socket path is in `~/.openrig/tmux-server.json`. Each seat is one session, `<seat>@<rig>`, with one window and one pane.
- `window-size latest`, and seats usually have other clients attached at other sizes.
- The daemon's terminal WebSocket (`GET /api/terminal/:sessionName`) is registered only when `ui.enabled` is true. The app doesn't use it.

### Gaps the app must cover
1. **No human identity.** `rig whoami` fails outside a seat. Closed: see "Acting as a person".
2. **No planned next hop.** Closed for workflow packets only: see "Next-hop wire".
3. **Two encodings of a handoff:** `state:"handed-off"`, and `state:"done", closureReason:"handed_off_to"`. The app reads both as handed off.
4. **No link from a permission prompt to a qitem.** It has to be inferred from the seat's `currentQitems`.
5. **`permission_stop`** is Claude-only, and withholds the command. Closed: the app reads the pane (M5).
6. **No short ids.** The app shows `q-` plus the last four hex characters, with the full id on hover.
7. **"Asked you" source: closed.** Agents ask the person with a queue row addressed to them (see "Acting as a person" below). `humanQuestions` is `[{id, question, options: [{id, label}]}]`; `GET /api/attention` is the daemon's own Feed of the same rows.
8. **`rig queue resolve`.** Closed: it needs no bearer on a loopback daemon that has none configured.

## 2. Architecture

### Targets
One local SwiftPM package, `OpenRigKit`, plus a thin app target.

| Target | Contents | Dependencies |
|---|---|---|
| `RigModel` | Codable DTOs and domain types | none |
| `RigClient` | Daemon discovery, HTTP reads, the event stream, the `rig` CLI, the phone relay | RigModel |
| `RigCanvasLayout` | Pure geometry: pod and seat layout, metro router | swift-collections (`HeapModule`) |
| `RigDomain` | Pure logic that turns daemon data into what the views show | RigModel, RigCanvasLayout, Yams |
| `RigTerminal` | tmux captures, the attached client, reading prompts off a pane | SwiftTerm |
| `App/` | SwiftUI views and `@Observable` stores | all of the above |

`AppStore` holds the daemon status and rig list, `RigStore` one rig's data, `SelectionStore` the selection (the focused terminal is separate from it), and `ActionStore` the commands in flight and each control's error. Derivations live in `RigDomain` as pure functions; views only bind.

### Data layer
- **Reads go direct to HTTP.** Spawning the Node CLI per read is too slow for a live UI.
- **Push comes from `/api/events`.** Events are invalidation signals, not state: on `queue.*` refetch the queue list, on `seat.activity_changed` or `agent.activity` refetch the graph. A refresh starts 250 ms after the first event and at most once every 2 s (see "Refresh load").
- **A 15-second safety poll** runs alongside, plus `/healthz` every 5 seconds.
- **Mutations shell out to `rig … --json`.** The CLI is the documented contract, and carries the prompt guards, identity stamping and fallback logic. The one exception is answering a decision's questions, which has no CLI verb (see "Answering options").
- **The HTTP API is internal.** Decode leniently (unknown keys ignored, most fields optional), gate on `/healthz` semver, and show an "untested daemon version" banner outside the tested range.

### Actions to commands

| UI action | Command |
|---|---|
| Message a seat, Nudge | `rig send <seat> <text>` |
| Queue task | `rig queue create --destination … --summary … --body-file -` |
| Hand off | `rig queue handoff <id> --to … --summary …`, then optionally `rig send` for "Also tell" |
| Block on | `rig queue block <id> --on … [--wake-after …] [--note …]` |
| Close | `rig queue update <id> --state done --closure-reason …` |
| Note only | `rig queue update <id> --note …` |
| New deadline | `rig queue update <id> --closure-required-at …` |
| Resolve | `rig queue resolve <id> --decision …` |
| Allow once, Decline | `rig send <seat> <option number> --dangerously-interact --reason …` (see M5) |

Bodies go over stdin, never through shell interpolation.

### Errors and offline
- No surface goes blank when the daemon is unreachable: the last data stays, dimmed, and writes are refused (M6).
- CLI non-zero exits show stderr inline on the control that issued them. No toasts, per the design.
- `rig send --verify` exit 1 means "unconfirmed", not "failed"; show it that way.

## 3. Terminal approach

**SwiftTerm** is the only renderer, with exactly one live tmux client: the keyboard-focused tile (`AttachSession`). Every other tile is a read-only snapshot (`capture-pane`, all tiles in one tmux call, once a second and at once on `seat.activity_changed`). A capture older than 3 seconds shows "stale". Moving focus ends the old client and starts one for the new tile. Clicking an answer button never moves focus.

Why not the alternatives:
- **A `tmux attach` per tile.** With `window-size latest`, every small tile fights the existing 84x52 clients for pane size and reflows Claude Code for everyone. `-f ignore-size,read-only` avoids the resize but crops to the top-left, hiding the prompt at the bottom.
- **tmux control mode (`-CC`).** A control client is bound to one session and seats are one session each, so it needs N clients plus a protocol parser and screen reconstruction.
- **libghostty.** The embedding API is not a stable public surface, and it needs a Zig toolchain in CI.
- **The daemon's terminal WebSocket.** No extra tmux clients and no effect on pane size, but it is off unless the web UI is enabled, and it is an internal contract built for xterm.js.

## 4. Canvas

### Rendering
- Seats and pods are real SwiftUI views in one scaled scroll view. All wires draw in a single layer beneath them; wire chips are views placed from router output.
- **Sheen on in-flight wires (2026-11-22).** Both ends of a wire looked alike and bundles share trunks, so a busy canvas didn't show which way work moved. A soft band of light now drifts from sender to receiver over a slightly dimmed wire, once every 12 s on every wire whatever its length. It was picked over a pulse, marching dashes, chevrons and beads in the motion study (https://claude.ai/artifact/Rgcyb3BeX7GLncw7S6tdeB); dashes already mean observes and next hop. Timing lives in `Sheen` (RigCanvasLayout, tested). The bands are `CAShapeLayer`s with keyframed stroke ends, run by Core Animation: a SwiftUI `TimelineView` cost about 15% CPU, mostly a window layout pass every frame. None with Reduce Motion; no dimming with Increase Contrast.
- Node sizes are measured with `onGeometryChange` and fed to the layout engine, because node height varies with the permission card.

### Layout
The daemon gives no positions and the graph is small, so use a deterministic layered layout in `RigCanvasLayout` rather than a general graph library.
- Pod rank is the longest path over the pod-level `delegates_to` graph, with cycles broken by spec order.
- Pods are columns left to right; seats stack inside a pod in spec order.
- Each seat has one out port at the header's right edge and one in port at its left edge.

### Metro router
A pure function, `route(layout, requests) -> [Wire]`.
1. **Channels.** Build vertical channels in each gap between pod columns and at the outer margins, horizontal channels above, below and between pod rows, and a gutter inside each pod.
2. **Channel graph.** Vertices are channel intersections plus a stub vertex per port. Edges are channel segments that cross no inflated node rectangle.
3. **Path.** Run Dijkstra per request with cost equal to length plus a bend penalty of about 40 pt. Break ties deterministically.
4. **Bundling.** Requests in one bundle (same kind, sharing a source or a target) share a trunk: route in order of target y and discount segments already used by that bundle. This reproduces the fan-out at x=574 in the design prototype's routing script.
5. **Lanes.** Within a channel, segments from different sources get lane offsets by greedy interval colouring at 8 pt spacing, ordered to minimise crossings.
6. **Classes.** Each wire is one of needs-you, in-flight, next, past, delegates or observes.
   - Work wires reuse the spec edge's geometry for the same seat pair and draw above it.
   - A next-hop wire runs in the adjacent lane, as the dashed amber does beside the red in the mock.
   - A work hop with no spec edge is routed fresh.
7. **Finish.** Round corners with `min(10, l1/2, l2/2)`, as in the prototype's routing script. Put junction dots at trunk branches: 4.5 pt, in the colour of the most prominent wire through them, and only one where several sit within a lane of each other (`thinned`). "Observes" wires draw faint and thin at rest and at full strength while either end's seat is hovered or selected, so watch lines stay context, not flow. Then place the labels (`placeLabels`): each at its drawn size, clear of seat cards and of each other, touching its wire. A label clear at the midpoint of its wire's longest clear run stays there. Otherwise it goes centred on the wire where that fits, else beside it with one edge on the wire. Open canvas beats a pod's frame, and a pod's frame beats its title. The bounds grow right and down to hold a label past the last column.

### Router tests
- Every segment is axis-aligned.
- No segment enters a node rectangle other than its endpoints.
- Trunks within a bundle coincide. A bundle is wires of one kind joined by a shared source (fan-out) or target (fan-in), so two builders watching the same reviewers draw as one watch line. A group bundles only if every source reaches every target; otherwise one trunk would suggest links that don't exist, and each source keeps its own fan-out.
- Bundles into one seat never share a final run: the most prominent kind keeps the port and each other bundle enters a lane below it (`staggerInPorts`).
- Branches turn square at junctions, so the dot sits on the corner; other corners stay rounded.
- Different-bundle parallel segments are at least one lane apart, centred on the line and ordered to cross each other's turns least (`assignLanes`).
- Two wires whose ends interleave along a shared line cross whatever their lane order. After lanes, a bundle that crosses another is re-routed with the crossed wire's grid points made expensive, and kept if it removes crossings for at most `detourPerCrossing` (480 pt, bends at the bend penalty) each. Work bundles are tried before spec bundles. Watch lines draw faint and don't count.
- Output is deterministic.
- A golden fixture for the denkeeper topology checks topology (bend counts and channel order) against the prototype's polylines.
- Labels, on denkeeper with a work wire for every ordered pair of seats, 50 and 110 pt wide, and each seat in turn 220 pt tall: each label clears the cards by 4 pt (the selection ring), touches its wire and sits inside the bounds. Labels sharing a wire, or on a fan-out, don't overlap. A clear label stays put. Input order doesn't change the result.

## 5. Views

### Shell
- Canvas, Queue board and Terminals are underlined tabs in a 36 pt tab strip above the content (`ViewTabs`, issue #2), with ⌘1/⌘2/⌘3 wired through `Commands`. The toolbar holds only the title and actions, so nothing in it changes with width. The tab strip is a `safeAreaBar` in a `BannerSlot`, above the banners; it drops the ⌘ hints, then scrolls, if the column is too narrow (at the default text size all of it fits in the 340 pt minimum).
- Needs you and Queue task are toolbar popovers; the right panel is the native `.inspector`, with Queue, Overview and Spec tabs.
- Glass stays on chrome only. Cards, columns and tiles are opaque content.

### Queue board
- Four columns. Done splits into "Closed" and "Handed off", the latter with successor links. Blocked cards have two variants: on-you and held-on-qitem.
- Hand off, Block on and Close are one `ActionPanel` rendered in place under the action row. The commit button names what it does and stays disabled until the required fields are filled.
- **Chain of record:** index by `handedOffFrom`, walk back through `chainOfRecord` and forward through successors. Tests use recorded fixtures and cover a missing ancestor, a branch, a cycle and both handoff encodings.

### Permission control
One `PermissionControl` view, used on the canvas node, the Needs-you list and the terminal's answer bar.
- It binds to a `PromptInstance`: seat, command and the observed-at stamp.
- It re-reads the prompt immediately before sending, and withholds the answer if anything changed. M5 has the details.

## 6. Milestones

M0 scaffold, M1 canvas, M2 queue board, M3 terminals, M4 actions, M5 permission prompts and Needs you, M6 hardening: all shipped.

## 7. Project setup

- **XcodeGen** generates the uncommitted `.xcodeproj` from `project.yml`. All logic is in the SwiftPM package, so `swift test` runs without Xcode. The justfile exports `DEVELOPER_DIR` and keeps build output in `~/Library/Caches/openrig-app`.
- **Dependencies** are pinned exactly in `Package.swift`: SwiftTerm, swift-collections and Yams. Foundation covers processes, HTTP and the event stream.
- **Lint** is `swift format` from the toolchain; SwiftLint was dropped to avoid an extra install.
- **CI** runs lint and tests, the Mac build and the iOS build as three jobs on the `xcode-27` image. Xcode 26.6 crashes compiling the app. Tests that need a daemon skip themselves.
- **App Sandbox off.** The app execs `/opt/homebrew/bin/rig` and `tmux`, opens the tmux unix socket, and reads `~/.openrig/daemon.json`.
- **Hardened runtime on.** Local builds are ad-hoc signed; `just release` signs with Developer ID and notarises (README, "Releasing").
- **Canary (2026-11-23).** `just install` builds `/Applications/OpenRig Canary.app` (`dev.openrig.OpenRig.canary`, yellow icon), so a local build can run beside the public release and look different. It has its own defaults, login item and notification permission; the Keychain token is shared, because the service name is fixed.
- **Loopback HTTP.** Set `NSAllowsLocalNetworking` for `http://127.0.0.1`.
- **PATH.** GUI apps do not inherit the shell PATH. Resolve `rig` and `tmux` from known locations plus a setting, and pass a PATH that includes Homebrew so the Node shebang resolves.
- **Secrets.** Never read `~/.openrig/activity-endpoint.json` or other token files for display or logging; it holds a plaintext bearer next to `baseUrl`.

## 8. Risks, ranked

1. **Who is "you"?** Decided: act as a person, never as `operator-human@kernel`. See "Acting as a person".
2. **Driving permission prompts.** `--dangerously-interact` is the only sanctioned path, and it is audited and guarded. Option numbers can change, so the app picks options by their label (M5). `permission_stop` is Claude-only.
3. **Internal HTTP API drift.** Mitigated by the version gate, lenient decoding and live contract tests. The alternative is CLI-only reads at a latency cost.
4. **Pane geometry ownership.** Decided: the app never resizes a pane that other terminals show (M3).
5. **"Always allow in this project…"** Decided: no rig command writes the rule; it is the prompt's own option (see "Remember").
6. **Next-hop wire.** Decided: drawn for workflow packets only, since nothing else says what comes next.
7. **Short qitem ids.** Decided: see gap 6.
8. **The daemon's terminal WebSocket.** Not used; snapshots plus one attached client met the bar.
9. **Multi-host, Stream, Watchdog, Chatroom and Library.** Not in the app.

## 9. Open items

Nothing here is known to be broken unless it says so. "Not checked" means nobody has seen it work in the running app; most were left because a background copy can't take the pointer or keyboard.

**Known limits**
- The first sidebar show after launch runs hot for about 3 s (framework layout, no app code in the sample).
- Sidebar badges differ by fill and lightness only; the VoiceOver label carries the summary (AX-02-02).
- Past 200 blocked rows across all rigs, the oldest held decisions drop from Needs You. Past 500 pending or in-progress rows, so do the oldest rows sent to the person at an unknown rig.
- Seat copies' status items sat off screen at (-1, 1068). Cause unknown.
- Once, after Teach Rig's restart, a background copy became the frontmost app. Not reproduced; cause unknown.
- A quit while a role is being drafted can leave the request open in the kernel lead's queue.

**Planned, not built**
- Allow once in a banner. It needs the per-prompt check the inspector does, against a banner that can sit in Notification Center for hours. Shown in Settings as coming later.
- Reading prompts on every rig, which means polling every rig's panes. Also shown as coming later.
- iPhone: Tailscale reach and notifications.
- iPhone: time in state ("4m"), a seat's model, and its current row's id and age. The relay's seat list doesn't carry them.
- iPhone: counts of working seats and decisions on each rig, and a "rig stopped" flag, so a stopped rig's rows still look urgent there.
- iPhone: the relay notices a closed event stream only on its next write. A connection the Mac closes cleanly while idle makes the phone's next call read as a lost reply: reads retry, actions aren't resent.

**Not checked: pointer, keyboard and assistive features**
- A pointer drag of the inspector to its 840 pt maximum, and the width update on release.
- Esc closing the Stop popover, and Return not stopping the rig; ⌘[.
- Quick Look on a row's images: a real click, Space, the arrow keys, and Tab with Full Keyboard Access.
- New Rig, seat detail and Teach Rig with real clicks and keys, the folder panel, Open File and the skill filter.
- Typing in the Needs You window, and its Open the seat.
- Hover freezing the tile order, menu items enabling per view, and Settings reopening on its last tab.
- Increase Contrast variants, and VoiceOver reading a stopped rig's labels.
- The graph preview's arrows, edge fade, and layout at 600×380.

**Not checked: behaviour**
- A daemon protected by a real operator token. A local proxy that refuses writes without the bearer passed.
- "Other…" answers against a live daemon (read from its source only).
- Start Daemon against a stopped daemon (tested on output taken from its source).
- Start Fresh's confirmation dialog, a failed start or stop banner, and drafts surviving a dismissal.
- That a real click on a notification leaves the seat selected on screen. The app logged the selection.
- The banners of a stopped rig in a running copy (tested in `NoticesTests`).
- The drop in daemon requests on a busy rig since "Refresh load".
- macOS's privacy prompt when a rig's folder is in iCloud Drive, Desktop, Documents or Downloads.
- Teach Rig with a Codex seat, or with seats in different folders. New Rig launching Claude Code or Codex seats, and an added skill in their `rig skill loadout --seat`.
- iPhone: a real phone (signing, install, camera, the Local Network prompt, real Wi-Fi), a Mac that sleeps or changes address, and a message, task or answer reaching a real seat. The relay's tests show the secret is required; they aren't a security review.

## 10. Debug launch hooks

Debug builds only. Set them at launch with `open --env` (CLAUDE.md has the recipe). The iPhone app's hooks are under "iPhone remote".

- `OPENRIG_DEBUG_OPEN=<rig>[/<canvas|queue|terminals>][/<session or qitem id>][/typing][/history]`: opens that view, seat or row. `typing` starts Type mode; `history` shows the pane's scrollback.
- `OPENRIG_DEBUG_SIZE=<w>x<h>[,<w>x<h>…]`: resizes the window once launch has settled, then to each later size 3 s apart.
- `OPENRIG_DEBUG_APPEARANCE=dark|light`: overrides the system appearance.
- `OPENRIG_DEBUG_DIFFERENTIATE=1`: acts as if Differentiate Without Color were on.
- `OPENRIG_DEBUG_SETTINGS=<tab>`: opens Settings on `general`, `connection`, `notifications`, `seats`, `terminals` or `phone`.
- `OPENRIG_DEBUG_SCOPE=today`: opens the board on Today, to show closed work.
- `OPENRIG_DEBUG_SCROLL=<points>`: scrolls the Terminals grid once.
- `OPENRIG_DEBUG_GOTO=1`: opens ⌘K after launch.
- `OPENRIG_DEBUG_NEEDS_YOU=1|open`: opens the toolbar's Needs you list; `open` then opens its first row from another rig.
- `OPENRIG_DEBUG_NEEDS_YOU=queue[/<qitem id>]`: opens the Needs You window, with that decision open. Only applies when no windows are restored, so add `--args -ApplePersistenceIgnoreState YES`.
- `OPENRIG_DEBUG_PROMPT="<session>|<command>[;…]"`: shows made-up permission prompts. Answering one sends nothing.
- `OPENRIG_DEBUG_PROMPT_AFTER=<seconds>`: holds those prompts back, so they arrive as new.
- `OPENRIG_DEBUG_ROW=<file>`: adds made-up rows, as `rig queue show --json` prints them, to the open rig's queue. Every action on them is refused, and they never post a banner.
- `OPENRIG_DEBUG_ASKS=<file>`: the same, for rows to the person on any rig: the Needs You window and Teach Rig.
- `OPENRIG_DEBUG_COMPACTIONS="<session>=<auto>[+<manual>][@<hours ago>,…][;…]"`: shows made-up compaction counts.
- `OPENRIG_DEBUG_STUDIO=<file>`: shows the Studio banner from that file, the stderr of a `rig daemon start` that exited 1. The next health read clears it when Studio is ready.
- `OPENRIG_DEBUG_PHONE=pairing|paired`: opens Settings › Phone in a made-up state. Nothing is issued, revoked or saved.
- `OPENRIG_RELAY_WIFI=1`: binds a Debug build's relay to the Wi-Fi. `just run` doesn't pass it through.
- `OPENRIG_DEBUG_NEWRIG=<folder>`: opens New Rig with that project folder.
- `OPENRIG_DEBUG_NEWRIG_RUNTIME=<runtime>`: puts every agent seat on that runtime when a template is picked.
- `OPENRIG_DEBUG_NEWROLE_DRAFT=<folder>`: a prepared draft folder stands in for the kernel's lead, so a test costs no tokens.
- `OPENRIG_DEBUG_SHOW="<seconds>|<rig>|<session>"`: does what clicking a seat's banner does.
- `OPENRIG_DEBUG_TYPING_OFF=<ms>`: with `…/typing`, ends Type mode that long after it starts, as Esc would.

These write what the app sees to a file:

- `OPENRIG_DEBUG_AX=<file>[,<tabs>]`: the main window's accessibility tree and its Tab stops, from inside the app. Works while the screen is locked, when macOS hides other apps' windows from AX. Run any AX client once first, so SwiftUI builds its tree.
- `OPENRIG_DEBUG_BADGE=<file>`: each poll's Dock badge.
- `OPENRIG_DEBUG_BANNERS=<file>`: each banner decision, and each banner posted.
- `OPENRIG_DEBUG_REQUESTS=<file>`: each daemon request: time, method, path, status, bytes, ms.
- `OPENRIG_DEBUG_WIDTHS=<file>`: each pane-width measurement.
- `OPENRIG_DEBUG_RESPONDER=<file>`: the main window's first responder each time it changes, with Type mode's state, to check where keys would go. Needs `OPENRIG_DEBUG_OPEN`.

## References
- Daemon routes: `daemon/dist/server.js`, `routes/queue.js` and `routes/events.js` in the installed `@openrig/cli`.
- Design: Paper file "OpenRig — Canvas prototype", page "Starter · Rig canvas" (https://app.paper.design/file/01M7P253KBMTNSBCBX3V1CRWRB/p-2-0), including the "Inline action states" board.

## Implementation notes

How each part works now, where the code alone doesn't say why.

### M1
- **SSE client is hand-written** (`RigClient/EventStream.swift`, about 150 lines) instead of a library. It splits raw bytes because `AsyncBytes.lines` drops the blank lines that end SSE messages.
- **URLSession withholds the response until body bytes arrive**, and a quiet daemon sends none. Each connection asks for one already-seen event (`replay=1`, or `Last-Event-ID` one back) so "live" shows at once.
- **Queue and seat-activity events carry no `rigId`.** The app uses the global stream and filters by event type.
- **`can_observe` points from observer to observed.** Observe wires and layout ranking reverse it.
- `RigDomain` depends on `RigCanvasLayout` for the graph-to-layout adapter.
- Router costs added beyond the plan: vertical runs outside channels cost 3x, and crossing a pod that is neither end's costs 2.5x. Without them, trunks hug pod borders.

### M2
- **`handedOffTo` is a session, not a qitem id.** Successors are found by indexing rows on `handedOffFrom`. `chainOfRecord` is ancestor ids, oldest first, ending with the direct predecessor.
- Queue fixtures replace summaries, bodies and resolutions with placeholder text; the rows are agents' free text.

### M3
- **SwiftTerm 1.99.2 ships a build-tool plugin** (generated build info). Xcode asks for "Trust & Enable" once per machine; CI passes `-skipPackagePluginValidation` (`just build -skipPackagePluginValidation`). 1.18.0, the last version without the plugin, needs the separately downloaded Metal toolchain.
- **The focused client attaches with `-f ignore-size`** at the pane's size, plus one row when the status bar is on. It never resizes panes that other terminals show (risk 4, decided). Tiles pick a font size that fits the pane's columns instead of scaling the image.
- **Attach output is buffered** (256 KB) and replayed to a late subscriber: tmux paints the whole screen once on attach, usually before the view binds.
- **Small tiles show the tail of the pane** ending at the last line with text or the cursor, so blank rows at the bottom don't hide the prompt.
- **Esc in Type mode is swallowed** and returns to Message mode, so a stray Esc can't interrupt an agent mid-turn.
- SwiftTerm's view takes clicks itself; unfocused tiles put a transparent Button over it to take focus (also reachable by VoiceOver).

### M4
- **Queue task always nudges** the destination (the CLI default). Live tests use `--no-nudge`, because a nudge to the human seat types into its terminal.
- **Hand-off targets** are limited to the owner's `delegates_to` seats, as planned. "Also tell" runs `rig send` only after the handoff succeeds.
- **Nudge opens an editable message** rather than sending at once; it types into an agent's pane.
- **`just test-live`** (opt-in, `OPENRIG_LIVE_WRITES=1`) creates one self-addressed qitem, notes it, closes it as canceled, and requires each step on the event stream within 1 s. It also runs the read-only chain check, `LiveChainTests` (`OPENRIG_LIVE_READS=1`), which left `just test` on 2026-11-24 because it timed out against a busy daemon.

### M5
- **The daemon withholds the command** (`"command": "Bash: details withheld"`). The control reads the prompt off the seat's pane (`PromptScreen`, tested on a live capture) to show the title, the agent's reason and the full command.
- **Answers pick options by label, never by position.** Allow once sends the number of the option reading exactly "Yes"; decline sends the option reading "No". On Claude Code's current menu, option 3 is "Yes, and switch to auto mode", so the planned "3 for redirect" would have changed the seat's mode. With no such label on screen, the button disables.
- **Esc can't be sent**: as a character it reaches the prompt as the start of an escape sequence and does nothing.
- **A decline sends no hook**, so the daemon keeps reporting the prompt and `rig send` refuses. The app waits for the pane to clear, runs `rig seat clear-attention --reason …` if the daemon still holds the prompt, then sends the redirect. Needs you lists a prompt only while the pane still shows one.
- **Before answering**, the control re-reads both the daemon's `permission_stop` and the pane; any difference shows "Prompt changed · View terminal" and sends nothing.
- `rig send` exit 1 counts as "sent, not confirmed" only when its JSON says `sent: true`; a refusal also exits 1.

### M6
- **Daemon down**: the last data stays on screen, dimmed, under a banner ("Daemon stopped. Showing data from 4:43 pm, read-only.") with Start daemon (`rig daemon start`) and Retry. Writes are refused while offline, and their buttons disable. To test it, point the app at a local proxy (`OPENRIG_URL`) and stop the proxy.
- **Version gate**: rig 0.7.28 through 0.8.x is tested (see "rig 0.8.0, 2026-12-20"); a later minor version shows an "untested" banner, and anything below 0.7.28 a "too old" one (`DaemonHealth.compatibility`, tested). 0.7.27 refuses words that name a question, so Send answers stops before sending anything when there's an "Other…" answer for it (`QuestionAnswers.refusal`, tested).
- **Reduce Transparency**: the floating legend uses an opaque surface instead of glass.
- **Layout loops.** AppKit aborts when a pane's size and its content feed each other. The canvas refit ignores changes under 20 pt, since scroll bars come and go, and the board's filter row scrolls instead of setting the column's minimum width. More causes are under "Layout loops in the split view".
- **Lesson**: pipe gate commands with `set -o pipefail`; a `| tail` hid a lint failure in the M5 commit.

### After M6
- **Down seats.** Killing a seat's tmux session leaves `status: running` until the daemon's reconciler marks it `detached`, but the activity reason turns `session_missing` at once. `presence(_:)` reads both, plus `exited` and `failed`.
- **Two prompts at once.** Each seat keeps its own control. Needs you lists prompts oldest first, and a prompting seat's terminal tile is large with the red border even before the daemon flags attention.
- **Canvas background.** The dot grid sits behind a frame at least the visible size, so a small rig has no bare band around it, and a tap anywhere on it clears the selection.
- **Remember (was "Always allow…").** No rig command writes the rule: it is the prompt's own option 2, which Claude Code words several ways (all seen live). "Yes, and allow access to /tmp and mkdir … commands" wrote `Bash(mkdir -p …)` and `Read(//tmp/**)` to the project's `.claude/settings.local.json`; "Yes, allow reading from … from this project" saved nothing on disk, so it lasts the session. The ⌄ menu item is labelled with the option's own words and picks it by label like Yes and No; a mode switch ("switch to auto mode") never matches.
- **Restoring a lost seat.** `rig up <rig> --existing` can report `fully_restored` for a seat killed before its first turn, though Claude exited at once and the seat sits at a shell (`generation_mismatch`).
- **Next-hop wire, for workflow packets.** `GET /api/workflow/list` returns each instance's frontier packets and its spec. `nextHop(for:in:)` ports the daemon's own rule for a normal close (`resolveNextStep`, `resolveDefaultOwner`): `forbid` stops, `suggested_roles` jump, `require` stops, else declaration order; the owner is the role's first preferred target, or the first matching a pinned harness. The daemon resolves a role with no targets live, so it gets no wire.
- **⌘↩ resolves only from 3 characters (#12).** A resolve can't be taken back, and ⌘↩ is also Approve and Send answers, so a stray key then ⌘↩ resolved a row with "O". A click still sends "ok" or "no". The rule and its hints are `ResolveDecision` in RigDomain.
- **⌘↩ belongs to the focused panel (#55, #65).** SwiftUI fires the first enabled ⌘↩ button in view order, whatever has focus, so a tile's draft was sent by a ⌘↩ pressed in Resolve. Each Send, commit, Approve and Resolve button now has ⌘↩ only while a control in its own panel has focus. A focused composer with nothing to send keeps ⌘↩ with a hidden button that beeps (`ReturnClaim`), so the key never falls through.
- **One-tap decisions (#54).** Go ahead, Wait and Cancel fill Resolve's field and never resolve, so a stray click sends nothing. A resolve always unparks the row and wakes its owner, so Wait and Cancel say what to do next instead of parking or closing it (the person's choice, 2026-12-13).
- **Block sends `--note`, not `--summary`.** rig refuses `--summary` on a block (`summary_evidence_not_persistable`) unless the blocker is a registered human seat.
- **Queue rows.** `canceled` (an aborted workflow's open packets) is closed, not in progress. Rows with no summary (workflow packets) show their body's first line.
- **Toolbar.** It is split by column: Needs you and Queue task over the detail column, the inspector toggle over the inspector. They are icons at every width, because labels that came and went with the width re-made each item with a fade. The queue's search sits in the board's filter row (`BoardSearchField`): `.searchable` put it over the inspector, and nothing moved it. That row has no ideal width of its own, or a resize squeezes the sidebar below its minimum.
- **Wire labels, 2026-11-23** (`design/ui/10-wire-labels/`, option A). A label with no clear spot on its wire hangs beside it, over the pod's border. Labels draw above cards but below a prompt card, whose buttons stay on top. Each chip's size comes from its text before it draws, so it is placed once. Chips cap at 120 pt, since a wider one has no clear spot in the 112 pt column gap.

### Terminals, reviewed against the mock
- **Grid fits the window.** Prompts (oldest first), needs-you and working seats share the top rows; idle seats sit in fixed-height rows. Columns come from width (460 pt large, 230 pt small), not a fixed 3 + 4, since panes are 84 or 170 columns wide. Focus freezes the order; a focused small tile moves up and leaves a placeholder, and a new prompt still gets a large tile.
- **Tiles show the transcript.** Tails end above Claude Code's input box (`PaneSnapshot.transcriptEnd`), at a font fitted to the pane width with an 8.5 pt floor; wider panes clip on the right.
- **Focused tile.** Message mode shows the snapshot tail; Type mode (second click, or ⌘T) shows the live client sized to the tile, with a tmux `refresh-client` after each resize. A live client positioned partly outside its clip draws nothing in SwiftTerm, so it is never offset. Type mode (reworked after a UX and UI review): the typing tile is as tall as its pane needs at the width-fit size, under a strip of the other seats (a chip turns coral when one needs you; clicking it focuses that seat). The client shows the whole pane when it fits at the smallest tile text or larger, else the width-fit size and the rows that fit, panned to where the person types. tmux follows only a visible cursor, and Claude Code hides its own, so a short client showed the pane's top and hid the input; `PaneSnapshot.panOffset` pans to the bottom when the cursor is there, else to the cursor, and the header says how many rows are above. Typing pauses when the typed-into seat raises a permission prompt (from the pane within a second, or the daemon), so Enter can't answer it; ⌘T afterwards is deliberate. Cell metrics follow SwiftTerm's rounding on the view's own display (width to the nearest pixel, height up to a whole point), a font change re-sets the grid and repaints the client, the keyboard is taken only as Type mode starts, and mouse reporting is off so a scroll can't put the shared pane in tmux copy mode. With it off, SwiftTerm turned the wheel into arrow keys on the client's alternate screen, which scrolled Claude Code's input history; a scroll up now shows the pane's history instead (`capture-pane -S -`, a read-only copy at the client's size, from tmux's `history-limit`, so it covers time the app was closed). Scrolling past the bottom or any key goes back to the live client; a pane on the alternate screen (vim, less) keeps the arrow keys. A focused tile in Message mode scrolls back the same way. `OPENRIG_DEBUG_OPEN=<rig>/terminals/<session>[/typing]/history` opens it. The switch into and out of Type mode is a short crossfade (none with Reduce Motion), not a resize, because tiles host live clients. Done stops typing, and the grid comes back scrolled to where it was. A pane wider than its tile at the smallest tile text fades out at the right edge instead of ending mid-glyph. The pane itself is never resized (`ignore-size`).
- **Fixed on the way:** the blank focused tile (one subscriber per `AttachSession`; SwiftUI's replacement view was unsubscribed by the old one), and attention tints drawing dark in light mode.
- **Keys:** ⌘] / ⌘[ move focus, ⌘T toggles Type mode, Esc leaves Type mode and then releases focus. No key answers a prompt.

### Acting as a person
- **Why not `operator-human@kernel`.** That seat is the TUI's own pane. An agent replying to it typed into the TUI, and the message was lost while rig reported it delivered.
- **Identity.** The app now acts as the gateway's default person (`rig gateway human add <id> --default`, here `artem@external`), else `human@host`. From either, the envelope's hint becomes `rig queue create --destination <you> …`, so replies are queue rows. Unregistered, `human@host` has no wake route and the daemon's stuck sweep files an `undelivered-wake` row back to the sender within minutes; a registered person is `gateway-owned` and isn't swept.
- **Rows to a person need `--evidence-ref`** (`human_route_fields_required`); `just test-live` now passes one.
- **Needs you** adds live rows addressed to the person (or to `human@host`/`human@kernel`): decisions with held rows, FYIs (`humanIntent: update`) last. The badge counts decisions only; FYIs alone show a grey count.
- **Answering.** Approve and Deny close the row (`no-follow-on` / `denied`, note as resolution). Closing doesn't tell the asker, so the app sends the answer with `rig send` first, then closes; a failed send leaves the row open. A retry after a failed close doesn't resend the same answer, and a changed answer goes out marked "Changed:" (`Answer`, RigClient, tested). A deny with no reason tells the agent to ask before retrying. FYIs get Got it (close) and Reply.
- **`just test-rig <seat>@<throwaway rig>`** runs the app's queue writes and send as the person, then has the seat ask the person and answers through the real CLI. Brief the test seat to ignore the "Approved" messages, or it stops at a permission prompt and later sends are refused (`target_needs_input`).
- **`RigCLI.run`** waits on a `terminationHandler` set before launch, because `waitUntilExit` hung after the child had exited.
- **Rows from other rigs.** A rig's queue lists only its own seats' rows, so the app also reads open rows addressed to the person: at the registered address and the legacy `human@host` and `human@kernel`. They sit in Needs you under each rig's name. Each sidebar row counts what waits there (`Waiting`, RigDomain): coral for decisions and prompts, grey when only FYIs wait. The toolbar's count is the sum. Another rig's prompts come from the daemon's `attentionCount`, which leaves asking seats out, so nothing is counted twice. `attention=1` would be one call, but it leaves out FYIs.
  - **The person at any rig (#21, #52).** The daemon reads `<id>@<any rig>` as the registered person but keeps the destination as written, and has no by-person list. So the app matches the same rule (`Human.isYou`), reads `<id>@<rig>` once per rig, and finds the rest (`artem@host`, a typo) in one read of every rig's newest 500 pending and in-progress rows. A row to `<id>@<selected rig>` is the selected rig's own; any other sits under the sender's rig (`listedUnder`). A row whose sender's rig isn't in the rig list drops (`elsewhereRows`).
- **Answering options.** A decision with questions shows one radio list per question, each with "Other…", and one Send. `QuestionAnswers` (RigClient, tested) sends each answer with the daemon's `answer` verb, in question order.
  - The verb has no CLI wrapper, so this is the app's one HTTP write: `POST /api/mission-control/action`, with `X-OpenRig-Session` naming the person. Without a stored token it works only while the daemon has none configured.
  - "Other…" words name their question: since rig 0.7.28 the daemon files unnamed words under the first unanswered question and keeps the decision open.
  - Picks already recorded on the row (an interrupted send) aren't sent again. When every answer is recorded but the return to the asker didn't finish, Send answers makes one call with no question, option or words, and the daemon's `resume` branch finishes it (#64).
- **A typed reply to the whole decision.** The daemon files it under the first open question (`placement: first-unanswered`, or none on older daemons), which read as answering only that one. The app shows it above the questions it covers (`RecordedAnswers`, RigDomain, tested). While the decision still waits for picks, it covers only the question it was filed under; that question gets no picker and isn't sent (`QItem.openQuestions`). A reply with `placement: explicit` stays under its question.

### Closed rows in plain words
- A finished row's tag says how it ended in one word (`Outcome`, RigDomain), not the daemon's `Closed · no-follow-on`. An approval is a `no-follow-on` close whose resolution starts "Approved", as the app's answer and the TUI's approve write it.
- Rows don't record who closed them, so the inspector reads the actor of the last transition into a finished state.

### Settings
- **Storage.** Preferences live in `UserDefaults` (`AppSettings`); the operator token lives in the Keychain (`OperatorToken`). The token is read in the background, since a Keychain prompt on the main thread froze the app at launch.
- **Polling runs from launch** (`AppStore.start()`), not from the window, so the Dock badge, menu bar and banners work with the window closed.
- **Connection.** A custom address beats `OPENRIG_URL` and `daemon.json`, and is used only once Test gets an answer. It is passed to `rig` as `OPENRIG_URL`, so reads and writes reach one daemon. The token goes out as `Authorization: Bearer` over HTTP and as `OPENRIG_AUTH_BEARER_TOKEN` to the CLI. Settings checks the token without changing anything: an `answer` to a made-up row passes the operator gate and is refused as not found, while a wrong token stops at the gate (401/403).
- **Tools from the shell's PATH.** An app opened from the Dock gets launchd's PATH, which misses nvm, asdf, mise and Volta. `ShellPath` (RigClient, tested) asks the login shell once per launch.
  - It has to be interactive (`$SHELL -ilc`): `zsh -lc` misses nvm, which loads from `.zshrc`.
  - PATH is printed after a marker, since startup files print their own text. The shell gets `OPENRIG_RESOLVING_ENVIRONMENT=1`, so startup files can skip slow work.
  - A shell that hasn't finished in 5 s gets SIGKILL, because interactive zsh ignores SIGTERM.
  - Lookup order: the pick in Settings (one that's gone gives nothing), the shell's PATH, then the Homebrew paths.
- **Banners.** `Notices` (RigDomain, tested) keys what waits so a refresh never reposts, and a new prompt on the same seat does. Nothing waiting at launch is replayed, and daemon-down waits 30 s. Other rigs only give a count, so their banners name no command. Clicking opens the prompt, row or rig; banners carry no actions.
- **Terminals.** The smallest tile text (default 8.5 pt) replaces the fixed floor. "Start typing on focus" never starts on a tile showing a prompt, since Enter there answers it. Esc can go to the pane (`TerminalKeyContext.escGoesToPane`), leaving ⌘T as the way out.
- **Menu bar icon** (`design/ui/9-menu-bar-icon/`, option A).
  - The item shows the rig mark, not a bell. `MenuBarMark` in `App/Assets.xcassets` is a template SVG: `rig.svg`'s seat centres at 16/700 pt per unit, seats radius 100 units, not 118, so they stay about 1 pt apart at 18 pt. Not `circle.hexagongrid`, which has two seats on top.
  - Decisions and prompts show as a count beside the mark (option A). FYIs alone leave it quiet, as the Dock badge. VoiceOver reads `Waiting.menuBarLabel`: "OpenRig, 2 need you".
  - A `.canary` bundle id gets `MenuBarMarkCanary`, whose centre seat is a ring: the canary's yellow can't show in a one-colour menu bar.
  - A `Label` in a `MenuBarExtra` draws only its image. The old bell's count never showed. Measured through AX on background copies: a `Label` with a count is 36 pt wide, as quiet; an `HStack` of image and count is about 50 pt, quiet 36 pt.
  - A status item has no window to capture on macOS 27; read it through AX by pid (`menu bar 2` of the process). Its look in the real menu bar is checked by the person.
  - The item is on when `menuBarItem` is absent. A stored value or a `-menuBarItem` launch argument wins.
  - `menuBarItem` saves only on change. Saving every write stored "off" at launch for every existing user.
  - The person chose to keep a stored "off": no migration. Existing users turn the item on in Settings › General.

### Design reviews
Findings, fixes and evidence are in `design/reviews/` (on the person's Mac only: it is gitignored). What they decided:
- Needs-you wires dash-dot only under Differentiate Without Color.
- The canvas layout and the tile order freeze while the pointer or VoiceOver is on them; a card that grows may overlap the seat below.
- Moving work (in-flight and next-hop wires, In progress) is green; orange means only "look at this".
- Keep "qitem", the CLI's word; one word for the blocked state, no "unpark".
- Success lines stay until the next action.
- The window's minimum width grows while the inspector is open.
- `.defaultLaunchBehavior(.presented)` opens the main window even when a killed process saved a state with none. Its `WindowGroup` has an id, for New Window.

### Rig controls, 2026-11-20

Picked in Paper, page "Rig controls · options" (`design/ui/6-rig-controls/`).
- **Status:** each sidebar row's dot and line come from `lifecycleState` and `latestSnapshot` in `/api/ps` (`rigLine`).
- **Stop** runs `rig down <rig> --snapshot --yes` after a popover that names seats mid-turn. There's no snapshot checkbox, because `rig down` snapshots anyway, and no force stop.
- **A stopped rig isn't dimmed** (its text fell to 2.7:1). Its seats read "stopped" with a hollow ring, not the crash ✕. Start Rig runs `rig up <rig> --existing --yes`.
- **Starting:** `rig up` returns in about 1.5 s, before the harnesses are ready. The subtitle and seats follow `startupStatus: "pending"`.
- **Seat down:** Resume Seat runs `rig launch <rig> <logicalId>`, and Start Fresh… runs `rig seat launch <seat> --fresh --reason …`. Both leave the other seats alone.
- `just test-lifecycle <rig>` covers down, up, and kill-then-resume on a throwaway rig.

#### Layout loops in the split view

The window aborts with "more Update Constraints passes than views", or spins at 100% CPU, when a pane's measured size feeds back into the window's or split view's limits. CLAUDE.md says how to read one from the log. On a Touch Bar Mac the loop aborts within seconds: the Touch Bar's window allows 3 layout passes per display cycle, the main window about 200. Causes found, all fixed:
- **The window's minimum was window width minus detail width,** two values read a frame apart. Each side pane is now measured itself. The detail width is not `@State`, which re-ran `ContentView.body` on every point of a column animation.
- **A banner's wrapping text set the detail pane's minimum width,** and changed it with each height. `BannerSlot` stops this with `.frame(minWidth: 0)`.
- **`onGeometryChange` after `inspectorColumnWidth` or `navigationSplitViewColumnWidth` drops the column's limits.** Apply the width limits last.
- **A new minimum width set in the same layout pass** put the inspector back at its old width, over and over. The update waits a run-loop turn, and until release while a mouse button is down.
- **An inspector wider than the detail column breaks the split view:** it snaps to its maximum and grows past the window. The maximum is half the room beside the sidebar, up to 840 pt, and the window's minimum keeps the detail at least as wide as the inspector.
- **Content narrower than its column hides the real width.** `InspectorPanel` fills its column, since "No selection" measured 400 pt in a 650 pt one.

### Images on queue rows, 2026-11-24

A row's images are thumbnails in the inspector; one opens in Quick Look, and the arrow keys step through the rest.
- **Rules** (`RowImages.find`, RigDomain, tested on real files):
  - It reads `evidenceRef` and the body. A body path is a one-line `backtick` span, a Markdown link's target, or any run with "/" in it, fenced code included.
  - A path is absolute, `~/`, or relative to the source seat's `launch_cwd` (from `/api/seat/status`). Only paths that exist count.
  - A folder gives the images directly in it, hidden files and subfolders skipped. The home and launch folders themselves give nothing.
  - Images group by folder, in the order folders are first named, and in number order within one (`2-` before `10-`). Symlinks are resolved, so each file shows once.
  - Nothing is read when the daemon isn't on this Mac.
- **Where:** on an open row for the person, above the questions; on any other row, an "Images" section. The evidence line stays unless `evidenceRef` itself named the images: a branch or a report is what the agent asked the person to judge.
- **Six at most,** so Approve and Deny stay in a 900 pt window. Quick Look steps through all of them.
- **Loading** is off the main thread: first the absolute and `~/` paths, then those in the launch folder, which is kept 30 s per seat. Thumbnails are drawn at their shown size, so a 6000 px board is never loaded whole.

### Refresh load, 2026-11-24

Every refresh used to read the rig's newest 500 rows, closed ones included, and every `queue.*` event re-read the rig list, identity and rows for the person. The changes below cut 18.5 MB to 0.9 MB over 2.6 minutes on a near-idle daemon.
- **Events without `rigId` are placed by what they name** (`EventReach`): the sessions (`<seat>@<rig>`), then seat ids, then row ids the store holds. `queue.updated` names only its row and actor. An event that names nothing refreshes the selected rig, as before. The daemon needs no change.
- **The gate** (`RefreshGate`): a refresh starts 250 ms after the first event, then no sooner than 2 s after the last one started, and never two at once. The person's own actions (answering, Refresh, Retry, switching rig) and the 15 s poll skip it.
- **Open rows on refresh, closed rows on demand.** Today's closed rows are read while the board's Today scope or ⌘K shows, and topped up on each refresh while held. A selected closed row and its chain are read by id. ⌘K lists open rows plus today's closed ones.

### iPhone remote, 2026-11-24

An iPhone app (`Remote/`, `OpenRigRemote`) that pairs with the Mac app from a QR code. At home on the same Wi-Fi it shows what waits on the person and lets them act on it. How to install and pair it is in the README. The boards are in `design/ui/11-ios-remote/`.

**A daemon on Wi-Fi is open to the whole network** (from rig 0.7.21's source and docs; not tried from another device).
- `rig daemon start --host <Wi-Fi address>` needs `OPENRIG_AUTH_BEARER_TOKEN`, but that token and the terminal token guard only Mission Control's writes, hosts and rig-mode writes, app credentials, seat starts, and the transport, compaction and terminal routes.
- Every other route has no token check, `/api/queue`, `/api/transcripts`, `/api/up`, `/api/down`, `/api/seat`, `/api/files` and `/api/config` included. So anyone on the Wi-Fi could read every transcript, and queue a task to a seat that runs with automatic permissions.
- `X-OpenRig-Session` names the caller but isn't authentication, and the traffic is plain HTTP.
- **So the phone goes through a relay in the Mac app** (the person's choice). The daemon stays on loopback, and other devices on the Wi-Fi reach nothing. The cost: the Mac app must be running, and a sleeping Mac answers nothing.

**The relay.** `RelayServer` is in RigClient; `RelayStore` starts it in the Mac app.
- **The link:** Network framework TLS 1.2 with `TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256` (0xCCAC). The pre-shared key authenticates; an ephemeral ECDH key gives forward secrecy. TLS 1.3 with an external PSK fails in Network framework (-9858 on macOS 27).
- **The keys:** one PSK per paired phone, under its credential id. The key is HMAC-SHA256(pairing secret, "openrig relay psk v1"). The 256-bit secret travels only in the QR code or link, never over the network.
- **Frames:** a 4-byte big-endian length, then a JSON `RelayRequest` or `RelayResponse`. `more` marks a streamed frame. A frame over 8 MiB is refused.
- **An allowlist,** checked on decoded path segments:
  - The seven app-contract routes go to the daemon, on a path rebuilt from the checked segments.
  - The Mac-side calls under `/relay/v1/` go to `MacRelayDesk`, which acts through `ActionStore` as the Mac's person. They are: Needs you, a prompt, allow once, decline, reply, got it, done, message, task, rigs, and a rig's seats.
  - Anything else gets 403.
- **Each Mac-side call, reads included, checks the phone's token first** (#20). The phone sends `Authorization: Bearer <app token>` inside the TLS-PSK channel. The relay asks the daemon `GET /api/apps/v1/capabilities` with only that header:
  - 2xx: the call runs. 401: refused as `unpaired`. No token: `bearer_required`, and the daemon isn't asked. Anything else: `cannot_check`. Nothing runs on a refusal.
  - Why: the PSK outlives a revoke made with the daemon's own tools, and the daemon lists no credentials, so the relay can't tell which phone was revoked. Reads are checked because a revoked phone shouldn't keep reading seats and prompt commands.
  - No yes is kept, so a revoke takes effect on a channel already open. `RelayServer.refusal(checking:with:)` is the one place to relax the check.
  - On `unpaired` the phone shows its Unpaired screen and closes its open ones (`RemoteStatus.closesOpenScreens`). An allow once or decline whose resend is refused this way may still have gone through, so that screen repeats it (`RemoteSession.unconfirmedPromptSeat`).
- **Acting calls refuse:**
  - while any phone paired on this daemon answers as someone other than the Mac's person (`actor_mismatch`). The relay can't tell which phone is calling.
  - a row that isn't waiting on the person (`not_for_you`).
  - a prompt whose command or `observedAt` changed (`prompt_changed`, `prompt_gone`).
- **When it listens:** port 7434, or a free port if that one is taken; the code carries the port. It listens only while "Let paired phones connect" is on and a phone is paired or a code is showing.
- **Where it binds:** a Debug build binds 127.0.0.1 unless `OPENRIG_RELAY_WIFI=1`, because seats run debug copies, and a Wi-Fi listener can put a firewall prompt on the person's screen. Release binds all interfaces.
- **Unpair** revokes the phone's credential and drops its key. The relay then restarts, which cuts the phone's connections.
- **On the phone:**
  - The app contract goes through `RelayTransport`, one channel per request.
  - The Mac-side calls go through `RelayDeskClient`: one call at a time on one channel, 15 s per call.
  - A call that never went out is tried once more. A read whose reply was lost is asked again. An acting call whose reply was lost isn't. The exception is Allow once and Decline, which are resent once, because the Mac's `observedAt` check stops a second answer.

**Several Macs** (the person's OK, 2026-12-13: one merged list, and a Mac id in the code)
- `PairedMacs` holds one `RemoteSession` per Mac, each checked on its own, so a sleeping Mac never holds up the others.
- **Storage:** one Keychain item per Mac (`KeychainPairingVault`), under the same service. The item phones kept before, account `pairing`, loads as a Mac.
- **The outbox** stays one file. A session sends and drops only its own credential's entries; entries whose Mac is gone are dropped at launch.
- **Same Mac or another:** the code carries `mac=<uuid>`, made once per Mac (`macID` in its defaults). A code from a paired Mac replaces that pairing, in its place; any other adds one. A code without an id matches by name and first address.
- **Screens:** one Mac looks as before. From two, Needs you and Rigs get a section per Mac, and a Mac that can't list shows a card in its section (Unpaired keeps `unconfirmedPromptSeat`'s line). Local Network off stops every Mac, so it stays one screen. A pushed screen carries its Mac (`MacRoute`), and only that Mac's Unpaired closes it.
- **Adding and removing:** Settings › Pair Another Mac…, and Pair Again… on a Mac's card or its screen in Settings, open the pairing flow in a sheet. A Mac that stops answering while the app is open keeps its last list and no card, so its Settings screen is the way back. Remove asks first, counting that Mac's unsent answers.

**The person's picks**
- **Reach:** the same Wi-Fi now. The pairing code lists reaches by kind (`loopback`, `lan`, `tailnet`), so Tailscale is a kind to add, not a redesign.
- **Scope C:** decisions, permission prompts, messages and tasks. FYIs, decisions without options and rows held on the person come along, so an empty list never hides something waiting. A row held on another agent's seat is not listed (Needs You window, 2026-11-25).
- **Boards** (`design/ui/11-ios-remote/`): 1B, 2, 3B, 4A, 5A and 6B. On 5A, Allow once is off until the end of a long command has been shown, and the buttons go if the prompt changes.
- "Always allow" stays on the Mac.

**DEBUG launch hooks**
- **Phone** (pass them to `simctl launch` with the `SIMCTL_CHILD_` prefix):
  - `OPENRIG_DEBUG_PAIR_LINK=<link> [<link>…]` pairs at launch, one Mac per link.
  - `OPENRIG_DEBUG_OPEN_LINK=<link>` handles a link as opening it does, and waits for the confirmation.
  - `OPENRIG_DEBUG_RELAY_HOST=<host>` sends every `lan` reach to that host, still through the relay. Use `127.0.0.1` to reach a Debug Mac copy.
  - `OPENRIG_DEBUG_STATE=unreachable|local-network-denied|unpaired|unsupported|no-safe-address` replaces the status after each check, on every Mac. `2:unpaired` sets only the second Mac's; separate several with commas. In the simulator, loopback is safe, so `no-safe-address` is the only way to see a loopback-only code's screen.
  - `OPENRIG_DEBUG_SCREEN=scanner|settings|rigs`.
  - `OPENRIG_DEBUG_OPEN_DECISION=<id>` and `OPENRIG_DEBUG_DRAFT=reply:<text>` or `picks:<question>=<option>,…`.
  - `OPENRIG_DEBUG_RIG=<rig>`, `OPENRIG_DEBUG_SEAT=<session>`, `OPENRIG_DEBUG_COMPOSE=message|task` and `OPENRIG_DEBUG_TEXT=<text>` open the Rigs tab on a seat, a sheet and its text. `OPENRIG_DEBUG_SEAT_PROMPT=1` opens that seat's prompt screen.
  - `OPENRIG_DEBUG_OPEN_PROMPT=<session>` and `OPENRIG_DEBUG_OPEN_ROW=<row id>` open a prompt or a row from Needs you.
  - On the opened prompt: `OPENRIG_DEBUG_PROMPT_ACTION=allow|decline|decline:<text>`, `OPENRIG_DEBUG_DECLINE_TEXT=<text>`, `OPENRIG_DEBUG_PROMPT_SCROLL=end`, and `OPENRIG_DEBUG_PROMPT_OUTCOME=lostReply|probablyAnswered|answeredThenNewPrompt|unreachable|cannotAllowOnce`, which shows that outcome without sending. `OPENRIG_DEBUG_ROW_ACTION=reply` opens the opened row's Reply sheet.
  - `OPENRIG_DEBUG_SEND=1` sends the opened decision's draft or the opened sheet. Use it against a fake daemon or relay only.
  - `OPENRIG_DEBUG_CONFIRM_PAIR_AGAIN=1` and `OPENRIG_DEBUG_UNSENT=<n>` (made-up unconfirmed answers) open the pairing confirmations.

### Needs You window, 2026-11-25
- **One list of every rig's decisions** (Rig › Needs You Queue, ⇧⌘J). It is its own window, since a sidebar item would have needed a selection that isn't a rig. It leaves out prompts and down seats; the toolbar's list has those for the selected rig.
- **What counts** (`humanQueue`, tested): rows to the person, and rows held on a person or on a gate that isn't a row (`external:…`), oldest first, then FYIs. A row blocked on another agent's seat is `Blocker.seat` and doesn't need the person, on the board and the phone too. One held on the person's own address at a rig (`artem@openrig-app`) does (`workStatus(_:me:)`). Sidebar counts use the same rule, counting a held row in its owner's rig, so the counts agree.
- **An opened decision** acts through a store for the asking rig, so Tell and Reply… reach that seat.
- The scene opens itself (`defaultLaunchBehavior`): an `openWindow` call at launch brought the app to the front.

### Teach Rig, 2026-11-30

Needs You offers it for a rig that has a decision for the person that doesn't follow the human-asks format, and a Claude Code or Codex seat that OpenRig doesn't list the skill for (`rig skill loadout --seat <seat> --json`, checked every 30 s).
- **The route is OpenRig's managed skill catalog** (the person's choice, 2026-11-29). The skill goes into `skills.root`, a Git checkout of which OpenRig reads only committed `<id>/SKILL.md` folders. Each seat's project selects it in `project.yaml` `install.skills`, in the seat's working folder. No rig command creates the catalog or adds a skill to it, so Teach Rig uses `git init` and `git commit`, under the person's own identity, locally.
- **A seat in a worktree is left out:** the file would be untracked there, and a builder could commit it.
- **The skill reaches a seat only when its rig is created from its spec** (rig 0.7.22). A resume, `rig skill loadout --apply` and `rig seat launch --fresh` don't pick it up; `rig down --delete` then `rig up <spec>` does.
- **The sheet lists every change before making any.** A catalog skill the app didn't write (no `owner: openrig-app`) is never replaced. A `project.yaml` with comments is left for the person to edit, since rewriting it would drop them.
- **"Restart <rig> from Its Spec…"** snapshots, deletes and recreates the rig, behind a confirm that says every seat loses its conversation. It needs a library spec named after the rig, and is off while any seat is running, waiting for input or holding open work. It is refused when seats work in different folders and the spec has a relative `cwd`. If `rig up` fails after the delete, the message gives the exact command to bring the rig back.

### New Rig from a template, 2026-11-25

Rig › New Rig… (⇧⌘N, and the sidebar) opens a sheet with three steps: Start, Seats and Review.
- **Templates** are the library's rig specs, built-in first. Managed apps (`hasServices`) are left out because they start services, and the built-in `kernel` because it is a preview of the running one.
- **The spec:** `RigDraft` (RigDomain, tested) parses the template with Yams, changes what the person changed, and keeps every other key. A removed seat takes its edges with it; a pod left empty goes too.
  - A saved spec can't use `..` or absolute paths for `culture_file`, docs or startup files (`rig spec validate`). Only an agent ref may be absolute (`path:`). So `local:` refs become `path:<absolute>`, and Launch copies the template's folder beside the new rig.yaml. A template that is a lone file at the top of `~/.openrig/specs` gets only its rig.yaml, as its folder is the whole library.
  - Every seat's `cwd` is written as the project's absolute path. `rig up --cwd` lasts one run, so a later `rig up <name>` started the seats in the spec's folder.
  - A seat switched to `terminal` gets the schema's terminal triple and drops the keys only an agent seat may carry.
- **Models and effort come from each runtime's CLI:** `codex debug models` (its local catalogue, no model call) and the aliases and levels in `claude --help`. "Other…" takes a full model ID. The first item leaves the model out and names what that means: the role's model (its profile's `preferences.model`, else the agent spec's `defaults.model`), which OpenRig passes on any runtime, else "<runtime> default".
- **Review** writes the spec to a temp folder and runs `rig up <spec> --plan --json` on it, so what Launch adds is what was checked. Not `rig spec preflight`, which resolves `cwd: "."` against the spec's own folder. It refuses a name that an existing rig or `~/.openrig/specs/<name>` has, because `rig specs remove` leaves files behind that `rig specs add` then refuses.
- **Preflight's messages** (`PreflightNote`, tested) come once per seat and twice in different words, so Review shows one row per thing, in plain words, with OpenRig's own as the tooltip. The model warning comes for any configured model, because launch checks make no model call.
- **Launch** runs `rig specs add <folder>`, then `rig up <saved rig.yaml> --yes`. If `up` fails after the save, the name and template are fixed. Only Launch writes a later edit over the saved spec, so a retry runs what was checked, and closing leaves the spec as last saved (`SpecLaunch`, tested).
- **Losing work.** Cancel and Esc ask first when there is work to lose (`NewRigWork`, tested), and so does picking another template after seat edits; the person kept that question though undo restores the seats. Every draft edit is on Edit › Undo, named. AppKit blocks quitting while the sheet is up, so no quit guard is needed.
- **One New Rig at a time, app-wide,** over the window that asked (`newRigWindow`).
- **Panels, not sheets on the sheet.** Add Seat, New role and a seat's detail replace the Seats table. Each has "‹ All Seats" (Esc) at the top and makes the footer its own action row.
- **Copy** (the person's choices, 2026-12-13): sentence case for headings and empty states, title case for buttons, menu items and step names; straight quotes and apostrophes; rig and seat names with their noun ("the build seat"); text stops at 620 pt (`readableWidth`).
- Stub is offered only in Debug builds, or on a seat already using it.

### Blank rig and Add Seat, 2026-11-26

- **Blank rig** starts from OpenRig's empty shape. Switching between Template and Blank Rig keeps the side left as it was, so it never drops seats.
- **Roles** are the library's agent specs that have a `default` profile, which leaves out `shared`. An added seat names its role as `path:<agent spec folder>`. Terminal is the list's first row, so Add Seat works when the roles can't be read.
- **Edges come from the roles.** OpenRig doesn't derive edges: a spec lists each one, per pod by member id or at rig level by `pod.member`. So New Rig learns them from the library's rig templates (`EdgeRules`). When a template has an edge from a seat of role A to a seat of role B, an added seat of role A gets that edge to every seat of role B in the rig, and the reverse. A role is its agent spec folder, so a template's `local:` ref and an added seat's `path:` ref match. Edges between seats in one pod go in the pod, and the rest at rig level, as the templates write them. Removing an added seat takes its edges with it. Edges aren't edited by hand.
- **Names:** a new seat's id and pod are the ones its role most often has in the templates. A taken id is numbered. A removed seat's name is free again, but its edges stay gone. A name suggested from a role's folds accents and drops other non-ASCII letters, so it always passes the name check.
- Picking another role keeps a name or pod the person typed. Role names and defaults are read from the draft's seats on every change, undo included, so a reused name never shows another seat's role (`RigDraft.roleNames`, tested).

### New Rig seat detail, 2026-11-26

On Seats, a seat's name opens its detail: its startup layers, notes and skills. A terminal seat has none, but keeps its notes and skills for switching back.
- **Layers come from OpenRig, not the mock** (`resolveStartup`, rig 0.7.30), in this order: Role (the agent spec's startup files, then its profile's); Culture (`CULTURE-default.md`, then the rig's `culture_file`); the rig's, then the pod's, then the member's startup files; then OpenRig's start files. Project instructions are shown first, because the harness reads them itself before anything is sent.
- **Each file says how it arrives.** `auto` is resolved as the daemon resolves it: a role file (`orientation: role` or `guidance/role.md`) is sent, a SKILL.md is installed, other Markdown is merged into the instruction file, and anything else is sent. Claude merges into the rig's `managed_blocks` file (default CLAUDE.md); Codex, Pi, OMP and the stub merge into AGENTS.md.
- **Shared layers are read-only.** Files OpenRig ships show "Show in Finder" instead of Open File, since an update replaces them (`GuidanceFile.isShipped`, tested).
- **Seat notes** become the member startup file `seat-notes/<pod>.<member>.md`, beside rig.yaml, with `delivery_hint: send_text`. Not merged: a merged block lands in the instruction file every seat in that folder reads.
- **Added skills.** A rig spec member has no skills field, so each is a member startup file, `seat-skills/<pod>.<member>/<id>/SKILL.md`, with `skill_install`. Each seat gets its own copy, so same-named skills don't overwrite each other, and links are copied as their target, since a relative link would dangle. OpenRig installs only that SKILL.md, not the folder's other files. Choices are the role's skill pools, the project's `.claude/skills` and `.agents/skills`, and `~/.openrig/skills`.
- **Saving.** Nothing writes to the agent spec. After a save, Launch swaps the notes and skill folders in with the checked rig.yaml, all or nothing (`RigDraft.replaceSavedSpec`, tested).
- **Reading a saved spec back** (`RigDraft.seatExtras`, tested): its paths are untrusted. Only the seat's own notes file and `seat-skills/<seat>` folders are read, links resolved; anything else stays an ordinary startup file. A skill whose name isn't one safe folder name isn't written, and Review says so.
- **The notes editor** is an `NSTextView` subclass that reports focus from the responder chain, so Return is always a new line there. One burst of typing is one undo (`TypingBurst`, tested).
- Layers and skills are read when the detail opens and when its seat's role, runtime or folder changes, not while typing.

### Community harnesses in New Rig, 2026-12-09

The daemon (rig 0.7.30) ships only claude-code, codex, pi, omp, omp-tui, stub and terminal. Any other runtime is a community harness: a preset at `$OPENRIG_HOME/community-harnesses/<name>.yaml`.
- **Offered from the daemon:** New Rig lists each usable preset from `GET /api/community-harnesses`, as "<name> (community)". An older daemon without the route offers none. omp-tui is built in but not offered.
- **Model and effort follow what OpenRig passes:** the seat's model only when the preset sets `passes_model: true`, and never an effort. The route leaves `passes_model` out, so New Rig reads the preset file it names (`ModelChoices.preset`, tested).
- **Seat detail:** OpenRig places no instruction-file layers or skills for a community seat, only text startup files in its first message (`StartupDelivery`, #90). With `first_input: true` every one goes, up to the daemon's 100 KiB budget less 4 KiB for its identity block; without it, only the first. A `pi-rpc` preset runs through Pi's adapter, so it keeps the built-in labels.
- **Harnesses found without a preset:** New Rig looks on the shell's PATH for known harness CLIs (`KnownHarness.all`) and names any that no preset covers. A command another program also installs (goose, dsh, amp) may be named by mistake, which only adds a name to a caption.
- **Add Preset** is offered only for harnesses checked by hand on a scratch daemon with a plain preset, only on a loopback daemon, and never over a file.
  - **OpenCode:** `command: <path>/opencode --standalone`. Without the flag, the seat's sessions run in the person's shared OpenCode service, outside the seat's pane. Launch-only: a resume is refused.
  - **agy 1.5.24:** a bare `command: <path>/agy`. In a folder it hasn't seen, it stops at its trust prompt, which `rig send` refuses, and the seat shows as working, not needing input.

### New role, 2026-11-26

- **Who drafts:** the kernel's lead, `advisor-lead@kernel`, whose role is to design topology with `openrig-architect`. The app sends the request as a queue row, so it survives a restart. The body (`RoleDraft.ask`) names a staging folder the app owns, the exact files and their format, and the skill ids that exist.
- **What comes back** is `agent.yaml`, `guidance/role.md`, `skills.json`, then an empty `READY`. The app treats them as a suggestion: it reads the values and writes the agent spec itself, in the built-in roles' shape.
- **Waiting:** a file-system watch for `READY`, plus the row's state every 15 s, so a refusal shows as one. It gives up after 10 minutes, saying the request is still queued. The app never reads the lead's screen.
- **No stale requests:** Cancel, Draft Again and closing the panel each withdraw an open request. Every `rig queue create` and close waits for the one before it (`OneAtATime`, `RoleRequests`, tested), so a cancel while sending closes the row once the send returns.
- **Skills:** an unknown suggestion is shown struck through and never written. A shared skill goes in the profile by id. A project or catalog skill is copied into the role, under one safe folder name, so the saved role works in any rig. `rig agent validate` doesn't check skill names, so the app does.
- **Saving:** `rig agent validate` on the staged role, then `rig specs add <folder>`. Save goes on only when validate exits cleanly with a report saying valid (`RoleDraft.validation`, tested), and checks the name after reading the roles again.
- From a seat's detail, Save gives that seat the role; it keeps its name, runtime, model, effort, notes, added skills and links (`RigDraft.useRole`, tested).
- Each new draft gets a fresh role.md editor, so its undo never replays the earlier text.

### Seats graph preview, 2026-11-27

- **Draws with the rig canvas's engine:** `RigDraft.previewGraph` (tested) makes the draft a `RigGraph`, which goes through the canvas's own `layoutInput` → `layoutRig` → `routeCanvas` and `WireLayer`. Its boxes are its own, since `CanvasView` and `SeatNode` read a live rig.
- `previewBounds` takes in every wire point, since the router can send a wire around a pod past the margin.
- **Differences from the canvas:** wires end in arrowheads, and a watch line runs from the watcher to the watched seat, so every arrow reads as the table's words. Lines draw at `WireStyle.legible`, about 3.8:1 in light and 5.2:1 in dark.
- Text is never scaled: a graph wider than its space scrolls sideways.
- **Accessibility:** wires aren't elements, so the diagram's value is `RigDraft.previewLinksText`, every link in plain words.

### Seat health: compaction count, 2026-11-30

- **Where the count comes from:** OpenRig 0.7.22 doesn't count compactions. Claude Code's transcript does: one `"subtype":"compact_boundary"` line per compaction, with `compactMetadata.trigger` `auto` or `manual`. The file is `<runtime_home.home>/projects/<launch_cwd, every non-alphanumeric as ->/<resumeToken>.jsonl`. The graph gives `resumeToken`, and `GET /api/seat/status/<seat>` gives `runtime_home` and `launch_cwd`; RigStore already reads that for each Claude seat's permission stop, so it costs no extra call. A new occupant has a new token, so its count starts again. Read only when the daemon is on this Mac.
- **Worktrees:** Claude Code's EnterWorktree moves the file to the worktree's project folder, while `launch_cwd` stays the same. When the file isn't in the launch folder's project, `ClaudeTranscript.find` looks for `<resumeToken>.jsonl` in every project folder and takes the newest.
- **Reading:** `CompactionReader` (an actor in RigDomain) keeps each session's file, offset and partial last line, so a transcript that moves is read on from where it was. Each graph refresh reads only the bytes added, in 4 MB pieces. A file shorter than what was read starts again from 0. Only lines containing `"compact_boundary"` are decoded, plus the first line's timestamp, which is shown as "since". If one status read fails, the seat's last known folder is used while its token is the same.
- **Showing it:** `CompactionMark` shows the count from the first threshold up. It is a rounded rectangle because the red capsule is the "needs you" count. The app's text calls the levels "warning" and "overcompacted", never by colour, so the colours can change. `CompactionColors` holds the sRGB values, with Increase Contrast variants; a test checks the ratios.
- **Counting the last 24 hours (2026-12-19):** Settings › Seats › Count. Each window keeps its own pair of thresholds. The mark redraws once a minute, since a count drops with no new transcript line. Why not per hour, or an average since the start: across 25 local transcripts no seat had more than 2 compactions in an hour, while 24 hours spread from 1 to 13. An average is inflated early, diluted by idle time, and never drops.
  - Found then: a launch argument arrives as a string, so the thresholds are read with `integer(forKey:)`.

### rig 0.8.0, 2026-12-20

0.7.28 through 0.8.x is tested, and nothing needs a branch for one version. Every field and CLI flag the app uses is still there.
- **Start Daemon:** `rig daemon start` now waits up to two minutes for Studio. If Studio isn't ready it prints `Core is running, but Studio …` on stderr and exits 1, with the daemon up. `DaemonStart` (RigClient, tested) reads that as `.studioNotReady`, not as a failure. The app then reads health again: with the daemon gone, `confirmed` gives `.stoppedAnswering` (shown as a failure, also after a clean exit); with Studio ready, a plain start; otherwise a banner gives Studio's reason. The banner goes when `/healthz` says `studio.state` is `ready` (`DaemonHealth.isStudioReady`, tested; 0.7 has no `studio`), when the daemon stops, or on Dismiss.
- **The "Daemon stopped" banner** puts a failed start's text under its own line; beside it, "Start daemon" was cut at 900×600.
- **The inspector waits for a selected rig** before it opens. "Daemon not running" needs about 440 pt; beside the inspector in a 900 pt window it has 380, and AppKit aborted the layout loop. "Select a rig" used to measure 400 pt at any width, which kept the inspector shut by accident; it now fills the column, for the banner. With no rig selected the toolbar's Inspector button is disabled unless the inspector is open, and ⌃⌘I is remembered until a rig is selected, without widening the window.
- **After a decline,** `permission_stop` still reads `request_observed`, but `rig send` goes through, and `rig seat clear-attention` exits 1 with `not_in_attention`. The app reads that refusal as nothing to clear (`CLIResult.hadNothingToClear`, tested), and still reports any other.
- **Checked on 0.8.0:** `LiveDaemonTests`, `LiveAppContractTests`, `just test-live`, `just test-rig` and `just test-lifecycle` all passed. Decoders are tested on recorded answers from both versions (`*-0.8.json`).
- **To get a prompt from a test seat in Auto mode,** give it `claude_permissions: ask: ["Bash(touch *)"]` and `permission_policy: builtin:auto` in the spec.

### A stopped rig's "needs you" signals go grey, 2026-12-20

Nothing in a stopped rig can act on an answer until it starts, so what waits on the person there isn't drawn or counted in coral.
- **Stopped** is `isStopped`: no seat running, whether the rig was stopped on purpose or not. A partly running rig counts as running.
- **Whose rig:** the one of the seat waiting for the answer (`stoppedRig(of:)`, tested): the sender of a row to the person, a parked question included, or a held row's owner. `countedUnder` differs for a row sent to `<person>@<rig>`: a running rig's decision would have gone grey while a stopped rig was selected.
- **Counts:** `Waiting` keeps a stopped rig's decisions and down seats apart from `urgent`, so the toolbar, menu bar, Dock and sidebar drop them from the coral number. With nothing urgent, the toolbar and the sidebar show them in the grey count, with FYIs. A permission prompt on the selected rig stays coral, as its banner still posts: it means a seat is running and the rig list is behind. Another rig's count of seats needing attention doesn't say which are prompts, so it is grey while that rig is stopped.
- **Words, not only colour:** "Rig stopped" replaces "Asks you", a rig's group header reads "<rig> · stopped", the Needs You window says "<rig> (stopped)", and the toolbar's and sidebar's help and VoiceOver labels carry the count. The menu bar's label, like its number, has only what is urgent. Rows keep their place and their buttons.
- **The answer panel:** `rig send` to a stopped seat fails with `session_missing` (read in the 0.8.0 source), and a failed Tell left the row open. So Tell is off and disabled while the asker's rig is stopped, as is Reply…, and the panel says the answer is recorded on the row. The person's Tell pick is kept for when the rig starts. An FYI, or a question whose options didn't decode, can only be answered by a reply, so there it says to start the rig to reply.
- **Banners:** a row from a stopped rig is marked seen but never posted, played or spoken, so starting the rig replays nothing. A seat going down still posts. So does a permission prompt.
- **Board, queue inspector and canvas** ask the same question per row (`AppStore.stoppedRig(of:)`), so a card and its row in the list agree when the row crosses rigs. A grey card has the ordinary border and its tag reads "Rig stopped", "Blocked on" uses the primary colour, and a needs-you wire and its label are grey. The wire first erases those under it, because translucent grey adds up where wires share a run. The seat inspector's "Needs you · rig stopped" heading and lost-seat notice go by the selected rig, whose seat it shows; over a live prompt the heading stays a coral "Needs you".
- **Kept coral:** the "needs you · 2 seats" state line of a rig whose start failed, beside its grey count, and on the canvas a stopped rig's seat left as a bare shell (`harness_not_started`). Both are something to act on.
- **Not changed:** the rig's state line and dot, a down seat's orange row, and the iPhone app, whose list carries no "rig stopped" flag yet.
