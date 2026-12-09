// Tests that need no display: geometry, options, input types, the event
// queue's coalescing, and event flow through `window/testing`.

package window_tests

import "window"
import {
    Window, WindowOptions, WindowId, Event, Frame, Theme, Cursor, CursorGrab, Icon,
    LogicalSize, PhysicalSize, LogicalPosition, PhysicalPosition,
    KeyEvent, Key, NamedKey, KeyCode, KeyLocation, Modifiers,
    PointerEvent, PointerId, PointerKind, MouseButton, ScrollEvent, ScrollDelta, ScrollPhase,
    Error, ErrorKind, SystemEvent,
} from "window"
import { WindowHandle, DisplayHandle, NativeWindow } from "window/raw"
import { FileDialog, MessageDialog, MessageLevel, MessageButtons } from "window/dialog"
import "window/testing"
import "task"
import "thread"

// ---------------------------------------------------------------------------
// Plain types
// ---------------------------------------------------------------------------

@test
func geometryRoundTrips() {
    let ls = LogicalSize.new(1280.0, 720.0)
    let ps = ls.toPhysical(2.0)
    assertEq(ps, PhysicalSize.new(2560, 1440))
    assertEq(ps.toLogical(2.0), ls)
    assertEq(LogicalSize.new(100.0, 50.0).toPhysical(1.5), PhysicalSize.new(150, 75))
    assert(PhysicalSize.new(0, 10).isEmpty())

    let lp = LogicalPosition.new(-20.0, 40.0)
    let pp = lp.toPhysical(2.0)
    assertEq(pp, PhysicalPosition.new(-40, 80))
    assertEq(pp.toLogical(2.0), lp)
}

@test
func optionsBuildersAndIcon() {
    let opts = WindowOptions.new()
        .withTitle("Editor")
        .withSize(LogicalSize.new(1024.0, 768.0))
        .withMinSize(LogicalSize.new(320.0, 240.0))
        .withResizable(false)
        .withVisible(false)
        .withTheme(Theme.Dark)
    assertEq(opts.title(), "Editor")
    assertEq(opts.size(), LogicalSize.new(1024.0, 768.0))
    assertEq(opts.minSize(), Some(LogicalSize.new(320.0, 240.0)))
    assert(!opts.isResizable())
    assert(!opts.isVisible())
    assert(opts.hasDecorations())
    assertEq(opts.theme(), Some(Theme.Dark))
    // The default title is the executable's name, never empty.
    assert(!WindowOptions.new().title().isEmpty())

    let pixels: [uint8; 8] = [255, 0, 0, 255, 0, 255, 0, 255]
    let icon = Icon.fromRgba(&pixels, 2, 1).unwrap()
    assertEq(icon.width(), 2)
    assertEq(icon.rgba().len(), 8)
    assertEq(Icon.fromRgba(&pixels, 3, 1).unwrapErr().kind(), ErrorKind.InvalidArgument)
    assertEq(Icon.fromRgba(&pixels, 0, 1).unwrapErr().kind(), ErrorKind.InvalidArgument)
}

@test
func keyboardTypes() {
    let combo = Modifiers.SHIFT.union(Modifiers.SUPER)
    assert(combo.shift() && combo.superKey())
    assert(!combo.control() && !combo.alt())
    assert(Modifiers.NONE.isEmpty())
    @cfg(target_os = "macos")
    assert(combo.isPrimary())

    let esc = KeyEvent.named(NamedKey.Escape)
    assertEq(esc.key, Key.Named(NamedKey.Escape))
    assertEq(esc.code, KeyCode.Escape)
    assertEq(esc.location, KeyLocation.Standard)
    assertEq(esc.text, None)

    let a = KeyEvent.character("a").withCode(KeyCode.KeyA)
    assertEq(a.key, Key.Character(String.from("a")))
    assertEq(a.text, Some(String.from("a")))
    // A shortcut types nothing.
    let save = KeyEvent.character("s").withModifiers(Modifiers.SUPER)
    assertEq(save.text, None)
}

@test
func pointerTypes() {
    let p = PointerEvent.mouse(LogicalPosition.new(10.0, 20.0))
    assertEq(p.id, PointerId.MOUSE)
    assertEq(p.kind, PointerKind.Mouse)
    assert(p.isPrimary)
    assertEq(p.button, None)
    let down = p.withButton(MouseButton.Left)
    assertEq(down.button, Some(MouseButton.Left))
    assertEq(down.pressure, 0.5)
}

@test
func errorShape() {
    let e = Error.new(ErrorKind.NotOnMainThread, "windows can only be opened on the main thread")
    assertEq(e.kind(), ErrorKind.NotOnMainThread)
    assertEq(format("{}", e), String.from("windows can only be opened on the main thread"))
}

// ---------------------------------------------------------------------------
// Event flow through window/testing
// ---------------------------------------------------------------------------

async func runPalette(win: Window) {
    while let Some(event) = win.next().await {
        match event {
            Event.CloseRequested => return
            Event.KeyDown(key) => {
                if key.key == Key.Named(NamedKey.Escape) {
                    return
                }
            }
            _ => {}
        }
    }
}

@test
async func escapeClosesThePalette() {
    let (win, host) = testing.open(WindowOptions.new().withTitle("Palette"))
    assertEq(win.title(), String.from("Palette"))
    host.send(Event.KeyDown(KeyEvent.character("x")))
    host.send(Event.KeyDown(KeyEvent.named(NamedKey.Escape)))
    assert(!host.isClosed())
    runPalette(win).await
    // Returning dropped the window, which closed it.
    assert(host.isClosed())
}

@test
async func eventsWaitAndWake() {
    let (win, host) = testing.open(WindowOptions.new())
    assertEq(win.tryNext(), None)
    // Deliver from another main task while `next` waits.
    let feeder = task.spawnLocal(async {
        task.yieldNow().await
        host.requestClose()
        host
    })
    assertEq(win.next().await, Some(Event.CloseRequested))
    let host = feeder.await
    host.destroy()
    assertEq(win.next().await, None)
}

@test
func coalescingKeepsInputAndMergesMotion() {
    let (win, host) = testing.open(WindowOptions.new())
    let at = func(x: float64) -> Event { Event.PointerMoved(PointerEvent.mouse(LogicalPosition.new(x, 0.0))) }
    host.send(at(1.0))
    host.send(at(2.0))
    host.send(at(3.0))
    host.send(Event.PointerDown(PointerEvent.mouse(LogicalPosition.new(3.0, 0.0)).withButton(MouseButton.Left)))
    host.send(at(4.0))
    host.send(Event.Resized(PhysicalSize.new(10, 10)))
    host.send(Event.Resized(PhysicalSize.new(20, 20)))
    let scroll = func(dy: float64) -> Event {
        Event.Scroll(ScrollEvent {
            delta: ScrollDelta.Pixels(0.0, dy),
            phase: ScrollPhase.Moved,
            position: LogicalPosition.new(0.0, 0.0),
            modifiers: Modifiers.NONE,
        })
    }
    host.send(scroll(1.5))
    host.send(scroll(2.5))
    win.requestRedraw()
    win.requestRedraw()
    host.send(Event.KeyDown(KeyEvent.character("a")))
    host.send(Event.KeyDown(KeyEvent.character("a")))

    assertEq(win.tryNext(), Some(at(3.0)))
    match win.tryNext() {
        Some(Event.PointerDown(p)) => assertEq(p.button, Some(MouseButton.Left))
        other => panic("expected PointerDown, got {other:?}")
    }
    assertEq(win.tryNext(), Some(at(4.0)))
    assertEq(win.tryNext(), Some(Event.Resized(PhysicalSize.new(20, 20))))
    assertEq(win.tryNext(), Some(scroll(4.0)))
    assertEq(win.tryNext(), Some(Event.RedrawRequested))
    // Key presses are never merged.
    assertEq(win.tryNext(), Some(Event.KeyDown(KeyEvent.character("a"))))
    assertEq(win.tryNext(), Some(Event.KeyDown(KeyEvent.character("a"))))
    assertEq(win.tryNext(), None)
}

@test
func settersReportBackAsEvents() {
    let (win, host) = testing.open(
        WindowOptions.new().withSize(LogicalSize.new(400.0, 300.0)).withMaxSize(LogicalSize.new(500.0, 500.0))
    )
    win.setSize(LogicalSize.new(800.0, 200.0))
    // Clamped to the maximum, and reported in pixels.
    assertEq(win.tryNext(), Some(Event.Resized(PhysicalSize.new(500, 200))))
    assertEq(win.size(), LogicalSize.new(500.0, 200.0))

    host.resize(PhysicalSize.new(1000, 400), 2.0)
    assertEq(win.tryNext(), Some(Event.ScaleFactorChanged(2.0)))
    assertEq(win.tryNext(), Some(Event.Resized(PhysicalSize.new(1000, 400))))
    assertEq(win.scaleFactor(), 2.0)
    assertEq(win.size(), LogicalSize.new(500.0, 200.0))
    assertEq(win.surfaceSize(), PhysicalSize.new(1000, 400))

    win.setTitle("Renamed")
    assertEq(host.title(), String.from("Renamed"))
    win.setCursor(Cursor.Hidden)
    assertEq(host.cursor(), Cursor.Hidden)
    win.setCursorGrab(CursorGrab.Locked).unwrap()
    assertEq(host.cursorGrab(), CursorGrab.Locked)

    assertEq(win.theme(), Theme.Light)
    host.setSystemTheme(Theme.Dark)
    assertEq(win.tryNext(), Some(Event.ThemeChanged(Theme.Dark)))
    win.setTheme(Some(Theme.Dark))
    assertEq(win.tryNext(), None)
    win.setTheme(Some(Theme.Light))
    assertEq(win.tryNext(), Some(Event.ThemeChanged(Theme.Light)))

    assertEq(win.windowHandle(), WindowHandle.Headless)
    assertEq(win.displayHandle(), DisplayHandle.Headless)
}

@test
async func framesArriveWhenTheHostTicks() {
    let (win, host) = testing.open(WindowOptions.new())
    assert(!host.frameRequested())
    let ticker = task.spawnLocal(async {
        // Wait until the window asks, as a display link would.
        while !host.frameRequested() {
            task.yieldNow().await
        }
        host.frame()
        host
    })
    let frame = win.nextFrame().await
    assert(frame.interval.asNanos() > 0)
    let host = ticker.await
    assert(!host.frameRequested())
}

@test
func openOffTheMainThreadFails() {
    let kind = thread.spawn(func() -> ErrorKind {
        Window.openBlocking(WindowOptions.new().withVisible(false)).unwrapErr().kind()
    }).join().unwrap()
    assertEq(kind, ErrorKind.NotOnMainThread)
}

@test
func dialogBuilders() {
    let d = FileDialog.new().withTitle("Open").withFilter("Vertex", &["vs", "vsi"])
    assertEq(d.title(), Some("Open"))
    assertEq(d.filters().len(), 1)
    assertEq(d.filters()[0].extensions.len(), 2)
    let m = MessageDialog.new().withTitle("Save?").withLevel(MessageLevel.Warning).withButtons(MessageButtons.YesNo)
    assertEq(m.level(), MessageLevel.Warning)
    assertEq(m.buttons(), MessageButtons.YesNo)
}
