import SwiftUI

/// The one big button at the top of an empty chat.
struct MagicBigButton: View {
    let handle: String?
    let count: Int
    let tint: Color
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.s) {
                Text("✨")
                Text("Make \(count) post\(count == 1 ? "" : "s")\(handle.map { " for \($0)" } ?? "")")
            }
            .font(.gmfHeadline).foregroundStyle(Brand.onGreen).lineLimit(1)
            .padding(.horizontal, Space.xl).frame(height: 52)
            .background(Capsule().fill(tint.opacity(enabled ? 1 : 0.35)))
            .shadow(color: tint.opacity(enabled ? 0.35 : 0), radius: 16, y: 6)
        }
        .buttonStyle(.plain).disabled(!enabled)
        .help("Your agent reads your feed and makes the posts. No typing needed.")
    }
}

/// A starter card. Tap sends it; hold or ⌥-click puts it in the composer to change first.
struct StarterCard: View {
    let starter: Starter
    let tint: Color
    let index: Int
    let enabled: Bool
    let send: () -> Void
    let edit: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var shown = false

    var body: some View {
        HStack(alignment: .top, spacing: Space.m) {
            Image(systemName: starter.icon).font(.system(size: 14, weight: .semibold)).foregroundStyle(tint)
                .frame(width: 30, height: 30).background(Circle().fill(tint.opacity(0.14)))
            VStack(alignment: .leading, spacing: 2) {
                Text(starter.title).font(.gmfCallout.weight(.semibold)).foregroundStyle(Brand.text).lineLimit(2)
                Text(starter.line).font(.gmfCaption).foregroundStyle(Brand.muted).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Brand.paper))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(tint.opacity(0.28)))
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .opacity(shown ? (enabled ? 1 : 0.5) : 0).offset(y: shown || reduce ? 0 : 10)
        .onTapGesture { guard enabled else { return }; if NSEvent.modifierFlags.contains(.option) { edit() } else { send() } }
        .onLongPressGesture(minimumDuration: 0.45) { if enabled { edit() } }
        .help("Tap to make it now. Hold, or ⌥-click, to change the words first.")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { if enabled { send() } }
        .accessibilityAction(named: "Change the words first") { if enabled { edit() } }
        .onAppear {
            if reduce { shown = true } else { withAnimation(.spring(duration: 0.4).delay(0.06 * Double(index))) { shown = true } }
        }
    }
}

/// Quick follow-ups under a finished result; one tap sends.
struct FollowUpChips: View {
    let enabled: Bool
    let send: (String) -> Void

    var body: some View {
        HStack(spacing: Space.s) {
            ForEach(MagicStarters.followUps, id: \.title) { f in
                Button { send(f.prompt) } label: {
                    Text(f.title).font(.gmfCallout).foregroundStyle(Brand.text).lineLimit(1).fixedSize()
                        .padding(.horizontal, Space.m).frame(height: 28)
                        .background(Capsule().fill(Brand.soft))
                        .overlay(Capsule().stroke(Brand.line))
                }
                .buttonStyle(.plain).disabled(!enabled)
            }
        }
        .opacity(enabled ? 1 : 0.5)
    }
}
