// `window.Event`, and the per-window queue that holds events until
// `Window.next` takes them.

package window

import { Deque } from "collections"
import { Path } from "path"

/// Something that happened to a window. Read them with `win.next().await`.
@derive(Clone, PartialEq, Debug)
public enum Event {
    // Window

    /// The surface's new size in pixels; `win.size()` has it in points.
    Resized(PhysicalSize)
    /// The frame's new top-left corner, in points.
    Moved(LogicalPosition)
    /// The window moved to a display with another scale; a `Resized` follows.
    ScaleFactorChanged(float64)
    Focused(bool)
    /// True when the window is completely hidden, as by another window or
    /// another Space: stop rendering until it is false again.
    Occluded(bool)
    ThemeChanged(Theme)
    /// The person asked to close the window (close button, Command-W).
    /// It only closes when you drop the `Window` or call `close`.
    CloseRequested
    /// Redraw now: the OS needs a new frame, or `requestRedraw` was called.
    RedrawRequested

    // Keyboard

    KeyDown(KeyEvent)
    KeyUp(KeyEvent)
    ModifiersChanged(Modifiers)
    Ime(ImeEvent)

    // Pointer: mouse, touch and pen

    PointerMoved(PointerEvent)
    PointerDown(PointerEvent)
    PointerUp(PointerEvent)
    PointerEntered(PointerEvent)
    PointerLeft(PointerEvent)
    PointerCancelled(PointerEvent)
    Scroll(ScrollEvent)
    /// Raw, unaccelerated mouse motion in points, delivered instead of
    /// `PointerMoved` while the cursor is grabbed with `CursorGrab.Locked`.
    MouseMotion(float64, float64)

    // Drag and drop

    FilesHovered(Vec<Path>)
    FilesDropped(Vec<Path>)
    FilesHoverCancelled
}

/// A window's pending events.
///
/// When the reader falls behind, consecutive `PointerMoved` events for one
/// pointer merge (the latest wins), consecutive `Scroll` deltas of one kind
/// and phase add up, consecutive `Resized` keep the last size, consecutive
/// `MouseMotion` deltas add up, and only one `RedrawRequested` is queued.
/// Key, button and IME events are never merged or dropped.
internal struct EventQueue {
    events: Deque<Event>
}

implement EventQueue {
    internal func new() -> EventQueue {
        EventQueue { events: Deque.new() }
    }

    internal func push(&mut self, event: Event) {
        if self.merge(&event) {
            return
        }
        self.events.pushBack(event)
    }

    internal func pop(&mut self) -> Option<Event> {
        self.events.popFront()
    }

    internal func len(&self) -> uint {
        self.events.len()
    }

    internal func isEmpty(&self) -> bool {
        self.events.isEmpty()
    }

    internal func clear(&mut self) {
        self.events.clear()
    }

    /// Folds `event` into the queue if it can; true if it did.
    func merge(&mut self, event: &Event) -> bool {
        match event {
            Event.RedrawRequested => {
                // One pending redraw is enough, wherever it sits.
                var i: uint = 0
                while i < self.events.len() {
                    if self.events[i] == Event.RedrawRequested {
                        return true
                    }
                    i += 1
                }
                return false
            }
            _ => {}
        }
        let last = match self.events.backMut() {
            Some(e) => e
            None => return false
        }
        match (last, event) {
            (Event.PointerMoved(prev), Event.PointerMoved(next)) => {
                if prev.id == next.id {
                    *prev = *next
                    return true
                }
                false
            }
            (Event.Resized(prev), Event.Resized(next)) => {
                *prev = *next
                true
            }
            (Event.MouseMotion(px, py), Event.MouseMotion(nx, ny)) => {
                *px = *px + *nx
                *py = *py + *ny
                true
            }
            (Event.Scroll(prev), Event.Scroll(next)) => {
                if prev.phase != next.phase || prev.modifiers != next.modifiers {
                    return false
                }
                match (prev.delta, next.delta) {
                    (ScrollDelta.Lines(ax, ay), ScrollDelta.Lines(bx, by)) => {
                        prev.delta = ScrollDelta.Lines(ax + bx, ay + by)
                    }
                    (ScrollDelta.Pixels(ax, ay), ScrollDelta.Pixels(bx, by)) => {
                        prev.delta = ScrollDelta.Pixels(ax + bx, ay + by)
                    }
                    _ => return false
                }
                prev.position = next.position
                true
            }
            _ => false
        }
    }
}
