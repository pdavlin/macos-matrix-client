import UIKit

/// What VoiceOver finds in a window: each element with its label and its
/// frame on the screen.
@MainActor
enum AccessibilityElements {
    struct Element: Equatable {
        let label: String
        let frame: CGRect
    }

    /// SwiftUI makes its accessibility elements only while an assistive
    /// technology or a test asks for them.
    static func setAutomation(_ isOn: Bool) {
        let library = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW)
        for name in ["_AXSSetAutomationEnabled", "_AXSApplicationAccessibilitySetEnabled"] {
            guard let symbol = dlsym(library, name) else { continue }
            unsafeBitCast(symbol, to: (@convention(c) (Int32) -> Void).self)(isOn ? 1 : 0)
        }
    }

    /// The elements in the order of VoiceOver.
    static func all(in root: NSObject) -> [Element] {
        objects(in: root).map { Element(label: $0.accessibilityLabel ?? "", frame: $0.accessibilityFrame) }
    }

    /// The objects behind `all(in:)`, for their custom actions.
    static func objects(in root: NSObject, depth: Int = 0) -> [NSObject] {
        guard depth < 80 else { return [] }
        if root.isAccessibilityElement { return [root] }
        if let view = root as? UIView, view.isHidden || view.accessibilityElementsHidden { return [] }
        if let children = root.accessibilityElements, !children.isEmpty {
            return children.compactMap { $0 as? NSObject }.flatMap { objects(in: $0, depth: depth + 1) }
        }
        let count = root.accessibilityElementCount()
        if count > 0, count != NSNotFound {
            return (0 ..< count).compactMap { root.accessibilityElement(at: $0) as? NSObject }
                .flatMap { objects(in: $0, depth: depth + 1) }
        }
        return (root as? UIView)?.subviews.flatMap { objects(in: $0, depth: depth + 1) } ?? []
    }
}
