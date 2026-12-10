// `Window` and what describes one: `WindowOptions`, `WindowId`, `Frame`,
// `Icon`, `Cursor`, `CursorGrab`, `Fullscreen`, `Theme`.

package window

import { Debug, Formatter, Result as FmtResult } from "fmt"
import { Hash, Hasher } from "hash"
import { Pin } from "pin"
import { Rc } from "rc"
import { Poll, Context } from "task"
import { AsyncIterator } from "async_iter"
import { pollFn } from "future"
import { Instant, Duration } from "time"
import { AtomicUint64, Ordering } from "sync/atomic"
import "env"
import "task"
import { WindowHandle, DisplayHandle, NativeWindow } from "./raw"

/// An OS window. Its events come from `win.next().await`; dropping it
/// closes it.
///
/// A `Window` lives on the main thread: it is neither `Send` nor `Sync`.
/// Background work runs on `task.spawn` workers and sends results back
/// through a channel or `task.onMain`.
///
/// Setters return nothing; the OS reports what actually happened as an event
/// (`Resized`, `Moved`, `Focused`), since it can refuse or adjust any request.
public struct Window {
    shared: Rc<Shared>
    backend: Box<dyn Backend>
}

implement Window {
    // Opening and events

    /// Opens a window. Fails with `ErrorKind.NotOnMainThread` off the main
    /// thread, and `ErrorKind.NoDisplay` or `ErrorKind.Unsupported` where
    /// there is nothing to open it on.
    public async func open(options: WindowOptions) -> Result<Window> {
        openWindow(options)
    }

    /// `open` for code that isn't async. Runs on the main thread only.
    public func openBlocking(options: WindowOptions) -> Result<Window> {
        openWindow(options)
    }

    /// Waits for the next event. `None` once the window is closed and its
    /// queued events are read.
    public async func next(&self) -> Option<Event> {
        pollFn(func(cx: &mut Context) -> Poll<Option<Event>> { self.pollEvent(cx) }).await
    }

    /// The next queued event, without waiting.
    public func tryNext(&self) -> Option<Event> {
        self.shared.queue.borrowMut().pop()
    }

    /// `next` for code that isn't async. Keeps the OS event loop and main
    /// tasks running while it waits. Main thread only.
    public func nextBlocking(&self) -> Option<Event> {
        task.blockOn(self.next())
    }

    /// Closes the window now. Dropping it does the same.
    public func close(self) {}

    // Frames

    /// Waits until the display is ready for the next frame (its vsync), so a
    /// render loop runs at the display's rate without spinning. Waits for as
    /// long as the window is hidden.
    public async func nextFrame(&self) -> Frame {
        pollFn(func(cx: &mut Context) -> Poll<Frame> { self.pollFrame(cx) }).await
    }

    /// `nextFrame` for code that isn't async. Main thread only.
    public func nextFrameBlocking(&self) -> Frame {
        task.blockOn(self.nextFrame())
    }

    /// Queues `Event.RedrawRequested`, at most one at a time.
    public func requestRedraw(&self) {
        self.shared.push(Event.RedrawRequested)
    }

    // Geometry

    public func id(&self) -> WindowId { self.shared.id }

    /// The content area's size, in points.
    public func size(&self) -> LogicalSize { self.backend.size() }

    /// The content area's size in pixels: the size for a `gpu` surface.
    public func surfaceSize(&self) -> PhysicalSize { self.backend.surfaceSize() }

    /// The whole window's size, title bar and borders included, in points.
    public func frameSize(&self) -> LogicalSize { self.backend.frameSize() }

    /// The frame's top-left corner on the desktop, in points. `None` where
    /// the OS doesn't say (Wayland).
    public func position(&self) -> Option<LogicalPosition> { self.backend.position() }

    /// Pixels per point: 2.0 on a Retina display.
    public func scaleFactor(&self) -> float64 { self.backend.scaleFactor() }

    /// Asks for a new content size, in points.
    public func setSize(&self, size: LogicalSize) { self.backend.setSize(size) }

    public func setMinSize(&self, size: Option<LogicalSize>) { self.backend.setMinSize(size) }

    public func setMaxSize(&self, size: Option<LogicalSize>) { self.backend.setMaxSize(size) }

    /// Asks to move the frame's top-left corner. Ignored on Wayland.
    public func setPosition(&self, position: LogicalPosition) { self.backend.setPosition(position) }

    /// The monitor showing most of the window.
    public func monitor(&self) -> Option<Monitor> { self.backend.monitor() }

    // State and decorations

    public func title(&self) -> string { self.backend.title() }
    public func setTitle(&self, title: &string) { self.backend.setTitle(title) }
    public func isVisible(&self) -> bool { self.backend.isVisible() }
    public func setVisible(&self, visible: bool) { self.backend.setVisible(visible) }
    public func isFocused(&self) -> bool { self.backend.isFocused() }

    /// Brings the window to the front and gives it keyboard focus.
    public func focus(&self) { self.backend.focus() }

    public func isMaximized(&self) -> bool { self.backend.isMaximized() }
    public func setMaximized(&self, maximized: bool) { self.backend.setMaximized(maximized) }
    public func isMinimized(&self) -> bool { self.backend.isMinimized() }
    public func setMinimized(&self, minimized: bool) { self.backend.setMinimized(minimized) }
    public func fullscreen(&self) -> Option<Fullscreen> { self.backend.fullscreen() }
    public func setFullscreen(&self, mode: Option<Fullscreen>) { self.backend.setFullscreen(mode) }
    public func setResizable(&self, resizable: bool) { self.backend.setResizable(resizable) }

    /// Shows or hides the title bar and borders.
    public func setDecorations(&self, decorations: bool) { self.backend.setDecorations(decorations) }

    /// The window's current theme.
    public func theme(&self) -> Theme { self.backend.theme() }

    /// Forces a theme; `None` follows the system.
    public func setTheme(&self, theme: Option<Theme>) { self.backend.setTheme(theme) }

    // Cursor and IME

    /// The cursor shown over the content area. `Cursor.Hidden` hides it.
    public func setCursor(&self, cursor: Cursor) { self.backend.setCursor(cursor) }

    /// Confines or locks the cursor. Fails with `ErrorKind.Unsupported` for a
    /// mode the OS lacks, such as `Confined` on macOS.
    public func setCursorGrab(&self, grab: CursorGrab) -> Result<()> { self.backend.setCursorGrab(grab) }

    /// Moves the cursor to a point in the content area.
    public func setCursorPosition(&self, position: LogicalPosition) -> Result<()> {
        self.backend.setCursorPosition(position)
    }

    /// Lets the input method compose text in this window.
    public func setImeAllowed(&self, allowed: bool) { self.backend.setImeAllowed(allowed) }

    /// Where the text cursor is, so the input method's candidate window sits
    /// next to it.
    public func setImeCursorArea(&self, position: LogicalPosition, size: LogicalSize) {
        self.backend.setImeCursorArea(position, size)
    }

    // Internal

    internal func fromBackend(shared: Rc<Shared>, backend: Box<dyn Backend>) -> Window {
        Window { shared, backend }
    }

    internal func backend(&self) -> &dyn Backend { &*self.backend }

    func pollEvent(&self, cx: &mut Context) -> Poll<Option<Event>> {
        match self.shared.queue.borrowMut().pop() {
            Some(e) => return Poll.Ready(Some(e))
            None => {}
        }
        if self.shared.closed.get() {
            return Poll.Ready(None)
        }
        *self.shared.eventWaker.borrowMut() = Some(cx.waker().clone())
        Poll.Pending
    }

    func pollFrame(&self, cx: &mut Context) -> Poll<Frame> {
        match self.shared.frame.borrowMut().take() {
            Some(f) => return Poll.Ready(f)
            None => {}
        }
        if self.shared.closed.get() {
            return Poll.Ready(Frame.now(Duration.fromMillis(16)))
        }
        *self.shared.frameWaker.borrowMut() = Some(cx.waker().clone())
        self.backend.requestFrame()
        Poll.Pending
    }
}

implement Drop for Window {
    func drop(&mut self) {
        if !self.shared.closed.get() {
            self.backend.close()
            self.shared.markClosed()
        }
    }
}

implement NativeWindow for Window {
    func windowHandle(&self) -> WindowHandle { self.backend.windowHandle() }
    func displayHandle(&self) -> DisplayHandle { self.backend.displayHandle() }
}

/// `while let Some(event) = win.next().await` is the usual loop; this makes
/// a window's events a stream for async iterator adapters too.
implement<a> AsyncIterator for &a Window {
    type Item = Event

    func pollNext(self: Pin<&mut &a Window>, cx: &mut Context) -> Poll<Option<Event>> {
        let this = unsafe { self.getUncheckedMut() }
        (*this).pollEvent(cx)
    }
}

implement Debug for Window {
    func fmt(&self, f: &mut Formatter) -> FmtResult {
        f.debugStruct("Window")
            .field("id", &self.shared.id)
            .field("closed", &self.shared.closed.get())
            .finish()
    }
}

/// Identifies a window for its lifetime; never reused within a process.
@derive(Clone, Copy, PartialEq, Eq, Debug)
public struct WindowId {
    raw: uint64
}

static NEXT_WINDOW_ID: AtomicUint64 = AtomicUint64.new(1)

implement WindowId {
    internal func next() -> WindowId {
        WindowId { raw: NEXT_WINDOW_ID.fetchAdd(1, Ordering.Relaxed) }
    }

    public func asUint64(&self) -> uint64 { self.raw }
}

implement Hash for WindowId {
    func hash<H: Hasher>(&self, state: &mut H) {
        self.raw.hash(state)
    }
}

/// When the next frame shows, from `Window.nextFrame`.
@derive(Clone, Copy, Debug)
public struct Frame {
    /// When this frame is expected on screen.
    public time: Instant
    /// The display's refresh interval.
    public interval: Duration
}

implement Frame {
    internal func now(interval: Duration) -> Frame {
        Frame { time: Instant.now(), interval }
    }
}

@derive(Clone, Copy, PartialEq, Eq, Debug)
public enum Theme {
    Light
    Dark
}

/// The cursor's shape over a window, after CSS `cursor` values.
@derive(Clone, Copy, PartialEq, Eq, Debug)
public enum Cursor {
    Default
    Pointer
    Text
    Crosshair
    Move
    NotAllowed
    Wait
    Progress
    Help
    Grab
    Grabbing
    ResizeNorthSouth
    ResizeEastWest
    ResizeNorthEastSouthWest
    ResizeNorthWestSouthEast
    ResizeColumn
    ResizeRow
    Hidden
}

/// Whether the cursor may leave the window.
@derive(Clone, Copy, PartialEq, Eq, Debug)
public enum CursorGrab {
    None
    /// Kept inside the window.
    Confined
    /// Held in place; motion arrives as `Event.MouseMotion`.
    Locked
}

@derive(Clone, PartialEq, Debug)
public enum Fullscreen {
    /// A borderless window covering a monitor (`None`: the current one).
    Borderless(Option<Monitor>)
    /// The monitor switched to `VideoMode`. Where the OS has no exclusive
    /// mode (macOS), this is borderless at the current mode.
    Exclusive(VideoMode)
}

/// A window icon from RGBA pixels. macOS ignores per-window icons; the
/// app's icon comes from its bundle.
@derive(Clone, PartialEq, Eq)
public struct Icon {
    rgba: Vec<uint8>
    width: uint32
    height: uint32
}

implement Icon {
    /// An icon from `width * height` RGBA pixels, four bytes each.
    public func fromRgba(rgba: &[uint8], width: uint32, height: uint32) -> Result<Icon> {
        if width == 0 || height == 0 {
            return Err(Error.new(ErrorKind.InvalidArgument, "icon width and height must be non-zero"))
        }
        let expected = (width as uint) * (height as uint) * 4
        if rgba.len() != expected {
            return Err(Error.new(ErrorKind.InvalidArgument, "icon data must be width * height * 4 bytes"))
        }
        var data: Vec<uint8> = Vec.withCapacity(expected)
        data.extendFromSlice(rgba)
        Ok(Icon { rgba: data, width, height })
    }

    public func width(&self) -> uint32 { self.width }
    public func height(&self) -> uint32 { self.height }
    public func rgba(&self) -> &[uint8] { self.rgba.asSlice() }
}

implement Debug for Icon {
    func fmt(&self, f: &mut Formatter) -> FmtResult {
        f.debugStruct("Icon").field("width", &self.width).field("height", &self.height).finish()
    }
}

/// How to open a window, as `.with*` builders.
///
/// ```vertex
/// let options = WindowOptions.new()
///     .withTitle("Vertex")
///     .withSize(LogicalSize.new(1280.0, 720.0))
/// ```
@derive(Clone, Debug)
public struct WindowOptions {
    internal title: string
    internal size: LogicalSize
    internal minSize: Option<LogicalSize>
    internal maxSize: Option<LogicalSize>
    internal position: Option<LogicalPosition>
    internal resizable: bool
    internal decorations: bool
    internal transparent: bool
    internal visible: bool
    internal maximized: bool
    internal fullscreen: Option<Fullscreen>
    internal icon: Option<Icon>
    internal theme: Option<Theme>
    internal parent: Option<WindowId>
}

implement WindowOptions {
    /// 800 by 600 points, resizable, decorated and visible, titled with the
    /// executable's name.
    public func new() -> WindowOptions {
        WindowOptions {
            title: defaultTitle(),
            size: LogicalSize.new(800.0, 600.0),
            minSize: None,
            maxSize: None,
            position: None,
            resizable: true,
            decorations: true,
            transparent: false,
            visible: true,
            maximized: false,
            fullscreen: None,
            icon: None,
            theme: None,
            parent: None,
        }
    }

    public func withTitle(var self, title: &string) -> WindowOptions {
        self.title = String.from(title)
        self
    }

    /// The content area's size, in points.
    public func withSize(var self, size: LogicalSize) -> WindowOptions {
        self.size = size
        self
    }

    public func withMinSize(var self, size: LogicalSize) -> WindowOptions {
        self.minSize = Some(size)
        self
    }

    public func withMaxSize(var self, size: LogicalSize) -> WindowOptions {
        self.maxSize = Some(size)
        self
    }

    /// The frame's top-left corner, in points. Without it the OS places the
    /// window (centered on macOS).
    public func withPosition(var self, position: LogicalPosition) -> WindowOptions {
        self.position = Some(position)
        self
    }

    public func withResizable(var self, resizable: bool) -> WindowOptions {
        self.resizable = resizable
        self
    }

    public func withDecorations(var self, decorations: bool) -> WindowOptions {
        self.decorations = decorations
        self
    }

    /// A see-through background, for a surface that draws its own alpha.
    public func withTransparent(var self, transparent: bool) -> WindowOptions {
        self.transparent = transparent
        self
    }

    public func withVisible(var self, visible: bool) -> WindowOptions {
        self.visible = visible
        self
    }

    public func withMaximized(var self, maximized: bool) -> WindowOptions {
        self.maximized = maximized
        self
    }

    public func withFullscreen(var self, mode: Fullscreen) -> WindowOptions {
        self.fullscreen = Some(mode)
        self
    }

    public func withIcon(var self, icon: Icon) -> WindowOptions {
        self.icon = Some(icon)
        self
    }

    /// Forces a theme instead of following the system.
    public func withTheme(var self, theme: Theme) -> WindowOptions {
        self.theme = Some(theme)
        self
    }

    /// Keeps the new window above `parent` and moves it with `parent`, as
    /// for palettes and tool windows.
    public func withParent(var self, parent: &Window) -> WindowOptions {
        self.parent = Some(parent.id())
        self
    }

    public func title(&self) -> &string { self.title.asStr() }
    public func size(&self) -> LogicalSize { self.size }
    public func minSize(&self) -> Option<LogicalSize> { self.minSize }
    public func maxSize(&self) -> Option<LogicalSize> { self.maxSize }
    public func position(&self) -> Option<LogicalPosition> { self.position }
    public func isResizable(&self) -> bool { self.resizable }
    public func hasDecorations(&self) -> bool { self.decorations }
    public func isTransparent(&self) -> bool { self.transparent }
    public func isVisible(&self) -> bool { self.visible }
    public func isMaximized(&self) -> bool { self.maximized }
    public func theme(&self) -> Option<Theme> { self.theme }
}

func defaultTitle() -> string {
    match env.currentExe() {
        Ok(path) => match path.fileStem() {
            Some(stem) => String.from(stem)
            None => String.from("Vertex")
        }
        Err(_) => String.from("Vertex")
    }
}
