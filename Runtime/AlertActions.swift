// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Abacus.AI, Inc.

import Foundation
import UIKit
import ObjectiveC

/// A tap on an alert's button (UIAlertController, and so SwiftUI's .alert and .confirmationDialog when UIKit draws them) runs
/// that button's action directly, as UIKit does when a person taps it: the action's handler, then the alert goes away. A
/// disabled action does nothing, as on a device. A synthesized touch on the action view relies on a gesture recognizer that
/// often does not fire in a window with no scene, so the alert stayed up and its action never ran.
enum AlertActions {
    /// The action of the alert button `view` is in (or is), with the controller that shows it; nil for any other view.
    static func action(of view: UIView?) -> (UIAlertAction, UIAlertController)? {
        var v = view
        var action: UIAlertAction?
        while let cur = v {
            if action == nil, String(describing: type(of: cur)).contains("AlertControllerActionView"),
               cur.responds(to: NSSelectorFromString("action")) {
                action = cur.value(forKey: "action") as? UIAlertAction
            }
            if let action {
                var r: UIResponder? = cur
                while let next = r {
                    if let controller = next as? UIAlertController, controller.actions.contains(where: { $0 === action }) { return (action, controller) }
                    r = next.next
                }
            }
            v = cur.superview
        }
        return nil
    }

    /// Runs the action of the alert button under `view`; nil when `view` is no alert button. "alert action" when it ran,
    /// "alert action disabled" when the action is disabled (nothing happens, as on a device).
    static func press(_ view: UIView?) -> String? {
        guard let (action, controller) = action(of: view) else { return nil }
        guard action.isEnabled else { return "alert action disabled" }
        typealias Handler = @convention(block) (UIAlertAction) -> Void
        let handler = ["handler", "_handler"].lazy.compactMap { key -> AnyObject? in
            action.responds(to: NSSelectorFromString(key)) ? action.value(forKey: key) as AnyObject? : nil
        }.first
        // As UIKit does for a tapped button: the handler runs (SwiftUI's runs the button's action and closes its
        // presentation), and the alert goes if it is still up.
        if let handler { unsafeBitCast(handler, to: Handler.self)(action) }
        Input.spin(0.05)
        if controller.presentingViewController != nil { controller.presentingViewController?.dismiss(animated: false) }
        let end = Date().addingTimeInterval(1)
        while controller.presentingViewController != nil && Date() < end { Input.spin(0.02) }
        return handler == nil ? "alert closed (its action has no handler)" : "alert action"
    }
}
