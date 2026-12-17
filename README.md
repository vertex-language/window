# window

Cross-platform windowing, input, clipboard, and native dialogs for [Vertex](https://github.com/vertex-language/vertex), modeled as owned values with an async event stream directly in `async func main`.

## Installation

Install [Vertex](https://github.com/vertex-language/vertex) if you haven't yet:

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
vertex add window
```

## Usage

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
            Event.Resized(size) => { /* resize surface to `size` pixels */ }
            Event.RedrawRequested => { /* draw */ }
            _ => {}
        }
    }
    Ok(())
}
```

Or add `window` manually in `vs.mod`:

```pkl
deps {
    window = "*"
}
```

### Frame-Paced Rendering and Raw Surface Handles

Drive rendering from `win.nextFrame()` (backed by `CADisplayLink` on macOS) and pass `win.windowHandle()` from `window/raw` to your renderer:

```vertex
import { Window, Event } from "window"
import { WindowHandle } from "window/raw"

async func renderLoop(win: &Window) -> window.Result<()> {
    match win.windowHandle() {
        WindowHandle.AppKit { nsView, metalLayer } => { /* attach Metal layer */ }
        _ => {}
    }

    loop {
        let frame = win.nextFrame().await
        while let Some(event) = win.tryNext() {
            match event {
                Event.CloseRequested => return Ok(())
                _ => {}
            }
        }
        let _ = frame.time
    }
}
```

### Clipboard, Native Dialogs, and Headless Testing

Read and write the clipboard, show native file and confirmation dialogs without blocking other windows, or test UI logic headlessly with `window/testing`:

```vertex
import "window/clipboard"
import { FileDialog, MessageDialog, MessageLevel, MessageButtons } from "window/dialog"
import { Window } from "window"

async func prompt(win: &Window) -> window.Result<()> {
    clipboard.writeText("copied from Vertex").await?
    let _pasted = clipboard.readText().await?

    let _path = FileDialog.new()
        .withTitle("Open Project")
        .withFilter("Vertex", &["vs"])
        .withParent(win)
        .pickFile().await?

    let _answer = MessageDialog.new()
        .withTitle("Save changes?")
        .withLevel(MessageLevel.Warning)
        .withButtons(MessageButtons.YesNo)
        .show().await?
    Ok(())
}
```

## Packages

| Import | Contents |
| --- | --- |
| `window` | `Window`, `WindowOptions`, `Event`, keyboard, pointer, geometry types, `SystemEvent`, `Monitor`, `Error` |
| `window/raw` | `WindowHandle`, `DisplayHandle`, `NativeWindow` |
| `window/clipboard` | `readText`, `writeText`, `clear` |
| `window/dialog` | `FileDialog`, `MessageDialog` |
| `window/testing` | `open() -> (Window, Host)` headless backend for unit tests |
| `window/macos` | `setActivationPolicy` |

## Examples

```bash
vertex run ./examples/hello       # one window and its events
vertex run ./examples/blocking    # the same without async
vertex run ./examples/render      # a nextFrame loop clearing a CAMetalLayer
vertex run ./examples/status      # a worker updating the title over a channel
vertex run ./examples/several     # two windows and system events with task.join
vertex run ./examples/dialogs     # clipboard, file dialogs, and confirmations
```

## Testing

```bash
vertex test
```
