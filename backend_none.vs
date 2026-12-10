// Platforms without a backend yet: Linux and Windows are phase 2, iOS,
// Android and Web phase 3. Opening a window fails with `Unsupported`;
// `window/testing` still works everywhere.

package window

import { Rc } from "rc"

@cfg(not(target_os = "macos"))
func platformOpen(_options: &WindowOptions, _shared: &Rc<Shared>) -> Result<Box<dyn Backend>> {
    Err(unsupported())
}

@cfg(not(target_os = "macos"))
func platformStart() {}

@cfg(not(target_os = "macos"))
func platformTheme() -> Theme { Theme.Light }

@cfg(not(target_os = "macos"))
func platformMonitors() -> Vec<Monitor> { Vec.new() }

@cfg(not(target_os = "macos"))
internal func platformReadText() -> Result<Option<string>> { Err(unsupported()) }

@cfg(not(target_os = "macos"))
internal func platformWriteText(_text: &string) -> Result<()> { Err(unsupported()) }

@cfg(not(target_os = "macos"))
internal func platformClearClipboard() -> Result<()> { Err(unsupported()) }

@cfg(not(target_os = "macos"))
internal async func platformFileDialog(_request: FileRequest) -> Result<Vec<string>> { Err(unsupported()) }

@cfg(not(target_os = "macos"))
internal async func platformAlert(_request: AlertRequest) -> Result<uint> { Err(unsupported()) }

@cfg(not(target_os = "macos"))
func unsupported() -> Error {
    Error.new(ErrorKind.Unsupported, "this platform has no window backend yet")
}
