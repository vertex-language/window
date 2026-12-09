// macOS smoke tests: real AppKit windows, kept hidden so nothing appears on
// screen and the app never activates.

package window_tests

import { Window, WindowOptions, Event, LogicalSize, Theme, ErrorKind } from "window"
import { WindowHandle, DisplayHandle } from "window/raw"
import "window"
import "window/clipboard"
import "task"
import "time"
import "thread"
import { Duration, Instant } from "time"

@cfg(target_os = "macos")
func hidden(title: &string) -> Window {
    Window.openBlocking(
        WindowOptions.new().withTitle(title).withSize(LogicalSize.new(320.0, 200.0)).withVisible(false)
    ).unwrap()
}

@cfg(target_os = "macos")
@test
func macHiddenWindowBasics() {
    let win = hidden("Smoke")
    assertEq(win.title(), String.from("Smoke"))
    assertEq(win.size(), LogicalSize.new(320.0, 200.0))
    assert(!win.isVisible())
    assert(win.scaleFactor() >= 1.0)
    assertEq(win.surfaceSize(), LogicalSize.new(320.0, 200.0).toPhysical(win.scaleFactor()))
    match win.windowHandle() {
        WindowHandle.AppKit { nsView, metalLayer } => {
            assert(!nsView.isNull())
            assert(!metalLayer.isNull())
        }
        other => panic("expected an AppKit handle, got {other:?}")
    }
    assertEq(win.displayHandle(), DisplayHandle.AppKit)
    // The first frame is the program's to draw.
    assertEq(win.tryNext(), Some(Event.RedrawRequested))
    assertEq(win.tryNext(), None)

    win.setTitle("Renamed")
    assertEq(win.title(), String.from("Renamed"))
}

@cfg(target_os = "macos")
@test
func macResizeIsReported() {
    let win = hidden("Resize")
    let _ = win.tryNext()
    win.setSize(LogicalSize.new(400.0, 300.0))
    assertEq(win.size(), LogicalSize.new(400.0, 300.0))
    let expected = LogicalSize.new(400.0, 300.0).toPhysical(win.scaleFactor())
    assertEq(win.tryNext(), Some(Event.Resized(expected)))
    assertEq(win.tryNext(), Some(Event.RedrawRequested))
}

@cfg(target_os = "macos")
@test
func macMonitorsAndTheme() {
    let all = window.monitors()
    assert(!all.isEmpty())
    let primary = window.primaryMonitor().unwrap()
    assert(primary.isPrimary())
    assert(primary.scaleFactor() >= 1.0)
    assert(!primary.size().isEmpty())
    let theme = window.theme()
    assert(theme == Theme.Light || theme == Theme.Dark)
}

@cfg(target_os = "macos")
@test
async func macLoopWakesFromOtherThreads() {
    // Opening a window installs the AppKit main loop.
    let win = hidden("Loop")
    let _ = win.tryNext()
    // A timer: `park` waits in AppKit until the deadline.
    let start = Instant.now()
    time.sleep(Duration.fromMillis(20)).await
    assert(start.elapsed() >= Duration.fromMillis(20))
    // A worker finishing wakes the main thread out of `nextEventMatchingMask:`.
    let n = task.spawnBlocking(func() -> uint {
        thread.sleep(Duration.fromMillis(20))
        42
    }).await
    assertEq(n, 42)
    win.requestRedraw()
    assertEq(win.next().await, Some(Event.RedrawRequested))
}

@cfg(target_os = "macos")
@test
func macFramesTick() {
    let win = hidden("Frames")
    let frame = win.nextFrameBlocking()
    assert(frame.interval.asNanos() > 0)
    let again = win.nextFrameBlocking()
    assert(again.time >= frame.time)
}

@cfg(target_os = "macos")
@test
func macClipboardRoundTrip() {
    // Put back whatever the user had.
    let saved = clipboard.readTextBlocking().unwrap()
    clipboard.writeTextBlocking("vertex window test ✓").unwrap()
    assertEq(clipboard.readTextBlocking().unwrap(), Some(String.from("vertex window test ✓")))
    match saved {
        Some(text) => clipboard.writeTextBlocking(text.asStr()).unwrap()
        None => clipboard.clearBlocking().unwrap()
    }
}

@cfg(target_os = "macos")
@test
func macDroppingClosesTheWindow() {
    let win = hidden("Drop")
    let id = win.id()
    drop(win)
    // A new window gets a new id, and opening after a close still works.
    let next = hidden("After")
    assert(next.id() != id)
}
