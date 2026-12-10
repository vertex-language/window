// Pointer input after W3C Pointer Events: one event type for mouse, touch
// and pen, plus scrolling.

package window

/// A mouse, touch or pen event.
///
/// A touch contact or pen tip counts as `MouseButton.Left`, as W3C defines
/// it, so code written for the mouse also handles taps.
@derive(Clone, Copy, PartialEq, Debug)
public struct PointerEvent {
    /// Stable for one touch or pen contact; always `PointerId.MOUSE` for the mouse.
    public id: PointerId
    public kind: PointerKind
    /// Where the pointer is, in points from the content area's top-left.
    public position: LogicalPosition
    /// The button that changed, for `PointerDown` and `PointerUp`; else `None`.
    public button: Option<MouseButton>
    /// 0.0 to 1.0. A mouse reports 0.5 while a button is held, as W3C does.
    public pressure: float32
    /// True for the mouse and for the first touch.
    public isPrimary: bool
    public modifiers: Modifiers
}

implement PointerEvent {
    /// A mouse event at `position`, for tests and synthetic input.
    public func mouse(position: LogicalPosition) -> PointerEvent {
        PointerEvent {
            id: PointerId.MOUSE,
            kind: PointerKind.Mouse,
            position,
            button: None,
            pressure: 0.0,
            isPrimary: true,
            modifiers: Modifiers.NONE,
        }
    }

    /// The same event with `button` as the button that changed.
    public func withButton(var self, button: MouseButton) -> PointerEvent {
        self.button = Some(button)
        self.pressure = 0.5
        self
    }

    public func withModifiers(var self, modifiers: Modifiers) -> PointerEvent {
        self.modifiers = modifiers
        self
    }
}

/// Identifies one pointer: the mouse, or one touch or pen contact.
@derive(Clone, Copy, PartialEq, Eq, Debug)
public struct PointerId {
    raw: uint64
}

implement PointerId {
    public const MOUSE: PointerId = PointerId { raw: 0 }

    public func fromRaw(raw: uint64) -> PointerId {
        PointerId { raw }
    }

    public func asUint64(&self) -> uint64 { self.raw }
}

@derive(Clone, Copy, PartialEq, Eq, Debug)
public enum PointerKind {
    Mouse
    Touch
    Pen
}

@derive(Clone, Copy, PartialEq, Eq, Debug)
public enum MouseButton {
    Left
    Right
    Middle
    Back
    Forward
    Other(uint16)
}

/// A scroll from a wheel or a trackpad.
@derive(Clone, Copy, PartialEq, Debug)
public struct ScrollEvent {
    public delta: ScrollDelta
    public phase: ScrollPhase
    /// Where the pointer is, in points.
    public position: LogicalPosition
    public modifiers: Modifiers
}

/// How far to scroll. Signs follow W3C `WheelEvent`: positive `y` scrolls
/// down (the content moves up), positive `x` scrolls right.
@derive(Clone, Copy, PartialEq, Debug)
public enum ScrollDelta {
    /// Wheel notches, in lines.
    Lines(float64, float64)
    /// Trackpad or precise wheel movement, in points.
    Pixels(float64, float64)
}

/// Where a scroll gesture is. Wheels only ever report `Moved`.
@derive(Clone, Copy, PartialEq, Eq, Debug)
public enum ScrollPhase {
    Started
    Moved
    Ended
    /// Inertial scrolling after the fingers lifted.
    Momentum
}
