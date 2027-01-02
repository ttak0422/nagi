# Mirror a macOS window in a Neovim split with NagiMirror

Run `:NagiMirror` to view an open window alongside your code. You can mirror any window offered by the macOS sharing picker. For Google Chrome and Microsoft Edge, you can also control the page from Nagi.

The mirror shows the original window, including any signed-in session. Nagi does not start a browser, duplicate the tab, copy a profile or read cookies. `:NagiWeb` uses a separate WebKit data store.

| Mode | Requirements | Where to interact |
| --- | --- | --- |
| View only (default) | macOS 14 or later | In the original app |
| Control | macOS 15.2 or later, Chrome or Edge, the Nagi Mirror extension and its native host | Inside the mirrored page |

## View a window with `:NagiMirror`

1. Open the window you want to share. **The mirror follows the entire window.** If you switch browser tabs, the new tab appears in Nagi too. To share only one tab, drag it into its own window.
2. Run `:NagiMirror` in Nagi. Click **Choose Window…** in the split on the right and select a window in the macOS picker.
3. In view-only mode, keystrokes go to Neovim. On macOS 15.2 or later, if Nagi can identify the source app, click **Show App** or double-click the mirror to switch to that app. If the app has several windows, check which one came to the front.
4. Click **Stop** to end sharing. Closing the split or switching to another Neovim tab also stops the stream. The original window stays open.

Nagi supports one mirror at a time. Running the command again focuses the existing split. The Lua call `local buf = nagi.web.mirror()` returns the mirror's buffer number.

## Control a Chrome or Edge tab

### Install the Nagi Mirror extension and Native Messaging host

Skip this setup for view-only use. The extension requests the powerful [`debugger` permission](https://developer.chrome.com/docs/extensions/reference/api/debugger). Only load code you trust. On a managed browser, check your organization's policies on extensions and [Native Messaging](https://developer.chrome.com/docs/extensions/develop/concepts/native-messaging).

1. From the repository root, run the [installer](../browser/install-host.sh) for your browser. It requires a C compiler such as the one in Xcode Command Line Tools and registers the native host for your macOS user account.
2. Open the extensions page for that browser and enable **Developer mode**.
3. Click **Load unpacked** and select the [`browser/extension` directory](../browser/extension). Keep the directory in place.
4. Check that **Nagi Mirror** is available from the browser toolbar. Its extension ID is `banblhplmkkcacboiaolabcgdnecefeh`.

| Browser | Install command | Extensions page |
| --- | --- | --- |
| Google Chrome | `sh browser/install-host.sh chrome` | `chrome://extensions` |
| Microsoft Edge | `sh browser/install-host.sh edge` | `edge://extensions` |

### Connect and use the mirrored page

1. Open an HTTP or HTTPS page in a normal window with one tab. Exit full screen, restore the window if maximized, and close side panels and docked DevTools. Turn off vertical tabs.
2. Share that window with `:NagiMirror`. Click **Control** in Nagi, then click **Nagi Mirror** in the toolbar of the **same browser window** within 60 seconds.
3. The browser displays a debugging notice. The extension moves and resizes the browser window to fit behind Nagi. If Nagi stays in the background, press ⌘Tab to switch back.
4. Click inside the mirrored page to type. Nagi forwards left clicks, drags, scrolling, committed IME text, plain text pasted with ⌘V, arrow keys, Enter, Tab, Backspace and Delete. Each text insertion or paste is limited to 4,096 UTF-16 code units. Click the page again after navigation. Press Esc to return keyboard focus to Neovim.
5. Click **Disconnect** or click the extension again to return to view-only mode. The extension tries to restore the original window position and size if the window has stayed where the extension placed it. Click **Stop** to end sharing as well.

### Switch back to the original browser window

- **⌘Tab** lets you work directly in the browser while staying connected. When you return to Nagi, keystrokes go to Neovim until you click the mirrored page again.
- **Show Window** disconnects the debugger and tries to restore the paired window and bring it to the front. The mirror stays visible. Use the original browser for its menus, separate sign-in windows and macOS passkey prompts. Click **Control** to pair again.

Only **Show Window** targets the paired window. In view-only mode, **Show App** activates the application.

### Troubleshoot pairing, window managers and paused video

| Symptom | What to check |
| --- | --- |
| **Control** is missing | Nagi needs macOS 15.2 or later and must be able to identify the selected window as Chrome or Edge. |
| Pairing times out | Hover over the extension icon for an error message. Check that you installed the native host for the browser you selected. |
| Pairing fails or control disconnects | A tiling window manager may override the requested position or size. Moving or resizing the browser window, adding or switching tabs, or detaching the debugger ends control. |
| The video stops updating | Restore the source window if minimized. Moving it off screen or hiding the app with ⌘H can interrupt updates. Protected content may be unavailable. |

The original window stays open behind Nagi during control. Moving Nagi can reveal it.

### Uninstall the extension and native host

Disconnect and remove **Nagi Mirror** from the browser's extensions page. Delete `io.github.ttak0422.nagi.mirror` and `io.github.ttak0422.nagi.mirror.json` from the directory for that browser.

- Chrome uses `~/Library/Application Support/Google/Chrome/NativeMessagingHosts/`.
- Edge uses `~/Library/Application Support/Microsoft Edge/NativeMessagingHosts/`.

## ScreenCaptureKit video and Chrome DevTools Protocol (CDP) input

Both modes capture the window selected in the [ScreenCaptureKit sharing picker](https://developer.apple.com/videos/play/wwdc2023/10053/?time=344). Nagi does not request screen-wide recording or Accessibility permissions. It does not capture audio, save video to disk or send frames through Neovim.

Nagi passes [IOSurface-backed sample buffers](https://developer.apple.com/videos/play/wwdc2022/10155/) directly to AVFoundation. Capture is capped at 30 fps and 2,560 pixels on the long edge. The image keeps its aspect ratio and is centered in the split. Nagi ignores clicks in the margins when forwarding input to the page.

In control mode, Nagi communicates with the native host over a per-user Unix domain socket. Nagi checks the browser process and verifies the selected window's bounds before and after the move. The extension then attaches to the selected tab through CDP. Input passes through Nagi and the native host. The host does not log input or open a TCP debugging port.

## Test NagiMirror

Run these checks from the repository root. None requires launching Chrome or Edge.

| Command | Coverage |
| --- | --- |
| `NAGI_TEST_WINDOW=hidden make check` | Rendering, input routing and packaged startup |
| `sh browser/host/check.sh` | Native Messaging relay and window pairing |
| `node --test browser/worker.test.mjs` | Extension behavior with simulated browser APIs |

For separate automated runs of Chrome for Testing on macOS, use a disposable `--user-data-dir` together with `--use-mock-keychain` on every launch. A separate profile alone can still trigger a **Chrome Safe Storage** prompt. Keep personal credentials out of tests and decline Keychain access requests.
