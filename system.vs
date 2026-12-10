// What isn't about one window: lifecycle and system events, the system
// theme, and monitors.

package window

import { Debug, Formatter, Result as FmtResult } from "fmt"
import { Pin } from "pin"
import { Rc } from "rc"
import { RefCell, Cell } from "cell"
import { Deque } from "collections"
import { Poll, Context, Waker } from "task"
import { AsyncIterator } from "async_iter"
import { pollFn } from "future"
import "task"
import "thread"

/// Something that happened to the program rather than to one window.
@derive(Clone, PartialEq, Debug)
public enum SystemEvent {
    /// Mobile and Web: surfaces may be created again.
    Resumed
    /// Mobile and Web: release surfaces now.
    Suspended
    /// The person asked to quit (Command-Q, logging out). Nothing quits
    /// until `main` returns. While no `SystemEvents` stream is live, every
    /// window gets `Event.CloseRequested` instead.
    QuitRequested
    /// macOS: the dock icon was clicked while no window was visible.
    Reopened
    /// Files or custom-scheme URLs were handed to the program.
    OpenedUrls(Vec<string>)
    ThemeChanged(Theme)
    MonitorsChanged
    LowMemory
}

/// The stream of `SystemEvent`s from `window.events()`. Each stream gets
/// every event that happens after it was made.
public struct SystemEvents {
    queue: Rc<SystemQueue>
}

implement SystemEvents {
    /// Waits for the next system event. `None` only for a stream made off the
    /// main thread, which never gets any.
    public async func next(&self) -> Option<SystemEvent> {
        pollFn(func(cx: &mut Context) -> Poll<Option<SystemEvent>> { self.poll(cx) }).await
    }

    /// The next queued system event, without waiting.
    public func tryNext(&self) -> Option<SystemEvent> {
        self.queue.events.borrowMut().popFront()
    }

    /// `next` for code that isn't async. Main thread only.
    public func nextBlocking(&self) -> Option<SystemEvent> {
        task.blockOn(self.next())
    }

    func poll(&self, cx: &mut Context) -> Poll<Option<SystemEvent>> {
        match self.queue.events.borrowMut().popFront() {
            Some(e) => return Poll.Ready(Some(e))
            None => {}
        }
        if !self.queue.live.get() {
            return Poll.Ready(None)
        }
        *self.queue.waker.borrowMut() = Some(cx.waker().clone())
        Poll.Pending
    }
}

implement Drop for SystemEvents {
    func drop(&mut self) {
        self.queue.live.set(false)
    }
}

implement Unpin for SystemEvents {}

implement AsyncIterator for SystemEvents {
    type Item = SystemEvent

    func pollNext(self: Pin<&mut SystemEvents>, cx: &mut Context) -> Poll<Option<SystemEvent>> {
        let this = unsafe { self.getUncheckedMut() }
        this.poll(cx)
    }
}

implement Debug for SystemEvents {
    func fmt(&self, f: &mut Formatter) -> FmtResult {
        f.debugStruct("SystemEvents").field("queued", &self.queue.events.borrow().len()).finish()
    }
}

/// Lifecycle, quit, reopen, open-URL, theme and monitor events. Call it on
/// the main thread; it starts the platform's event handling if no window has.
///
/// ```vertex
/// let events = window.events()
/// while let Some(event) = events.next().await {
///     match event {
///         SystemEvent.QuitRequested => break
///         _ => {}
///     }
/// }
/// ```
public func events() -> SystemEvents {
    let queue = Rc.new(SystemQueue {
        events: RefCell.new(Deque.new()),
        waker: RefCell.new(None),
        live: Cell.new(thread.isMain()),
    })
    if thread.isMain() {
        platformStart()
        hub().subscribers.borrowMut().push(queue.clone())
    }
    SystemEvents { queue }
}

/// The system's light or dark theme.
public func theme() -> Theme {
    platformTheme()
}

/// Every connected monitor.
public func monitors() -> Vec<Monitor> {
    platformMonitors()
}

/// The monitor with the menu bar or taskbar.
public func primaryMonitor() -> Option<Monitor> {
    for m in platformMonitors() {
        if m.isPrimary() {
            return Some(m)
        }
    }
    None
}

struct SystemQueue {
    events: RefCell<Deque<SystemEvent>>
    waker: RefCell<Option<Waker>>
    live: Cell<bool>
}

struct Hub {
    subscribers: RefCell<Vec<Rc<SystemQueue>>>
    lastTheme: Cell<Option<Theme>>
}

/// The main thread's subscriber list, as a leaked `Box<Hub>` pointer.
@threadLocal
static var HUB: uint = 0

func hub() -> &static Hub {
    if unsafe { HUB } == 0 {
        let h = Box.new(Hub { subscribers: RefCell.new(Vec.new()), lastTheme: Cell.new(None) })
        unsafe { HUB = Box.intoRaw(h) as uint }
    }
    unsafe { &*(HUB as *const Hub) }
}

/// Sends `event` to every live `SystemEvents` stream; false if there are
/// none. Backends call this on the main thread.
internal func broadcast(event: SystemEvent) -> bool {
    let h = hub()
    match &event {
        SystemEvent.ThemeChanged(t) => {
            if h.lastTheme.get() == Some(*t) {
                return true
            }
            h.lastTheme.set(Some(*t))
        }
        _ => {}
    }
    var wakers: Vec<Waker> = Vec.new()
    var delivered = false
    {
        var subs = h.subscribers.borrowMut()
        subs.retain(func(q: &Rc<SystemQueue>) -> bool { q.live.get() })
        delivered = !subs.isEmpty()
        for q in subs.iter() {
            q.events.borrowMut().pushBack(event.clone())
            match q.waker.borrowMut().take() {
                Some(w) => wakers.push(w)
                None => {}
            }
        }
    }
    for w in wakers {
        w.wake()
    }
    delivered
}

/// A display mode: resolution and refresh rate.
@derive(Clone, Copy, PartialEq, Debug)
public struct VideoMode {
    public size: PhysicalSize
    /// Hertz.
    public refreshRate: float64
}

/// A connected display.
@derive(Clone, PartialEq)
public struct Monitor {
    name: string
    position: PhysicalPosition
    size: PhysicalSize
    scaleFactor: float64
    refreshRate: Option<float64>
    modes: Vec<VideoMode>
    primary: bool
}

implement Monitor {
    internal func new(
        name: string,
        position: PhysicalPosition,
        size: PhysicalSize,
        scaleFactor: float64,
        refreshRate: Option<float64>,
        primary: bool,
    ) -> Monitor {
        var modes: Vec<VideoMode> = Vec.new()
        match refreshRate {
            Some(hz) => modes.push(VideoMode { size, refreshRate: hz })
            None => {}
        }
        Monitor { name, position, size, scaleFactor, refreshRate, modes, primary }
    }

    public func name(&self) -> &string { self.name.asStr() }

    /// The monitor's top-left corner on the desktop, in pixels.
    public func position(&self) -> PhysicalPosition { self.position }

    /// The resolution, in pixels.
    public func size(&self) -> PhysicalSize { self.size }

    public func scaleFactor(&self) -> float64 { self.scaleFactor }

    /// The refresh rate in hertz, if the OS reports it.
    public func refreshRate(&self) -> Option<float64> { self.refreshRate }

    /// The modes it can switch to. The current mode only, for now.
    public func videoModes(&self) -> Vec<VideoMode> { self.modes.clone() }

    public func isPrimary(&self) -> bool { self.primary }
}

implement Debug for Monitor {
    func fmt(&self, f: &mut Formatter) -> FmtResult {
        f.debugStruct("Monitor")
            .field("name", &self.name)
            .field("position", &self.position)
            .field("size", &self.size)
            .field("scaleFactor", &self.scaleFactor)
            .field("primary", &self.primary)
            .finish()
    }
}
