// The system clipboard (`window/clipboard`).
//
// Async because on Wayland and X11 a read is a transfer from another process,
// and the Web's Clipboard API returns promises. Images, file lists and the
// Linux primary selection will come with the same function shape.
//
// ```vertex
// clipboard.writeText("copied from Vertex").await?
// let pasted: Option<string> = clipboard.readText().await?
// ```

package clipboard

import { Result, platformReadText, platformWriteText, platformClearClipboard } from "window"

/// The clipboard's text, or `None` if it holds no text.
public async func readText() -> Result<Option<string>> {
    platformReadText()
}

/// Replaces the clipboard's contents with `text`.
public async func writeText(text: &string) -> Result<()> {
    platformWriteText(text)
}

/// Empties the clipboard.
public async func clear() -> Result<()> {
    platformClearClipboard()
}

/// `readText` for code that isn't async.
public func readTextBlocking() -> Result<Option<string>> {
    platformReadText()
}

/// `writeText` for code that isn't async.
public func writeTextBlocking(text: &string) -> Result<()> {
    platformWriteText(text)
}

/// `clear` for code that isn't async.
public func clearBlocking() -> Result<()> {
    platformClearClipboard()
}
