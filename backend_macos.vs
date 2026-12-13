// The macOS backend, over `objc/appkit`.
//
// The main thread's executor parks in AppKit: `MacLoop.park` waits in
// `nextEventMatchingMask:` and dispatches with `sendEvent:`, so OS events and
// main tasks share the thread. `MacLoop.wake` (any thread) runs `vertexWake:`
// on the main run loop in the common modes: inside `park` it posts an event
// so `park` returns; inside one of AppKit's own loops (live resize, menu
// tracking, modal panels) it calls `task.drainMain()` so tasks keep running.
//
// Each window is a plain `NSWindow` with a `VertexWindowDelegate` and a
// `VertexView` content view (both `objc.ClassBuilder` subclasses) that turn
// AppKit callbacks into `Event`s. Nothing is polled.

package window

import { Rc } from "rc"
import { RefCell, Cell } from "cell"
import { Deque } from "collections"
import { Path } from "path"
import { transmute } from "mem"
import { nullMut } from "ptr"
import { AtomicBool, AtomicUint64, Ordering } from "sync/atomic"
import { Poll, Context, Waker } from "task"
import { pollFn } from "future"
import { Instant, Duration } from "time"
import "task"
import "time"
import "thread"
@cfg(target_os = "macos")
import {
    AutoreleasePool, Retained, MainThread, Class, Sel, ClassBuilder, Block, allocInit, send0,
    sendPtr2, sendVoidPtrPtrBoolPtr,
} from "darwin/objc"
@cfg(target_os = "macos")
import { CGPoint, CGSize, CGRect } from "darwin/coregraphics"
@cfg(target_os = "macos")
import { NSString, NSDate, NSURL, NSArray, NSRunLoop } from "darwin/foundation"
@cfg(target_os = "macos")
import {
    NSApplication, NSWindow, NSView, NSEvent, NSScreen, NSCursor, NSPasteboard, NSFilePanel,
    NSAlert, NSMenu, NSMenuItem, NS_WINDOW_STYLE_BORDERLESS, NS_WINDOW_STYLE_TITLED,
    NS_WINDOW_STYLE_CLOSABLE, NS_WINDOW_STYLE_MINIATURIZABLE, NS_WINDOW_STYLE_RESIZABLE,
    NS_WINDOW_STYLE_FULLSCREEN, NS_EVENT_APPLICATION_DEFINED, NS_EVENT_KEY_DOWN,
    NS_EVENT_LEFT_MOUSE_DOWN, NS_EVENT_RIGHT_MOUSE_DRAGGED, NS_EVENT_OTHER_MOUSE_DOWN,
    NS_EVENT_OTHER_MOUSE_DRAGGED, NS_EVENT_MOD_SHIFT, NS_EVENT_MOD_CONTROL, NS_EVENT_MOD_OPTION,
    NS_EVENT_MOD_COMMAND, NS_EVENT_MOD_CAPS_LOCK, NS_EVENT_PHASE_BEGAN,
    NS_EVENT_PHASE_MAY_BEGIN, NS_EVENT_PHASE_ENDED, NS_EVENT_PHASE_CANCELLED,
    NS_EVENT_SUBTYPE_TABLET_POINT, NS_APPLICATION_ACTIVATION_POLICY_REGULAR,
    NS_TERMINATE_CANCEL, NS_WINDOW_OCCLUSION_STATE_VISIBLE, NS_DRAG_OPERATION_COPY,
    NS_MODAL_RESPONSE_OK, NS_ALERT_FIRST_BUTTON_RETURN, NS_ALERT_STYLE_WARNING,
    NS_ALERT_STYLE_INFORMATIONAL, NS_ALERT_STYLE_CRITICAL,
} from "darwin/appkit"
@cfg(target_os = "macos")
import { CAMetalLayer, CADisplayLink } from "darwin/quartzcore"
import { WindowHandle, DisplayHandle } from "./raw"

// ---------------------------------------------------------------------------
// The main-thread loop host
// ---------------------------------------------------------------------------

/// `subtype` of the `ApplicationDefined` event that ends `park`.
@cfg(target_os = "macos")
const WAKE_SUBTYPE: int16 = 0x5654

/// The `task.MainLoop` AppKit drives. Its fields are what `wake` needs from
/// any thread; everything else lives in `MacPlatform` on the main thread.
@cfg(target_os = "macos")
struct MacLoop {
    /// A wake is already on its way to the main thread.
    pending: AtomicBool
    /// The `VertexWaker` object, as a raw pointer; 0 before startup.
    target: AtomicUint64
    /// `[NSRunLoopCommonModes]`, retained forever.
    modes: AtomicUint64
}

@cfg(target_os = "macos")
static MAC_LOOP: MacLoop = MacLoop {
    pending: AtomicBool.new(false),
    target: AtomicUint64.new(0),
    modes: AtomicUint64.new(0),
}

@cfg(target_os = "macos")
implement task.MainLoop for MacLoop {
    func park(&self, deadline: Option<Instant>) {
        let p = match platform() {
            Some(p) => p
            None => return
        }
        // Modal alerts without a parent run here, inside `park`, so
        // `task.drainMain` keeps tasks running while they are up.
        if p.runPendingAlerts() {
            return
        }
        let _pool = AutoreleasePool.new()
        let until = match deadline {
            Some(t) => {
                let now = Instant.now()
                if t <= now {
                    NSDate.distantPast()
                } else {
                    NSDate.withTimeIntervalSinceNow(t.durationSince(now).asSecsF64())
                }
            }
            None => NSDate.distantFuture()
        }
        p.inWait.set(true)
        let first = NSApplication.nextEvent(&p.app, ALL_EVENTS, &until, &p.defaultMode, true)
        p.inWait.set(false)
        match first {
            Some(ev) => p.dispatch(&ev)
            None => return
        }
        // Take what else is queued without waiting.
        let past = NSDate.distantPast()
        var n: uint = 0
        while n < 64 {
            match NSApplication.nextEvent(&p.app, ALL_EVENTS, &past, &p.defaultMode, true) {
                Some(ev) => p.dispatch(&ev)
                None => break
            }
            n += 1
        }
    }

    func wake(&self) {
        if self.pending.swap(true, Ordering.AcqRel) {
            return
        }
        let target = self.target.load(Ordering.Acquire)
        let modes = self.modes.load(Ordering.Acquire)
        if target == 0 || modes == 0 {
            self.pending.store(false, Ordering.Release)
            return
        }
        unsafe {
            sendVoidPtrPtrBoolPtr(
                target as *mut c_void,
                Sel.register("performSelectorOnMainThread:withObject:waitUntilDone:modes:"),
                Sel.register("vertexWake:").asRaw(),
                nullMut<c_void>(),
                false,
                modes as *mut c_void,
            )
        }
    }
}

@cfg(target_os = "macos")
unsafe implement Sync for MacLoop {}

@cfg(target_os = "macos")
const ALL_EVENTS: uint64 = 0xFFFFFFFFFFFFFFFF

/// `-[VertexWaker vertexWake:]`, on the main thread.
@cfg(target_os = "macos")
extern "C" func wakeImp(_this: *mut c_void, _cmd: *mut c_void, _arg: *mut c_void) {
    MAC_LOOP.pending.store(false, Ordering.Release)
    match platform() {
        Some(p) => {
            if p.inWait.get() {
                NSApplication.postApplicationEvent(&p.app, WAKE_SUBTYPE, true)
            } else {
                task.drainMain()
            }
        }
        None => {}
    }
}

// ---------------------------------------------------------------------------
// Platform state (main thread)
// ---------------------------------------------------------------------------

@cfg(target_os = "macos")
struct MacPlatform {
    mtm: MainThread
    app: Retained<NSApplication>
    defaultMode: Retained<NSString>
    viewClass: Class
    delegateClass: Class
    windows: RefCell<Vec<Entry>>
    inWait: Cell<bool>
    activated: Cell<bool>
    alerts: RefCell<Deque<PendingAlert>>
}

/// A window the callbacks can find by its view or delegate.
@cfg(target_os = "macos")
struct Entry {
    id: WindowId
    view: *mut c_void
    delegate: *mut c_void
    shared: Rc<Shared>
    state: Rc<MacWindow>
}

/// The `MacPlatform`, as a leaked `Box` pointer; 0 before startup.
@cfg(target_os = "macos")
@threadLocal
static var PLATFORM: uint = 0

@cfg(target_os = "macos")
func platform() -> Option<&static MacPlatform> {
    let p = unsafe { PLATFORM }
    if p == 0 { None } else { Some(unsafe { &*(p as *const MacPlatform) }) }
}

/// Starts AppKit once: the shared application, its delegate and menu, the
/// runtime classes, and the `task.MainLoop` host.
@cfg(target_os = "macos")
func ensureStarted() -> Result<&static MacPlatform> {
    match platform() {
        Some(p) => return Ok(p)
        None => {}
    }
    let mtm = match MainThread.current() {
        Some(m) => m
        None => return Err(Error.new(ErrorKind.NotOnMainThread, "AppKit can only start on the main thread"))
    }
    let _pool = AutoreleasePool.new()
    let app = match NSApplication.shared(mtm) {
        Some(a) => a
        None => return Err(Error.new(ErrorKind.NoDisplay, "NSApplication is unavailable"))
    }
    let appDelegate = unsafe { allocInit(appDelegateClass()) }
    NSApplication.setDelegate(&app, appDelegate)
    NSApplication.setMainMenu(&app, &defaultMenu())
    NSApplication.finishLaunching(&app)

    let waker = unsafe { allocInit(wakerClass()) }
    let common = NSRunLoop.commonModes()
    let modes = NSArray.fromRaws(&[common.asRaw()])
    let modesRaw = modes.asRaw()
    unsafe { send0(modesRaw, Sel.register("retain")) }
    MAC_LOOP.modes.store(modesRaw as uint64, Ordering.Release)
    MAC_LOOP.target.store(waker as uint64, Ordering.Release)

    let p = Box.new(MacPlatform {
        mtm,
        app,
        defaultMode: NSRunLoop.defaultMode(),
        viewClass: viewClass(),
        delegateClass: windowDelegateClass(),
        windows: RefCell.new(Vec.new()),
        inWait: Cell.new(false),
        activated: Cell.new(false),
        alerts: RefCell.new(Deque.new()),
    })
    unsafe { PLATFORM = Box.intoRaw(p) as uint }
    match task.setMainLoop(&MAC_LOOP) {
        Ok(_) => {}
        Err(_) => return Err(Error.new(ErrorKind.Unsupported, "another main loop already owns the main thread"))
    }
    Ok(platform().unwrap())
}

@cfg(target_os = "macos")
implement MacPlatform {
    func dispatch(&self, ev: &Retained<NSEvent>) {
        if NSEvent.eventType(ev) == NS_EVENT_APPLICATION_DEFINED && NSEvent.subtype(ev) == WAKE_SUBTYPE as int64 {
            return
        }
        NSApplication.sendEvent(&self.app, ev)
    }

    /// The first visible window makes this a regular app with a dock icon and
    /// menu bar, and brings it to the front.
    func activate(&self) {
        if self.activated.get() {
            return
        }
        self.activated.set(true)
        if !POLICY_SET.load(Ordering.Acquire) {
            NSApplication.setActivationPolicy(&self.app, NS_APPLICATION_ACTIVATION_POLICY_REGULAR)
        }
        NSApplication.activateIgnoringOtherApps(&self.app, true)
    }

    func find(&self, view: *mut c_void, delegate: *mut c_void) -> Option<(Rc<Shared>, Rc<MacWindow>)> {
        for e in self.windows.borrow().iter() {
            if (!view.isNull() && e.view == view) || (!delegate.isNull() && e.delegate == delegate) {
                return Some((e.shared.clone(), e.state.clone()))
            }
        }
        None
    }

    func nsWindowFor(&self, id: WindowId) -> Option<Retained<NSWindow>> {
        for e in self.windows.borrow().iter() {
            if e.id == id {
                return Some(e.state.nsWindow.clone())
            }
        }
        None
    }

    func unregister(&self, id: WindowId) {
        self.windows.borrowMut().retain(func(e: &Entry) -> bool { e.id != id })
    }

    /// Runs queued parentless alerts; true if any ran.
    func runPendingAlerts(&self) -> bool {
        var ran = false
        loop {
            let next = self.alerts.borrowMut().popFront()
            match next {
                Some(a) => {
                    let response = NSAlert.runModal(&a.alert)
                    a.slot.finish(response)
                    ran = true
                }
                None => break
            }
        }
        ran
    }
}

/// Set by `window/macos.setActivationPolicy`, so the default doesn't override it.
@cfg(target_os = "macos")
static POLICY_SET: AtomicBool = AtomicBool.new(false)

@cfg(target_os = "macos")
internal func platformSetActivationPolicy(policy: int64) -> Result<()> {
    let p = ensureStarted()?
    POLICY_SET.store(true, Ordering.Release)
    NSApplication.setActivationPolicy(&p.app, policy)
    Ok(())
}

@cfg(not(target_os = "macos"))
internal func platformSetActivationPolicy(_policy: int64) -> Result<()> {
    Err(Error.new(ErrorKind.Unsupported, "activation policies are macOS-only"))
}

@cfg(target_os = "macos")
func platformStart() {
    let _ = ensureStarted()
}

@cfg(target_os = "macos")
func defaultMenu() -> Retained<NSMenu> {
    let name = defaultTitle()
    let bar = NSMenu.new("")

    let appItem = NSMenuItem.new("", None, "")
    let appMenu = NSMenu.new(name.asStr())
    NSMenu.addItem(&appMenu, &NSMenuItem.new(format("Hide {}", name).asStr(), Some(Sel.register("hide:")), "h"))
    let others = NSMenuItem.new("Hide Others", Some(Sel.register("hideOtherApplications:")), "h")
    NSMenuItem.setKeyEquivalentModifierMask(&others, NS_EVENT_MOD_COMMAND | NS_EVENT_MOD_OPTION)
    NSMenu.addItem(&appMenu, &others)
    NSMenu.addItem(&appMenu, &NSMenuItem.new("Show All", Some(Sel.register("unhideAllApplications:")), ""))
    NSMenu.addItem(&appMenu, &NSMenuItem.separator())
    NSMenu.addItem(&appMenu, &NSMenuItem.new(format("Quit {}", name).asStr(), Some(Sel.register("terminate:")), "q"))
    NSMenuItem.setSubmenu(&appItem, &appMenu)
    NSMenu.addItem(&bar, &appItem)

    let windowItem = NSMenuItem.new("", None, "")
    let windowMenu = NSMenu.new("Window")
    NSMenu.addItem(&windowMenu, &NSMenuItem.new("Minimize", Some(Sel.register("performMiniaturize:")), "m"))
    NSMenu.addItem(&windowMenu, &NSMenuItem.new("Close", Some(Sel.register("performClose:")), "w"))
    NSMenuItem.setSubmenu(&windowItem, &windowMenu)
    NSMenu.addItem(&bar, &windowItem)
    bar
}

// ---------------------------------------------------------------------------
// Runtime classes
// ---------------------------------------------------------------------------

@cfg(target_os = "macos")
type Imp2 = extern "C" func(*mut c_void, *mut c_void)
@cfg(target_os = "macos")
type Imp3 = extern "C" func(*mut c_void, *mut c_void, *mut c_void)
@cfg(target_os = "macos")
type BoolImp2 = extern "C" func(*mut c_void, *mut c_void) -> uint8
@cfg(target_os = "macos")
type BoolImp3 = extern "C" func(*mut c_void, *mut c_void, *mut c_void) -> uint8
@cfg(target_os = "macos")
type UintImp3 = extern "C" func(*mut c_void, *mut c_void, *mut c_void) -> uint64

@cfg(target_os = "macos")
func add(b: &mut ClassBuilder, name: &string, imp: *mut c_void, types: &string) {
    unsafe { b.addMethod(Sel.register(name), imp, types) }
}

@cfg(target_os = "macos")
func v2(f: Imp2) -> *mut c_void { unsafe { transmute(f) } }
@cfg(target_os = "macos")
func v3(f: Imp3) -> *mut c_void { unsafe { transmute(f) } }
@cfg(target_os = "macos")
func b2(f: BoolImp2) -> *mut c_void { unsafe { transmute(f) } }
@cfg(target_os = "macos")
func b3(f: BoolImp3) -> *mut c_void { unsafe { transmute(f) } }
@cfg(target_os = "macos")
func u3(f: UintImp3) -> *mut c_void { unsafe { transmute(f) } }

/// Registers a class once; a second call finds the existing one.
@cfg(target_os = "macos")
func defineClass(name: &string, superName: &string, define: func(&mut ClassBuilder)) -> Class {
    match Class.get(name) {
        Some(c) => return c
        None => {}
    }
    var b = ClassBuilder.new(name, Class.getOrPanic(superName)).unwrap()
    define(&mut b)
    b.register()
}

@cfg(target_os = "macos")
func wakerClass() -> Class {
    defineClass("VertexWaker", "NSObject", func(b: &mut ClassBuilder) {
        add(b, "vertexWake:", v3(wakeImp), "v@:@")
    })
}

@cfg(target_os = "macos")
func appDelegateClass() -> Class {
    defineClass("VertexAppDelegate", "NSObject", func(b: &mut ClassBuilder) {
        add(b, "applicationShouldTerminate:", u3(appShouldTerminate), "Q@:@")
        let reopen: extern "C" func(*mut c_void, *mut c_void, *mut c_void, uint8) -> uint8 = appShouldHandleReopen
        add(b, "applicationShouldHandleReopen:hasVisibleWindows:", unsafe { transmute(reopen) }, "B@:@B")
        let open: extern "C" func(*mut c_void, *mut c_void, *mut c_void, *mut c_void) = appOpenUrls
        add(b, "application:openURLs:", unsafe { transmute(open) }, "v@:@@")
        add(b, "applicationDidChangeScreenParameters:", v3(appScreensChanged), "v@:@")
    })
}

@cfg(target_os = "macos")
func windowDelegateClass() -> Class {
    defineClass("VertexWindowDelegate", "NSObject", func(b: &mut ClassBuilder) {
        add(b, "windowShouldClose:", b3(windowShouldClose), "B@:@")
        add(b, "windowWillClose:", v3(windowWillClose), "v@:@")
        add(b, "windowDidResize:", v3(windowDidResize), "v@:@")
        add(b, "windowDidMove:", v3(windowDidMove), "v@:@")
        add(b, "windowDidBecomeKey:", v3(windowDidBecomeKey), "v@:@")
        add(b, "windowDidResignKey:", v3(windowDidResignKey), "v@:@")
        add(b, "windowDidChangeBackingProperties:", v3(windowDidChangeBacking), "v@:@")
        add(b, "windowDidChangeOcclusionState:", v3(windowDidChangeOcclusion), "v@:@")
    })
}

@cfg(target_os = "macos")
func viewClass() -> Class {
    defineClass("VertexView", "NSView", func(b: &mut ClassBuilder) {
        add(b, "isFlipped", b2(yesImp), "B@:")
        add(b, "acceptsFirstResponder", b2(yesImp), "B@:")
        add(b, "acceptsFirstMouse:", b3(yesImp3), "B@:@")
        add(b, "keyDown:", v3(viewKeyDown), "v@:@")
        add(b, "keyUp:", v3(viewKeyUp), "v@:@")
        add(b, "flagsChanged:", v3(viewFlagsChanged), "v@:@")
        add(b, "mouseDown:", v3(viewMouseDown), "v@:@")
        add(b, "mouseUp:", v3(viewMouseUp), "v@:@")
        add(b, "rightMouseDown:", v3(viewMouseDown), "v@:@")
        add(b, "rightMouseUp:", v3(viewMouseUp), "v@:@")
        add(b, "otherMouseDown:", v3(viewMouseDown), "v@:@")
        add(b, "otherMouseUp:", v3(viewMouseUp), "v@:@")
        add(b, "mouseMoved:", v3(viewMouseMoved), "v@:@")
        add(b, "mouseDragged:", v3(viewMouseMoved), "v@:@")
        add(b, "rightMouseDragged:", v3(viewMouseMoved), "v@:@")
        add(b, "otherMouseDragged:", v3(viewMouseMoved), "v@:@")
        add(b, "mouseEntered:", v3(viewMouseEntered), "v@:@")
        add(b, "mouseExited:", v3(viewMouseExited), "v@:@")
        add(b, "scrollWheel:", v3(viewScrollWheel), "v@:@")
        add(b, "viewDidChangeEffectiveAppearance", v2(viewAppearanceChanged), "v@:")
        add(b, "draggingEntered:", u3(viewDraggingEntered), "Q@:@")
        add(b, "draggingExited:", v3(viewDraggingExited), "v@:@")
        add(b, "prepareForDragOperation:", b3(yesImp3), "B@:@")
        add(b, "performDragOperation:", b3(viewPerformDrag), "B@:@")
        add(b, "vertexFrame:", v3(viewFrame), "v@:@")
    })
}

@cfg(target_os = "macos")
extern "C" func yesImp(_this: *mut c_void, _cmd: *mut c_void) -> uint8 { 1 }

@cfg(target_os = "macos")
extern "C" func yesImp3(_this: *mut c_void, _cmd: *mut c_void, _arg: *mut c_void) -> uint8 { 1 }

// ---------------------------------------------------------------------------
// App delegate
// ---------------------------------------------------------------------------

@cfg(target_os = "macos")
extern "C" func appShouldTerminate(_this: *mut c_void, _cmd: *mut c_void, _app: *mut c_void) -> uint64 {
    // Quitting is `main` returning; tell the program and cancel. A program
    // that doesn't watch `window.events()` gets `CloseRequested` on every
    // window instead, so the usual window loop still ends.
    if !broadcast(SystemEvent.QuitRequested) {
        match platform() {
            Some(p) => {
                let all: Vec<Rc<Shared>> = p.windows.borrow().iter().map(func(e: &Entry) -> Rc<Shared> { e.shared.clone() }).collect()
                for shared in all {
                    shared.push(Event.CloseRequested)
                }
            }
            None => {}
        }
    }
    NS_TERMINATE_CANCEL
}

@cfg(target_os = "macos")
extern "C" func appShouldHandleReopen(_this: *mut c_void, _cmd: *mut c_void, _app: *mut c_void, hasVisible: uint8) -> uint8 {
    if hasVisible == 0 {
        let _ = broadcast(SystemEvent.Reopened)
    }
    1
}

@cfg(target_os = "macos")
extern "C" func appOpenUrls(_this: *mut c_void, _cmd: *mut c_void, _app: *mut c_void, urls: *mut c_void) {
    var out: Vec<string> = Vec.new()
    match unsafe { Retained<NSArray>.retain(urls) } {
        Some(arr) => {
            let n = NSArray.count(&arr)
            var i: uint64 = 0
            while i < n {
                match unsafe { Retained<NSURL>.retain(NSArray.objectAtIndexRaw(&arr, i)) } {
                    Some(url) => {
                        if NSURL.isFileUrl(&url) {
                            out.push(NSURL.path(&url))
                        } else {
                            out.push(NSURL.absoluteString(&url))
                        }
                    }
                    None => {}
                }
                i += 1
            }
        }
        None => {}
    }
    let _ = broadcast(SystemEvent.OpenedUrls(out))
}

@cfg(target_os = "macos")
extern "C" func appScreensChanged(_this: *mut c_void, _cmd: *mut c_void, _note: *mut c_void) {
    let _ = broadcast(SystemEvent.MonitorsChanged)
}

// ---------------------------------------------------------------------------
// Window delegate
// ---------------------------------------------------------------------------

@cfg(target_os = "macos")
func byDelegate(this: *mut c_void) -> Option<(Rc<Shared>, Rc<MacWindow>)> {
    match platform() {
        Some(p) => p.find(nullMut<c_void>(), this)
        None => None
    }
}

@cfg(target_os = "macos")
extern "C" func windowShouldClose(this: *mut c_void, _cmd: *mut c_void, _sender: *mut c_void) -> uint8 {
    match byDelegate(this) {
        Some((shared, _)) => shared.push(Event.CloseRequested)
        None => {}
    }
    // The window closes when the program drops it.
    0
}

@cfg(target_os = "macos")
extern "C" func windowWillClose(this: *mut c_void, _cmd: *mut c_void, _note: *mut c_void) {
    match byDelegate(this) {
        Some((shared, state)) => {
            if !state.closing.get() {
                shared.markClosed()
            }
        }
        None => {}
    }
}

@cfg(target_os = "macos")
extern "C" func windowDidResize(this: *mut c_void, _cmd: *mut c_void, _note: *mut c_void) {
    match byDelegate(this) {
        Some((shared, state)) => {
            let size = state.surfaceSize()
            if size != state.lastSize.get() {
                state.lastSize.set(size)
                shared.push(Event.Resized(size))
                shared.push(Event.RedrawRequested)
                // During live resize AppKit is in its own loop and wants the
                // new frame drawn before this returns: run the waiting task now.
                task.drainMain()
            }
        }
        None => {}
    }
}

@cfg(target_os = "macos")
extern "C" func windowDidMove(this: *mut c_void, _cmd: *mut c_void, _note: *mut c_void) {
    match byDelegate(this) {
        Some((shared, state)) => match state.position() {
            Some(p) => shared.push(Event.Moved(p))
            None => {}
        }
        None => {}
    }
}

@cfg(target_os = "macos")
extern "C" func windowDidBecomeKey(this: *mut c_void, _cmd: *mut c_void, _note: *mut c_void) {
    match byDelegate(this) {
        Some((shared, _)) => shared.push(Event.Focused(true))
        None => {}
    }
}

@cfg(target_os = "macos")
extern "C" func windowDidResignKey(this: *mut c_void, _cmd: *mut c_void, _note: *mut c_void) {
    match byDelegate(this) {
        Some((shared, _)) => shared.push(Event.Focused(false))
        None => {}
    }
}

@cfg(target_os = "macos")
extern "C" func windowDidChangeBacking(this: *mut c_void, _cmd: *mut c_void, _note: *mut c_void) {
    match byDelegate(this) {
        Some((shared, state)) => {
            let scale = NSWindow.backingScaleFactor(&state.nsWindow)
            if scale != state.lastScale.get() {
                state.lastScale.set(scale)
                CAMetalLayer.setContentsScale(&state.layer, scale)
                shared.push(Event.ScaleFactorChanged(scale))
                let size = state.surfaceSize()
                state.lastSize.set(size)
                shared.push(Event.Resized(size))
            }
        }
        None => {}
    }
}

@cfg(target_os = "macos")
extern "C" func windowDidChangeOcclusion(this: *mut c_void, _cmd: *mut c_void, _note: *mut c_void) {
    match byDelegate(this) {
        Some((shared, state)) => {
            let visible = (NSWindow.occlusionState(&state.nsWindow) & NS_WINDOW_OCCLUSION_STATE_VISIBLE) != 0
            shared.push(Event.Occluded(!visible))
        }
        None => {}
    }
}

// ---------------------------------------------------------------------------
// View: keyboard, pointer, scroll, appearance, drops, frames
// ---------------------------------------------------------------------------

@cfg(target_os = "macos")
func byView(this: *mut c_void) -> Option<(Rc<Shared>, Rc<MacWindow>)> {
    match platform() {
        Some(p) => p.find(this, nullMut<c_void>())
        None => None
    }
}

@cfg(target_os = "macos")
func event(raw: *mut c_void) -> Option<Retained<NSEvent>> {
    unsafe { Retained<NSEvent>.retain(raw) }
}

@cfg(target_os = "macos")
extern "C" func viewKeyDown(this: *mut c_void, _cmd: *mut c_void, ev: *mut c_void) {
    match (byView(this), event(ev)) {
        (Some((shared, _)), Some(e)) => shared.push(Event.KeyDown(keyEvent(&e, true)))
        _ => {}
    }
}

@cfg(target_os = "macos")
extern "C" func viewKeyUp(this: *mut c_void, _cmd: *mut c_void, ev: *mut c_void) {
    match (byView(this), event(ev)) {
        (Some((shared, _)), Some(e)) => shared.push(Event.KeyUp(keyEvent(&e, false)))
        _ => {}
    }
}

@cfg(target_os = "macos")
extern "C" func viewFlagsChanged(this: *mut c_void, _cmd: *mut c_void, ev: *mut c_void) {
    match (byView(this), event(ev)) {
        (Some((shared, _)), Some(e)) => {
            let flags = NSEvent.modifierFlags(&e)
            let code = macKeyCode(NSEvent.keyCode(&e))
            // A modifier key went down or up: which, from its flag.
            let flag = match code {
                KeyCode.ShiftLeft => NS_EVENT_MOD_SHIFT
                KeyCode.ShiftRight => NS_EVENT_MOD_SHIFT
                KeyCode.ControlLeft => NS_EVENT_MOD_CONTROL
                KeyCode.ControlRight => NS_EVENT_MOD_CONTROL
                KeyCode.AltLeft => NS_EVENT_MOD_OPTION
                KeyCode.AltRight => NS_EVENT_MOD_OPTION
                KeyCode.SuperLeft => NS_EVENT_MOD_COMMAND
                KeyCode.SuperRight => NS_EVENT_MOD_COMMAND
                KeyCode.CapsLock => NS_EVENT_MOD_CAPS_LOCK
                _ => 0
            }
            if flag != 0 {
                let key = KeyEvent {
                    key: Key.Named(namedFor(code).unwrapOr(NamedKey.Shift)),
                    code,
                    location: locationFor(code),
                    text: None,
                    repeat: false,
                    modifiers: decodeModifiers(flags),
                }
                if (flags & flag) != 0 {
                    shared.push(Event.KeyDown(key))
                } else {
                    shared.push(Event.KeyUp(key))
                }
            }
            shared.push(Event.ModifiersChanged(decodeModifiers(flags)))
        }
        _ => {}
    }
}

@cfg(target_os = "macos")
func buttonOf(e: &Retained<NSEvent>) -> MouseButton {
    match NSEvent.buttonNumber(e) {
        0 => MouseButton.Left
        1 => MouseButton.Right
        2 => MouseButton.Middle
        3 => MouseButton.Back
        4 => MouseButton.Forward
        n => MouseButton.Other(n as uint16)
    }
}

/// Whether `e` is a mouse button, move or drag event (`LeftMouseDown`
/// through `RightMouseDragged`, `OtherMouseDown` through `OtherMouseDragged`):
/// the only pointer events AppKit lets `subtype` be read from. Enter, exit
/// and scroll events throw `NSInternalInconsistencyException` instead.
@cfg(target_os = "macos")
func hasMouseSubtype(e: &Retained<NSEvent>) -> bool {
    let t = NSEvent.eventType(e)
    (t >= NS_EVENT_LEFT_MOUSE_DOWN && t <= NS_EVENT_RIGHT_MOUSE_DRAGGED) || (t >= NS_EVENT_OTHER_MOUSE_DOWN && t <= NS_EVENT_OTHER_MOUSE_DRAGGED)
}

@cfg(target_os = "macos")
func pointerAt(state: &MacWindow, e: &Retained<NSEvent>, button: Option<MouseButton>) -> PointerEvent {
    let pt = NSView.convertPointFromWindow(&state.view, NSEvent.locationInWindow(e))
    let isPen = hasMouseSubtype(e) && NSEvent.subtype(e) == NS_EVENT_SUBTYPE_TABLET_POINT
    let pressure = if isPen {
        NSEvent.pressure(e)
    } else if state.buttons.get() != 0 {
        0.5
    } else {
        0.0
    }
    PointerEvent {
        id: PointerId.MOUSE,
        kind: if isPen { PointerKind.Pen } else { PointerKind.Mouse },
        position: LogicalPosition.new(pt.x, pt.y),
        button,
        pressure,
        isPrimary: true,
        modifiers: decodeModifiers(NSEvent.modifierFlags(e)),
    }
}

@cfg(target_os = "macos")
extern "C" func viewMouseDown(this: *mut c_void, _cmd: *mut c_void, ev: *mut c_void) {
    match (byView(this), event(ev)) {
        (Some((shared, state)), Some(e)) => {
            let b = buttonOf(&e)
            state.buttons.set(state.buttons.get() | buttonBit(b))
            shared.push(Event.PointerDown(pointerAt(&state, &e, Some(b))))
        }
        _ => {}
    }
}

@cfg(target_os = "macos")
extern "C" func viewMouseUp(this: *mut c_void, _cmd: *mut c_void, ev: *mut c_void) {
    match (byView(this), event(ev)) {
        (Some((shared, state)), Some(e)) => {
            let b = buttonOf(&e)
            state.buttons.set(state.buttons.get() & !buttonBit(b))
            shared.push(Event.PointerUp(pointerAt(&state, &e, Some(b))))
        }
        _ => {}
    }
}

@cfg(target_os = "macos")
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

@cfg(target_os = "macos")
extern "C" func viewMouseMoved(this: *mut c_void, _cmd: *mut c_void, ev: *mut c_void) {
    match (byView(this), event(ev)) {
        (Some((shared, state)), Some(e)) => {
            if state.grab.get() == CursorGrab.Locked {
                shared.push(Event.MouseMotion(NSEvent.deltaX(&e), NSEvent.deltaY(&e)))
            } else {
                shared.push(Event.PointerMoved(pointerAt(&state, &e, None)))
            }
        }
        _ => {}
    }
}

@cfg(target_os = "macos")
extern "C" func viewMouseEntered(this: *mut c_void, _cmd: *mut c_void, ev: *mut c_void) {
    match (byView(this), event(ev)) {
        (Some((shared, state)), Some(e)) => {
            state.applyCursor()
            shared.push(Event.PointerEntered(pointerAt(&state, &e, None)))
        }
        _ => {}
    }
}

@cfg(target_os = "macos")
extern "C" func viewMouseExited(this: *mut c_void, _cmd: *mut c_void, ev: *mut c_void) {
    match (byView(this), event(ev)) {
        (Some((shared, state)), Some(e)) => {
            state.releaseCursor()
            shared.push(Event.PointerLeft(pointerAt(&state, &e, None)))
        }
        _ => {}
    }
}

@cfg(target_os = "macos")
extern "C" func viewScrollWheel(this: *mut c_void, _cmd: *mut c_void, ev: *mut c_void) {
    match (byView(this), event(ev)) {
        (Some((shared, state)), Some(e)) => {
            // W3C signs: positive y scrolls down; AppKit's are the reverse.
            let dx = 0.0 - NSEvent.scrollingDeltaX(&e)
            let dy = 0.0 - NSEvent.scrollingDeltaY(&e)
            let delta = if NSEvent.hasPreciseScrollingDeltas(&e) {
                ScrollDelta.Pixels(dx, dy)
            } else {
                ScrollDelta.Lines(dx, dy)
            }
            let phase = scrollPhase(NSEvent.phase(&e), NSEvent.momentumPhase(&e))
            let p = pointerAt(&state, &e, None)
            shared.push(Event.Scroll(ScrollEvent { delta, phase, position: p.position, modifiers: p.modifiers }))
        }
        _ => {}
    }
}

@cfg(target_os = "macos")
func scrollPhase(phase: uint64, momentum: uint64) -> ScrollPhase {
    if momentum != 0 {
        return ScrollPhase.Momentum
    }
    if (phase & (NS_EVENT_PHASE_BEGAN | NS_EVENT_PHASE_MAY_BEGIN)) != 0 {
        ScrollPhase.Started
    } else if (phase & (NS_EVENT_PHASE_ENDED | NS_EVENT_PHASE_CANCELLED)) != 0 {
        ScrollPhase.Ended
    } else {
        ScrollPhase.Moved
    }
}

@cfg(target_os = "macos")
extern "C" func viewAppearanceChanged(this: *mut c_void, _cmd: *mut c_void) {
    match byView(this) {
        Some((shared, state)) => {
            let theme = if NSView.isDarkAppearance(&state.view) { Theme.Dark } else { Theme.Light }
            if theme != state.theme.get() {
                state.theme.set(theme)
                shared.push(Event.ThemeChanged(theme))
            }
            let _ = broadcast(SystemEvent.ThemeChanged(platformTheme()))
        }
        None => {}
    }
}

/// The file paths on a drag's pasteboard.
@cfg(target_os = "macos")
func draggedPaths(info: *mut c_void) -> Vec<Path> {
    var out: Vec<Path> = Vec.new()
    let pb = unsafe { send0(info, Sel.register("draggingPasteboard")) }
    if pb.isNull() {
        return out
    }
    let classes = NSArray.fromRaws(&[Class.getOrPanic("NSURL").asRaw()])
    let arrRaw = unsafe {
        sendPtr2(pb, Sel.register("readObjectsForClasses:options:"), classes.asRaw(), nullMut<c_void>())
    }
    match unsafe { Retained<NSArray>.retain(arrRaw) } {
        Some(arr) => {
            let n = NSArray.count(&arr)
            var i: uint64 = 0
            while i < n {
                match unsafe { Retained<NSURL>.retain(NSArray.objectAtIndexRaw(&arr, i)) } {
                    Some(url) => {
                        if NSURL.isFileUrl(&url) {
                            out.push(Path.fromString(NSURL.path(&url)))
                        }
                    }
                    None => {}
                }
                i += 1
            }
        }
        None => {}
    }
    out
}

@cfg(target_os = "macos")
extern "C" func viewDraggingEntered(this: *mut c_void, _cmd: *mut c_void, info: *mut c_void) -> uint64 {
    match byView(this) {
        Some((shared, _)) => {
            let paths = draggedPaths(info)
            if paths.isEmpty() {
                return 0
            }
            shared.push(Event.FilesHovered(paths))
            NS_DRAG_OPERATION_COPY
        }
        None => 0
    }
}

@cfg(target_os = "macos")
extern "C" func viewDraggingExited(this: *mut c_void, _cmd: *mut c_void, _info: *mut c_void) {
    match byView(this) {
        Some((shared, _)) => shared.push(Event.FilesHoverCancelled)
        None => {}
    }
}

@cfg(target_os = "macos")
extern "C" func viewPerformDrag(this: *mut c_void, _cmd: *mut c_void, info: *mut c_void) -> uint8 {
    match byView(this) {
        Some((shared, _)) => {
            shared.push(Event.FilesDropped(draggedPaths(info)))
            1
        }
        None => 0
    }
}

/// `-[VertexView vertexFrame:]`, from the view's display link.
@cfg(target_os = "macos")
extern "C" func viewFrame(this: *mut c_void, _cmd: *mut c_void, _link: *mut c_void) {
    match byView(this) {
        Some((shared, state)) => {
            let frame = match &*state.link.borrow() {
                Some(link) => {
                    CADisplayLink.setPaused(link, true)
                    let interval = CADisplayLink.targetTimestamp(link) - CADisplayLink.timestamp(link)
                    frameIn(if interval > 0.0 { interval } else { 1.0 / 60.0 })
                }
                None => frameIn(1.0 / 60.0)
            }
            shared.pushFrame(frame)
        }
        None => {}
    }
}

/// A frame due one `interval` (seconds) from now.
@cfg(target_os = "macos")
func frameIn(interval: float64) -> Frame {
    let d = Duration.fromSecsF64(interval)
    let now = Instant.now()
    Frame { time: now.checkedAdd(d).unwrapOr(now), interval: d }
}

// ---------------------------------------------------------------------------
// Keys
// ---------------------------------------------------------------------------

@cfg(target_os = "macos")
func decodeModifiers(flags: uint64) -> Modifiers {
    var m = Modifiers.NONE
    if (flags & NS_EVENT_MOD_SHIFT) != 0 { m = m.union(Modifiers.SHIFT) }
    if (flags & NS_EVENT_MOD_CONTROL) != 0 { m = m.union(Modifiers.CONTROL) }
    if (flags & NS_EVENT_MOD_OPTION) != 0 { m = m.union(Modifiers.ALT) }
    if (flags & NS_EVENT_MOD_COMMAND) != 0 { m = m.union(Modifiers.SUPER) }
    m
}

@cfg(target_os = "macos")
func keyEvent(e: &Retained<NSEvent>, down: bool) -> KeyEvent {
    let code = macKeyCode(NSEvent.keyCode(e))
    let modifiers = decodeModifiers(NSEvent.modifierFlags(e))
    let key = match namedFor(code) {
        Some(n) => Key.Named(n)
        None => {
            let chars = NSEvent.charactersIgnoringModifiers(e)
            if isPrintable(&chars) { Key.Character(chars) } else { Key.Unidentified }
        }
    }
    let text = if down && !modifiers.control() && !modifiers.superKey() {
        let chars = NSEvent.characters(e)
        if isPrintable(&chars) { Some(chars) } else { None }
    } else {
        None
    }
    KeyEvent {
        key,
        code,
        location: locationFor(code),
        text,
        repeat: down && NSEvent.isRepeat(e),
        modifiers,
    }
}

/// False for empty strings, control characters and AppKit's private-use
/// function-key characters (U+F700–U+F8FF).
@cfg(target_os = "macos")
func isPrintable(s: &string) -> bool {
    match s.chars().next() {
        Some(c) => {
            let v = c as uint32
            v >= 0x20 && v != 0x7F && !(v >= 0xF700 && v <= 0xF8FF)
        }
        None => false
    }
}

@cfg(target_os = "macos")
func locationFor(code: KeyCode) -> KeyLocation {
    match code {
        KeyCode.ShiftLeft => KeyLocation.Left
        KeyCode.ControlLeft => KeyLocation.Left
        KeyCode.AltLeft => KeyLocation.Left
        KeyCode.SuperLeft => KeyLocation.Left
        KeyCode.ShiftRight => KeyLocation.Right
        KeyCode.ControlRight => KeyLocation.Right
        KeyCode.AltRight => KeyLocation.Right
        KeyCode.SuperRight => KeyLocation.Right
        KeyCode.Numpad0 => KeyLocation.Numpad
        KeyCode.Numpad1 => KeyLocation.Numpad
        KeyCode.Numpad2 => KeyLocation.Numpad
        KeyCode.Numpad3 => KeyLocation.Numpad
        KeyCode.Numpad4 => KeyLocation.Numpad
        KeyCode.Numpad5 => KeyLocation.Numpad
        KeyCode.Numpad6 => KeyLocation.Numpad
        KeyCode.Numpad7 => KeyLocation.Numpad
        KeyCode.Numpad8 => KeyLocation.Numpad
        KeyCode.Numpad9 => KeyLocation.Numpad
        KeyCode.NumpadAdd => KeyLocation.Numpad
        KeyCode.NumpadSubtract => KeyLocation.Numpad
        KeyCode.NumpadMultiply => KeyLocation.Numpad
        KeyCode.NumpadDivide => KeyLocation.Numpad
        KeyCode.NumpadDecimal => KeyLocation.Numpad
        KeyCode.NumpadEnter => KeyLocation.Numpad
        KeyCode.NumpadEqual => KeyLocation.Numpad
        KeyCode.NumLock => KeyLocation.Numpad
        _ => KeyLocation.Standard
    }
}

/// The named key a physical key always produces, if it's not a character key.
@cfg(target_os = "macos")
func namedFor(code: KeyCode) -> Option<NamedKey> {
    match code {
        KeyCode.Escape => Some(NamedKey.Escape)
        KeyCode.Enter => Some(NamedKey.Enter)
        KeyCode.NumpadEnter => Some(NamedKey.Enter)
        KeyCode.Tab => Some(NamedKey.Tab)
        KeyCode.Backspace => Some(NamedKey.Backspace)
        KeyCode.Space => Some(NamedKey.Space)
        KeyCode.Delete => Some(NamedKey.Delete)
        KeyCode.Help => Some(NamedKey.Insert)
        KeyCode.ArrowUp => Some(NamedKey.ArrowUp)
        KeyCode.ArrowDown => Some(NamedKey.ArrowDown)
        KeyCode.ArrowLeft => Some(NamedKey.ArrowLeft)
        KeyCode.ArrowRight => Some(NamedKey.ArrowRight)
        KeyCode.Home => Some(NamedKey.Home)
        KeyCode.End => Some(NamedKey.End)
        KeyCode.PageUp => Some(NamedKey.PageUp)
        KeyCode.PageDown => Some(NamedKey.PageDown)
        KeyCode.ShiftLeft => Some(NamedKey.Shift)
        KeyCode.ShiftRight => Some(NamedKey.Shift)
        KeyCode.ControlLeft => Some(NamedKey.Control)
        KeyCode.ControlRight => Some(NamedKey.Control)
        KeyCode.AltLeft => Some(NamedKey.Alt)
        KeyCode.AltRight => Some(NamedKey.Alt)
        KeyCode.SuperLeft => Some(NamedKey.Super)
        KeyCode.SuperRight => Some(NamedKey.Super)
        KeyCode.CapsLock => Some(NamedKey.CapsLock)
        KeyCode.NumLock => Some(NamedKey.NumLock)
        KeyCode.Fn => Some(NamedKey.Fn)
        KeyCode.ContextMenu => Some(NamedKey.ContextMenu)
        KeyCode.F1 => Some(NamedKey.F1)
        KeyCode.F2 => Some(NamedKey.F2)
        KeyCode.F3 => Some(NamedKey.F3)
        KeyCode.F4 => Some(NamedKey.F4)
        KeyCode.F5 => Some(NamedKey.F5)
        KeyCode.F6 => Some(NamedKey.F6)
        KeyCode.F7 => Some(NamedKey.F7)
        KeyCode.F8 => Some(NamedKey.F8)
        KeyCode.F9 => Some(NamedKey.F9)
        KeyCode.F10 => Some(NamedKey.F10)
        KeyCode.F11 => Some(NamedKey.F11)
        KeyCode.F12 => Some(NamedKey.F12)
        KeyCode.F13 => Some(NamedKey.F13)
        KeyCode.F14 => Some(NamedKey.F14)
        KeyCode.F15 => Some(NamedKey.F15)
        KeyCode.F16 => Some(NamedKey.F16)
        KeyCode.F17 => Some(NamedKey.F17)
        KeyCode.F18 => Some(NamedKey.F18)
        KeyCode.F19 => Some(NamedKey.F19)
        KeyCode.F20 => Some(NamedKey.F20)
        _ => None
    }
}

/// macOS virtual key codes (`kVK_*`) to W3C codes.
@cfg(target_os = "macos")
func macKeyCode(code: uint16) -> KeyCode {
    match code {
        0 => KeyCode.KeyA
        11 => KeyCode.KeyB
        8 => KeyCode.KeyC
        2 => KeyCode.KeyD
        14 => KeyCode.KeyE
        3 => KeyCode.KeyF
        5 => KeyCode.KeyG
        4 => KeyCode.KeyH
        34 => KeyCode.KeyI
        38 => KeyCode.KeyJ
        40 => KeyCode.KeyK
        37 => KeyCode.KeyL
        46 => KeyCode.KeyM
        45 => KeyCode.KeyN
        31 => KeyCode.KeyO
        35 => KeyCode.KeyP
        12 => KeyCode.KeyQ
        15 => KeyCode.KeyR
        1 => KeyCode.KeyS
        17 => KeyCode.KeyT
        32 => KeyCode.KeyU
        9 => KeyCode.KeyV
        13 => KeyCode.KeyW
        7 => KeyCode.KeyX
        16 => KeyCode.KeyY
        6 => KeyCode.KeyZ
        29 => KeyCode.Digit0
        18 => KeyCode.Digit1
        19 => KeyCode.Digit2
        20 => KeyCode.Digit3
        21 => KeyCode.Digit4
        23 => KeyCode.Digit5
        22 => KeyCode.Digit6
        26 => KeyCode.Digit7
        28 => KeyCode.Digit8
        25 => KeyCode.Digit9
        53 => KeyCode.Escape
        36 => KeyCode.Enter
        48 => KeyCode.Tab
        51 => KeyCode.Backspace
        49 => KeyCode.Space
        27 => KeyCode.Minus
        24 => KeyCode.Equal
        33 => KeyCode.BracketLeft
        30 => KeyCode.BracketRight
        42 => KeyCode.Backslash
        10 => KeyCode.IntlBackslash
        41 => KeyCode.Semicolon
        39 => KeyCode.Quote
        50 => KeyCode.Backquote
        43 => KeyCode.Comma
        47 => KeyCode.Period
        44 => KeyCode.Slash
        57 => KeyCode.CapsLock
        56 => KeyCode.ShiftLeft
        60 => KeyCode.ShiftRight
        59 => KeyCode.ControlLeft
        62 => KeyCode.ControlRight
        58 => KeyCode.AltLeft
        61 => KeyCode.AltRight
        55 => KeyCode.SuperLeft
        54 => KeyCode.SuperRight
        63 => KeyCode.Fn
        110 => KeyCode.ContextMenu
        126 => KeyCode.ArrowUp
        125 => KeyCode.ArrowDown
        123 => KeyCode.ArrowLeft
        124 => KeyCode.ArrowRight
        115 => KeyCode.Home
        119 => KeyCode.End
        116 => KeyCode.PageUp
        121 => KeyCode.PageDown
        114 => KeyCode.Help
        117 => KeyCode.Delete
        71 => KeyCode.NumLock
        82 => KeyCode.Numpad0
        83 => KeyCode.Numpad1
        84 => KeyCode.Numpad2
        85 => KeyCode.Numpad3
        86 => KeyCode.Numpad4
        87 => KeyCode.Numpad5
        88 => KeyCode.Numpad6
        89 => KeyCode.Numpad7
        91 => KeyCode.Numpad8
        92 => KeyCode.Numpad9
        69 => KeyCode.NumpadAdd
        78 => KeyCode.NumpadSubtract
        67 => KeyCode.NumpadMultiply
        75 => KeyCode.NumpadDivide
        65 => KeyCode.NumpadDecimal
        76 => KeyCode.NumpadEnter
        81 => KeyCode.NumpadEqual
        122 => KeyCode.F1
        120 => KeyCode.F2
        99 => KeyCode.F3
        118 => KeyCode.F4
        96 => KeyCode.F5
        97 => KeyCode.F6
        98 => KeyCode.F7
        100 => KeyCode.F8
        101 => KeyCode.F9
        109 => KeyCode.F10
        103 => KeyCode.F11
        111 => KeyCode.F12
        105 => KeyCode.F13
        107 => KeyCode.F14
        113 => KeyCode.F15
        106 => KeyCode.F16
        64 => KeyCode.F17
        79 => KeyCode.F18
        80 => KeyCode.F19
        90 => KeyCode.F20
        other => KeyCode.Unidentified(other as uint32)
    }
}

// ---------------------------------------------------------------------------
// Windows
// ---------------------------------------------------------------------------

/// One window's AppKit objects and the state its callbacks track.
@cfg(target_os = "macos")
struct MacWindow {
    nsWindow: Retained<NSWindow>
    view: Retained<NSView>
    delegate: *mut c_void
    layer: Retained<CAMetalLayer>
    link: RefCell<Option<Retained<CADisplayLink>>>
    frameTimer: Cell<bool>
    lastScale: Cell<float64>
    lastSize: Cell<PhysicalSize>
    buttons: Cell<uint32>
    cursor: Cell<Cursor>
    cursorHidden: Cell<bool>
    grab: Cell<CursorGrab>
    theme: Cell<Theme>
    imeAllowed: Cell<bool>
    closing: Cell<bool>
}

@cfg(target_os = "macos")
implement MacWindow {
    func size(&self) -> LogicalSize {
        let r = NSView.frame(&self.view)
        LogicalSize.new(r.size.width, r.size.height)
    }

    func surfaceSize(&self) -> PhysicalSize {
        self.size().toPhysical(NSWindow.backingScaleFactor(&self.nsWindow))
    }

    func position(&self) -> Option<LogicalPosition> {
        let f = NSWindow.frame(&self.nsWindow)
        Some(LogicalPosition.new(f.origin.x, primaryHeight() - (f.origin.y + f.size.height)))
    }

    /// Shows this window's cursor; called when the pointer enters it.
    func applyCursor(&self) {
        match self.cursor.get() {
            Cursor.Hidden => {
                if !self.cursorHidden.get() {
                    NSCursor.hide()
                    self.cursorHidden.set(true)
                }
            }
            c => {
                if self.cursorHidden.get() {
                    NSCursor.unhide()
                    self.cursorHidden.set(false)
                }
                NSCursor.setNamed(cursorSelector(c))
            }
        }
    }

    /// Puts the system cursor back; called when the pointer leaves.
    func releaseCursor(&self) {
        if self.cursorHidden.get() {
            NSCursor.unhide()
            self.cursorHidden.set(false)
        }
        NSCursor.setNamed("arrowCursor")
    }
}

@cfg(target_os = "macos")
func cursorSelector(c: Cursor) -> &static string {
    match c {
        Cursor.Default => "arrowCursor"
        Cursor.Pointer => "pointingHandCursor"
        Cursor.Text => "IBeamCursor"
        Cursor.Crosshair => "crosshairCursor"
        Cursor.Move => "openHandCursor"
        Cursor.NotAllowed => "operationNotAllowedCursor"
        Cursor.Wait => "arrowCursor"
        Cursor.Progress => "arrowCursor"
        Cursor.Help => "arrowCursor"
        Cursor.Grab => "openHandCursor"
        Cursor.Grabbing => "closedHandCursor"
        Cursor.ResizeNorthSouth => "resizeUpDownCursor"
        Cursor.ResizeEastWest => "resizeLeftRightCursor"
        Cursor.ResizeNorthEastSouthWest => "arrowCursor"
        Cursor.ResizeNorthWestSouthEast => "arrowCursor"
        Cursor.ResizeColumn => "resizeLeftRightCursor"
        Cursor.ResizeRow => "resizeUpDownCursor"
        Cursor.Hidden => "arrowCursor"
    }
}

/// The primary screen's height: AppKit's y axis points up from its bottom.
@cfg(target_os = "macos")
func primaryHeight() -> float64 {
    let screens = NSScreen.screens()
    if screens.isEmpty() {
        return 0.0
    }
    NSScreen.frame(&screens[0]).size.height
}

@cfg(target_os = "macos")
func styleMask(decorations: bool, resizable: bool) -> uint64 {
    var mask = if decorations {
        NS_WINDOW_STYLE_TITLED | NS_WINDOW_STYLE_CLOSABLE | NS_WINDOW_STYLE_MINIATURIZABLE
    } else {
        NS_WINDOW_STYLE_BORDERLESS
    }
    if resizable {
        mask = mask | NS_WINDOW_STYLE_RESIZABLE
    }
    mask
}

@cfg(target_os = "macos")
func appearanceName(theme: Theme) -> &static string {
    match theme {
        Theme.Light => "NSAppearanceNameAqua"
        Theme.Dark => "NSAppearanceNameDarkAqua"
    }
}

@cfg(target_os = "macos")
func osError(what: &string) -> Error {
    Error.new(ErrorKind.Os, what)
}

@cfg(target_os = "macos")
func platformOpen(options: &WindowOptions, shared: &Rc<Shared>) -> Result<Box<dyn Backend>> {
    let p = ensureStarted()?
    let _pool = AutoreleasePool.new()
    if options.visible {
        p.activate()
    }
    let content = CGRect.new(0.0, 0.0, options.size.width, options.size.height)
    let nsWindow = match NSWindow.new(p.mtm, content, styleMask(options.decorations, options.resizable)) {
        Some(w) => w
        None => return Err(osError("AppKit could not create a window"))
    }
    let view = match NSView.newOfClass(p.viewClass, content) {
        Some(v) => v
        None => return Err(osError("AppKit could not create the content view"))
    }
    let layer = match CAMetalLayer.new() {
        Some(l) => l
        None => return Err(osError("QuartzCore could not create a CAMetalLayer"))
    }
    let scale = NSWindow.backingScaleFactor(&nsWindow)
    CAMetalLayer.setContentsScale(&layer, scale)
    NSView.setWantsLayer(&view, true)
    NSView.setMetalLayer(&view, &layer)
    NSWindow.setContentView(&nsWindow, &view)
    NSWindow.makeFirstResponder(&nsWindow, &view)
    NSView.addMouseTracking(&view)
    NSWindow.registerForFileDrops(&nsWindow)
    NSWindow.setAcceptsMouseMovedEvents(&nsWindow, true)
    NSWindow.setTitle(&nsWindow, options.title.asStr())

    if options.transparent {
        CAMetalLayer.setOpaque(&layer, false)
        NSWindow.setOpaque(&nsWindow, false)
        NSWindow.setClearBackground(&nsWindow)
    }
    match options.minSize {
        Some(s) => NSWindow.setContentMinSize(&nsWindow, CGSize.new(s.width, s.height))
        None => {}
    }
    match options.maxSize {
        Some(s) => NSWindow.setContentMaxSize(&nsWindow, CGSize.new(s.width, s.height))
        None => {}
    }
    match options.theme {
        Some(t) => NSWindow.setAppearanceNamed(&nsWindow, Some(appearanceName(t)))
        None => {}
    }
    match options.position {
        Some(pos) => NSWindow.setFrameTopLeftPoint(&nsWindow, CGPoint.new(pos.x, primaryHeight() - pos.y))
        None => NSWindow.center(&nsWindow)
    }
    match options.parent {
        Some(id) => match p.nsWindowFor(id) {
            Some(parent) => NSWindow.addChildWindow(&parent, &nsWindow)
            None => {}
        }
        None => {}
    }

    let delegate = unsafe { allocInit(p.delegateClass) }
    let state = Rc.new(MacWindow {
        nsWindow: nsWindow.clone(),
        view: view.clone(),
        delegate,
        layer,
        link: RefCell.new(None),
        frameTimer: Cell.new(false),
        lastScale: Cell.new(scale),
        lastSize: Cell.new(LogicalSize.new(options.size.width, options.size.height).toPhysical(scale)),
        buttons: Cell.new(0),
        cursor: Cell.new(Cursor.Default),
        cursorHidden: Cell.new(false),
        grab: Cell.new(CursorGrab.None),
        theme: Cell.new(if NSView.isDarkAppearance(&view) { Theme.Dark } else { Theme.Light }),
        imeAllowed: Cell.new(false),
        closing: Cell.new(false),
    })
    p.windows.borrowMut().push(Entry {
        id: shared.id,
        view: view.asRaw(),
        delegate,
        shared: shared.clone(),
        state: state.clone(),
    })
    // The delegate goes on last, once callbacks can find the window.
    NSWindow.setDelegate(&nsWindow, delegate)

    if options.maximized {
        NSWindow.zoom(&nsWindow)
    }
    if options.visible {
        NSWindow.makeKeyAndOrderFront(&nsWindow)
    }
    if options.fullscreen.isSome() {
        NSWindow.toggleFullScreen(&nsWindow)
    }
    state.lastSize.set(state.surfaceSize())
    // The first frame is the program's to draw.
    shared.push(Event.RedrawRequested)
    let backend: Box<dyn Backend> = Box.new(MacBackend { shared: shared.clone(), state })
    Ok(backend)
}

@cfg(target_os = "macos")
struct MacBackend {
    shared: Rc<Shared>
    state: Rc<MacWindow>
}

@cfg(target_os = "macos")
implement Backend for MacBackend {
    func title(&self) -> string { NSWindow.title(&self.state.nsWindow) }

    func setTitle(&self, title: &string) {
        let _pool = AutoreleasePool.new()
        NSWindow.setTitle(&self.state.nsWindow, title)
    }

    func size(&self) -> LogicalSize { self.state.size() }

    func surfaceSize(&self) -> PhysicalSize { self.state.surfaceSize() }

    func frameSize(&self) -> LogicalSize {
        let f = NSWindow.frame(&self.state.nsWindow)
        LogicalSize.new(f.size.width, f.size.height)
    }

    func position(&self) -> Option<LogicalPosition> { self.state.position() }

    func scaleFactor(&self) -> float64 { NSWindow.backingScaleFactor(&self.state.nsWindow) }

    func setSize(&self, size: LogicalSize) {
        NSWindow.setContentSize(&self.state.nsWindow, CGSize.new(size.width, size.height))
    }

    func setMinSize(&self, size: Option<LogicalSize>) {
        let s = match size {
            Some(s) => CGSize.new(s.width, s.height)
            None => CGSize.zero()
        }
        NSWindow.setContentMinSize(&self.state.nsWindow, s)
    }

    func setMaxSize(&self, size: Option<LogicalSize>) {
        let s = match size {
            Some(s) => CGSize.new(s.width, s.height)
            None => CGSize.new(1000000.0, 1000000.0)
        }
        NSWindow.setContentMaxSize(&self.state.nsWindow, s)
    }

    func setPosition(&self, position: LogicalPosition) {
        NSWindow.setFrameTopLeftPoint(&self.state.nsWindow, CGPoint.new(position.x, primaryHeight() - position.y))
    }

    func monitor(&self) -> Option<Monitor> {
        let scr = NSWindow.screen(&self.state.nsWindow)?
        let screens = NSScreen.screens()
        let primary = !screens.isEmpty() && screens[0] == scr
        Some(readMonitor(&scr, primary))
    }

    func isVisible(&self) -> bool { NSWindow.isVisible(&self.state.nsWindow) }

    func setVisible(&self, visible: bool) {
        if visible {
            match platform() {
                Some(p) => p.activate()
                None => {}
            }
            NSWindow.makeKeyAndOrderFront(&self.state.nsWindow)
        } else {
            NSWindow.orderOut(&self.state.nsWindow)
        }
    }

    func isFocused(&self) -> bool { NSWindow.isKeyWindow(&self.state.nsWindow) }

    func focus(&self) {
        match platform() {
            Some(p) => {
                p.activate()
                NSApplication.activateIgnoringOtherApps(&p.app, true)
            }
            None => {}
        }
        NSWindow.makeKeyAndOrderFront(&self.state.nsWindow)
    }

    func isMaximized(&self) -> bool { NSWindow.isZoomed(&self.state.nsWindow) }

    func setMaximized(&self, maximized: bool) {
        if NSWindow.isZoomed(&self.state.nsWindow) != maximized {
            NSWindow.zoom(&self.state.nsWindow)
        }
    }

    func isMinimized(&self) -> bool { NSWindow.isMiniaturized(&self.state.nsWindow) }

    func setMinimized(&self, minimized: bool) {
        if minimized {
            NSWindow.miniaturize(&self.state.nsWindow)
        } else {
            NSWindow.deminiaturize(&self.state.nsWindow)
        }
    }

    func fullscreen(&self) -> Option<Fullscreen> {
        if (NSWindow.styleMask(&self.state.nsWindow) & NS_WINDOW_STYLE_FULLSCREEN) != 0 {
            Some(Fullscreen.Borderless(None))
        } else {
            None
        }
    }

    func setFullscreen(&self, mode: Option<Fullscreen>) {
        let isFullscreen = (NSWindow.styleMask(&self.state.nsWindow) & NS_WINDOW_STYLE_FULLSCREEN) != 0
        if isFullscreen != mode.isSome() {
            NSWindow.toggleFullScreen(&self.state.nsWindow)
        }
    }

    func setResizable(&self, resizable: bool) {
        var mask = NSWindow.styleMask(&self.state.nsWindow)
        mask = if resizable { mask | NS_WINDOW_STYLE_RESIZABLE } else { mask & !NS_WINDOW_STYLE_RESIZABLE }
        NSWindow.setStyleMask(&self.state.nsWindow, mask)
    }

    func setDecorations(&self, decorations: bool) {
        let mask = NSWindow.styleMask(&self.state.nsWindow)
        let resizable = (mask & NS_WINDOW_STYLE_RESIZABLE) != 0
        NSWindow.setStyleMask(&self.state.nsWindow, styleMask(decorations, resizable))
    }

    func theme(&self) -> Theme {
        if NSView.isDarkAppearance(&self.state.view) { Theme.Dark } else { Theme.Light }
    }

    func setTheme(&self, theme: Option<Theme>) {
        let name = match theme {
            Some(t) => Some(appearanceName(t))
            None => None
        }
        NSWindow.setAppearanceNamed(&self.state.nsWindow, name)
    }

    func setCursor(&self, cursor: Cursor) {
        self.state.cursor.set(cursor)
        self.state.applyCursor()
    }

    func setCursorGrab(&self, grab: CursorGrab) -> Result<()> {
        match grab {
            CursorGrab.None => {
                NSCursor.setAssociatedWithMouse(true)
            }
            CursorGrab.Confined => {
                return Err(Error.new(ErrorKind.Unsupported, "macOS can't confine the cursor; use CursorGrab.Locked"))
            }
            CursorGrab.Locked => {
                if !NSCursor.setAssociatedWithMouse(false) {
                    return Err(osError("CGAssociateMouseAndMouseCursorPosition failed"))
                }
            }
        }
        self.state.grab.set(grab)
        Ok(())
    }

    func setCursorPosition(&self, position: LogicalPosition) -> Result<()> {
        let frame = NSWindow.frame(&self.state.nsWindow)
        let content = NSWindow.contentRectForFrameRect(&self.state.nsWindow, frame)
        let top = primaryHeight() - (content.origin.y + content.size.height)
        if NSCursor.warp(CGPoint.new(content.origin.x + position.x, top + position.y)) {
            Ok(())
        } else {
            Err(osError("CGWarpMouseCursorPosition failed"))
        }
    }

    // Input methods (`NSTextInputClient`) arrive in a later phase; the
    // settings are kept so code written against them already works.
    func setImeAllowed(&self, allowed: bool) { self.state.imeAllowed.set(allowed) }

    func setImeCursorArea(&self, _position: LogicalPosition, _size: LogicalSize) {}

    func requestFrame(&self) {
        // A display link doesn't tick for a window that isn't on screen; pace
        // hidden windows by the clock so code waiting on frames still runs.
        if !NSWindow.isVisible(&self.state.nsWindow) {
            self.startFrameTimer()
            return
        }
        let existing = self.state.link.borrow().clone()
        match existing {
            Some(link) => {
                CADisplayLink.setPaused(&link, false)
                return
            }
            None => {}
        }
        match NSView.displayLink(&self.state.view, self.state.view.asRaw(), Sel.register("vertexFrame:")) {
            Some(link) => {
                CADisplayLink.addToMainRunLoop(&link)
                *self.state.link.borrowMut() = Some(link)
            }
            None => self.startFrameTimer()
        }
    }

    func windowHandle(&self) -> WindowHandle {
        WindowHandle.AppKit { nsView: self.state.view.asRaw(), metalLayer: self.state.layer.asRaw() }
    }

    func displayHandle(&self) -> DisplayHandle { DisplayHandle.AppKit }

    func close(&self) {
        let _pool = AutoreleasePool.new()
        self.state.closing.set(true)
        match self.state.link.borrowMut().take() {
            Some(link) => CADisplayLink.invalidate(&link)
            None => {}
        }
        if self.state.grab.get() == CursorGrab.Locked {
            NSCursor.setAssociatedWithMouse(true)
        }
        if self.state.cursorHidden.get() {
            NSCursor.unhide()
            self.state.cursorHidden.set(false)
        }
        NSWindow.setDelegate(&self.state.nsWindow, nullMut<c_void>())
        match platform() {
            Some(p) => p.unregister(self.shared.id)
            None => {}
        }
        NSWindow.orderOut(&self.state.nsWindow)
        NSWindow.close(&self.state.nsWindow)
        unsafe { send0(self.state.delegate, Sel.register("release")) }
    }
}

@cfg(target_os = "macos")
implement MacBackend {
    /// Times frames from the screen's refresh rate: for hidden windows, and
    /// before macOS 14, which has no `NSView.displayLink`.
    func startFrameTimer(&self) {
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
}

// ---------------------------------------------------------------------------
// Monitors and theme
// ---------------------------------------------------------------------------

@cfg(target_os = "macos")
func readMonitor(scr: &Retained<NSScreen>, primary: bool) -> Monitor {
    let f = NSScreen.frame(scr)
    let scale = NSScreen.backingScaleFactor(scr)
    let top = primaryHeight() - (f.origin.y + f.size.height)
    let hz = NSScreen.maximumFramesPerSecond(scr)
    Monitor.new(
        NSScreen.localizedName(scr),
        LogicalPosition.new(f.origin.x, top).toPhysical(scale),
        LogicalSize.new(f.size.width, f.size.height).toPhysical(scale),
        scale,
        if hz > 0 { Some(hz as float64) } else { None },
        primary,
    )
}

@cfg(target_os = "macos")
func platformMonitors() -> Vec<Monitor> {
    let _pool = AutoreleasePool.new()
    let screens = NSScreen.screens()
    var out: Vec<Monitor> = Vec.withCapacity(screens.len())
    var i: uint = 0
    while i < screens.len() {
        out.push(readMonitor(&screens[i], i == 0))
        i += 1
    }
    out
}

@cfg(target_os = "macos")
func platformTheme() -> Theme {
    match MainThread.current() {
        Some(mtm) => {
            let _pool = AutoreleasePool.new()
            match NSApplication.shared(mtm) {
                Some(app) => if NSApplication.isDarkAppearance(&app) { Theme.Dark } else { Theme.Light }
                None => Theme.Light
            }
        }
        None => Theme.Light
    }
}

// ---------------------------------------------------------------------------
// Clipboard
// ---------------------------------------------------------------------------

@cfg(target_os = "macos")
const UTF8_TEXT: &static string = "public.utf8-plain-text"

@cfg(target_os = "macos")
internal func platformReadText() -> Result<Option<string>> {
    let _pool = AutoreleasePool.new()
    match NSPasteboard.general() {
        Some(pb) => Ok(NSPasteboard.stringForType(&pb, UTF8_TEXT))
        None => Err(osError("the general pasteboard is unavailable"))
    }
}

@cfg(target_os = "macos")
internal func platformWriteText(text: &string) -> Result<()> {
    let _pool = AutoreleasePool.new()
    match NSPasteboard.general() {
        Some(pb) => {
            NSPasteboard.clearContents(&pb)
            if NSPasteboard.setStringForType(&pb, text, UTF8_TEXT) {
                Ok(())
            } else {
                Err(osError("the pasteboard refused the text"))
            }
        }
        None => Err(osError("the general pasteboard is unavailable"))
    }
}

@cfg(target_os = "macos")
internal func platformClearClipboard() -> Result<()> {
    let _pool = AutoreleasePool.new()
    match NSPasteboard.general() {
        Some(pb) => {
            NSPasteboard.clearContents(&pb)
            Ok(())
        }
        None => Err(osError("the general pasteboard is unavailable"))
    }
}

// ---------------------------------------------------------------------------
// Dialogs
// ---------------------------------------------------------------------------

/// Where a dialog's completion handler leaves the response.
@cfg(target_os = "macos")
struct DialogSlot {
    response: Cell<Option<int64>>
    waker: RefCell<Option<Waker>>
}

@cfg(target_os = "macos")
implement DialogSlot {
    func new() -> Rc<DialogSlot> {
        Rc.new(DialogSlot { response: Cell.new(None), waker: RefCell.new(None) })
    }

    func finish(&self, response: int64) {
        self.response.set(Some(response))
        let w = self.waker.borrowMut().take()
        match w {
            Some(w) => w.wake()
            None => {}
        }
    }

    async func wait(&self) -> int64 {
        pollFn(func(cx: &mut Context) -> Poll<int64> {
            match self.response.get() {
                Some(r) => Poll.Ready(r)
                None => {
                    *self.waker.borrowMut() = Some(cx.waker().clone())
                    Poll.Pending
                }
            }
        }).await
    }

    /// A completion-handler block that finishes this slot. The block is
    /// left alive (see `objc.Block`); it owns one `Rc` to the slot.
    func block(slot: &Rc<DialogSlot>) -> Block {
        let ctx = Box.intoRaw(Box.new(slot.clone())) as *mut c_void
        let invoke: extern "C" func(*mut c_void, int64) = dialogDone
        unsafe { Block.new(transmute(invoke), ctx) }
    }
}

/// A parentless alert waiting for `park` to run it modally.
@cfg(target_os = "macos")
struct PendingAlert {
    alert: Retained<NSAlert>
    slot: Rc<DialogSlot>
}

@cfg(target_os = "macos")
extern "C" func dialogDone(block: *mut c_void, response: int64) {
    let ctx = unsafe { Block.context(block) as *mut Rc<DialogSlot> }
    let slot = unsafe { Box.fromRaw(ctx) }
    slot.finish(response)
}

@cfg(target_os = "macos")
internal async func platformFileDialog(request: FileRequest) -> Result<Vec<string>> {
    let p = ensureStarted()?
    let _pool = AutoreleasePool.new()
    let panel = match request.mode {
        FileMode.Save => NSFilePanel.savePanel(p.mtm)
        FileMode.OpenFolder => NSFilePanel.openPanel(p.mtm, false, true)
        _ => NSFilePanel.openPanel(p.mtm, true, false)
    }
    let panel = match panel {
        Some(x) => x
        None => return Err(osError("AppKit could not create a file panel"))
    }
    if request.mode == FileMode.OpenFiles {
        NSFilePanel.setAllowsMultipleSelection(&panel, true)
    }
    if request.mode == FileMode.Save {
        NSFilePanel.setCanCreateDirectories(&panel, true)
    }
    match &request.title {
        Some(t) => NSFilePanel.setTitle(&panel, t.asStr())
        None => {}
    }
    match &request.fileName {
        Some(n) => NSFilePanel.setNameFieldStringValue(&panel, n.asStr())
        None => {}
    }
    match &request.directory {
        Some(d) => NSFilePanel.setDirectoryPath(&panel, d.asStr())
        None => {}
    }
    if !request.extensions.isEmpty() {
        NSFilePanel.setAllowedExtensions(&panel, request.extensions.asSlice())
    }
    p.activate()
    let slot = DialogSlot.new()
    let block = DialogSlot.block(&slot)
    let parent = match request.parent {
        Some(id) => p.nsWindowFor(id)
        None => None
    }
    match parent {
        Some(win) => NSFilePanel.beginSheet(&panel, &win, &block)
        None => NSFilePanel.begin(&panel, &block)
    }
    let response = slot.wait().await
    if response != NS_MODAL_RESPONSE_OK {
        return Ok(Vec.new())
    }
    let _pool2 = AutoreleasePool.new()
    Ok(NSFilePanel.chosenPaths(&panel))
}

@cfg(target_os = "macos")
internal async func platformAlert(request: AlertRequest) -> Result<uint> {
    let p = ensureStarted()?
    let _pool = AutoreleasePool.new()
    let alert = match NSAlert.new(p.mtm) {
        Some(a) => a
        None => return Err(osError("AppKit could not create an alert"))
    }
    NSAlert.setMessageText(&alert, request.title.asStr())
    NSAlert.setInformativeText(&alert, request.description.asStr())
    NSAlert.setAlertStyle(&alert, match request.level {
        AlertLevel.Info => NS_ALERT_STYLE_INFORMATIONAL
        AlertLevel.Warning => NS_ALERT_STYLE_WARNING
        AlertLevel.Error => NS_ALERT_STYLE_CRITICAL
    })
    for b in request.buttons.iter() {
        NSAlert.addButtonWithTitle(&alert, b.asStr())
    }
    p.activate()
    let slot = DialogSlot.new()
    let parent = match request.parent {
        Some(id) => p.nsWindowFor(id)
        None => None
    }
    match parent {
        Some(win) => {
            let block = DialogSlot.block(&slot)
            NSAlert.beginSheet(&alert, &win, &block)
        }
        None => {
            // NSAlert has no modeless form: `park` runs it modally, and
            // `task.drainMain` keeps tasks running while it is up.
            p.alerts.borrowMut().pushBack(PendingAlert { alert: alert.clone(), slot: slot.clone() })
            task.drainMain()
        }
    }
    let response = slot.wait().await
    let index = response - NS_ALERT_FIRST_BUTTON_RETURN
    Ok(if index < 0 { 0 } else { index as uint })
}
