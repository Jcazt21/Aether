import AppKit
import SwiftUI

/// Puts the cursor in the text field it sits behind, when it appears and every time `request` changes.
/// `@FocusState` can't do this for a field that lives in the window toolbar.
struct SearchFieldFocus: NSViewRepresentable {
    let request: Int

    func makeNSView(context: Context) -> Anchor { Anchor(request: request) }

    func updateNSView(_ anchor: Anchor, context: Context) {
        guard anchor.request != request else { return }
        anchor.request = request
        anchor.focusField()
    }

    final class Anchor: NSView {
        var request: Int

        init(request: Int) {
            self.request = request
            super.init(frame: .zero)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used from a nib") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            focusField()
        }

        func focusField() {
            // Next turn of the run loop: the toolbar may still be laying the field out.
            Task { @MainActor [weak self] in
                guard let self, let window, let field = nearestField() else { return }
                window.makeFirstResponder(field)
            }
        }

        /// The closest editable text field, searching outwards from this view.
        private func nearestField() -> NSTextField? {
            var ancestor = superview
            while let view = ancestor {
                if let field = Self.editableField(in: view) { return field }
                ancestor = view.superview
            }
            return nil
        }

        private static func editableField(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            return view.subviews.lazy.compactMap(editableField(in:)).first
        }
    }
}
