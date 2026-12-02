import SwiftUI

/// The question of the shown session, with one button for each answer. It shows over the input box, in the Reader
/// and in the terminal. A tap sends only the keys of that answer.
struct AnswerPanel: View {
    let ask: AnswerAsk
    let busy: Bool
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
            // The keyboard leaves little room: more than four answers scroll.
            if ask.choices.count > 4 {
                ScrollView { buttons }.frame(height: 240)
            } else {
                buttons
            }
            if !problem.isEmpty {
                Text(problem).font(.hub(.footnote)).foregroundStyle(Look.waiting)
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .padding(.top, 6)
        .background(Look.background)
    }

    private var buttons: some View {
        VStack(spacing: 6) {
            ForEach(Array(ask.choices.enumerated()), id: \.offset) { _, choice in
                Button { choose(choice) } label: { label(choice) }.disabled(busy)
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
