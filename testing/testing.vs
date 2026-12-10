// A headless backend for tests (`window/testing`).
//
// `testing.open` gives a real `Window` with no display behind it, plus a
// `Host` that plays the OS: it injects events and frames, and reads back what
// the window asked for. Event-handling code runs unchanged under
// `vertex test`, in CI, with no display server.
//
// ```vertex
// @test
// async func escapeClosesThePalette() {
//     let (win, host) = testing.open(WindowOptions.new().withTitle("Palette"))
//     host.send(Event.KeyDown(KeyEvent.named(NamedKey.Escape)))
//     runPalette(win).await
//     assert(host.isClosed())
// }
// ```

package testing

import { Rc } from "rc"
import { RefCell, Cell } from "cell"
import { Duration, Instant } from "time"
import {
    Window, WindowId, WindowOptions, Event, Frame, Theme, Cursor, CursorGrab, Fullscreen,
    LogicalSize, PhysicalSize, LogicalPosition, Monitor, Result,
    Shared, Backend,
} from "window"
import { WindowHandle, DisplayHandle } from "window/raw"

/// Opens a headless window. Needs no display and never fails.
public func open(options: WindowOptions) -> (Window, Host) {
    let shared = Shared.new(WindowId.next())
    let state = Rc.new(State {
        title: RefCell.new(String.from(options.title())),
        size: Cell.new(options.size()),
        scale: Cell.new(1.0),
        position: Cell.new(options.position()),
        minSize: Cell.new(options.minSize()),
        maxSize: Cell.new(options.maxSize()),
        visible: Cell.new(options.isVisible()),
        focused: Cell.new(options.isVisible()),
        maximized: Cell.new(options.isMaximized()),
        minimized: Cell.new(false),
        fullscreen: RefCell.new(None),
        resizable: Cell.new(options.isResizable()),
        decorations: Cell.new(options.hasDecorations()),
        systemTheme: Cell.new(Theme.Light),
        forcedTheme: Cell.new(options.theme()),
        cursor: Cell.new(Cursor.Default),
        grab: Cell.new(CursorGrab.None),
        imeAllowed: Cell.new(false),
        frameRequested: Cell.new(false),
        closed: Cell.new(false),
    })
    let backend = TestBackend { shared: shared.clone(), state: state.clone() }
    let win = Window.fromBackend(shared.clone(), Box.new(backend))
    (win, Host { shared, state })
}

/// Plays the OS for a window from `testing.open`.
public struct Host {
    shared: Rc<Shared>
    state: Rc<State>
}

implement Host {
    /// Delivers an event, as the OS would.
    public func send(&self, event: Event) {
        self.shared.push(event)
    }

    /// Resizes the surface: `ScaleFactorChanged` if the scale changed, then
    /// `Resized`.
    public func resize(&self, size: PhysicalSize, scaleFactor: float64) {
        if scaleFactor != self.state.scale.get() {
            self.state.scale.set(scaleFactor)
            self.shared.push(Event.ScaleFactorChanged(scaleFactor))
        }
        self.state.size.set(size.toLogical(scaleFactor))
        self.shared.push(Event.Resized(size))
    }

    /// Delivers a display refresh to `nextFrame`, timed now at 60 Hz.
    public func frame(&self) {
        self.state.frameRequested.set(false)
        self.shared.pushFrame(Frame { time: Instant.now(), interval: Duration.fromNanos(16666667) })
    }

    /// True if the window is waiting in `nextFrame`.
    public func frameRequested(&self) -> bool {
        self.state.frameRequested.get()
    }

    /// The close button: delivers `CloseRequested`.
    public func requestClose(&self) {
        self.shared.push(Event.CloseRequested)
    }

    /// The OS destroys the window: `next` returns `None` once the queue drains.
    public func destroy(&self) {
        self.shared.markClosed()
    }

    /// Switches the system theme; a window that follows it gets `ThemeChanged`.
    public func setSystemTheme(&self, theme: Theme) {
        let before = self.effectiveTheme()
        self.state.systemTheme.set(theme)
        let after = self.effectiveTheme()
        if before != after {
            self.shared.push(Event.ThemeChanged(after))
        }
    }

    /// Events still queued for the window.
    public func pending(&self) -> uint {
        self.shared.queue.borrow().len()
    }

    public func title(&self) -> string { self.state.title.borrow().clone() }
    public func size(&self) -> LogicalSize { self.state.size.get() }
    public func cursor(&self) -> Cursor { self.state.cursor.get() }
    public func cursorGrab(&self) -> CursorGrab { self.state.grab.get() }
    public func isVisible(&self) -> bool { self.state.visible.get() }
    public func isFocused(&self) -> bool { self.state.focused.get() }
    public func isMaximized(&self) -> bool { self.state.maximized.get() }
    public func isMinimized(&self) -> bool { self.state.minimized.get() }
    public func isImeAllowed(&self) -> bool { self.state.imeAllowed.get() }

    /// True once the `Window` was dropped or closed.
    public func isClosed(&self) -> bool { self.state.closed.get() }

    func effectiveTheme(&self) -> Theme {
        match self.state.forcedTheme.get() {
            Some(t) => t
            None => self.state.systemTheme.get()
        }
    }
}

struct State {
    title: RefCell<string>
    size: Cell<LogicalSize>
    scale: Cell<float64>
    position: Cell<Option<LogicalPosition>>
    minSize: Cell<Option<LogicalSize>>
    maxSize: Cell<Option<LogicalSize>>
    visible: Cell<bool>
    focused: Cell<bool>
    maximized: Cell<bool>
    minimized: Cell<bool>
    fullscreen: RefCell<Option<Fullscreen>>
    resizable: Cell<bool>
    decorations: Cell<bool>
    systemTheme: Cell<Theme>
    forcedTheme: Cell<Option<Theme>>
    cursor: Cell<Cursor>
    grab: Cell<CursorGrab>
    imeAllowed: Cell<bool>
    frameRequested: Cell<bool>
    closed: Cell<bool>
}

/// Behaves like a cooperative OS: every request is granted and reported
/// back as the matching event.
struct TestBackend {
    shared: Rc<Shared>
    state: Rc<State>
}

implement Backend for TestBackend {
    func title(&self) -> string { self.state.title.borrow().clone() }

    func setTitle(&self, title: &string) {
        *self.state.title.borrowMut() = String.from(title)
    }

    func size(&self) -> LogicalSize { self.state.size.get() }

    func surfaceSize(&self) -> PhysicalSize {
        self.state.size.get().toPhysical(self.state.scale.get())
    }

    func frameSize(&self) -> LogicalSize { self.state.size.get() }

    func position(&self) -> Option<LogicalPosition> { self.state.position.get() }

    func scaleFactor(&self) -> float64 { self.state.scale.get() }

    func setSize(&self, size: LogicalSize) {
        let clamped = clampSize(size, self.state.minSize.get(), self.state.maxSize.get())
        if clamped != self.state.size.get() {
            self.state.size.set(clamped)
            self.shared.push(Event.Resized(clamped.toPhysical(self.state.scale.get())))
        }
    }

    func setMinSize(&self, size: Option<LogicalSize>) { self.state.minSize.set(size) }

    func setMaxSize(&self, size: Option<LogicalSize>) { self.state.maxSize.set(size) }

    func setPosition(&self, position: LogicalPosition) {
        self.state.position.set(Some(position))
        self.shared.push(Event.Moved(position))
    }

    func monitor(&self) -> Option<Monitor> { None }

    func isVisible(&self) -> bool { self.state.visible.get() }

    func setVisible(&self, visible: bool) { self.state.visible.set(visible) }

    func isFocused(&self) -> bool { self.state.focused.get() }

    func focus(&self) {
        if !self.state.focused.get() {
            self.state.focused.set(true)
            self.shared.push(Event.Focused(true))
        }
    }

    func isMaximized(&self) -> bool { self.state.maximized.get() }

    func setMaximized(&self, maximized: bool) { self.state.maximized.set(maximized) }

    func isMinimized(&self) -> bool { self.state.minimized.get() }

    func setMinimized(&self, minimized: bool) { self.state.minimized.set(minimized) }

    func fullscreen(&self) -> Option<Fullscreen> { self.state.fullscreen.borrow().clone() }

    func setFullscreen(&self, mode: Option<Fullscreen>) { *self.state.fullscreen.borrowMut() = mode }

    func setResizable(&self, resizable: bool) { self.state.resizable.set(resizable) }

    func setDecorations(&self, decorations: bool) { self.state.decorations.set(decorations) }

    func theme(&self) -> Theme {
        match self.state.forcedTheme.get() {
            Some(t) => t
            None => self.state.systemTheme.get()
        }
    }

    func setTheme(&self, theme: Option<Theme>) {
        let before = self.theme()
        self.state.forcedTheme.set(theme)
        let after = self.theme()
        if before != after {
            self.shared.push(Event.ThemeChanged(after))
        }
    }

    func setCursor(&self, cursor: Cursor) { self.state.cursor.set(cursor) }

    func setCursorGrab(&self, grab: CursorGrab) -> Result<()> {
        self.state.grab.set(grab)
        Ok(())
    }

    func setCursorPosition(&self, _position: LogicalPosition) -> Result<()> { Ok(()) }

    func setImeAllowed(&self, allowed: bool) { self.state.imeAllowed.set(allowed) }

    func setImeCursorArea(&self, _position: LogicalPosition, _size: LogicalSize) {}

    func requestFrame(&self) { self.state.frameRequested.set(true) }

    func windowHandle(&self) -> WindowHandle { WindowHandle.Headless }

    func displayHandle(&self) -> DisplayHandle { DisplayHandle.Headless }

    func close(&self) { self.state.closed.set(true) }
}

func clampSize(size: LogicalSize, min: Option<LogicalSize>, max: Option<LogicalSize>) -> LogicalSize {
    var w = size.width
    var h = size.height
    match min {
        Some(m) => {
            if w < m.width { w = m.width }
            if h < m.height { h = m.height }
        }
        None => {}
    }
    match max {
        Some(m) => {
            if w > m.width { w = m.width }
            if h > m.height { h = m.height }
        }
        None => {}
    }
    LogicalSize.new(w, h)
}
