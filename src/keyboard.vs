// Keyboard input, after W3C UI Events: `key` is what the layout produced,
// `code` is where the key sits.

package window

import { Debug, Formatter, Result as FmtResult } from "fmt"

/// A key press or release.
///
/// Use `key` for shortcuts and text, and `code` for game bindings: WASD stays
/// WASD on AZERTY.
@derive(Clone, PartialEq, Debug)
public struct KeyEvent {
    /// The layout-resolved key: `Key.Character("a")`, `Key.Named(NamedKey.Enter)`.
    public key: Key
    /// The physical key: `KeyCode.KeyW`, `KeyCode.Space`.
    public code: KeyCode
    /// Which of several copies of the key: left or right Shift, numpad digits.
    public location: KeyLocation
    /// The text this press types, if any. `None` for releases, for keys that
    /// type nothing, and while Command or Control is held.
    public text: Option<string>
    /// True for auto-repeats of a held key.
    public repeat: bool
    public modifiers: Modifiers
}

implement KeyEvent {
    /// A press of a named key, for tests and synthetic input.
    public func named(key: NamedKey) -> KeyEvent {
        KeyEvent {
            key: Key.Named(key),
            code: codeForNamed(key),
            location: KeyLocation.Standard,
            text: None,
            repeat: false,
            modifiers: Modifiers.NONE,
        }
    }

    /// A press of a key that types `text`, for tests and synthetic input.
    public func character(text: &string) -> KeyEvent {
        KeyEvent {
            key: Key.Character(String.from(text)),
            code: KeyCode.Unidentified(0),
            location: KeyLocation.Standard,
            text: Some(String.from(text)),
            repeat: false,
            modifiers: Modifiers.NONE,
        }
    }

    public func withCode(var self, code: KeyCode) -> KeyEvent {
        self.code = code
        self
    }

    public func withModifiers(var self, modifiers: Modifiers) -> KeyEvent {
        self.modifiers = modifiers
        if modifiers.control() || modifiers.superKey() {
            self.text = None
        }
        self
    }

    public func withRepeat(var self, repeat: bool) -> KeyEvent {
        self.repeat = repeat
        self
    }
}

/// The key as the keyboard layout resolves it (W3C `KeyboardEvent.key`).
@derive(Clone, PartialEq, Eq, Debug)
public enum Key {
    Named(NamedKey)
    /// The character the key produces with the current layout, ignoring
    /// Shift for letters' case (`"a"` for both `a` and `A`; `text` has the case).
    Character(string)
    Unidentified
}

/// Keys that don't produce a character (W3C named key values).
@derive(Clone, Copy, PartialEq, Eq, Debug)
public enum NamedKey {
    Escape
    Enter
    Tab
    Backspace
    Space
    Delete
    Insert
    ArrowUp
    ArrowDown
    ArrowLeft
    ArrowRight
    Home
    End
    PageUp
    PageDown
    Shift
    Control
    Alt
    Super
    CapsLock
    NumLock
    ScrollLock
    Fn
    ContextMenu
    PrintScreen
    Pause
    Help
    F1
    F2
    F3
    F4
    F5
    F6
    F7
    F8
    F9
    F10
    F11
    F12
    F13
    F14
    F15
    F16
    F17
    F18
    F19
    F20
}

/// The physical key, independent of layout (W3C `KeyboardEvent.code`).
@derive(Clone, Copy, PartialEq, Eq, Debug)
public enum KeyCode {
    KeyA
    KeyB
    KeyC
    KeyD
    KeyE
    KeyF
    KeyG
    KeyH
    KeyI
    KeyJ
    KeyK
    KeyL
    KeyM
    KeyN
    KeyO
    KeyP
    KeyQ
    KeyR
    KeyS
    KeyT
    KeyU
    KeyV
    KeyW
    KeyX
    KeyY
    KeyZ
    Digit0
    Digit1
    Digit2
    Digit3
    Digit4
    Digit5
    Digit6
    Digit7
    Digit8
    Digit9
    Escape
    Enter
    Tab
    Backspace
    Space
    Minus
    Equal
    BracketLeft
    BracketRight
    Backslash
    IntlBackslash
    Semicolon
    Quote
    Backquote
    Comma
    Period
    Slash
    CapsLock
    ShiftLeft
    ShiftRight
    ControlLeft
    ControlRight
    AltLeft
    AltRight
    SuperLeft
    SuperRight
    Fn
    ContextMenu
    ArrowUp
    ArrowDown
    ArrowLeft
    ArrowRight
    Home
    End
    PageUp
    PageDown
    Insert
    Delete
    Help
    NumLock
    Numpad0
    Numpad1
    Numpad2
    Numpad3
    Numpad4
    Numpad5
    Numpad6
    Numpad7
    Numpad8
    Numpad9
    NumpadAdd
    NumpadSubtract
    NumpadMultiply
    NumpadDivide
    NumpadDecimal
    NumpadEnter
    NumpadEqual
    F1
    F2
    F3
    F4
    F5
    F6
    F7
    F8
    F9
    F10
    F11
    F12
    F13
    F14
    F15
    F16
    F17
    F18
    F19
    F20
    /// A key with no W3C name; carries the platform's own key code.
    Unidentified(uint32)
}

/// Which copy of a key was pressed (W3C `KeyboardEvent.location`).
@derive(Clone, Copy, PartialEq, Eq, Debug)
public enum KeyLocation {
    Standard
    Left
    Right
    Numpad
}

/// Shift, Control, Alt (Option) and Super (Command, Windows key).
@derive(Clone, Copy, PartialEq, Eq)
public struct Modifiers {
    bits: uint8
}

implement Modifiers {
    public const NONE: Modifiers = Modifiers { bits: 0 }
    public const SHIFT: Modifiers = Modifiers { bits: 1 }
    public const CONTROL: Modifiers = Modifiers { bits: 2 }
    public const ALT: Modifiers = Modifiers { bits: 4 }
    public const SUPER: Modifiers = Modifiers { bits: 8 }

    public func isEmpty(&self) -> bool { self.bits == 0 }
    public func contains(&self, other: Modifiers) -> bool { (self.bits & other.bits) == other.bits }
    public func union(&self, other: Modifiers) -> Modifiers { Modifiers { bits: self.bits | other.bits } }

    public func shift(&self) -> bool { self.contains(Modifiers.SHIFT) }
    public func control(&self) -> bool { self.contains(Modifiers.CONTROL) }
    public func alt(&self) -> bool { self.contains(Modifiers.ALT) }
    public func superKey(&self) -> bool { self.contains(Modifiers.SUPER) }

    /// True when the platform's shortcut modifier is held: Command on macOS,
    /// Control elsewhere.
    @cfg(target_os = "macos")
    public func isPrimary(&self) -> bool { self.superKey() }

    /// True when the platform's shortcut modifier is held: Command on macOS,
    /// Control elsewhere.
    @cfg(not(target_os = "macos"))
    public func isPrimary(&self) -> bool { self.control() }
}

implement Debug for Modifiers {
    func fmt(&self, f: &mut Formatter) -> FmtResult {
        f.debugStruct("Modifiers")
            .field("shift", &self.shift())
            .field("control", &self.control())
            .field("alt", &self.alt())
            .field("super", &self.superKey())
            .finish()
    }
}

/// Input method editor composition, for languages typed through a
/// candidate window.
@derive(Clone, PartialEq, Eq, Debug)
public enum ImeEvent {
    Enabled
    /// Text being composed, with the cursor range in bytes, if any.
    Preedit(string, Option<(uint, uint)>)
    /// Finished text to insert.
    Commit(string)
    Disabled
}

/// The usual physical key for a named key, for synthetic events.
func codeForNamed(key: NamedKey) -> KeyCode {
    match key {
        NamedKey.Escape => KeyCode.Escape
        NamedKey.Enter => KeyCode.Enter
        NamedKey.Tab => KeyCode.Tab
        NamedKey.Backspace => KeyCode.Backspace
        NamedKey.Space => KeyCode.Space
        NamedKey.Delete => KeyCode.Delete
        NamedKey.Insert => KeyCode.Insert
        NamedKey.ArrowUp => KeyCode.ArrowUp
        NamedKey.ArrowDown => KeyCode.ArrowDown
        NamedKey.ArrowLeft => KeyCode.ArrowLeft
        NamedKey.ArrowRight => KeyCode.ArrowRight
        NamedKey.Home => KeyCode.Home
        NamedKey.End => KeyCode.End
        NamedKey.PageUp => KeyCode.PageUp
        NamedKey.PageDown => KeyCode.PageDown
        NamedKey.Shift => KeyCode.ShiftLeft
        NamedKey.Control => KeyCode.ControlLeft
        NamedKey.Alt => KeyCode.AltLeft
        NamedKey.Super => KeyCode.SuperLeft
        NamedKey.CapsLock => KeyCode.CapsLock
        NamedKey.F1 => KeyCode.F1
        NamedKey.F2 => KeyCode.F2
        NamedKey.F3 => KeyCode.F3
        NamedKey.F4 => KeyCode.F4
        NamedKey.F5 => KeyCode.F5
        NamedKey.F6 => KeyCode.F6
        NamedKey.F7 => KeyCode.F7
        NamedKey.F8 => KeyCode.F8
        NamedKey.F9 => KeyCode.F9
        NamedKey.F10 => KeyCode.F10
        NamedKey.F11 => KeyCode.F11
        NamedKey.F12 => KeyCode.F12
        _ => KeyCode.Unidentified(0)
    }
}
