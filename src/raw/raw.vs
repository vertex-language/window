// Native handles for `gpu` and other renderers (`window/raw`).
//
// Everyday code doesn't import this. Fields use each platform's own names
// (`hwnd`, `nsView`), since that is what code reading them searches for.

package raw

/// The display connection a surface belongs to.
@derive(Clone, Copy, PartialEq, Eq, Debug)
public enum DisplayHandle {
    AppKit
    UiKit
    Win32
    Wayland { display: *mut c_void }
    Xlib { display: *mut c_void; screen: int32 }
    Xcb { connection: *mut c_void; screen: int32 }
    Android
    Web
    /// `window/testing`: no real display.
    Headless
}

/// The native view or window a surface draws into.
@derive(Clone, Copy, PartialEq, Eq, Debug)
public enum WindowHandle {
    /// The content view, and the `CAMetalLayer` already attached to it.
    AppKit { nsView: *mut c_void; metalLayer: *mut c_void }
    UiKit { uiView: *mut c_void; metalLayer: *mut c_void }
    Win32 { hwnd: *mut c_void; hinstance: *mut c_void }
    Wayland { surface: *mut c_void }
    Xlib { window: uint64; visualId: uint64 }
    Xcb { window: uint32; visualId: uint32 }
    Android { nativeWindow: *mut c_void }
    Web { canvasId: uint32 }
    /// `window/testing`: no real surface.
    Headless
}

/// Anything `gpu` can draw into. `window.Window` implements it, and so can
/// a window from another toolkit.
///
/// `gpu.Surface.new(&win)` borrows the window, so a surface can't outlive
/// the handles it was made from.
public trait NativeWindow {
    func windowHandle(&self) -> WindowHandle
    func displayHandle(&self) -> DisplayHandle
}
