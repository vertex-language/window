// `window.Error`, `window.ErrorKind` and `window.Result`, shaped like `crypto`'s.

package window

import { Debug, Display, Formatter, Result as FmtResult } from "fmt"
import { Error as CoreError } from "error"
import { Result as CoreResult } from "result"

/// What went wrong.
@derive(Clone, Copy, PartialEq, Eq, Debug)
public enum ErrorKind {
    /// Not available on this platform.
    Unsupported
    /// Called off the main thread; windows live on the main thread.
    NotOnMainThread
    /// There is no display server (CI, SSH). Tests skip on this.
    NoDisplay
    /// The window is already closed.
    Closed
    /// An argument was out of range, such as an icon of the wrong size.
    InvalidArgument
    /// The OS refused or failed; the message has the details.
    Os
}

/// An error from `window`. `?` converts it into `AnyError`.
@derive(Clone, PartialEq, Eq)
public struct Error {
    kind: ErrorKind
    message: string
}

/// `Result<T, window.Error>`.
public type Result<T> = CoreResult<T, Error>

implement Error {
    public func new(kind: ErrorKind, message: &string) -> Error {
        Error { kind, message: String.from(message) }
    }

    public func kind(&self) -> ErrorKind { self.kind }
    public func message(&self) -> &string { self.message.asStr() }
}

implement Display for Error {
    func fmt(&self, f: &mut Formatter) -> FmtResult {
        f.writeStr(self.message.asStr())
    }
}

implement Debug for Error {
    func fmt(&self, f: &mut Formatter) -> FmtResult {
        f.debugStruct("Error")
            .field("kind", &self.kind)
            .field("message", &self.message)
            .finish()
    }
}

implement CoreError for Error {}
