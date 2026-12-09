// macOS-only settings (`window/macos`).

package macos

import { Result, platformSetActivationPolicy } from "window"

/// How the app appears in the Dock and app switcher.
@derive(Clone, Copy, PartialEq, Eq, Debug)
public enum ActivationPolicy {
    /// A Dock icon and a menu bar: the default once a window is shown.
    Regular
    /// No Dock icon; can still show windows and come to the front (menu bar
    /// extras, utility panels).
    Accessory
    /// No Dock icon and no windows of its own.
    Prohibited
}

/// Sets the activation policy. Call it before the first window is shown to
/// keep the default (`Regular`) from applying.
public func setActivationPolicy(policy: ActivationPolicy) -> Result<()> {
    platformSetActivationPolicy(match policy {
        ActivationPolicy.Regular => 0
        ActivationPolicy.Accessory => 1
        ActivationPolicy.Prohibited => 2
    })
}
