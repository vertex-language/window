// What a backend implements, and the state a window shares with it.
//
// Each `Window` owns a `Box<dyn Backend>` for the OS calls and shares an
// `Rc<Shared>` with it. The backend pushes events and frames into `Shared`
// from OS callbacks; `Window.next` and `Window.nextFrame` take them out. All
// of it is main-thread only.

package window

import { Rc } from "rc"
import { RefCell, Cell } from "cell"
import { Waker } from "task"
import "thread"
import { WindowHandle, DisplayHandle } from "./raw"

/// The OS side of one window.
internal trait Backend {
    func title(&self) -> string
    func setTitle(&self, title: &string)
    func size(&self) -> LogicalSize
    func surfaceSize(&self) -> PhysicalSize
    func frameSize(&self) -> LogicalSize
    func position(&self) -> Option<LogicalPosition>
    func scaleFactor(&self) -> float64
    func setSize(&self, size: LogicalSize)
    func setMinSize(&self, size: Option<LogicalSize>)
    func setMaxSize(&self, size: Option<LogicalSize>)
    func setPosition(&self, position: LogicalPosition)
    func monitor(&self) -> Option<Monitor>
    func isVisible(&self) -> bool
    func setVisible(&self, visible: bool)
    func isFocused(&self) -> bool
    func focus(&self)
    func isMaximized(&self) -> bool
    func setMaximized(&self, maximized: bool)
    func isMinimized(&self) -> bool
    func setMinimized(&self, minimized: bool)
    func fullscreen(&self) -> Option<Fullscreen>
    func setFullscreen(&self, mode: Option<Fullscreen>)
    func setResizable(&self, resizable: bool)
    func setDecorations(&self, decorations: bool)
    func theme(&self) -> Theme
    func setTheme(&self, theme: Option<Theme>)
    func setCursor(&self, cursor: Cursor)
    func setCursorGrab(&self, grab: CursorGrab) -> Result<()>
    func setCursorPosition(&self, position: LogicalPosition) -> Result<()>
    func setImeAllowed(&self, allowed: bool)
    func setImeCursorArea(&self, position: LogicalPosition, size: LogicalSize)
    /// Deliver one `Frame` to `Shared` at the display's next refresh.
    func requestFrame(&self)
    func windowHandle(&self) -> WindowHandle
    func displayHandle(&self) -> DisplayHandle
    /// Destroy the OS window. Called once, from `Window`'s drop.
    func close(&self)
}

/// What a window and its backend share.
internal struct Shared {
    internal id: WindowId
    internal queue: RefCell<EventQueue>
    internal eventWaker: RefCell<Option<Waker>>
    internal frame: RefCell<Option<Frame>>
    internal frameWaker: RefCell<Option<Waker>>
    internal closed: Cell<bool>
}

implement Shared {
    internal func new(id: WindowId) -> Rc<Shared> {
        Rc.new(Shared {
            id,
            queue: RefCell.new(EventQueue.new()),
            eventWaker: RefCell.new(None),
            frame: RefCell.new(None),
            frameWaker: RefCell.new(None),
            closed: Cell.new(false),
        })
    }

    /// Queues an event and wakes whoever waits in `next`.
    internal func push(&self, event: Event) {
        if self.closed.get() {
            return
        }
        self.queue.borrowMut().push(event)
        let waker = self.eventWaker.borrowMut().take()
        match waker {
            Some(w) => w.wake()
            None => {}
        }
    }

    /// Hands over a frame and wakes whoever waits in `nextFrame`.
    internal func pushFrame(&self, frame: Frame) {
        *self.frame.borrowMut() = Some(frame)
        let waker = self.frameWaker.borrowMut().take()
        match waker {
            Some(w) => w.wake()
            None => {}
        }
    }

    /// True if someone is waiting in `nextFrame`.
    internal func wantsFrame(&self) -> bool {
        self.frameWaker.borrow().isSome()
    }

    /// The OS window is gone: `next` returns `None` once the queue drains.
    internal func markClosed(&self) {
        self.closed.set(true)
        let w1 = self.eventWaker.borrowMut().take()
        match w1 {
            Some(w) => w.wake()
            None => {}
        }
        let w2 = self.frameWaker.borrowMut().take()
        match w2 {
            Some(w) => w.wake()
            None => {}
        }
    }
}

func openWindow(options: WindowOptions) -> Result<Window> {
    if !thread.isMain() {
        return Err(Error.new(ErrorKind.NotOnMainThread, "windows can only be opened on the main thread"))
    }
    let shared = Shared.new(WindowId.next())
    let backend = platformOpen(&options, &shared)?
    Ok(Window.fromBackend(shared, backend))
}
