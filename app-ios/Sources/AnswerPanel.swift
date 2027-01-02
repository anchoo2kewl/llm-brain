import SwiftUI

/// The question of the shown session, with one button for each answer. It shows over the input box, in the Reader
/// and in the terminal. A tap sends only the keys of that answer.
struct AnswerPanel: View {
    let ask: AnswerAsk
    let busy: Bool
    let captureKeys: Bool
    @FocusState private var focused: Bool
    @State private var selected: Int?
    @State private var appeared = false
    let problem: String
    let choose: (AskChoice) -> Void
    let hide: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Text(ask.question).font(.hub(.callout, bold: true)).foregroundStyle(Look.text).lineLimit(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if busy { ProgressView().tint(Look.muted).frame(minWidth: 44, minHeight: 44) }
                Button(action: hide) {
                    Image(systemName: "xmark").foregroundStyle(Look.muted).frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Hide the answers")
            }
            if #available(iOS 17.0, *), captureKeys {
                // It never takes the focus later: the person can be in the message field with a hardware keyboard.
                Text(focused ? "Use the arrow keys to choose. Press Return to confirm." : "Tap here to choose with the arrow keys.")
                    .font(.hub(.footnote)).foregroundStyle(Look.muted)
                    .onTapGesture { focused = true }
                    .focusable()
                    .focused($focused)
                    .onDisappear { selected = nil }
                    .onChange(of: focused) { if !$0 { selected = nil } }
                    .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow, .return], phases: [.down, .repeat]) { event in
                        guard event.modifiers.intersection([.command, .control, .option]).isEmpty else { return .ignored }
                        if busy { return .handled }
                        if event.key == .return {
                            guard !event.modifiers.contains(.shift) else { return .ignored }
                            if event.phase == .repeat { return .handled }
                            if let selected, ask.choices.indices.contains(selected) {
                                self.selected = nil
                                choose(ask.choices[selected])
                                return .handled
                            }
                        }
                        selected = ask.move(from: selected, backward: event.key == .upArrow || event.key == .leftArrow)
                        return .handled
                    }
            }
            // The keyboard leaves little room: more than four answers scroll.
            if ask.choices.count > 4 {
                ScrollViewReader { proxy in
                    ScrollView { buttons }.frame(height: 240)
                        .onChange(of: selected) { if let index = $0 { proxy.scrollTo(index) } }
                }
            } else {
                buttons
            }
            if !problem.isEmpty {
                Text(problem).font(.hub(.footnote)).foregroundStyle(Look.waiting)
            }
        }
        .onAppear {
            if !appeared && captureKeys { focused = true }
            appeared = true
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .padding(.top, 6)
        .background(Look.background)
    }

    private var buttons: some View {
        VStack(spacing: 6) {
            ForEach(Array(ask.choices.enumerated()), id: \.offset) { index, choice in
                Button { choose(choice) } label: { label(choice) }
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(captureKeys && focused && selected == index ? Look.accent : .clear, lineWidth: 3))
                    .disabled(busy)
                    .id(index)
            }
        }
    }

    private func label(_ choice: AskChoice) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(Answers.title(choice)).font(.hub(.body, bold: true)).foregroundStyle(Look.text)
            if let detail = choice.detail, !detail.isEmpty {
                Text(detail).font(.hub(.footnote)).foregroundStyle(Look.muted)
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(Look.card, in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
    }
}
