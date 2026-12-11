import SwiftUI

/// 收词后的浮动提示：词、音标、简释，可撤销、可朗读
struct VocabToastModifier: ViewModifier {
    let scope: String
    var bottom: CGFloat = 24
    @Environment(AppModel.self) private var app
    @State private var shown: VocabAdded?

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let a = shown {
                    toast(a)
                        .padding(.bottom, bottom)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.3), value: shown)
            .onChange(of: app.lastVocab) { _, v in
                guard let v, v.scope == scope else { return }
                shown = v
                Task {
                    try? await Task.sleep(for: .seconds(5))
                    if shown?.id == v.id { shown = nil }
                }
            }
    }

    private func toast(_ a: VocabAdded) -> some View {
        HStack(spacing: 12) {
            Image(systemName: a.isNew ? "character.book.closed.fill" : "checkmark.circle.fill")
                .font(.title3)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(a.word).font(.headline)
                    if let p = a.phonetic { Text(p).font(.callout).foregroundStyle(.secondary) }
                    Text(a.undoable ? (a.isNew ? "已加入单词本" : "已在单词本，记下这个出处") : "")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let b = a.brief, !b.isEmpty {
                    Text(b).font(.callout).lineLimit(2).frame(maxWidth: 420, alignment: .leading)
                }
            }
            if a.undoable {
                Button { Speaker.shared.say(a.word) } label: { Image(systemName: "speaker.wave.2") }
                    .buttonStyle(.borderless)
                    .help("朗读")
                Button("撤销") {
                    app.undoVocab(a)
                    shown = nil
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
        .fixedSize()
    }
}

extension View {
    func vocabToast(scope: String, bottom: CGFloat = 24) -> some View {
        modifier(VocabToastModifier(scope: scope, bottom: bottom))
    }
}
