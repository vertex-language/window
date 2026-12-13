# window

Windows, input, the clipboard and native dialogs for [Vertex](https://github.com/vertex-language/vertex), straight over each OS's own APIs.

A window is a value you own. Its events are an async stream you pull from, on the main thread, in plain `async func main`. There's no callback-driven event loop to hand control to: `main` returning is the only exit, and dropping a `Window` closes it.

```vertex
package main

import "window"
import { Window, WindowOptions, Event, Key, NamedKey, LogicalSize } from "window"

async func main() -> window.Result<()> {
    let win = Window.open(
        WindowOptions.new()
            .withTitle("Vertex")
            .withSize(LogicalSize.new(1280.0, 720.0))
    ).await?

    while let Some(event) = win.next().await {
        match &event {
            Event.CloseRequested => break
            Event.KeyDown(key) if key.key == Key.Named(NamedKey.Escape) => break
            Event.Resized(size) => { /* resize the gpu surface to `size` pixels */ }
            Event.RedrawRequested => { /* draw */ }
            _ => {}
        }
    }
    Ok(())
}
```

| Platform | Status |
| --- | --- |
| macOS | AppKit, over [`darwin`](https://github.com/vertex-language/darwin) |
| Windows | Win32, over [`windows`](https://github.com/vertex-language/windows) |
| Linux (Wayland, X11) | planned; `Window.open` returns `ErrorKind.Unsupported` |
| iOS, Android, Web | later |
| Headless (`window/testing`) | everywhere |

## Installation

Install Vertex, if you haven't yet:

```bash
# Linux and macOS
curl -fsSL https://vertex-language.github.io/install.sh | sh
```

```powershell
# Windows (PowerShell)
irm https://vertex-language.github.io/install.ps1 | iex
```

Then add `window` to your module:

```bash
vertex add window --git https://github.com/vertex-language/window
```

That writes this line to your `vs.mod`:

```
require window git https://github.com/vertex-language/window
```

## The model

- **Windows live on the main thread.** `Window.open` fails with `ErrorKind.NotOnMainThread` anywhere else. In `async func main` you are already there. Background work goes to `task.spawn` and comes back over a channel, or hops over with `task.onMain`.
- **The OS loop is the main executor.** The first window installs the platform loop with `task.setMainLoop`. From then on, main-thread tasks run between OS events, wakes from worker threads reach the OS loop, and tasks keep running during live resize and modal dialogs.
- **Every async call has a blocking form.** These are `openBlocking`, `nextBlocking`, `nextFrameBlocking`, `pickFileBlocking` and so on, for programs that don't use async. Each is `task.blockOn` of the async form.
- **Events coalesce.** A slow consumer sees the latest pointer position, size and scroll total, never a backlog. Presses, releases and key events are never merged.

## Rendering

`nextFrame` waits for the display: a `CADisplayLink` on macOS, or a timer at the monitor's rate while the window is hidden. It replaces busy polling:

```vertex
loop {
    let frame = win.nextFrame().await
    while let Some(event) = win.tryNext() {   // drain input without waiting
        match event {
            Event.CloseRequested => return Ok(())
            Event.Resized(size) => renderer.resize(size)
            _ => {}
        }
    }
    renderer.draw(frame.time)?
}
```

`window/raw` hands renderers the native surface. On macOS that is the content `NSView` and the `CAMetalLayer` already attached to it:

```vertex
match win.windowHandle() {
    WindowHandle.AppKit { nsView, metalLayer } => { /* point Metal at metalLayer */ }
    _ => {}
}
```

## Several windows and system events

Each window is its own loop. Run them side by side with `task.join`: no spawning, and no `Send` needed.

```vertex
task.join(runEditor(editor), runPalette(palette)).await
```

`window.events()` streams app-level events: `ThemeChanged`, `MonitorsChanged`, `QuitRequested` (Cmd-Q), `Reopened` (a Dock click), `OpenedUrls`, and on mobile `Suspended`/`Resumed`. `window.monitors()`, `window.primaryMonitor()` and `window.theme()` read the current state.

## Clipboard and dialogs

```vertex
import "window/clipboard"
import { FileDialog, MessageDialog, MessageLevel, MessageButtons } from "window/dialog"

clipboard.writeText("copied from Vertex").await?
let pasted: Option<string> = clipboard.readText().await?

let path = FileDialog.new()
    .withTitle("Open Project")
    .withFilter("Vertex", &["vs"])
    .withParent(&win)                 // a sheet on macOS
    .pickFile().await?

let answer = MessageDialog.new()
    .withTitle("Save changes?")
    .withLevel(MessageLevel.Warning)
    .withButtons(MessageButtons.YesNo)
    .show().await?
```

While a dialog is up, other windows keep drawing and tasks keep running.

## Testing without a display

`window/testing` opens a real `Window` over a headless backend and returns a `Host` that plays the OS:

```vertex
import "window/testing"

@test
async func escapeClosesThePalette() {
    let (win, host) = testing.open(WindowOptions.new())
    host.send(Event.KeyDown(KeyEvent.named(NamedKey.Escape)))
    runPalette(win).await
    assert(host.isClosed())
}
```

The `Host` can also resize the window, tick frames, request close, change the system theme, and read back the title, cursor and visibility the program set.

## Packages

| Import | What's in it |
| --- | --- |
| `window` | `Window`, `WindowOptions`, `Event`, keyboard, pointer and geometry types, `SystemEvent`, `Monitor`, `Error` |
| `window/raw` | `WindowHandle`, `DisplayHandle`, `NativeWindow` |
| `window/clipboard` | `readText`, `writeText`, `clear` |
| `window/dialog` | `FileDialog`, `MessageDialog` |
| `window/testing` | `open() -> (Window, Host)` |
| `window/macos` | `setActivationPolicy` |

## Examples

Each folder in [`examples/`](examples) is a program (`package main`) that imports `window` from this checkout. From the repo root:

```bash
vertex run ./examples/hello
vertex run ./examples/blocking
vertex run ./examples/render
vertex run ./examples/status
vertex run ./examples/several
vertex run ./examples/dialogs
```

Or `cd examples/hello && vertex run`. `vertex build` builds the library and all six into `target/debug/`.

| Example | Shows |
| --- | --- |
| `hello` | one window and its events |
| `blocking` | the same without async |
| `render` | a `nextFrame` loop clearing the `CAMetalLayer` with Metal |
| `status` | a worker updating the title over a channel, with `task.select` |
| `windows` | two windows and a system-event watcher with `task.join` |
| `dialogs` | the clipboard, file dialogs and confirmations |

## Not yet

- Input methods (IME composition): `setImeAllowed` and `setImeCursorArea` are stored, but macOS doesn't act on them yet.
- Window icons are ignored on macOS, where the app bundle supplies the icon.
- `CursorGrab.Confined` is `Unsupported` on macOS; use `CursorGrab.Locked` for raw `MouseMotion`.
- Trackpad gestures, drag sources, exclusive fullscreen video modes, menus and tray icons.

## Backends to do

| Backend | Over | Notes |
| --- | --- | --- |
| Linux: Wayland | a `wayland` binding package | `wl_surface.frame` for `nextFrame`, `text-input-v3` for IME |
| Linux: X11 | an `x11`/`xcb` binding package | fallback when there's no Wayland compositor |
| Windows: the rest | [`windows`](https://github.com/vertex-language/windows) | DXGI/DWM frame pacing (frames are timed by the refresh rate for now), TSF for IME, dropped files, window icons, exclusive fullscreen |
| iOS | `darwin` (UIKit) | `CADisplayLink`, `Suspended`/`Resumed` lifecycle |
| Android | an NDK binding package | `ANativeWindow`, surface lost/recreated as `Suspended`/`Resumed` |
| Web | wasm32 | a `<canvas>`, `requestAnimationFrame` for `nextFrame` |

Each goes in `backend_<platform>.vs` behind `@cfg`, implementing the same internal `Backend` trait as `backend_macos.vs`; `backend_none.vs` covers platforms until then. Its binding package goes in `vs.mod` behind the same `@cfg` (`@cfg(target_os = "windows") require windows git …`), so each platform fetches only its own, and the files importing it carry that `@cfg` too.
