import SwiftUI
import UIKit

/// A one-line field that never rewrites what the teacher typed.
///
/// A stock SwiftUI `TextField` hands an edit to iOS first: Smart Punctuation
/// and Text Replacement turn `(c)` into `©` inside the text view, and the
/// binding only ever sees the symbol. Question refs are identifiers, so that
/// substitution silently breaks the row it was typed in — the rubric stops
/// matching the paper, the crops and the marking output.
///
/// Folding the symbol in the binding was not enough: the substitution happens
/// before the binding is read, so the field kept showing `©` while the model
/// held `c`. This view stops the substitution at the `UITextField` — quotes,
/// dashes, text replacement and spell checking are all off — and folds any
/// symbol that still arrives, so what is on screen and what is stored agree.
struct PlainRefField: UIViewRepresentable {
    @Binding var text: String

    var placeholder: String = ""
    var alignment: NSTextAlignment = .left
    var fontSize: CGFloat = 17
    var weight: UIFont.Weight = .bold
    var fontName: String? = "Manrope-Bold"

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.delegate = context.coordinator
        field.text = QuestionRef.typing(text)
        field.placeholder = placeholder
        field.textAlignment = alignment
        field.borderStyle = .none
        field.backgroundColor = .clear
        field.tintColor = UIColor(MAColor.primary)
        field.textColor = UIColor(MAColor.primary)
        field.font = font
        // Every one of these is a path iOS uses to rewrite a typed letter.
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.smartInsertDeleteType = .no
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.autocapitalizationType = .none
        field.keyboardType = .asciiCapable
        field.textContentType = nil
        field.returnKeyType = .done
        field.adjustsFontSizeToFitWidth = true
        field.minimumFontSize = 9
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.addTarget(
            context.coordinator,
            action: #selector(Coordinator.editingChanged(_:)),
            for: .editingChanged
        )
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.parent = self
        let shown = QuestionRef.typing(text)
        // Only write when the model truly differs: assigning `text` on every
        // body pass would put the caret back at the start mid-edit.
        if field.text != shown { field.text = shown }
        if field.font != font { field.font = font }
    }

    private var font: UIFont {
        if let fontName {
            return UIFont.maCustom(fontName, size: fontSize, fallbackWeight: weight)
        }
        return UIFont.systemFont(ofSize: fontSize, weight: weight)
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: PlainRefField

        init(parent: PlainRefField) {
            self.parent = parent
        }

        /// The substitution arrives here as a replacement of the characters the
        /// teacher just typed, so folding it before it is applied is what stops
        /// `©` from ever reaching the field.
        func textField(
            _ field: UITextField,
            shouldChangeCharactersIn range: NSRange,
            replacementString string: String
        ) -> Bool {
            let current = field.text ?? ""
            guard let edited = Range(range, in: current) else { return true }
            let proposed = current.replacingCharacters(in: edited, with: string)
            let folded = QuestionRef.typing(proposed)
            guard folded != proposed else { return true }
            field.text = folded
            // The replacement is one character wide in every substitution this
            // guards (`©` for `(c)` is the one that matters), so the caret
            // belongs at the end of the edited run.
            let caret = range.location + (folded.count - (current.count - range.length))
            if let position = field.position(from: field.beginningOfDocument, offset: max(caret, 0)) {
                field.selectedTextRange = field.textRange(from: position, to: position)
            }
            parent.text = folded
            return false
        }

        @objc func editingChanged(_ field: UITextField) {
            let value = QuestionRef.typing(field.text ?? "")
            if value != field.text { field.text = value }
            parent.text = value
        }

        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            field.resignFirstResponder()
            return true
        }
    }
}
