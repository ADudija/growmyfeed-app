import SwiftUI

/// Onboarding tip: Claude can't make pictures, so remaking Pinterest photos into the user's own needs Codex,
/// which comes with the free ChatGPT app (same as slideshow.app). Hidden once Codex or an OpenAI key is there.
struct ChatGPTTip: View {
    @Environment(AppModel.self) private var model
    @State private var hasCodex = CodexRedraw.find() != nil

    private var needed: Bool { !hasCodex && !model.hasOpenAIKey }

    var body: some View {
        if needed {
            HStack(spacing: Space.m) {
                Image(systemName: "wand.and.rays").foregroundStyle(Brand.violet)
                Text("Get the free ChatGPT app to turn Pinterest photos into your own.")
                    .font(.gmfCallout).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Space.s)
                Button("Get it") { NSWorkspace.shared.open(URL(string: "https://openai.com/chatgpt/download/")!) }
                    .buttonStyle(.gmf(.secondary))
            }
            .padding(.vertical, Space.m).padding(.horizontal, Space.l)
            .background(RoundedRectangle(cornerRadius: Metric.cardRadius).fill(Brand.violet.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: Metric.cardRadius).stroke(Brand.violet.opacity(0.25)))
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                hasCodex = CodexRedraw.find() != nil
            }
        }
    }
}
