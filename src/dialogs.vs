// What `window/dialog` asks a backend for. The builders live in
// `window/dialog`; the platform code that shows them lives here.

package window

/// What a file dialog picks.
@derive(Clone, Copy, PartialEq, Eq, Debug)
internal enum FileMode {
    OpenFile
    OpenFiles
    OpenFolder
    Save
}

@derive(Clone, Debug)
internal struct FileRequest {
    internal mode: FileMode
    internal title: Option<string>
    internal directory: Option<string>
    internal fileName: Option<string>
    /// Every extension any filter allows; macOS panels take one list.
    internal extensions: Vec<string>
    internal parent: Option<WindowId>
}

@derive(Clone, Copy, PartialEq, Eq, Debug)
internal enum AlertLevel {
    Info
    Warning
    Error
}

@derive(Clone, Debug)
internal struct AlertRequest {
    internal title: string
    internal description: string
    internal level: AlertLevel
    /// Button titles, the default first.
    internal buttons: Vec<string>
    internal parent: Option<WindowId>
}
