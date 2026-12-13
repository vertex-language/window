// The Windows backend, over `windows/user`.
//
// The main thread's executor parks in the message queue: `WinLoop.park`
// waits in `MsgWaitForMultipleObjectsEx` and dispatches what is queued, so
// window messages and main tasks share the thread. `WinLoop.wake` (any
// thread) posts a message to a message-only window, whose procedure runs
// `task.drainMain()`: that ends `park` and keeps tasks running inside the
// loops Windows runs on its own (live resize and move, menus, message boxes
// and file dialogs).
//
// Each window is a plain top-level window of the `VertexWindow` class, made
// per-monitor DPI aware (v2); `wndProc` turns its messages into `Event`s.
// Positions and sizes are logical: pixels over the window's DPI / 96.
//
// Not yet: input methods (TSF), dropped files, window icons, exclusive
// fullscreen (it is borderless at the current mode), and frame pacing from
// DWM or DXGI (frames are timed by the monitor's refresh rate).

package window

@cfg(target_os = "windows")
import { Rc } from "rc"
@cfg(target_os = "windows")
import { RefCell, Cell } from "cell"
@cfg(target_os = "windows")
import { Deque } from "collections"
@cfg(target_os = "windows")
import { nullMut, null } from "ptr"
@cfg(target_os = "windows")
import { sizeOf } from "mem"
@cfg(target_os = "windows")
import { AtomicBool, AtomicUint64, Ordering } from "sync/atomic"
@cfg(target_os = "windows")
import { Poll, Context, Waker } from "task"
@cfg(target_os = "windows")
import { pollFn } from "future"
@cfg(target_os = "windows")
import { Result as CoreResult } from "result"
@cfg(target_os = "windows")
import { Instant, Duration } from "time"
@cfg(target_os = "windows")
import "task"
@cfg(target_os = "windows")
import "time"
@cfg(target_os = "windows")
import "thread"
@cfg(target_os = "windows")
import {
    HWND, HINSTANCE, HANDLE, HMONITOR, WPARAM, LPARAM, LRESULT, POINT, RECT,
    loword, hiword, xFromLparam, yFromLparam, toWide, fromWide, fromWidePtr,
    Error as WinError,
} from "windows/foundation"
@cfg(target_os = "windows")
import { currentModule, INFINITE } from "windows/system"
@cfg(target_os = "windows")
import {
    WNDCLASSEXW, RegisterClassExW, DefWindowProcW, CS_HREDRAW, CS_VREDRAW,
    CreateWindowExW, DestroyWindow, ShowWindow, IsWindowVisible, IsIconic, IsZoomed,
    GetWindowRect, GetClientRect, SetWindowPos, GetWindowLongPtrW, SetWindowLongPtrW,
    ClientToScreen, ScreenToClient, SetForegroundWindow, GetForegroundWindow, SetFocus,
    setWindowText, windowText,
    WS_OVERLAPPED, WS_POPUP, WS_CAPTION, WS_SYSMENU, WS_THICKFRAME, WS_MINIMIZEBOX,
    WS_MAXIMIZEBOX, WS_CLIPCHILDREN, WS_CLIPSIBLINGS, WS_VISIBLE, WS_MINIMIZE, WS_MAXIMIZE,
    WS_EX_APPWINDOW, HWND_MESSAGE, HWND_TOP, SW_HIDE, SW_SHOW, SW_SHOWMAXIMIZED,
    SW_MINIMIZE, SW_RESTORE, SWP_NOSIZE, SWP_NOMOVE, SWP_NOZORDER, SWP_NOACTIVATE,
    SWP_FRAMECHANGED, SWP_NOOWNERZORDER, GWL_STYLE, GWL_EXSTYLE, MINMAXINFO,
    MSG, PeekMessageW, TranslateMessage, DispatchMessageW, PostMessageW,
    MsgWaitForMultipleObjectsEx, PM_REMOVE, QS_ALLINPUT, MWMO_INPUTAVAILABLE,
    WM_APP, WM_CLOSE, WM_DESTROY, WM_SIZE, WM_MOVE, WM_SETFOCUS, WM_KILLFOCUS, WM_PAINT,
    WM_ERASEBKGND, WM_SETTINGCHANGE, WM_DISPLAYCHANGE, WM_SETCURSOR, WM_GETMINMAXINFO,
    WM_DPICHANGED, WM_KEYDOWN, WM_KEYUP, WM_SYSKEYDOWN, WM_SYSKEYUP, WM_CHAR, WM_SYSCHAR,
    WM_MOUSEMOVE, WM_MOUSELEAVE, WM_LBUTTONDOWN, WM_LBUTTONUP, WM_RBUTTONDOWN, WM_RBUTTONUP,
    WM_MBUTTONDOWN, WM_MBUTTONUP, WM_XBUTTONDOWN, WM_XBUTTONUP, WM_MOUSEWHEEL, WM_MOUSEHWHEEL,
    WM_CAPTURECHANGED, WM_INPUT, SIZE_MINIMIZED, HTCLIENT,
    GetKeyState, MapVirtualKeyW, SetCapture, ReleaseCapture, TrackMouseEvent, TRACKMOUSEEVENT,
    GetCursorPos, SetCursorPos, ClipCursor, RegisterRawInputDevices, RAWINPUTDEVICE,
    GetRawInputData, RAWINPUT, RAWINPUTHEADER,
    VK_SHIFT, VK_CONTROL, VK_MENU, VK_LWIN, VK_RWIN, MAPVK_VK_TO_VSC, MAPVK_VK_TO_CHAR,
    XBUTTON1, WHEEL_DELTA, TME_LEAVE, HID_USAGE_PAGE_GENERIC, HID_USAGE_GENERIC_MOUSE,
    RIDEV_REMOVE, RID_INPUT, RIM_TYPEMOUSE, MOUSE_MOVE_ABSOLUTE,
    SetCursor, systemCursor, IDC_ARROW, IDC_HAND, IDC_IBEAM, IDC_CROSS, IDC_SIZEALL, IDC_NO,
    IDC_WAIT, IDC_APPSTARTING, IDC_HELP, IDC_SIZENS, IDC_SIZEWE, IDC_SIZENESW, IDC_SIZENWSE,
    MonitorFromWindow, MONITOR_DEFAULTTONEAREST, monitors as monitorHandles, monitorInfo,
    currentDisplayMode,
    SetProcessDpiAwarenessContext, DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2, GetDpiForWindow,
    AdjustWindowRectExForDpi, monitorDpi, scaleFactor as dpiScale,
    readClipboardText, writeClipboardText, OpenClipboard, EmptyClipboard, CloseClipboard,
    messageBox, MB_OK, MB_OKCANCEL, MB_YESNO, MB_YESNOCANCEL, MB_ICONINFORMATION,
    MB_ICONWARNING, MB_ICONERROR, MB_SETFOREGROUND, IDOK, IDYES, IDNO, IDCANCEL,
} from "windows/user"
@cfg(target_os = "windows")
import { ValidateRect } from "windows/gdi"
@cfg(target_os = "windows")
import { setDarkMode } from "windows/dwm"
@cfg(target_os = "windows")
import { appsUseDarkTheme } from "windows/registry"
@cfg(target_os = "windows")
import { Apartment, ComPtr } from "windows/com"
@cfg(target_os = "windows")
import {
    FileDialog, IFileDialog, IFileOpenDialog, IFileSaveDialog, IShellItem, IShellItemArray,
    FOS_FORCEFILESYSTEM, FOS_ALLOWMULTISELECT, FOS_PICKFOLDERS, FOS_OVERWRITEPROMPT,
} from "windows/shell"
@cfg(target_os = "windows")
import { WindowHandle, DisplayHandle } from "./raw"

// ---------------------------------------------------------------------------
// The main-thread loop host
// ---------------------------------------------------------------------------

/// Posted to the wake window by `WinLoop.wake`.
@cfg(target_os = "windows")
const WM_VERTEX_WAKE: uint32 = WM_APP + 0x5654

/// The `task.MainLoop` the message queue drives. Its fields are what `wake`
/// needs from any thread; everything else lives in `WinPlatform`.
@cfg(target_os = "windows")
struct WinLoop {
    /// A wake is already on its way to the main thread.
    pending: AtomicBool
    /// The wake window's handle; 0 before startup.
    target: AtomicUint64
}

@cfg(target_os = "windows")
static WIN_LOOP: WinLoop = WinLoop {
    pending: AtomicBool.new(false),
    target: AtomicUint64.new(0),
}

@cfg(target_os = "windows")
implement task.MainLoop for WinLoop {
    func park(&self, deadline: Option<Instant>) {
        let p = match platform() {
            Some(p) => p
            None => return
        }
        // Dialogs run here, inside `park`, so `task.drainMain` keeps tasks
        // running while they are up.
        if p.runPendingDialogs() {
            return
        }
        let timeout = match deadline {
            Some(t) => {
                let now = Instant.now()
                if t <= now { 0 } else { millisUntil(t.durationSince(now)) }
            }
            None => INFINITE
        }
        if timeout != 0 {
            let _ = unsafe { MsgWaitForMultipleObjectsEx(0, null<HANDLE>(), timeout, QS_ALLINPUT, MWMO_INPUTAVAILABLE) }
        }
        // Dispatch what is queued without waiting.
        var msg = MSG.default()
        var n: uint = 0
        while n < 64 {
            let got = unsafe { PeekMessageW(&mut msg as *mut MSG, 0, 0, 0, PM_REMOVE) }
            if got == 0 {
                break
            }
            unsafe {
                let _ = TranslateMessage(&msg as *const MSG)
                let _ = DispatchMessageW(&msg as *const MSG)
            }
            n += 1
        }
    }

    func wake(&self) {
        if self.pending.swap(true, Ordering.AcqRel) {
            return
        }
        let target = self.target.load(Ordering.Acquire)
        if target == 0 {
            self.pending.store(false, Ordering.Release)
            return
        }
        let _ = unsafe { PostMessageW(target as HWND, WM_VERTEX_WAKE, 0, 0) }
    }
}

@cfg(target_os = "windows")
unsafe implement Sync for WinLoop {}

/// Whole milliseconds until `d` has passed, rounded up so `park` doesn't
/// return just before its deadline.
@cfg(target_os = "windows")
func millisUntil(d: Duration) -> uint32 {
    let ms = d.asSecsF64() * 1000.0
    if ms >= 4294967294.0 {
        return INFINITE - 1
    }
    let whole = ms as uint32
    if (whole as float64) < ms { whole + 1 } else { whole }
}

/// The wake window's procedure, on the main thread.
@cfg(target_os = "windows")
extern "C" func wakeProc(hwnd: HWND, msg: uint32, wParam: WPARAM, lParam: LPARAM) -> LRESULT {
    if msg == WM_VERTEX_WAKE {
        WIN_LOOP.pending.store(false, Ordering.Release)
        // Inside `park` this runs the ready tasks; inside a loop of Windows'
        // own it is the only way they run.
        task.drainMain()
        return 0
    }
    unsafe { DefWindowProcW(hwnd, msg, wParam, lParam) }
}

// ---------------------------------------------------------------------------
// Platform state (main thread)
// ---------------------------------------------------------------------------

@cfg(target_os = "windows")
struct WinPlatform {
    instance: HINSTANCE
    /// `VertexWindow`, nul-terminated, kept for `CreateWindowExW`.
    className: Vec<uint16>
    wakeWindow: HWND
    windows: RefCell<Vec<Entry>>
    dialogs: RefCell<Deque<PendingDialog>>
    /// The system theme last reported, so it's broadcast once per change.
    theme: Cell<Theme>
}

/// A window `wndProc` can find by its handle.
@cfg(target_os = "windows")
struct Entry {
    id: WindowId
    hwnd: HWND
    shared: Rc<Shared>
    state: Rc<WinWindow>
}

/// The `WinPlatform`, as a leaked `Box` pointer; 0 before startup.
@cfg(target_os = "windows")
@threadLocal
static var PLATFORM: uint = 0

@cfg(target_os = "windows")
func platform() -> Option<&static WinPlatform> {
    let p = unsafe { PLATFORM }
    if p == 0 { None } else { Some(unsafe { &*(p as *const WinPlatform) }) }
}

/// Starts once: DPI awareness, the window classes, the wake window and the
/// `task.MainLoop` host.
@cfg(target_os = "windows")
func ensureStarted() -> Result<&static WinPlatform> {
    match platform() {
        Some(p) => return Ok(p)
        None => {}
    }
    if !thread.isMain() {
        return Err(Error.new(ErrorKind.NotOnMainThread, "the window backend can only start on the main thread"))
    }
    // Fails if the manifest or an earlier call already chose; either is fine.
    let _ = unsafe { SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2) }
    let instance = currentModule()

    let className = toWide("VertexWindow")
    var wc = WNDCLASSEXW.new(wndProc, instance, className.asPtr())
    wc.style = CS_HREDRAW | CS_VREDRAW
    if (unsafe { RegisterClassExW(&wc as *const WNDCLASSEXW) }) == 0 {
        return Err(lastOsError("RegisterClassExW"))
    }
    let wakeName = toWide("VertexWake")
    let wakeClass = WNDCLASSEXW.new(wakeProc, instance, wakeName.asPtr())
    if (unsafe { RegisterClassExW(&wakeClass as *const WNDCLASSEXW) }) == 0 {
        return Err(lastOsError("RegisterClassExW"))
    }
    let wakeWindow = unsafe {
        CreateWindowExW(0, wakeName.asPtr(), null<uint16>(), 0, 0, 0, 0, 0, HWND_MESSAGE, 0, instance, nullMut<c_void>())
    }
    if wakeWindow == 0 {
        return Err(lastOsError("CreateWindowExW"))
    }
    WIN_LOOP.target.store(wakeWindow as uint64, Ordering.Release)

    let p = Box.new(WinPlatform {
        instance,
        className,
        wakeWindow,
        windows: RefCell.new(Vec.new()),
        dialogs: RefCell.new(Deque.new()),
        theme: Cell.new(platformTheme()),
    })
    unsafe { PLATFORM = Box.intoRaw(p) as uint }
    match task.setMainLoop(&WIN_LOOP) {
        Ok(_) => {}
        Err(_) => return Err(Error.new(ErrorKind.Unsupported, "another main loop already owns the main thread"))
    }
    Ok(platform().unwrap())
}

@cfg(target_os = "windows")
implement WinPlatform {
    func find(&self, hwnd: HWND) -> Option<(Rc<Shared>, Rc<WinWindow>)> {
        for e in self.windows.borrow().iter() {
            if e.hwnd == hwnd {
                return Some((e.shared.clone(), e.state.clone()))
            }
        }
        None
    }

    func hwndFor(&self, id: WindowId) -> HWND {
        for e in self.windows.borrow().iter() {
            if e.id == id {
                return e.hwnd
            }
        }
        0
    }

    func ownerOf(&self, parent: Option<WindowId>) -> HWND {
        match parent {
            Some(id) => self.hwndFor(id)
            None => 0
        }
    }

    func unregister(&self, id: WindowId) {
        self.windows.borrowMut().retain(func(e: &Entry) -> bool { e.id != id })
    }

    /// Runs queued dialogs; true if any ran.
    func runPendingDialogs(&self) -> bool {
        var ran = false
        loop {
            let next = self.dialogs.borrowMut().popFront()
            match next {
                Some(d) => {
                    let answer = match &d.request {
                        DialogRequest.Alert(a) => Ok(DialogAnswer.Button(runAlert(a, self.ownerOf(a.parent))))
                        DialogRequest.File(f) => match runFileDialog(f, self.ownerOf(f.parent)) {
                            Ok(paths) => Ok(DialogAnswer.Paths(paths))
                            Err(e) => Err(winError("the file dialog failed", e))
                        }
                    }
                    d.slot.finish(answer)
                    ran = true
                }
                None => break
            }
        }
        ran
    }

    /// The system theme changed: tell every subscriber, once.
    func systemThemeChanged(&self) {
        let theme = platformTheme()
        if theme != self.theme.get() {
            self.theme.set(theme)
            let _ = broadcast(SystemEvent.ThemeChanged(theme))
        }
    }
}

@cfg(target_os = "windows")
func platformStart() {
    let _ = ensureStarted()
}

@cfg(target_os = "windows")
func lastOsError(what: &string) -> Error {
    winError(what, WinError.lastError())
}

@cfg(target_os = "windows")
func winError(what: &string, e: WinError) -> Error {
    Error.new(ErrorKind.Os, &format("{}: {}", what, e.message()))
}

// ---------------------------------------------------------------------------
// Window messages
// ---------------------------------------------------------------------------

@cfg(target_os = "windows")
extern "C" func wndProc(hwnd: HWND, msg: uint32, wParam: WPARAM, lParam: LPARAM) -> LRESULT {
    let found = match platform() {
        Some(p) => p.find(hwnd)
        None => None
    }
    match found {
        Some((shared, state)) => match handle(&shared, &state, msg, wParam, lParam) {
            Some(result) => return result
            None => {}
        }
        None => {}
    }
    unsafe { DefWindowProcW(hwnd, msg, wParam, lParam) }
}

/// One message for a window; `None` passes it on to `DefWindowProcW`.
@cfg(target_os = "windows")
func handle(shared: &Rc<Shared>, state: &Rc<WinWindow>, msg: uint32, wParam: WPARAM, lParam: LPARAM) -> Option<LRESULT> {
    // Size limits and DPI changes apply while `platformOpen` places the
    // window; events start once it has.
    if msg == WM_GETMINMAXINFO {
        state.limitSize(lParam as *mut MINMAXINFO)
        return Some(0)
    }
    if msg == WM_DPICHANGED {
        state.dpiChanged(shared, loword(wParam) as uint32, lParam as *const RECT)
        return Some(0)
    }
    if !state.ready.get() {
        return None
    }
    if msg == WM_CLOSE {
        // The window closes when the program drops it.
        shared.push(Event.CloseRequested)
        return Some(0)
    }
    if msg == WM_DESTROY {
        if !state.closing.get() {
            shared.markClosed()
        }
        return None
    }
    if msg == WM_SIZE {
        if wParam == SIZE_MINIMIZED {
            if !state.minimized.get() {
                state.minimized.set(true)
                shared.push(Event.Occluded(true))
            }
            return Some(0)
        }
        if state.minimized.get() {
            state.minimized.set(false)
            shared.push(Event.Occluded(false))
        }
        state.reportSize(shared)
        state.applyGrab()
        return Some(0)
    }
    if msg == WM_MOVE {
        match state.position() {
            Some(p) => shared.push(Event.Moved(p))
            None => {}
        }
        state.applyGrab()
        return Some(0)
    }
    if msg == WM_SETFOCUS {
        shared.push(Event.Focused(true))
        state.syncModifiers(shared)
        state.applyGrab()
        return Some(0)
    }
    if msg == WM_KILLFOCUS {
        shared.push(Event.Focused(false))
        if !state.modifiers.get().isEmpty() {
            state.modifiers.set(Modifiers.NONE)
            shared.push(Event.ModifiersChanged(Modifiers.NONE))
        }
        let _ = unsafe { ClipCursor(null<RECT>()) }
        return Some(0)
    }
    if msg == WM_PAINT {
        let _ = unsafe { ValidateRect(state.hwnd, null<RECT>()) }
        shared.push(Event.RedrawRequested)
        return Some(0)
    }
    if msg == WM_ERASEBKGND {
        // The program draws every pixel; erasing first only flickers.
        return Some(1)
    }
    if msg == WM_SETTINGCHANGE {
        let name = unsafe { fromWidePtr(lParam as *const uint16) }
        if name == String.from("ImmersiveColorSet") {
            state.themeMayHaveChanged(shared)
            match platform() {
                Some(p) => p.systemThemeChanged()
                None => {}
            }
        }
        return None
    }
    if msg == WM_DISPLAYCHANGE {
        let _ = broadcast(SystemEvent.MonitorsChanged)
        return None
    }
    if msg == WM_SETCURSOR {
        if loword(lParam as uint) as LRESULT == HTCLIENT {
            state.applyCursor()
            return Some(1)
        }
        return None
    }

    // Keyboard
    if msg == WM_KEYDOWN || msg == WM_SYSKEYDOWN || msg == WM_KEYUP || msg == WM_SYSKEYUP {
        let down = msg == WM_KEYDOWN || msg == WM_SYSKEYDOWN
        let ev = keyEvent(state.hwnd, wParam, lParam, down)
        state.syncModifiers(shared)
        shared.push(if down { Event.KeyDown(ev) } else { Event.KeyUp(ev) })
        // System keys go on, so Alt+F4 and Alt+Space still work.
        return if msg == WM_SYSKEYDOWN || msg == WM_SYSKEYUP { None } else { Some(0) }
    }
    if msg == WM_CHAR {
        // Text arrives with its key, in `KeyDown`.
        return Some(0)
    }
    if msg == WM_SYSCHAR {
        // Alt+Space opens the window menu; other Alt+letters would beep.
        return if wParam == 0x20 { None } else { Some(0) }
    }

    // Pointer
    if msg == WM_MOUSEMOVE {
        let (x, y) = (xFromLparam(lParam), yFromLparam(lParam))
        if !state.tracking.get() {
            var track = TRACKMOUSEEVENT {
                cbSize: sizeOf<TRACKMOUSEEVENT>() as uint32,
                dwFlags: TME_LEAVE,
                hwndTrack: state.hwnd,
                dwHoverTime: 0,
            }
            let _ = unsafe { TrackMouseEvent(&mut track as *mut TRACKMOUSEEVENT) }
            state.tracking.set(true)
            shared.push(Event.PointerEntered(state.pointerAt(x, y, None)))
        }
        if state.grab.get() != CursorGrab.Locked {
            shared.push(Event.PointerMoved(state.pointerAt(x, y, None)))
        }
        return Some(0)
    }
    if msg == WM_MOUSELEAVE {
        state.tracking.set(false)
        let (x, y) = state.cursorInClient()
        shared.push(Event.PointerLeft(state.pointerAt(x, y, None)))
        return Some(0)
    }
    match buttonFor(msg, wParam) {
        Some((button, down)) => {
            let (x, y) = (xFromLparam(lParam), yFromLparam(lParam))
            let bit = buttonBit(button)
            if down {
                if state.buttons.get() == 0 {
                    let _ = unsafe { SetCapture(state.hwnd) }
                }
                state.buttons.set(state.buttons.get() | bit)
                shared.push(Event.PointerDown(state.pointerAt(x, y, Some(button))))
            } else {
                state.buttons.set(state.buttons.get() & !bit)
                if state.buttons.get() == 0 {
                    let _ = unsafe { ReleaseCapture() }
                }
                shared.push(Event.PointerUp(state.pointerAt(x, y, Some(button))))
            }
            // X buttons say they were handled by returning TRUE.
            return Some(if msg == WM_XBUTTONDOWN || msg == WM_XBUTTONUP { 1 } else { 0 })
        }
        None => {}
    }
    if msg == WM_CAPTURECHANGED {
        state.buttons.set(0)
        return Some(0)
    }
    if msg == WM_MOUSEWHEEL || msg == WM_MOUSEHWHEEL {
        // The position is on the screen; the delta is in 120ths of a notch.
        var pt = POINT { x: xFromLparam(lParam), y: yFromLparam(lParam) }
        let _ = unsafe { ScreenToClient(state.hwnd, &mut pt as *mut POINT) }
        let notches = (hiword(wParam) as int16) as float64 / WHEEL_DELTA as float64
        // W3C signs: positive y scrolls down, positive x right. A wheel turned
        // away from the person is positive on Windows.
        let delta = if msg == WM_MOUSEWHEEL {
            ScrollDelta.Lines(0.0, 0.0 - notches)
        } else {
            ScrollDelta.Lines(notches, 0.0)
        }
        let p = state.pointerAt(pt.x, pt.y, None)
        shared.push(Event.Scroll(ScrollEvent { delta, phase: ScrollPhase.Moved, position: p.position, modifiers: p.modifiers }))
        return Some(0)
    }
    if msg == WM_INPUT {
        if state.grab.get() == CursorGrab.Locked {
            match rawMouseDelta(lParam) {
                Some((dx, dy)) => shared.push(Event.MouseMotion(dx, dy))
                None => {}
            }
        }
        // `DefWindowProcW` cleans up after `WM_INPUT`.
        return None
    }
    None
}

/// The button a mouse message is about, and whether it went down.
@cfg(target_os = "windows")
func buttonFor(msg: uint32, wParam: WPARAM) -> Option<(MouseButton, bool)> {
    if msg == WM_LBUTTONDOWN { return Some((MouseButton.Left, true)) }
    if msg == WM_LBUTTONUP { return Some((MouseButton.Left, false)) }
    if msg == WM_RBUTTONDOWN { return Some((MouseButton.Right, true)) }
    if msg == WM_RBUTTONUP { return Some((MouseButton.Right, false)) }
    if msg == WM_MBUTTONDOWN { return Some((MouseButton.Middle, true)) }
    if msg == WM_MBUTTONUP { return Some((MouseButton.Middle, false)) }
    if msg == WM_XBUTTONDOWN || msg == WM_XBUTTONUP {
        let which = if hiword(wParam) == XBUTTON1 { MouseButton.Back } else { MouseButton.Forward }
        return Some((which, msg == WM_XBUTTONDOWN))
    }
    None
}

@cfg(target_os = "windows")
func buttonBit(b: MouseButton) -> uint32 {
    match b {
        MouseButton.Left => 1
        MouseButton.Right => 2
        MouseButton.Middle => 4
        MouseButton.Back => 8
        MouseButton.Forward => 16
        MouseButton.Other(_) => 32
    }
}

/// A relative mouse motion from a `WM_INPUT` message.
@cfg(target_os = "windows")
func rawMouseDelta(lParam: LPARAM) -> Option<(float64, float64)> {
    var raw = RAWINPUT.default()
    var size = sizeOf<RAWINPUT>() as uint32
    let got = unsafe {
        GetRawInputData(
            lParam as HANDLE,
            RID_INPUT,
            &mut raw as *mut RAWINPUT as *mut c_void,
            &mut size as *mut uint32,
            sizeOf<RAWINPUTHEADER>() as uint32,
        )
    }
    if got == 0xFFFF_FFFF || raw.header.dwType != RIM_TYPEMOUSE {
        return None
    }
    if (raw.mouse.usFlags & MOUSE_MOVE_ABSOLUTE) != 0 {
        return None
    }
    Some((raw.mouse.lLastX as float64, raw.mouse.lLastY as float64))
}

// ---------------------------------------------------------------------------
// Keys
// ---------------------------------------------------------------------------

@cfg(target_os = "windows")
func currentModifiers() -> Modifiers {
    var m = Modifiers.NONE
    if keyHeld(VK_SHIFT) { m = m.union(Modifiers.SHIFT) }
    if keyHeld(VK_CONTROL) { m = m.union(Modifiers.CONTROL) }
    if keyHeld(VK_MENU) { m = m.union(Modifiers.ALT) }
    if keyHeld(VK_LWIN) || keyHeld(VK_RWIN) { m = m.union(Modifiers.SUPER) }
    m
}

/// Down as of the message being handled.
@cfg(target_os = "windows")
func keyHeld(vk: uint32) -> bool {
    let state = unsafe { GetKeyState(vk as int32) }
    state < 0
}

@cfg(target_os = "windows")
func keyEvent(hwnd: HWND, wParam: WPARAM, lParam: LPARAM, down: bool) -> KeyEvent {
    let bits = lParam as uint
    let vk = (wParam & 0xFF) as uint32
    var scan = ((bits >> 16) & 0xFF) as uint32
    if scan == 0 {
        scan = unsafe { MapVirtualKeyW(vk, MAPVK_VK_TO_VSC) }
    }
    if ((bits >> 24) & 1) != 0 {
        scan = scan | 0xE000
    }
    let code = keyCodeFor(scan)
    // `TranslateMessage` queued this key's characters just behind it.
    let text = if down { charactersAfter(hwnd) } else { None }
    let key = match namedFor(code) {
        Some(n) => Key.Named(n)
        None => match &text {
            Some(t) => Key.Character(t.clone())
            None => keyForVirtualKey(vk)
        }
    }
    KeyEvent {
        key,
        code,
        location: locationFor(code),
        text,
        repeat: down && ((bits >> 30) & 1) != 0,
        modifiers: currentModifiers(),
    }
}

/// Takes the `WM_CHAR`s queued for `hwnd`: the text of the key just pressed.
@cfg(target_os = "windows")
func charactersAfter(hwnd: HWND) -> Option<string> {
    var units: Vec<uint16> = Vec.new()
    var msg = MSG.default()
    loop {
        let got = unsafe { PeekMessageW(&mut msg as *mut MSG, hwnd, WM_CHAR, WM_CHAR, PM_REMOVE) }
        if got == 0 {
            break
        }
        units.push(msg.wParam as uint16)
    }
    if units.isEmpty() {
        return None
    }
    let s = fromWide(units.asSlice())
    if isPrintable(&s) { Some(s) } else { None }
}

/// The character a key types without modifiers, from the keyboard layout.
@cfg(target_os = "windows")
func keyForVirtualKey(vk: uint32) -> Key {
    // The high bit marks a dead key.
    let c = unsafe { MapVirtualKeyW(vk, MAPVK_VK_TO_CHAR) } & 0x7FFF_FFFF
    match char.fromU32(c) {
        Some(ch) => {
            var s = String.new()
            s.push(ch.toAsciiLowercase())
            if isPrintable(&s) { Key.Character(s) } else { Key.Unidentified }
        }
        None => Key.Unidentified
    }
}

/// PC/AT scan codes (set 1, with 0xE000 for the extended keys) to W3C codes:
/// the physical key, whatever the layout.
@cfg(target_os = "windows")
func keyCodeFor(scan: uint32) -> KeyCode {
    match scan {
        0x01 => KeyCode.Escape
        0x02 => KeyCode.Digit1
        0x03 => KeyCode.Digit2
        0x04 => KeyCode.Digit3
        0x05 => KeyCode.Digit4
        0x06 => KeyCode.Digit5
        0x07 => KeyCode.Digit6
        0x08 => KeyCode.Digit7
        0x09 => KeyCode.Digit8
        0x0A => KeyCode.Digit9
        0x0B => KeyCode.Digit0
        0x0C => KeyCode.Minus
        0x0D => KeyCode.Equal
        0x0E => KeyCode.Backspace
        0x0F => KeyCode.Tab
        0x10 => KeyCode.KeyQ
        0x11 => KeyCode.KeyW
        0x12 => KeyCode.KeyE
        0x13 => KeyCode.KeyR
        0x14 => KeyCode.KeyT
        0x15 => KeyCode.KeyY
        0x16 => KeyCode.KeyU
        0x17 => KeyCode.KeyI
        0x18 => KeyCode.KeyO
        0x19 => KeyCode.KeyP
        0x1A => KeyCode.BracketLeft
        0x1B => KeyCode.BracketRight
        0x1C => KeyCode.Enter
        0x1D => KeyCode.ControlLeft
        0x1E => KeyCode.KeyA
        0x1F => KeyCode.KeyS
        0x20 => KeyCode.KeyD
        0x21 => KeyCode.KeyF
        0x22 => KeyCode.KeyG
        0x23 => KeyCode.KeyH
        0x24 => KeyCode.KeyJ
        0x25 => KeyCode.KeyK
        0x26 => KeyCode.KeyL
        0x27 => KeyCode.Semicolon
        0x28 => KeyCode.Quote
        0x29 => KeyCode.Backquote
        0x2A => KeyCode.ShiftLeft
        0x2B => KeyCode.Backslash
        0x2C => KeyCode.KeyZ
        0x2D => KeyCode.KeyX
        0x2E => KeyCode.KeyC
        0x2F => KeyCode.KeyV
        0x30 => KeyCode.KeyB
        0x31 => KeyCode.KeyN
        0x32 => KeyCode.KeyM
        0x33 => KeyCode.Comma
        0x34 => KeyCode.Period
        0x35 => KeyCode.Slash
        0x36 => KeyCode.ShiftRight
        0x37 => KeyCode.NumpadMultiply
        0x38 => KeyCode.AltLeft
        0x39 => KeyCode.Space
        0x3A => KeyCode.CapsLock
        0x3B => KeyCode.F1
        0x3C => KeyCode.F2
        0x3D => KeyCode.F3
        0x3E => KeyCode.F4
        0x3F => KeyCode.F5
        0x40 => KeyCode.F6
        0x41 => KeyCode.F7
        0x42 => KeyCode.F8
        0x43 => KeyCode.F9
        0x44 => KeyCode.F10
        0x47 => KeyCode.Numpad7
        0x48 => KeyCode.Numpad8
        0x49 => KeyCode.Numpad9
        0x4A => KeyCode.NumpadSubtract
        0x4B => KeyCode.Numpad4
        0x4C => KeyCode.Numpad5
        0x4D => KeyCode.Numpad6
        0x4E => KeyCode.NumpadAdd
        0x4F => KeyCode.Numpad1
        0x50 => KeyCode.Numpad2
        0x51 => KeyCode.Numpad3
        0x52 => KeyCode.Numpad0
        0x53 => KeyCode.NumpadDecimal
        0x56 => KeyCode.IntlBackslash
        0x57 => KeyCode.F11
        0x58 => KeyCode.F12
        0x59 => KeyCode.NumpadEqual
        0x64 => KeyCode.F13
        0x65 => KeyCode.F14
        0x66 => KeyCode.F15
        0x67 => KeyCode.F16
        0x68 => KeyCode.F17
        0x69 => KeyCode.F18
        0x6A => KeyCode.F19
        0x6B => KeyCode.F20
        0xE01C => KeyCode.NumpadEnter
        0xE01D => KeyCode.ControlRight
        0xE035 => KeyCode.NumpadDivide
        0xE038 => KeyCode.AltRight
        // Num Lock is reported extended; Pause (0x45) is not.
        0xE045 => KeyCode.NumLock
        0xE047 => KeyCode.Home
        0xE048 => KeyCode.ArrowUp
        0xE049 => KeyCode.PageUp
        0xE04B => KeyCode.ArrowLeft
        0xE04D => KeyCode.ArrowRight
        0xE04F => KeyCode.End
        0xE050 => KeyCode.ArrowDown
        0xE051 => KeyCode.PageDown
        0xE052 => KeyCode.Insert
        0xE053 => KeyCode.Delete
        0xE05B => KeyCode.SuperLeft
        0xE05C => KeyCode.SuperRight
        0xE05D => KeyCode.ContextMenu
        other => KeyCode.Unidentified(other)
    }
}

// ---------------------------------------------------------------------------
// One window
// ---------------------------------------------------------------------------

/// The window's style and placement before it went fullscreen.
@cfg(target_os = "windows")
@derive(Clone, Copy)
struct Restore {
    style: int
    exStyle: int
    rect: RECT
    maximized: bool
}

/// One window's handle and the state its messages track.
@cfg(target_os = "windows")
struct WinWindow {
    hwnd: HWND
    instance: HINSTANCE
    /// Placed by `platformOpen`: messages turn into events from then on.
    ready: Cell<bool>
    scale: Cell<float64>
    lastSize: Cell<PhysicalSize>
    minSize: Cell<Option<LogicalSize>>
    maxSize: Cell<Option<LogicalSize>>
    resizable: Cell<bool>
    decorations: Cell<bool>
    /// Maximize when next shown: a hidden window can't be maximized.
    maximizeWhenShown: Cell<bool>
    minimized: Cell<bool>
    fullscreen: RefCell<Option<Fullscreen>>
    restore: Cell<Option<Restore>>
    buttons: Cell<uint32>
    /// The pointer is inside, and `WM_MOUSELEAVE` will say when it leaves.
    tracking: Cell<bool>
    modifiers: Cell<Modifiers>
    cursor: Cell<Cursor>
    grab: Cell<CursorGrab>
    /// Set by `setTheme`; `None` follows the system.
    themeOverride: Cell<Option<Theme>>
    theme: Cell<Theme>
    imeAllowed: Cell<bool>
    frameTimer: Cell<bool>
    closing: Cell<bool>
}

@cfg(target_os = "windows")
implement WinWindow {
    func dpi(&self) -> uint32 {
        let d = unsafe { GetDpiForWindow(self.hwnd) }
        if d == 0 { 96 } else { d }
    }

    func clientRect(&self) -> RECT {
        var r = RECT.default()
        let _ = unsafe { GetClientRect(self.hwnd, &mut r as *mut RECT) }
        r
    }

    func surfaceSize(&self) -> PhysicalSize {
        let r = self.clientRect()
        PhysicalSize.new(atLeastZero(r.width()), atLeastZero(r.height()))
    }

    func size(&self) -> LogicalSize { self.surfaceSize().toLogical(self.scale.get()) }

    func position(&self) -> Option<LogicalPosition> {
        var r = RECT.default()
        if (unsafe { GetWindowRect(self.hwnd, &mut r as *mut RECT) }) == 0 {
            return None
        }
        Some(PhysicalPosition.new(r.left, r.top).toLogical(self.scale.get()))
    }

    func style(&self) -> uint32 { (unsafe { GetWindowLongPtrW(self.hwnd, GWL_STYLE) }) as uint32 }

    func exStyle(&self) -> uint32 { (unsafe { GetWindowLongPtrW(self.hwnd, GWL_EXSTYLE) }) as uint32 }

    /// The outer size of a window whose content is `size`, in pixels.
    func outerSize(&self, size: LogicalSize) -> (int32, int32) {
        let dpi = self.dpi()
        let s = dpiScale(dpi)
        var r = RECT { left: 0, top: 0, right: toPixels(size.width * s), bottom: toPixels(size.height * s) }
        let _ = unsafe { AdjustWindowRectExForDpi(&mut r as *mut RECT, self.style(), 0, self.exStyle(), dpi) }
        (r.width(), r.height())
    }

    /// Pushes `Resized` (and `RedrawRequested`) if the content size changed.
    func reportSize(&self, shared: &Rc<Shared>) {
        let size = self.surfaceSize()
        if size == self.lastSize.get() || size.isEmpty() {
            return
        }
        self.lastSize.set(size)
        shared.push(Event.Resized(size))
        shared.push(Event.RedrawRequested)
        // During a live resize Windows is in its own loop and wants the new
        // frame drawn before this returns: run the waiting task now.
        task.drainMain()
    }

    func limitSize(&self, info: *mut MINMAXINFO) {
        match self.minSize.get() {
            Some(s) => {
                let (w, h) = self.outerSize(s)
                unsafe {
                    (*info).ptMinTrackSize.x = w
                    (*info).ptMinTrackSize.y = h
                }
            }
            None => {}
        }
        match self.maxSize.get() {
            Some(s) => {
                let (w, h) = self.outerSize(s)
                unsafe {
                    (*info).ptMaxTrackSize.x = w
                    (*info).ptMaxTrackSize.y = h
                }
            }
            None => {}
        }
    }

    /// The window moved to a monitor of another DPI: take the rectangle
    /// Windows suggests, which keeps the logical size.
    func dpiChanged(&self, shared: &Rc<Shared>, dpi: uint32, suggested: *const RECT) {
        let scale = dpiScale(dpi)
        let changed = scale != self.scale.get()
        self.scale.set(scale)
        if changed && self.ready.get() {
            shared.push(Event.ScaleFactorChanged(scale))
        }
        let r = unsafe { *suggested }
        let _ = unsafe {
            SetWindowPos(self.hwnd, 0, r.left, r.top, r.width(), r.height(), SWP_NOZORDER | SWP_NOACTIVATE)
        }
        if self.ready.get() {
            // `Resized` follows `ScaleFactorChanged`, even at the same size.
            let size = self.surfaceSize()
            if changed && size == self.lastSize.get() {
                shared.push(Event.Resized(size))
            } else {
                self.reportSize(shared)
            }
        }
    }

    func pointerAt(&self, x: int32, y: int32, button: Option<MouseButton>) -> PointerEvent {
        PointerEvent {
            id: PointerId.MOUSE,
            kind: PointerKind.Mouse,
            position: PhysicalPosition.new(x, y).toLogical(self.scale.get()),
            button,
            pressure: if self.buttons.get() != 0 { 0.5 } else { 0.0 },
            isPrimary: true,
            modifiers: currentModifiers(),
        }
    }

    /// The cursor's position in the content area, in pixels.
    func cursorInClient(&self) -> (int32, int32) {
        var pt = POINT.default()
        let _ = unsafe { GetCursorPos(&mut pt as *mut POINT) }
        let _ = unsafe { ScreenToClient(self.hwnd, &mut pt as *mut POINT) }
        (pt.x, pt.y)
    }

    func syncModifiers(&self, shared: &Rc<Shared>) {
        let m = currentModifiers()
        if m != self.modifiers.get() {
            self.modifiers.set(m)
            shared.push(Event.ModifiersChanged(m))
        }
    }

    /// Sets the cursor while the pointer is over the content area.
    func applyCursor(&self) {
        let c = match self.cursor.get() {
            Cursor.Hidden => 0
            other => systemCursor(cursorId(other))
        }
        let _ = unsafe { SetCursor(c) }
    }

    /// Keeps the cursor inside (`Confined`) or in place (`Locked`), again:
    /// Windows lets go of it when the window moves or loses focus.
    func applyGrab(&self) {
        match self.grab.get() {
            CursorGrab.None => {}
            CursorGrab.Confined => {
                let r = self.screenClientRect()
                let _ = unsafe { ClipCursor(&r as *const RECT) }
            }
            CursorGrab.Locked => {
                var pt = POINT.default()
                let _ = unsafe { GetCursorPos(&mut pt as *mut POINT) }
                let r = RECT { left: pt.x, top: pt.y, right: pt.x + 1, bottom: pt.y + 1 }
                let _ = unsafe { ClipCursor(&r as *const RECT) }
            }
        }
    }

    /// The content area, in screen pixels.
    func screenClientRect(&self) -> RECT {
        let r = self.clientRect()
        var tl = POINT { x: r.left, y: r.top }
        var br = POINT { x: r.right, y: r.bottom }
        let _ = unsafe { ClientToScreen(self.hwnd, &mut tl as *mut POINT) }
        let _ = unsafe { ClientToScreen(self.hwnd, &mut br as *mut POINT) }
        RECT { left: tl.x, top: tl.y, right: br.x, bottom: br.y }
    }

    /// Applies the decorations and resizability to the window's style,
    /// keeping whether it is visible, minimized or maximized.
    func applyStyle(&self) {
        if self.fullscreen.borrow().isSome() {
            return
        }
        let keep = self.style() & (WS_VISIBLE | WS_MINIMIZE | WS_MAXIMIZE)
        let style = keep | styleFor(self.decorations.get(), self.resizable.get())
        let _ = unsafe { SetWindowLongPtrW(self.hwnd, GWL_STYLE, style as int) }
        let _ = unsafe {
            SetWindowPos(self.hwnd, 0, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED)
        }
    }

    /// The effective theme, applied to the title bar, with `ThemeChanged`
    /// if it differs from the last one.
    func themeMayHaveChanged(&self, shared: &Rc<Shared>) {
        let theme = match self.themeOverride.get() {
            Some(t) => t
            None => platformTheme()
        }
        let _ = setDarkMode(self.hwnd, theme == Theme.Dark)
        if theme != self.theme.get() {
            self.theme.set(theme)
            shared.push(Event.ThemeChanged(theme))
        }
    }
}

@cfg(target_os = "windows")
func atLeastZero(v: int32) -> uint32 { if v < 0 { 0 } else { v as uint32 } }

@cfg(target_os = "windows")
func toPixels(v: float64) -> int32 { (v + 0.5) as int32 }

@cfg(target_os = "windows")
func styleFor(decorations: bool, resizable: bool) -> uint32 {
    var style = if decorations {
        WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU | WS_MINIMIZEBOX
    } else {
        WS_POPUP
    }
    if resizable {
        style = style | WS_THICKFRAME
        if decorations {
            style = style | WS_MAXIMIZEBOX
        }
    }
    style | WS_CLIPCHILDREN | WS_CLIPSIBLINGS
}

@cfg(target_os = "windows")
func cursorId(c: Cursor) -> uint16 {
    match c {
        Cursor.Default => IDC_ARROW
        Cursor.Pointer => IDC_HAND
        Cursor.Text => IDC_IBEAM
        Cursor.Crosshair => IDC_CROSS
        Cursor.Move => IDC_SIZEALL
        Cursor.NotAllowed => IDC_NO
        Cursor.Wait => IDC_WAIT
        Cursor.Progress => IDC_APPSTARTING
        Cursor.Help => IDC_HELP
        Cursor.Grab => IDC_HAND
        Cursor.Grabbing => IDC_SIZEALL
        Cursor.ResizeNorthSouth => IDC_SIZENS
        Cursor.ResizeEastWest => IDC_SIZEWE
        Cursor.ResizeNorthEastSouthWest => IDC_SIZENESW
        Cursor.ResizeNorthWestSouthEast => IDC_SIZENWSE
        Cursor.ResizeColumn => IDC_SIZEWE
        Cursor.ResizeRow => IDC_SIZENS
        Cursor.Hidden => IDC_ARROW
    }
}

@cfg(target_os = "windows")
func platformOpen(options: &WindowOptions, shared: &Rc<Shared>) -> Result<Box<dyn Backend>> {
    let p = ensureStarted()?
    let title = toWide(&options.title)
    let style = styleFor(options.decorations, options.resizable)
    let owner = p.ownerOf(options.parent)
    // Made hidden and empty, then placed once its DPI is known.
    let hwnd = unsafe {
        CreateWindowExW(
            WS_EX_APPWINDOW, p.className.asPtr(), title.asPtr(), style,
            0, 0, 0, 0, owner, 0, p.instance, nullMut<c_void>(),
        )
    }
    if hwnd == 0 {
        return Err(lastOsError("CreateWindowExW"))
    }
    let state = Rc.new(WinWindow {
        hwnd,
        instance: p.instance,
        ready: Cell.new(false),
        scale: Cell.new(1.0),
        lastSize: Cell.new(PhysicalSize.new(0, 0)),
        minSize: Cell.new(options.minSize),
        maxSize: Cell.new(options.maxSize),
        resizable: Cell.new(options.resizable),
        decorations: Cell.new(options.decorations),
        maximizeWhenShown: Cell.new(false),
        minimized: Cell.new(false),
        fullscreen: RefCell.new(None),
        restore: Cell.new(None),
        buttons: Cell.new(0),
        tracking: Cell.new(false),
        modifiers: Cell.new(Modifiers.NONE),
        cursor: Cell.new(Cursor.Default),
        grab: Cell.new(CursorGrab.None),
        themeOverride: Cell.new(options.theme),
        theme: Cell.new(Theme.Light),
        imeAllowed: Cell.new(false),
        frameTimer: Cell.new(false),
        closing: Cell.new(false),
    })
    state.scale.set(dpiScale(state.dpi()))
    p.windows.borrowMut().push(Entry { id: shared.id, hwnd, shared: shared.clone(), state: state.clone() })

    // Size, then position: the content size is in the DPI of where it is.
    let (w, h) = state.outerSize(options.size)
    let (x, y) = match options.position {
        Some(pos) => {
            let px = pos.toPhysical(state.scale.get())
            (px.x, px.y)
        }
        None => {
            // Centered on the work area of its monitor.
            let mon = unsafe { MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST) }
            match monitorInfo(mon) {
                Some(info) => (
                    info.rcWork.left + (info.rcWork.width() - w) / 2,
                    info.rcWork.top + (info.rcWork.height() - h) / 2,
                )
                None => (0, 0)
            }
        }
    }
    let _ = unsafe { SetWindowPos(hwnd, 0, x, y, w, h, SWP_NOZORDER | SWP_NOACTIVATE) }
    // A move to a monitor of another DPI changed the scale: size it again.
    let (w2, h2) = state.outerSize(options.size)
    if w2 != w || h2 != h {
        let _ = unsafe { SetWindowPos(hwnd, 0, 0, 0, w2, h2, SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE) }
    }
    let theme = match options.theme {
        Some(t) => t
        None => platformTheme()
    }
    state.theme.set(theme)
    let _ = setDarkMode(hwnd, theme == Theme.Dark)

    state.lastSize.set(state.surfaceSize())
    state.ready.set(true)
    // The first frame is the program's to draw.
    shared.push(Event.RedrawRequested)

    let backend = WinBackend { shared: shared.clone(), state }
    if options.visible {
        backend.setVisible(true)
    }
    if options.maximized {
        backend.setMaximized(true)
    }
    match &options.fullscreen {
        Some(mode) => backend.setFullscreen(Some(mode.clone()))
        None => {}
    }
    let boxed: Box<dyn Backend> = Box.new(backend)
    Ok(boxed)
}

@cfg(target_os = "windows")
struct WinBackend {
    shared: Rc<Shared>
    state: Rc<WinWindow>
}

@cfg(target_os = "windows")
implement Backend for WinBackend {
    func title(&self) -> string { windowText(self.state.hwnd) }

    func setTitle(&self, title: &string) {
        let _ = setWindowText(self.state.hwnd, title)
    }

    func size(&self) -> LogicalSize { self.state.size() }

    func surfaceSize(&self) -> PhysicalSize { self.state.surfaceSize() }

    func frameSize(&self) -> LogicalSize {
        var r = RECT.default()
        let _ = unsafe { GetWindowRect(self.state.hwnd, &mut r as *mut RECT) }
        PhysicalSize.new(atLeastZero(r.width()), atLeastZero(r.height())).toLogical(self.state.scale.get())
    }

    func position(&self) -> Option<LogicalPosition> { self.state.position() }

    func scaleFactor(&self) -> float64 { self.state.scale.get() }

    func setSize(&self, size: LogicalSize) {
        let (w, h) = self.state.outerSize(size)
        let _ = unsafe {
            SetWindowPos(self.state.hwnd, 0, 0, 0, w, h, SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE)
        }
    }

    func setMinSize(&self, size: Option<LogicalSize>) {
        self.state.minSize.set(size)
        self.clampSize()
    }

    func setMaxSize(&self, size: Option<LogicalSize>) {
        self.state.maxSize.set(size)
        self.clampSize()
    }

    func setPosition(&self, position: LogicalPosition) {
        let p = position.toPhysical(self.state.scale.get())
        let _ = unsafe {
            SetWindowPos(self.state.hwnd, 0, p.x, p.y, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE)
        }
    }

    func monitor(&self) -> Option<Monitor> {
        let mon = unsafe { MonitorFromWindow(self.state.hwnd, MONITOR_DEFAULTTONEAREST) }
        readMonitor(mon)
    }

    func isVisible(&self) -> bool { (unsafe { IsWindowVisible(self.state.hwnd) }) != 0 }

    func setVisible(&self, visible: bool) {
        if !visible {
            let _ = unsafe { ShowWindow(self.state.hwnd, SW_HIDE) }
            return
        }
        let cmd = if self.state.maximizeWhenShown.get() { SW_SHOWMAXIMIZED } else { SW_SHOW }
        self.state.maximizeWhenShown.set(false)
        let _ = unsafe { ShowWindow(self.state.hwnd, cmd) }
    }

    func isFocused(&self) -> bool { (unsafe { GetForegroundWindow() }) == self.state.hwnd }

    func focus(&self) {
        let _ = unsafe { SetForegroundWindow(self.state.hwnd) }
        let _ = unsafe { SetFocus(self.state.hwnd) }
    }

    func isMaximized(&self) -> bool {
        self.state.maximizeWhenShown.get() || (unsafe { IsZoomed(self.state.hwnd) }) != 0
    }

    func setMaximized(&self, maximized: bool) {
        if !self.isVisible() {
            self.state.maximizeWhenShown.set(maximized)
            return
        }
        let _ = unsafe { ShowWindow(self.state.hwnd, if maximized { SW_SHOWMAXIMIZED } else { SW_RESTORE }) }
    }

    func isMinimized(&self) -> bool { (unsafe { IsIconic(self.state.hwnd) }) != 0 }

    func setMinimized(&self, minimized: bool) {
        let _ = unsafe { ShowWindow(self.state.hwnd, if minimized { SW_MINIMIZE } else { SW_RESTORE }) }
    }

    func fullscreen(&self) -> Option<Fullscreen> { self.state.fullscreen.borrow().clone() }

    func setFullscreen(&self, mode: Option<Fullscreen>) {
        let hwnd = self.state.hwnd
        match mode {
            Some(m) => {
                let target = match &m {
                    Fullscreen.Borderless(Some(monitor)) => monitorAt(monitor.position())
                    _ => 0
                }
                let mon = if target != 0 { target } else { unsafe { MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST) } }
                let rect = match monitorInfo(mon) {
                    Some(info) => info.rcMonitor
                    None => return
                }
                if self.state.restore.get().isNone() {
                    var r = RECT.default()
                    let _ = unsafe { GetWindowRect(hwnd, &mut r as *mut RECT) }
                    self.state.restore.set(Some(Restore {
                        style: unsafe { GetWindowLongPtrW(hwnd, GWL_STYLE) },
                        exStyle: unsafe { GetWindowLongPtrW(hwnd, GWL_EXSTYLE) },
                        rect: r,
                        maximized: (unsafe { IsZoomed(hwnd) }) != 0,
                    }))
                }
                *self.state.fullscreen.borrowMut() = Some(m)
                let keep = self.state.style() & WS_VISIBLE
                let style = keep | WS_POPUP | WS_CLIPCHILDREN | WS_CLIPSIBLINGS
                let _ = unsafe { SetWindowLongPtrW(hwnd, GWL_STYLE, style as int) }
                let _ = unsafe {
                    SetWindowPos(hwnd, HWND_TOP, rect.left, rect.top, rect.width(), rect.height(), SWP_FRAMECHANGED | SWP_NOOWNERZORDER)
                }
            }
            None => {
                let saved = match self.state.restore.get() {
                    Some(s) => s
                    None => return
                }
                self.state.restore.set(None)
                *self.state.fullscreen.borrowMut() = None
                let keep = self.state.style() & WS_VISIBLE
                let style = (saved.style as uint32 & !WS_VISIBLE) | keep
                let _ = unsafe { SetWindowLongPtrW(hwnd, GWL_STYLE, style as int) }
                let _ = unsafe { SetWindowLongPtrW(hwnd, GWL_EXSTYLE, saved.exStyle) }
                let r = saved.rect
                let _ = unsafe {
                    SetWindowPos(hwnd, 0, r.left, r.top, r.width(), r.height(), SWP_FRAMECHANGED | SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOOWNERZORDER)
                }
                if saved.maximized {
                    let _ = unsafe { ShowWindow(hwnd, SW_SHOWMAXIMIZED) }
                }
            }
        }
    }

    func setResizable(&self, resizable: bool) {
        self.state.resizable.set(resizable)
        self.state.applyStyle()
    }

    func setDecorations(&self, decorations: bool) {
        self.state.decorations.set(decorations)
        self.state.applyStyle()
    }

    func theme(&self) -> Theme { self.state.theme.get() }

    func setTheme(&self, theme: Option<Theme>) {
        self.state.themeOverride.set(theme)
        self.state.themeMayHaveChanged(&self.shared)
    }

    func setCursor(&self, cursor: Cursor) {
        self.state.cursor.set(cursor)
        if self.state.tracking.get() {
            self.state.applyCursor()
        }
    }

    func setCursorGrab(&self, grab: CursorGrab) -> Result<()> {
        let was = self.state.grab.get()
        if was == CursorGrab.Locked && grab != CursorGrab.Locked {
            registerRawMouse(0, false)?
        }
        if grab == CursorGrab.Locked && was != CursorGrab.Locked {
            registerRawMouse(self.state.hwnd, true)?
        }
        self.state.grab.set(grab)
        if grab == CursorGrab.None {
            let _ = unsafe { ClipCursor(null<RECT>()) }
        } else {
            self.state.applyGrab()
        }
        Ok(())
    }

    func setCursorPosition(&self, position: LogicalPosition) -> Result<()> {
        let p = position.toPhysical(self.state.scale.get())
        var pt = POINT { x: p.x, y: p.y }
        let _ = unsafe { ClientToScreen(self.state.hwnd, &mut pt as *mut POINT) }
        if (unsafe { SetCursorPos(pt.x, pt.y) }) == 0 {
            return Err(lastOsError("SetCursorPos"))
        }
        Ok(())
    }

    // Input methods (TSF) arrive in a later phase; the settings are kept so
    // code written against them already works.
    func setImeAllowed(&self, allowed: bool) { self.state.imeAllowed.set(allowed) }

    func setImeCursorArea(&self, _position: LogicalPosition, _size: LogicalSize) {}

    func requestFrame(&self) {
        if self.state.frameTimer.get() {
            return
        }
        self.state.frameTimer.set(true)
        let hz = match self.monitor() {
            Some(m) => m.refreshRate().unwrapOr(60.0)
            None => 60.0
        }
        let shared = self.shared.clone()
        let state = self.state.clone()
        let _ = task.spawnLocal(async {
            time.sleep(Duration.fromSecsF64(1.0 / hz)).await
            state.frameTimer.set(false)
            shared.pushFrame(frameIn(1.0 / hz))
        })
    }

    func windowHandle(&self) -> WindowHandle {
        WindowHandle.Win32 { hwnd: self.state.hwnd as *mut c_void, hinstance: self.state.instance as *mut c_void }
    }

    func displayHandle(&self) -> DisplayHandle { DisplayHandle.Win32 }

    func close(&self) {
        self.state.closing.set(true)
        if self.state.grab.get() != CursorGrab.None {
            let _ = unsafe { ClipCursor(null<RECT>()) }
        }
        if self.state.grab.get() == CursorGrab.Locked {
            let _ = registerRawMouse(0, false)
        }
        match platform() {
            Some(p) => p.unregister(self.shared.id)
            None => {}
        }
        let _ = unsafe { DestroyWindow(self.state.hwnd) }
    }
}

@cfg(target_os = "windows")
implement WinBackend {
    /// Brings the size back inside the limits just set.
    func clampSize(&self) {
        let size = self.state.size()
        var w = size.width
        var h = size.height
        match self.state.minSize.get() {
            Some(m) => {
                if w < m.width { w = m.width }
                if h < m.height { h = m.height }
            }
            None => {}
        }
        match self.state.maxSize.get() {
            Some(m) => {
                if w > m.width { w = m.width }
                if h > m.height { h = m.height }
            }
            None => {}
        }
        if w != size.width || h != size.height {
            self.setSize(LogicalSize.new(w, h))
        }
    }
}

/// Raw mouse input to `hwnd`, for `CursorGrab.Locked`; or none.
@cfg(target_os = "windows")
func registerRawMouse(hwnd: HWND, on: bool) -> Result<()> {
    let device = RAWINPUTDEVICE {
        usUsagePage: HID_USAGE_PAGE_GENERIC,
        usUsage: HID_USAGE_GENERIC_MOUSE,
        dwFlags: if on { 0 } else { RIDEV_REMOVE },
        hwndTarget: hwnd,
    }
    let ok = unsafe {
        RegisterRawInputDevices(&device as *const RAWINPUTDEVICE, 1, sizeOf<RAWINPUTDEVICE>() as uint32)
    }
    if ok == 0 {
        return Err(lastOsError("RegisterRawInputDevices"))
    }
    Ok(())
}

/// A frame due one `interval` (seconds) from now.
@cfg(target_os = "windows")
func frameIn(interval: float64) -> Frame {
    let d = Duration.fromSecsF64(interval)
    let now = Instant.now()
    Frame { time: now.checkedAdd(d).unwrapOr(now), interval: d }
}

// ---------------------------------------------------------------------------
// Monitors and theme
// ---------------------------------------------------------------------------

@cfg(target_os = "windows")
func readMonitor(mon: HMONITOR) -> Option<Monitor> {
    let info = monitorInfo(mon)?
    let scale = dpiScale(monitorDpi(mon))
    // 0 and 1 mean "the hardware default".
    let hz = match currentDisplayMode(&info.szDevice) {
        Some(mode) => if mode.dmDisplayFrequency > 1 { Some(mode.dmDisplayFrequency as float64) } else { None }
        None => None
    }
    let r = info.rcMonitor
    Some(Monitor.new(
        info.deviceName(),
        PhysicalPosition.new(r.left, r.top),
        PhysicalSize.new(atLeastZero(r.width()), atLeastZero(r.height())),
        scale,
        hz,
        info.isPrimary(),
    ))
}

/// The monitor whose top-left corner is at `position`; 0 if none.
@cfg(target_os = "windows")
func monitorAt(position: PhysicalPosition) -> HMONITOR {
    for mon in monitorHandles().iter() {
        match monitorInfo(*mon) {
            Some(info) => {
                if info.rcMonitor.left == position.x && info.rcMonitor.top == position.y {
                    return *mon
                }
            }
            None => {}
        }
    }
    0
}

@cfg(target_os = "windows")
func platformMonitors() -> Vec<Monitor> {
    var out: Vec<Monitor> = Vec.new()
    for mon in monitorHandles().iter() {
        match readMonitor(*mon) {
            // The primary monitor first, as on macOS.
            Some(m) => if m.isPrimary() { out.insert(0, m) } else { out.push(m) }
            None => {}
        }
    }
    out
}

@cfg(target_os = "windows")
func platformTheme() -> Theme {
    if appsUseDarkTheme() { Theme.Dark } else { Theme.Light }
}

// ---------------------------------------------------------------------------
// Clipboard
// ---------------------------------------------------------------------------

/// A message-only window to own the clipboard while it's written: with no
/// owner, `SetClipboardData` fails. Any thread can make one.
@cfg(target_os = "windows")
func clipboardWindow() -> Result<HWND> {
    let cls = toWide("STATIC")
    let hwnd = unsafe {
        CreateWindowExW(0, cls.asPtr(), null<uint16>(), 0, 0, 0, 0, 0, HWND_MESSAGE, 0, currentModule(), nullMut<c_void>())
    }
    if hwnd == 0 {
        return Err(lastOsError("CreateWindowExW"))
    }
    Ok(hwnd)
}

@cfg(target_os = "windows")
internal func platformReadText() -> Result<Option<string>> {
    match readClipboardText(0) {
        Ok(text) => Ok(text)
        Err(e) => Err(winError("reading the clipboard failed", e))
    }
}

@cfg(target_os = "windows")
internal func platformWriteText(text: &string) -> Result<()> {
    let owner = clipboardWindow()?
    let result = writeClipboardText(owner, text)
    let _ = unsafe { DestroyWindow(owner) }
    match result {
        Ok(_) => Ok(())
        Err(e) => Err(winError("writing the clipboard failed", e))
    }
}

@cfg(target_os = "windows")
internal func platformClearClipboard() -> Result<()> {
    let owner = clipboardWindow()?
    let opened = (unsafe { OpenClipboard(owner) }) != 0
    let result = if opened {
        let emptied = (unsafe { EmptyClipboard() }) != 0
        let failure = if emptied { Ok(()) } else { Err(lastOsError("EmptyClipboard")) }
        let _ = unsafe { CloseClipboard() }
        failure
    } else {
        Err(lastOsError("OpenClipboard"))
    }
    let _ = unsafe { DestroyWindow(owner) }
    result
}

// ---------------------------------------------------------------------------
// Dialogs
// ---------------------------------------------------------------------------

/// What a dialog asks for, queued for `park` to run.
@cfg(target_os = "windows")
enum DialogRequest {
    Alert(AlertRequest)
    File(FileRequest)
}

@cfg(target_os = "windows")
enum DialogAnswer {
    Button(uint)
    Paths(Vec<string>)
}

@cfg(target_os = "windows")
struct PendingDialog {
    request: DialogRequest
    slot: Rc<DialogSlot>
}

/// Where `park` leaves a dialog's answer for the task awaiting it.
@cfg(target_os = "windows")
struct DialogSlot {
    answer: RefCell<Option<Result<DialogAnswer>>>
    waker: RefCell<Option<Waker>>
}

@cfg(target_os = "windows")
implement DialogSlot {
    func new() -> Rc<DialogSlot> {
        Rc.new(DialogSlot { answer: RefCell.new(None), waker: RefCell.new(None) })
    }

    func finish(&self, answer: Result<DialogAnswer>) {
        *self.answer.borrowMut() = Some(answer)
        let w = self.waker.borrowMut().take()
        match w {
            Some(w) => w.wake()
            None => {}
        }
    }

    async func wait(&self) -> Result<DialogAnswer> {
        pollFn(func(cx: &mut Context) -> Poll<Result<DialogAnswer>> {
            let answer = self.answer.borrowMut().take()
            match answer {
                Some(a) => Poll.Ready(a)
                None => {
                    *self.waker.borrowMut() = Some(cx.waker().clone())
                    Poll.Pending
                }
            }
        }).await
    }
}

/// Queues `request` for `park` and waits for its answer. Dialogs are modal
/// loops of their own: run from `park`, `task.drainMain` keeps tasks running
/// while they are up.
@cfg(target_os = "windows")
async func showDialog(request: DialogRequest) -> Result<DialogAnswer> {
    let p = ensureStarted()?
    let slot = DialogSlot.new()
    p.dialogs.borrowMut().pushBack(PendingDialog { request, slot: slot.clone() })
    slot.wait().await
}

@cfg(target_os = "windows")
internal async func platformFileDialog(request: FileRequest) -> Result<Vec<string>> {
    match showDialog(DialogRequest.File(request)).await? {
        DialogAnswer.Paths(paths) => Ok(paths)
        DialogAnswer.Button(_) => Ok(Vec.new())
    }
}

@cfg(target_os = "windows")
internal async func platformAlert(request: AlertRequest) -> Result<uint> {
    match showDialog(DialogRequest.Alert(request)).await? {
        DialogAnswer.Button(index) => Ok(index)
        DialogAnswer.Paths(_) => Ok(0)
    }
}

/// A message box. Its buttons are the standard ones the request's titles
/// name (OK; OK, Cancel; Yes, No; Yes, No, Cancel), answered by index.
@cfg(target_os = "windows")
func runAlert(request: &AlertRequest, owner: HWND) -> uint {
    let n = request.buttons.len()
    let yesNo = n >= 2 && request.buttons[0] == String.from("Yes")
    let buttons = if n >= 3 {
        MB_YESNOCANCEL
    } else if n == 2 {
        if yesNo { MB_YESNO } else { MB_OKCANCEL }
    } else {
        MB_OK
    }
    let icon = match request.level {
        AlertLevel.Info => MB_ICONINFORMATION
        AlertLevel.Warning => MB_ICONWARNING
        AlertLevel.Error => MB_ICONERROR
    }
    let text = if request.description.isEmpty() { request.title.clone() } else { request.description.clone() }
    let id = messageBox(owner, &text, &request.title, buttons | icon | MB_SETFOREGROUND)
    if id == IDNO {
        1
    } else if id == IDCANCEL && n > 0 {
        n - 1
    } else {
        0
    }
}

@cfg(target_os = "windows")
func runFileDialog(request: &FileRequest, owner: HWND) -> CoreResult<Vec<string>, WinError> {
    // The dialog needs COM on this thread; if something else set it up
    // already, that will do.
    let _apartment = Apartment.singleThreaded().ok()
    var out: Vec<string> = Vec.new()
    match request.mode {
        FileMode.Save => {
            let d = IFileSaveDialog.create()?
            IFileDialog.addOptions(&d, FOS_FORCEFILESYSTEM | FOS_OVERWRITEPROMPT)?
            configure(&d, request)?
            if !request.extensions.isEmpty() {
                IFileDialog.setDefaultExtension(&d, &request.extensions[0])?
            }
            if !IFileDialog.show(&d, owner)? {
                return Ok(out)
            }
            let item = IFileDialog.result(&d)?
            out.push(IShellItem.fileSystemPath(&item)?)
        }
        _ => {
            let d = IFileOpenDialog.create()?
            var flags = FOS_FORCEFILESYSTEM
            if request.mode == FileMode.OpenFiles {
                flags = flags | FOS_ALLOWMULTISELECT
            }
            if request.mode == FileMode.OpenFolder {
                flags = flags | FOS_PICKFOLDERS
            }
            IFileDialog.addOptions(&d, flags)?
            configure(&d, request)?
            if !IFileDialog.show(&d, owner)? {
                return Ok(out)
            }
            let items = IFileOpenDialog.results(&d)?
            out = IShellItemArray.fileSystemPaths(&items)?
        }
    }
    Ok(out)
}

/// The settings every file dialog shares: title, file name, folder, and the
/// extensions it lists.
@cfg(target_os = "windows")
func configure<D: FileDialog>(d: &ComPtr<D>, request: &FileRequest) -> CoreResult<(), WinError> {
    match &request.title {
        Some(t) => IFileDialog.setTitle(d, t)?
        None => {}
    }
    match &request.fileName {
        Some(name) => IFileDialog.setFileName(d, name)?
        None => {}
    }
    match &request.directory {
        Some(dir) => match IShellItem.fromPath(dir) {
            Ok(folder) => IFileDialog.setFolder(d, &folder)?
            // A folder that isn't there: the dialog opens where it would.
            Err(_) => {}
        }
        None => {}
    }
    if !request.extensions.isEmpty() && request.mode != FileMode.OpenFolder {
        var spec = String.new()
        for ext in request.extensions.iter() {
            spec = if spec.isEmpty() { format("*.{}", ext) } else { format("{};*.{}", spec, ext) }
        }
        var types: Vec<(string, string)> = Vec.new()
        types.push((spec.clone(), spec))
        IFileDialog.setFileTypes(d, types.asSlice())?
    }
    Ok(())
}
