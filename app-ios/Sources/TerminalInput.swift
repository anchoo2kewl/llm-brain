import SwiftUI
import UIKit

/// The keys and the input box under a terminal. They are native, so typing does not wait for the web page. A sent
/// text shows at once as a bubble in the Reader (EchoStore). Without one (a shell), the text stays in the box until
/// the terminal's connection takes it.
struct TerminalInput: View {
    @ObservedObject var model: HubWeb
    /// A shell needs its text without changes by iOS, and Return runs the command.
    let shell: Bool
    let direct: Bool
    let drafting: Bool
    let backToTerminal: () -> Void
    /// Where this terminal's bubbles go. Nil: no bubbles.
    let echoKey: String?
    /// The newest transcript row that the Reader has, so that only a newer row can match the bubble.
    let newest: () -> Int64?
    /// Set after a tap on an answer that wants typed text: Send gives the text to it (nil when the hub took it, else
    /// what to show). No bubble: the transcript does not show such an answer as a prompt.
    var answer: ((String) async -> String?)? = nil
    /// A change puts the keyboard on the box.
    var focusRequest = 0
    /// The unsent text. The screen keeps it while the Text page shows.
    @Binding var text: String
    @State private var problem = ""
    @State private var sending = false
    @FocusState private var focused: Bool
    @State private var editing = false
    @State private var keysOpen = false

    private static let keys: [(name: String, label: String, spoken: String)] = [
        ("esc", "Esc", "Escape"), ("up", "↑", "Up"), ("down", "↓", "Down"), ("enter", "⏎", "Enter"),
        ("ctrlc", "⌃C", "Interrupt"), ("tab", "Tab", "Tab"), ("stab", "⇧Tab", "Shift Tab"),
        ("left", "←", "Left"), ("right", "→", "Right"), ("ctrld", "⌃D", "Control D"),
    ]
    private static let replies = ["1", "2", "3", "yes", "no", "continue"]

    var body: some View {
        VStack(spacing: 6) {
            if !problem.isEmpty {
                Text(problem).font(.hub(.footnote)).foregroundStyle(Look.waiting)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if keysOpen && !drafting {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Menu {
                            ForEach(Self.replies, id: \.self) { reply in Button(reply) { deliver(reply, clear: false) } }
                        } label: {
                            cap(Image(systemName: "bolt.fill"))
                        }
                        .accessibilityLabel("Quick replies")
                        ForEach(Self.keys, id: \.name) { key in
                            Button { press(key.name) } label: { cap(Text(key.label)) }
                                .accessibilityLabel(key.spoken)
                        }
                    }
                }
            }
            HStack(alignment: .bottom, spacing: 6) {
                // Also for the keyboard of the page: with it up, the app bar is gone.
                if focused || editing || model.keyboardUp {
                    Button(action: dismissKeyboard) { cap(Image(systemName: "keyboard.chevron.compact.down")) }
                        .accessibilityLabel("Hide the keyboard")
                }
                if !drafting {
                    Button { keysOpen.toggle() } label: {
                        cap(Label("Keys", systemImage: keysOpen ? "chevron.down" : "chevron.up"))
                    }
                    .accessibilityLabel(keysOpen ? "Hide terminal keys" : "Show terminal keys")
                }
                if direct {
                    Button { model.show(all: false, direct: false) } label: {
                        cap(Text(text.isEmpty ? "Draft" : "Resume draft"))
                    }
                } else {
                    if drafting {
                        Button(action: backToTerminal) { cap(Text("Back")) }
                    }
                    field
                }
                Button(action: { if direct { press("enter") } else { submit() } }) {
                    Image(systemName: !direct && !drafting && text.isEmpty ? "return" : "arrow.up")
                        .font(.title3.bold()).foregroundStyle(Look.onAccent)
                        .frame(width: 48, height: 44)
                        .background(Look.accent, in: RoundedRectangle(cornerRadius: 12))
                }
                .disabled(sending || (drafting && text.isEmpty))
                .opacity(sending || (drafting && text.isEmpty) ? 0.4 : 1)
                .accessibilityLabel(!direct && !drafting && text.isEmpty ? "Press Enter" : "Send")
            }
        }
        .buttonStyle(.plain)
        .onChange(of: model.keyboardUp) { if $0 { keysOpen = false } }
        .onChange(of: drafting) { open in
            keysOpen = false
            editing = open
        }
        .onChange(of: focusRequest) { _ in
            if shell { focused = true } else { editing = true }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Look.background)
    }

    @ViewBuilder private var field: some View {
        Group {
            if shell {
                TextField("Command", text: $text, prompt: hint("Command"))
                    .submitLabel(.send)
                    .autocorrectionDisabled()
                    .focused($focused)
                    .onSubmit {
                        submit()
                        focused = true
                    }
            } else {
                let prompt = answer == nil ? "Message the agent" : "Type your answer"
                MessageField(text: $text, focused: $editing, submit: submit)
                    .accessibilityLabel(prompt)
                    .overlay(alignment: .leading) {
                        if text.isEmpty { hint(prompt).allowsHitTesting(false).accessibilityHidden(true) }
                    }
            }
        }
        .textInputAutocapitalization(.never)
        .font(.hub(.body))
        .foregroundStyle(Look.text)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(minHeight: 44)
        .background(Look.card, in: RoundedRectangle(cornerRadius: 12))
    }

    private func hint(_ words: String) -> Text { Text(words).foregroundColor(Look.muted) }

    private func cap<Content: View>(_ content: Content) -> some View {
        content.font(.hub(.callout, bold: true)).foregroundStyle(Look.text)
            .padding(.horizontal, 8)
            .frame(minWidth: 48, minHeight: 44)
            .background(Look.card, in: RoundedRectangle(cornerRadius: 10))
    }

    private func dismissKeyboard() {
        focused = false
        editing = false
        keysOpen = false
        model.hideKeyboard()
    }

    private func submit() {
        if let answer {
            guard !sending else { return }
            sending = true
            let typed = text
            Task {
                if let failure = await answer(typed) {
                    refuse(failure)
                } else if text == typed {
                    (problem, text) = ("", "")
                    if model.keyboardUp { dismissKeyboard() }
                }
                sending = false
            }
            return
        }
        deliver(shell ? PhonePage.plainPunctuation(text) : text, clear: true)
    }

    private func deliver(_ message: String, clear: Bool) {
        if sending { return }
        sending = true
        // The bubble shows the text at once, so the box empties at once. An empty text is only Enter: no bubble.
        // A quick reply ("1", "yes") answers a menu, and the transcript does not show it as a prompt: no bubble.
        let bubble = echoKey.flatMap { key in
            !clear || ReaderEcho.normalized(message).isEmpty ? nil : (key, EchoStore.shared.add(message, key: key, after: newest()))
        }
        if bubble != nil && clear { text = "" }
        let typed = text
        Task {
            let sent = await model.send(message)
            if let (key, id) = bubble { EchoStore.shared.mark(id, key: key, sent ? .accepted : .failed) }
            if sent {
                problem = ""
                // The person can type on while the text goes.
                if clear && text == typed {
                    text = ""
                    if model.keyboardUp { dismissKeyboard() }
                    if drafting && !model.showsAll { model.show(all: false, direct: true) }
                }
            } else if bubble != nil {
                refuse("Not sent. Tap Retry on the message in the Reader.")
            } else {
                refuse("Not sent. Your text is still here. Check the terminal before you send it again.")
            }
            sending = false
        }
    }

    private func press(_ key: String) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        Task {
            guard await model.press(key) else { return refuse("Key not sent: the terminal is not connected.") }
            problem = ""
            if key == "enter" && direct && model.keyboardUp { dismissKeyboard() }
        }
    }

    private func refuse(_ message: String) {
        problem = message
        UIAccessibility.post(notification: .announcement, argument: message)
    }
}

/// The vertical SwiftUI TextField inserts a newline for Return even with the Send label.
private struct MessageField: UIViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    let submit: () -> Void

    final class Editor: UITextView, UITextViewDelegate {
        var field: MessageField?

        override func insertText(_ text: String) {
            if text == "\n", markedTextRange == nil, let field {
                if !self.text.isEmpty { field.submit() }
            } else {
                super.insertText(text)
            }
        }

        override var keyCommands: [UIKeyCommand]? {
            let line = UIKeyCommand(input: "\r", modifierFlags: .shift, action: #selector(newLine))
            line.wantsPriorityOverSystemBehavior = true
            return [line]
        }

        @objc private func newLine() { super.insertText("\n") }

        func textViewDidChange(_ view: UITextView) { field?.text = view.text }
        func textViewDidBeginEditing(_ view: UITextView) {
            if field?.focused == false { field?.focused = true }
        }
        func textViewDidEndEditing(_ view: UITextView) {
            if field?.focused == true { field?.focused = false }
        }
    }

    func makeUIView(context: Context) -> Editor {
        let view = Editor()
        view.delegate = view
        view.returnKeyType = .send
        view.autocapitalizationType = .none
        view.backgroundColor = .clear
        view.textColor = UIColor(Look.text)
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        let font = UIFont(name: "JetBrainsMonoNF-Regular", size: 17) ?? .systemFont(ofSize: 17)
        view.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: font)
        view.adjustsFontForContentSizeCategory = true
        return view
    }

    func updateUIView(_ view: Editor, context: Context) {
        view.field = self
        if view.text != text && (text.isEmpty || view.markedTextRange == nil) { view.text = text }
        guard focused != view.isFirstResponder else { return }
        DispatchQueue.main.async { [weak view] in
            guard let view, view.window != nil, let field = view.field else { return }
            if field.focused { view.becomeFirstResponder() } else { view.resignFirstResponder() }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Editor, context: Context) -> CGSize? {
        guard let width = proposal.width, let font = uiView.font else { return nil }
        let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: ceil(min(max(height, font.lineHeight), 5 * font.lineHeight)))
    }
}
