// Sizes and positions in logical points and physical pixels.
//
// The surface is pixels; anything a person points at is points. `Resized` and
// `Window.surfaceSize` are `PhysicalSize` for `gpu`; pointer positions,
// window size, position and IME areas are logical.

package window

/// A size in logical points (device-independent pixels).
@derive(Clone, Copy, PartialEq, Debug)
public struct LogicalSize {
    public width: float64
    public height: float64
}

implement LogicalSize {
    public func new(width: float64, height: float64) -> LogicalSize {
        LogicalSize { width, height }
    }

    /// The size in pixels at `scaleFactor`, rounded to the nearest pixel.
    public func toPhysical(&self, scaleFactor: float64) -> PhysicalSize {
        PhysicalSize { width: roundToPixels(self.width * scaleFactor), height: roundToPixels(self.height * scaleFactor) }
    }
}

/// A size in physical pixels.
@derive(Clone, Copy, PartialEq, Eq, Debug)
public struct PhysicalSize {
    public width: uint32
    public height: uint32
}

implement PhysicalSize {
    public func new(width: uint32, height: uint32) -> PhysicalSize {
        PhysicalSize { width, height }
    }

    /// The size in points at `scaleFactor`.
    public func toLogical(&self, scaleFactor: float64) -> LogicalSize {
        let s = saneScale(scaleFactor)
        LogicalSize { width: (self.width as float64) / s, height: (self.height as float64) / s }
    }

    /// True if either side is zero, as for a minimized window.
    public func isEmpty(&self) -> bool {
        self.width == 0 || self.height == 0
    }
}

/// A position in logical points (device-independent pixels).
@derive(Clone, Copy, PartialEq, Debug)
public struct LogicalPosition {
    public x: float64
    public y: float64
}

implement LogicalPosition {
    public func new(x: float64, y: float64) -> LogicalPosition {
        LogicalPosition { x, y }
    }

    /// The position in pixels at `scaleFactor`, rounded to the nearest pixel.
    public func toPhysical(&self, scaleFactor: float64) -> PhysicalPosition {
        PhysicalPosition { x: roundSigned(self.x * scaleFactor), y: roundSigned(self.y * scaleFactor) }
    }
}

/// A position in physical pixels.
@derive(Clone, Copy, PartialEq, Eq, Debug)
public struct PhysicalPosition {
    public x: int32
    public y: int32
}

implement PhysicalPosition {
    public func new(x: int32, y: int32) -> PhysicalPosition {
        PhysicalPosition { x, y }
    }

    /// The position in points at `scaleFactor`.
    public func toLogical(&self, scaleFactor: float64) -> LogicalPosition {
        let s = saneScale(scaleFactor)
        LogicalPosition { x: (self.x as float64) / s, y: (self.y as float64) / s }
    }
}

func saneScale(scaleFactor: float64) -> float64 {
    if scaleFactor <= 0.0 { 1.0 } else { scaleFactor }
}

func roundToPixels(v: float64) -> uint32 {
    if v <= 0.0 { 0 } else { (v + 0.5) as uint32 }
}

func roundSigned(v: float64) -> int32 {
    if v >= 0.0 { (v + 0.5) as int32 } else { (v - 0.5) as int32 }
}
