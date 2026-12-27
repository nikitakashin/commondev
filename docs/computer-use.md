# Computer Use in Commondev for macOS

Build the app from this checkout with the [macOS build guide](../macos/README.md). The browser and native app modes are independently disabled by default. Switching workspaces ends the previous connection. A new browser profile loses the previous profile's state.

## Native macOS apps

1. Install the signed [Cua Driver](https://cua.ai/docs/cua-driver/quickstart) in `/Applications/CuaDriver.app`. The integration was tested with 0.73.7. Commondev verifies the signed identifier and Cua AI Developer ID before starting the local MCP process. The driver runs separately from Commondev.
2. In **Настройки → Компьютер**, use **Выдать права…** if needed. Grant CuaDriver Accessibility and Screen Recording in macOS Privacy & Security. Follow macOS restart prompts, then use **Проверить**. These system privileges apply to the driver across applications. Turn them off in System Settings to revoke them globally.
3. Enable **Управлять приложениями** there. Leave the desired app open on the current Space with its target window frontmost **within that app**. It can sit behind other apps. Do not minimize or hide it.
4. Start a new chat task outside Plan mode. For example, open an empty unsaved TextEdit document, then ask “Через computer_use подключись к TextEdit, покажи поле ввода и напечатай «Привет Mac!» без сохранения.” Check the proposed app, window title and window number before approving. One approval covers that running app until the task ends. The model can then read filtered control names and static text in its windows, click, scroll and type. A few steps still ask, see below. The next task or a restarted app asks again.
5. Choose **На экране** to see the shared virtual cursor over the approved window. The transparent panel accepts no input. Windows in front stay above the panel. **В фоне** hides that panel and skips motion delays. In either mode you can open the read-only viewer from the cursor icon in the chat header. **Остановить** cancels the run. Disabling the native toggle stops an active native task.

### When it still asks

- A control whose label means sending, publishing or calling, deleting or discarding, paying or ordering, allowing, confirming or installing, or running a command. “OK”, “Yes” and “Continue” ask when the window mentions any of these.
- A control that the app left without a label.
- Enter, except in a search field and in the text area of TextEdit, Notes, Stickies and Pages. Apps that open web pages always ask, because their address field looks like a search field.
- Backspace and Delete outside a text field, and drags to the Trash.
- Every click, key, text and drag in terminals, code editors, System Settings, Script Editor, Automator, Shortcuts, Disk Utility, Activity Monitor, password managers and crypto wallets.

The card names the control, the text beside it, the reason and what the agent typed since the last question. [CuaStepPolicy](../macos/Sources/CommondevApp/CuaStepPolicy.swift) holds the lists. They go by labels, mostly Russian and English, and catch mistakes. They are not a security boundary: a wrong ordinary click goes through without a question.

### How a step runs

Every action returns the window as it is afterwards, with a new snapshot ID, so the model does not observe in between. `batch` runs up to 20 steps planned from one snapshot and stops at the first one that fails.

[CuaNativeWorkspace](../macos/Sources/CommondevApp/CuaNativeWorkspace.swift) resolves an exact running app name or bundle identifier, checks permissions and binds one window. Each session disables its additional driver cursor. Before dispatch Commondev reads the window and finds the planned control again by its role and name. Several alike are told apart by the text on their line, such as the file name beside a Delete button. A control that is gone or can't be told from others is not pressed. A disabled one gets up to a second to become active. After a question the whole window must be as it was, apart from clock readings.

Commondev sends fresh element tokens or window-relative pixels to the [driver in strict background mode](https://github.com/trycua/cua/blob/cua-driver-rs-v0.73.7/libs/cua-driver/rust/crates/cua-driver-core/src/delivery.rs#L16-L84). Hover uses only the [window target](https://github.com/trycua/cua/blob/cua-driver-rs-v0.73.7/libs/cua-driver/rust/crates/platform-macos/src/tools/move_cursor.rs#L145-L213). Commondev never retries with foreground input or a desktop pointer. Then it reads the window until two reads agree, for at most 0.7 seconds, and says so if nothing changed. An event that opened another window is reported as delivered, so the model does not repeat it. A native app can still change keyboard focus or open another window itself.

Only controls that macOS Accessibility exposes are actionable. Protected fields, embedded web content (this includes Electron apps), menus, sheets, dialogs and cross-window drags are outside this mode. For another window of the same app the model calls `attachApp` again, which does not ask. Some apps ignore background keys, drag, scrolling or hover effects. With Cua Driver 0.73.7 a wheel event did not move a list in our covered AppKit test window.

The driver reads the Accessibility tree locally, and a window image only to aim by pixels or to show the window in the viewer. Commondev sends the selected model up to 120 filtered elements, 20 static text labels and window dimensions. It withholds editable values and raw driver data. The local preview masks detected fields and sensitive regions and is withheld for truncated trees or unsafe masking geometry. Filtering is heuristic. Use nonsensitive documents and inspect approval prompts carefully. The chat keeps the names of the actions and their outcome, not the view of the window. Native previews are cleared on disconnect. Commondev closes its MCP connection at the end of the task and leaves the user's app open.

## Isolated browser

Use a recent Google Chrome, Google Chrome for Testing or Chromium installation in `/Applications`. The app bundle provides Node.js. The standalone Swift executable needs the same packaged runtime.

1. In **Настройки → Курсор агента**, click **Показать пример** or click an icon in the preview. This exercises the motion planner without opening Chrome.
2. In **Настройки → Компьютер**, click **Открыть рабочее пространство агента**, then **Запустить пример**. This local demonstration opens a temporary headless browser, enters a Russian task title, clicks Add and drags the card into the completed column. It uses a fixed script, real browser input and the same monitoring window as chat tasks. It needs no model account.
3. To make the tool available to the model, turn on **Управлять отдельным браузером** in **Настройки → Компьютер**. Start a new task outside Plan mode. For example, ask “Use computer_use to open demo, add a task called Test the build, drag it to Готово and verify the result.” Use public, non-sensitive test data.
4. In **На экране**, the viewer opens automatically. In **В фоне**, click the cursor icon in the chat header to see the workspace. Close the viewer to hide it. Use **Остановить** in the viewer or Stop in chat to cancel the run. Closing the viewer alone leaves the agent running.

Changes to visibility, speed (0.5–2×), smoothness, trail, click wave, highlight, color and size (16–44 points) persist locally and apply without restarting. The next motion uses the updated path settings. Zero smoothness skips movement animation. macOS Reduce Motion suppresses animated movement and waves. The background mode does not wait for cursor animations. Enabling the tool takes effect for new tasks. Revoking access while the browser is active stops the task.

## What runs

The host injects [one typed tool](../macos/Sources/AgentCore/ComputerUse.swift) into the main LiveAgent, including the implementation stage of Ultracode. Plan mode, children, reviewers and the CLI have no Computer Use handler. The selected model chooses actions. There is no second inference service.

| Action | Arguments and behavior |
| --- | --- |
| `open` | `url` is an HTTP(S) address or `demo`. Each open starts a new temporary profile. |
| `attachApp` | `name` is an exact name or bundle ID such as `com.apple.TextEdit`. The app must already be running. Returns its current window. |
| `observe`, `screenshot` | Return a fresh snapshot ID, viewport dimensions, filtered text and targets. The latter also refreshes the local image. Native actions already return this view. |
| `moveTo` | Current snapshot plus viewport coordinates `x` and `y` in CSS pixels or native window points. Coordinates can move the virtual pointer only. |
| `hover`, `click`, `doubleClick`, `rightClick` | Current snapshot and observed `target` ID. |
| `typeText`, `pressKey` | Snapshot, target ID and `text` or a permitted `key`. Focus first in the browser. Address native fields directly. Enter may submit a form. |
| `scroll` | Snapshot plus `deltaX` and `deltaY` at the current pointer. Use one axis per native call. In the browser observe again after scrolling. |
| `dragAndDrop` | Snapshot, source `target` and destination `to`, both observed IDs. HTML drag-and-drop and pointer drags depend on the site's event handling. |
| `waitFor` | Poll for visible text or element `name` for up to eight seconds. In the browser observe again for actionable IDs. |
| `batch` | Snapshot and 1 to 20 `steps`: hover, clicks, typing, keys, scrolling, drags and `waitFor`, with IDs from that snapshot. Runs in order and stops at the first failure. Each step keeps its own prompt where it has one. |

[ComputerWorkspace](../macos/Sources/CommondevApp/ComputerWorkspace.swift) coordinates permissions, motion, execution and cancellation. A bundled Node helper speaks the [Chrome DevTools Protocol](https://chromedevtools.github.io/devtools-protocol/) through private pipes with a [separate profile](https://developer.chrome.com/blog/remote-debugging-port). It accepts a fixed command set. There is no arbitrary JavaScript, shell, debugger URL or user-tab selector in the browser tool. The [isolated DOM script](../macos/Sources/CommondevApp/Resources/computer-dom.js) retains the actual nodes. Before dispatch and during trusted events the driver checks identity, page, focus where applicable, geometry, attributes, visibility and hit testing. A changed or obscured target requires another observation. The click wave acknowledges event delivery. Verify page state separately. A timeout or interruption can leave a partially completed action.

The local viewport is 1024 × 640 CSS pixels at device scale 1. The viewer scales the image and SwiftUI overlay together. A changed scroll position, viewport, zoom or navigation invalidates old targeting information. A capture is withheld if the mask geometry is unstable or the viewport no longer matches. The viewer samples frames while open. Motion renders between captures. The overlay cannot receive pointer input.

[AgentCursor](../macos/Sources/CommondevApp/AgentCursor.swift) calls [Cua Cursor Motion 0.1.0](https://github.com/trycua/cua/tree/65c84a97cd518173aab66e9f4b4189cd1a353f92/libs/typescript/cursor-motion) through JavaScriptCore. The vendored [planner](../macos/Sources/CommondevApp/Resources/cua-motion.js) retains the MIT notice and omits the ES module export for JavaScriptCore. It samples `planMove` using Fitts timing, the previous hotspot, target size and distance. The six styles are signature arc, spring settle, magnetic, comet swoop, adaptive and classic. The host adjusts the time curve, confines paths to the viewport and lands on the exact target. The preview and the workspace share this renderer.

## Browser permissions and limits

- The browser mode controls a single, temporary tab. It does not access existing profiles, require Cua Driver or request macOS Screen Recording or Accessibility privileges.
- An external open and each click, key press, text insertion and drag require separate approval, including in full-access mode. The offline board does not ask. Movement, hover, scrolling and observation can trigger site scripts. Only visit trusted pages. These checks apply to this tool. Other tools, including shell commands, retain their own permissions.
- The driver checks the top-level origin, restricts intercepted page requests to that origin, blocks embedded document requests, denies downloads and closes new tabs. Cross-origin assets and sign-in redirects may fail. This is a browser control boundary, not a network firewall. The agent works with visible main-document HTML. Canvas, video, nested frames and shadow components are unsupported.
- The selected model receives filtered DOM text (up to 3,500 characters) and target metadata. It receives no image pixels. Form values and known sensitive controls are excluded. Local frames obscure fields and detected sensitive regions. The fixed, user-launched board demonstration shows its own scripted text. Filtering is heuristic. Never put credentials or sensitive records in prompts, URLs or pages.
- The action log retains operation names, outcomes and errors. The latest browser observation is used for the current model turn. Raw browser tool arguments, DOM results and image pixels are excluded from checkpoints. User messages and model replies are still saved and can contain page content. The browser closes when a run finishes. A last preview can remain in memory until cleared, the next run, a chat switch or app exit. Stopping cannot undo a delivered action. Abnormal process termination may leave temporary files.

## Offline checks

With a local gateway built at the default path, run from the repository root.

```sh
macos/.build/FreeLLMAPI/node --test macos/Tests/ComputerUse/*.test.mjs
COMMONDEV_BROWSER_TEST_NODE="$PWD/macos/.build/FreeLLMAPI/node" swift test --package-path macos
```

The Chrome suite uses the bundled board and ephemeral loopback servers. The Swift browser tests are opt-in. One uses a deterministic chat-completions provider against real Chrome and verifies approval, revocation and saved history. Set `COMMONDEV_DEMO_FRAMES` to an existing empty directory to export frames from the scripted SwiftUI demo test.

The Swift suite includes fake MCP, window binding, privacy, Retina conversion and overlay tests. To exercise the installed Cua Driver with both permissions, run the following in an idle, unlocked GUI session. Leave the mouse and foreground app unchanged for several seconds. The test builds and removes a dedicated AppKit fixture, exercises hover, click, a batch with text and Backspace, and checks the returned views, the native overlay, mouse coordinates, active app and resulting fixture state.

```sh
COMMONDEV_CUA_LIVE=1 swift test --package-path macos --filter CuaLiveTests
```
