import SwiftUI

/// The two connect cards, staggered in. Used by the onboarding step and the in-app gate.
struct ConnectRows: View {
    var delay: Double = 0.2
    @Environment(AppModel.self) private var model
    @State private var soon = false

    var body: some View {
        VStack(spacing: Space.m) {
            ConnectRow(platform: .instagram, delay: delay)
            ConnectRow(platform: .tiktok, delay: delay + 0.1)
            if soon {
                Text("Connecting opens soon. You'll get a note when it's ready.")
                    .font(.gmfCallout).foregroundStyle(Brand.muted).riseIn(delay + 0.2)
            }
        }
        .task {
            var any = false
            for p in PostPlatform.allCases where !model.isConnected(p) { if await !model.platformReady(p) { any = true } }
            soon = any
        }
    }
}

/// Required onboarding step: connect Instagram or TikTok. Continue stays off until one is connected.
struct ConnectStep: View {
    @Environment(AppModel.self) private var model
    let eyebrow: String

    var body: some View {
        StepLayout(eyebrow: eyebrow, title: model.hasAccount ? "You're connected" : "Connect your account",
                   lede: model.hasAccount ? "Your posts go here." : "GrowMyFeed posts to your Instagram or TikTok. Connect one to continue.") {
            ConnectRows()
        } visual: {
            ConnectStepVisual()
        }
    }
}

/// Right side of the step: a large chip for the connected account, otherwise both chips floating over a glow.
struct ConnectStepVisual: View {
    @Environment(AppModel.self) private var model

    private var connectedPlatform: PostPlatform? { PostPlatform.allCases.first { model.isConnected($0) } }

    var body: some View {
        VStack(spacing: Space.xl) {
            if let p = connectedPlatform {
                PlatformChip(platform: p, size: 96).shadow(color: p.tint.opacity(0.4), radius: 28).riseIn(0.1)
                Text(model.accounts(on: p).first?.handle.map { $0.hasPrefix("@") ? $0 : "@" + $0 } ?? p.label)
                    .font(.system(size: 22, weight: .heavy, design: .rounded)).riseIn(0.2)
                Text("\(p.label) · connected").font(.gmfCallout).foregroundStyle(Brand.muted).riseIn(0.28)
            } else {
                ConnectHero(size: 84)
                Text("Required: GrowMyFeed needs one account").font(.gmfCaption).foregroundStyle(Brand.muted).riseIn(0.4)
            }
        }
    }
}

/// Shown instead of the app whenever no Instagram or TikTok account is connected.
struct ConnectGateView: View {
    var body: some View {
        VStack(spacing: Space.l) {
            ConnectHero(size: 64)
            Text("Connect your account").font(.gmfTitle).riseIn(0.25)
            Text("GrowMyFeed posts to your Instagram or TikTok. Connect one to continue.")
                .font(.gmfBody).foregroundStyle(Brand.muted).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).riseIn(0.32)
            ConnectRows(delay: 0.4)
        }
        .frame(maxWidth: 480)
        .padding(Space.huge)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
