// Platforms without a backend yet: Linux is phase 2, iOS, Android and Web
// phase 3. Opening a window fails with `Unsupported`;
// `window/testing` still works everywhere.

package window

import { Rc } from "rc"

@cfg(not(any(target_os = "macos", target_os = "windows")))
func platformOpen(_options: &WindowOptions, _shared: &Rc<Shared>) -> Result<Box<dyn Backend>> {
    Err(unsupported())
}

@cfg(not(any(target_os = "macos", target_os = "windows")))
func platformStart() {}

@cfg(not(any(target_os = "macos", target_os = "windows")))
func platformTheme() -> Theme { Theme.Light }

@cfg(not(any(target_os = "macos", target_os = "windows")))
func platformMonitors() -> Vec<Monitor> { Vec.new() }

@cfg(not(any(target_os = "macos", target_os = "windows")))
internal func platformReadText() -> Result<Option<string>> { Err(unsupported()) }

@cfg(not(any(target_os = "macos", target_os = "windows")))
internal func platformWriteText(_text: &string) -> Result<()> { Err(unsupported()) }

@cfg(not(any(target_os = "macos", target_os = "windows")))
internal func platformClearClipboard() -> Result<()> { Err(unsupported()) }

@cfg(not(any(target_os = "macos", target_os = "windows")))
internal async func platformFileDialog(_request: FileRequest) -> Result<Vec<string>> { Err(unsupported()) }

@cfg(not(any(target_os = "macos", target_os = "windows")))
internal async func platformAlert(_request: AlertRequest) -> Result<uint> { Err(unsupported()) }

@cfg(not(any(target_os = "macos", target_os = "windows")))
func unsupported() -> Error {
    Error.new(ErrorKind.Unsupported, "this platform has no window backend yet")
}
