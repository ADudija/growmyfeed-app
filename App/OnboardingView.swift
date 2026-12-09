import SwiftUI

struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @State private var step = OnboardingView.initialStep
    @State private var reached = OnboardingView.initialStep
    @State private var licenseKey = ""

    /// The one list of steps: the rail, the "Step N of M" labels and the last step all come from it.
    static let titles = ["Welcome", "Connect account", "Your agent", "Your feed", "Your images", "US results", "First swipe", "License"]
    /// Steps you can skip: everything except Welcome, the account, your agent and the license.
    static let optional: Set<Int> = [3, 4, 5, 6]
    private var titles: [String] { Self.titles }
    private var last: Int { titles.count - 1 }

    /// "Step 2 of 5 · Your feed" for the step at index i (Welcome is not counted).
    static func eyebrow(_ i: Int) -> String { "Step \(i) of \(titles.count - 1) · \(titles[i])" }

    static var initialStep: Int {
        #if DEBUG
        return DebugLaunch.onboardingStep ?? 0
        #else
        return 0
        #endif
    }

    var body: some View {
        HStack(spacing: 0) {
            rail.frame(width: 230)
            Rectangle().fill(Brand.line).frame(width: 1)
            VStack(spacing: 0) {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .id(step)
                    .transition(.opacity)
                bar
            }
            .background(Brand.win)
        }
        .animation(.easeOut(duration: 0.18), value: step)
        .task { Showcase.shared.load(model) }
        .onAppear {
            // Set up before but no license (removed or never added): straight to the license step.
            if model.settings.onboarded { step = last; reached = last }
        }
    }

    // MARK: Rail and bar

    private var rail: some View {
        VStack(alignment: .leading, spacing: Space.xl) {
            Wordmark(size: 19).padding(.top, Space.xs).padding(.horizontal, Space.s)
            VStack(spacing: Space.xs) {
                ForEach(titles.indices, id: \.self) { i in railRow(i) }
            }
            Spacer()
            Text("No account. Your posts and numbers stay on this Mac.").font(.gmfCaption).foregroundStyle(Brand.muted.opacity(0.8))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Space.l)
        .background(Brand.surface0)
        .overlay(alignment: .bottomTrailing) {
            BrandMark(size: 170).opacity(0.06).offset(x: 30, y: -80).allowsHitTesting(false)
        }
        .clipped()
    }

    private func railRow(_ i: Int) -> some View {
        let done = i < step
        let current = i == step
        return Button { step = i } label: {
            HStack(spacing: Space.m) {
                ZStack {
                    Circle().stroke(done ? Brand.green : current ? Brand.violet : Brand.hex(0x333333), lineWidth: 1.5)
                        .background(Circle().fill(done ? Brand.green : .clear))
                    if done {
                        Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Brand.onGreen)
                    } else {
                        Text(i == 0 ? "•" : "\(i)").font(.gmfCaption).foregroundStyle(current ? Brand.violet : Brand.muted)
                    }
                }
                .frame(width: 24, height: 24)
                VStack(alignment: .leading, spacing: 0) {
                    Text(titles[i]).font(.gmfBody.weight(.medium)).lineLimit(1).fixedSize()
                    if Self.optional.contains(i) && !done {
                        Text("Optional").font(.system(size: 10, weight: .medium)).foregroundStyle(Brand.muted)
                    } else if (i == 1 || i == last) && !done {
                        Text("Required").font(.system(size: 10, weight: .semibold)).foregroundStyle(Brand.amber)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Space.m).frame(minHeight: Metric.regular + 4)
            .foregroundStyle(current ? Brand.text : done ? Brand.text.opacity(0.8) : Brand.muted)
            .background(RoundedRectangle(cornerRadius: 9).fill(current ? Color.white.opacity(0.08) : .clear))
            .hoverFill(radius: 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // The rail only shows where you are: moving is Back and Continue, never a jump.
        .allowsHitTesting(false)
    }

    private var bar: some View {
        HStack(spacing: Space.m) {
            if step > 0 { Button("Back") { step -= 1 }.buttonStyle(.gmf(.plain, large: true)).keyboardShortcut(.cancelAction) }
            Spacer()
            actions
        }
        .padding(.horizontal, Space.huge).padding(.vertical, Space.l)
        .overlay(alignment: .top) { Rectangle().fill(Brand.line).frame(height: 1) }
    }

    private func primary(_ title: String, enabled: Bool = true, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(.gmf(.primary, large: true)).keyboardShortcut(.defaultAction).disabled(!enabled)
    }

    /// Only optional steps get a Skip; the account, agent and license steps never do.
    @ViewBuilder private var skipIfOptional: some View {
        if Self.optional.contains(step) { Button("Skip for now") { go(step + 1) }.buttonStyle(.gmf(.plain, large: true)) }
    }

    private var agentsChecking: Bool {
        model.runnableAgents.contains { [.checking, .unchecked].contains(model.agentState($0)) }
    }

    @ViewBuilder private var actions: some View {
        switch step {
        case 0:
            primary("Get started") { go(1) }
        case 1:
            if !model.connectOpen { Button("Skip for now") { go(2) }.buttonStyle(.gmf(.plain, large: true)) }
            primary("Continue", enabled: model.hasAccount || !model.connectOpen) { go(2) }
        case 2:
            if !model.readyAgents.isEmpty {
                primary("Continue") { go(3) }
            } else {
                // Always a way forward: a check that is slow or failed must not trap anyone here.
                Button("Continue without an agent") { go(3) }.buttonStyle(.gmf(.plain, large: true))
                    .keyboardShortcut(.defaultAction)
                if agentsChecking { primary("Checking…", enabled: false) {} }
            }
        case 3:
            skipIfOptional
            primary("Continue") { model.startFirstDrafts(); go(4) }
        case 4:
            skipIfOptional
            primary(model.imageFolderPath == nil ? "Continue without photos" : "Use this folder") { go(5) }
        case 5:
            skipIfOptional
            primary("Continue") { go(6) }
        case 6:
            skipIfOptional
            primary("Continue") { go(7) }
        default:
            primary(model.license.isActivated ? "Open GrowMyFeed" : "Enter your key to continue", enabled: model.license.isActivated) { finish() }
        }
    }

    private func go(_ to: Int) {
        step = min(to, last)
        reached = max(reached, step)
    }

    private func finish() {
        model.screen = model.waiting.isEmpty ? .today : .swipe
        model.settings.onboarded = true
    }

    // MARK: Steps

    @ViewBuilder private var content: some View {
        switch step {
        case 0: welcome
        case 1: ConnectStep(eyebrow: Self.eyebrow(1))
        case 2: agentStep
        case 3: feedStep
        case 4: imagesStep
        case 5: VPNStep(step: 5)
        case 6: SampleSwipe(eyebrow: Self.eyebrow(6))
        default: licenseStep
        }
    }

    private var welcome: some View { WelcomeHero() }

    private func numbered(_ n: String, _ title: String, _ text: String) -> some View {
        HStack(spacing: Space.l) {
            Text(n).font(.gmfCaption).foregroundStyle(Brand.green)
                .frame(width: 28, height: 28).background(Circle().fill(Brand.green.opacity(0.14)))
            (Text(title).font(.gmfBody.weight(.semibold)) + Text("  \(text)").font(.gmfBody).foregroundColor(Brand.muted))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .card(padding: Space.m)
    }

    private var agentStep: some View {
        StepLayout(eyebrow: Self.eyebrow(2), title: "We find your agent for you",
                   lede: "GrowMyFeed has no AI of its own. Your agent writes each time you ask, with your own sign-in.") {
            VStack(alignment: .leading, spacing: Space.m) {
                if model.onlyClaudeApp && model.readyAgents.isEmpty && !agentsChecking { ClaudeAppCard() }
                ForEach(Agent.allCases) { AgentRow(agent: $0) }
                if model.needsSignIn(.claudeCode) || model.needsSignIn(.codex) {
                    Text("Sign in opens Terminal with one command. Allow it in your browser, then come back: this updates on its own.")
                        .font(.gmfCallout).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
        } visual: {
            FlowVisual(agentName: model.activeAgent?.name ?? "Your agent")
        }
        .onAppear { model.scanAgents(check: true) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshAgents()
            model.recheckSignedOut()
        }
    }

    private var feedStep: some View {
        StepLayout(eyebrow: Self.eyebrow(3), title: "What is your feed about?",
                   lede: "Your agent reads this before every post, so it sounds like you. Two lines are enough.") {
            BriefForm(onChange: model.saveBrief)
        } visual: {
            BriefPreview()
        }
    }

    private var imagesStep: some View {
        ImagesStep()
    }

    private var licenseStep: some View {
        StepLayout(eyebrow: Self.eyebrow(7), title: model.license.isActivated ? "You're all set" : "Unlock GrowMyFeed",
                   lede: "One payment, yours to keep. No account: paste the key from your receipt email.") {
            LicensePanel(key: $licenseKey)
        } visual: {
            LicenseCardVisual(key: licenseKey)
        }
    }
}

// MARK: Placeholders

/// Stand-in until App/ConnectStep.swift lands.
struct ConnectStepPlaceholder: View {
    let eyebrow: String

    var body: some View {
        StepLayout(eyebrow: eyebrow, title: "Connect your accounts",
                   lede: "Optional. Connecting TikTok and Instagram is coming soon. Nothing to do here yet.") {
            EmptyView()
        } visual: {
            BrandMark(size: 120).opacity(0.2)
        }
    }
}

/// Stand-in until App/VPNStep.swift lands.
struct VPNStepPlaceholder: View {
    let eyebrow: String

    var body: some View {
        StepLayout(eyebrow: eyebrow, title: "See US results",
                   lede: "Optional. Seeing what works with US viewers is coming soon. Nothing to do here yet.") {
            EmptyView()
        } visual: {
            BrandMark(size: 120).opacity(0.2)
        }
    }
}

// MARK: Layout

/// Left column (max 520): eyebrow, title, why, controls. Right column: a live visual of what the step does.
struct StepLayout<Controls: View, Visual: View>: View {
    let eyebrow: String
    let title: String
    let lede: String
    @ViewBuilder var controls: Controls
    @ViewBuilder var visual: Visual

    var body: some View {
        HStack(alignment: .top, spacing: Space.xxl) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xl) {
                    VStack(alignment: .leading, spacing: Space.m) {
                        Eyebrow(eyebrow, color: Brand.green)
                        Text(title).font(.gmfLargeTitle).fixedSize(horizontal: false, vertical: true)
                        Text(lede).font(.gmfBody).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)
                    }
                    controls
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, Space.xs)
            }
            .scrollIndicators(.hidden)
            .frame(maxWidth: 520)
            VisualPanel { visual }
        }
        .padding(.horizontal, Space.huge).padding(.top, Space.xxl).padding(.bottom, Space.xl)
    }
}

/// The soft ground behind a step's visual.
struct VisualPanel<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ZStack {
            Brand.surface1
            RadialGradient(colors: [Brand.green.opacity(0.10), .clear], center: .topTrailing, startRadius: 0, endRadius: 420)
            RadialGradient(colors: [Brand.violet.opacity(0.10), .clear], center: .bottomLeading, startRadius: 0, endRadius: 380)
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: Metric.cardRadius + 4))
        .overlay(RoundedRectangle(cornerRadius: Metric.cardRadius + 4).stroke(Brand.line))
    }
}

// MARK: Visuals

/// Three slides rise, then the top one is kept with a swipe to the right. Loops.
private struct PostStackVisual: View {
    @State private var risen = false
    @State private var kept = false

    private let slides: [(String, [Color])] = [
        ("3 tea mistakes", SampleGradients.brown), ("Boiling water", SampleGradients.blue), ("Old leaves", SampleGradients.green),
    ]

    var body: some View {
        GeometryReader { geo in
            let w = min(220, geo.size.width * 0.5, geo.size.height * 0.46)
            ZStack {
                ForEach(Array(slides.indices.reversed()), id: \.self) { i in card(i, width: w) }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .task {
            while !Task.isCancelled {
                withTransaction(Transaction(animation: nil)) { risen = false; kept = false }
                try? await Task.sleep(for: .milliseconds(500))
                risen = true
                try? await Task.sleep(for: .milliseconds(2300))
                kept = true
                try? await Task.sleep(for: .milliseconds(1300))
                risen = false
                try? await Task.sleep(for: .milliseconds(700))
            }
        }
    }

    private func card(_ i: Int, width: CGFloat) -> some View {
        let isTop = i == 0
        return SampleSlide(colors: slides[i].1, text: slides[i].0, radius: 14, photo: i)
            .frame(width: width)
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.12)))
            .overlay(alignment: .topTrailing) {
                Text("KEEP").font(.gmfTitle).foregroundStyle(Brand.green)
                    .padding(.horizontal, Space.s).overlay(RoundedRectangle(cornerRadius: 8).stroke(Brand.green, lineWidth: 3))
                    .padding(Space.m).opacity(isTop && kept ? 1 : 0).rotationEffect(.degrees(8))
            }
            .shadow(color: .black.opacity(0.4), radius: 16, y: 8)
            .scaleEffect(1 - 0.07 * CGFloat(i))
            .offset(x: isTop && kept ? 420 : 0, y: (risen ? 0 : 160 + CGFloat(i) * 50) - CGFloat(i) * 26)
            .rotationEffect(.degrees(isTop && kept ? 14 : 0))
            .opacity(risen ? (isTop && kept ? 0 : 1 - 0.15 * Double(i)) : 0)
            .animation(.spring(duration: 0.8, bounce: 0.2).delay(Double(2 - i) * 0.14), value: risen)
            .animation(.easeIn(duration: 0.4), value: kept)
    }
}

/// You ask, the agent writes, GrowMyFeed makes slides, you swipe.
private struct FlowVisual: View {
    let agentName: String

    var body: some View {
        VStack(spacing: 0) {
            node("bubble.left", "You ask", "\"3 posts about winter tea\"", tint: Brand.sky)
            link
            node("sparkles", "\(agentName) writes", "Uses your own sign-in and plan", tint: Brand.violet)
            link
            node("rectangle.on.rectangle", "GrowMyFeed makes the slides", "With your photos, 1080×1920", tint: Brand.green)
            link
            node("hand.draw", "You swipe", "Nothing is posted without you", tint: Brand.amber)
            Text("Nothing is installed or changed in your agent.").font(.gmfCallout).foregroundStyle(Brand.muted).padding(.top, Space.l)
        }
        .padding(Space.xl)
        .frame(maxWidth: 420)
    }

    private var link: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Brand.line).frame(width: 1, height: Space.m + 4)
            Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold)).foregroundStyle(Brand.muted)
            Rectangle().fill(Brand.line).frame(width: 1, height: Space.s)
        }
    }

    private func node(_ symbol: String, _ title: String, _ detail: String, tint: Color) -> some View {
        HStack(spacing: Space.l) {
            Image(systemName: symbol).font(.system(size: 18, weight: .medium)).foregroundStyle(tint)
                .frame(width: 44, height: 44).background(RoundedRectangle(cornerRadius: 11).fill(tint.opacity(0.14)))
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(title).font(.gmfBody.weight(.semibold))
                Text(detail).font(.gmfCallout).foregroundStyle(Brand.muted)
            }
            Spacer(minLength: 0)
        }
        .card(padding: Space.m)
    }
}

/// The brief as the agent gets it, live.
private struct BriefPreview: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            Eyebrow("What your agent reads")
            VStack(alignment: .leading, spacing: Space.m) {
                line("about:", model.brief.about.isEmpty ? "(empty: write two lines on the left)" : model.brief.about)
                line("voice:", model.brief.voice.isEmpty ? "—" : model.brief.voice.joined(separator: ", "))
                line("posts on:", model.brief.platforms.isEmpty ? "—" : model.brief.platforms.joined(separator: " + "))
                line("language:", model.brief.language)
                Text("rule: nothing goes out until you keep it")
                    .font(.system(size: 13, design: .monospaced)).foregroundStyle(Brand.violet)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(padding: Space.l)
            Text("Updates as you type").font(.gmfCallout).foregroundStyle(Brand.muted)
        }
        .padding(Space.xl)
        .frame(maxWidth: 440)
    }

    private func line(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.gmfCaption).foregroundStyle(Brand.muted)
            Text(value).font(.system(size: 13, design: .monospaced)).foregroundStyle(Brand.text.opacity(0.9)).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// What the receipt email looks like, so people know where the key comes from.
private struct LicenseCardVisual: View {
    @Environment(AppModel.self) private var model
    let key: String

    var body: some View {
        VStack(spacing: Space.l) {
            VStack(alignment: .leading, spacing: Space.l) {
                HStack {
                    Wordmark(size: 17)
                    Spacer()
                    if model.license.isActivated { Pill(text: "Activated", tone: .ok) }
                }
                Text("Your GrowMyFeed license").font(.gmfTitle)
                Text("Thanks for your purchase. Paste this key in the app:").font(.gmfCallout).foregroundStyle(Brand.muted)
                Text("XXXX-XXXX-XXXX-XXXX")
                    .font(.system(size: 20, weight: .medium, design: .monospaced))
                    .frame(maxWidth: .infinity).frame(height: 56)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Brand.surface1))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Brand.green.opacity(0.5)))
                Text("Works on \(licenseMaxMacs) Macs. Checked once, then offline.").font(.gmfCaption).foregroundStyle(Brand.muted)
            }
            .padding(Space.xl)
            .frame(maxWidth: 400)
            .background(RoundedRectangle(cornerRadius: 18).fill(LinearGradient(colors: [Brand.surface2, Brand.paper], startPoint: .topLeading, endPoint: .bottomTrailing)))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(Brand.line))
            .shadow(color: .black.opacity(0.4), radius: 20, y: 10)
            Text("Where to find your key: the receipt email").font(.gmfCallout).foregroundStyle(Brand.muted)
        }
        .padding(Space.xl)
    }
}


/// First screen: a glowing hero that builds itself in. Mark grows in and tips,
/// the headline rises line by line, the three steps follow, and the post stack floats.
private struct WelcomeHero: View {
    @State private var shown = 0
    @State private var drift = false

    var body: some View {
        ZStack {
            glow
            HStack(alignment: .center, spacing: Space.huge) {
                VStack(alignment: .leading, spacing: Space.xl) {
                    BrandMark(size: 64, slides: Brand.text, leaf: Brand.green)
                        .rotationEffect(.degrees(shown > 0 ? -8 : -40))
                        .scaleEffect(shown > 0 ? 1 : 0.4)
                        .opacity(shown > 0 ? 1 : 0)
                        .shadow(color: Brand.green.opacity(0.45), radius: 24)
                    VStack(alignment: .leading, spacing: Space.s) {
                        Eyebrow("Welcome to GrowMyFeed", color: Brand.green).reveal(shown > 1)
                        Text("Your social media superpower.").font(.system(size: 44, weight: .heavy, design: .rounded)).fixedSize(horizontal: false, vertical: true).reveal(shown > 1)
                        Text("Finds what goes viral. Makes it. Posts it.")
                            .font(.system(size: 44, weight: .heavy, design: .rounded)).fixedSize(horizontal: false, vertical: true)
                            .foregroundStyle(LinearGradient(colors: [Brand.green, Brand.sky, Brand.violet], startPoint: .leading, endPoint: .trailing))
                            .reveal(shown > 2)
                        Text("Your agent finds what's working in your niche and turns it into TikTok and Instagram slideshows in your voice. You keep the ones you like, and GrowMyFeed reminds you when to post.")
                            .font(.gmfBody).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: 480, alignment: .leading).padding(.top, Space.s).reveal(shown > 2)
                    }
                    HStack(spacing: Space.s) {
                        PlatformBadge(tiktok: true)
                        PlatformBadge(tiktok: false)
                        Text("Made for TikTok · Instagram Reels · Instagram carousels").font(.gmfCaption).foregroundStyle(Brand.muted)
                    }
                    .reveal(shown > 2)
                    HStack(alignment: .top, spacing: Space.m) {
                        stepCard("Magic", "Ask in plain words. Your agent makes the posts.", Brand.violet, 3) { magicPreview }
                        stepCard("Swipe", "Right keeps, left skips. Two minutes a day.", Brand.green, 4) { swipePreview }
                        stepCard("Post", "Plan a time and GrowMyFeed reminds you. Your agent learns what works.", Brand.sky, 5) { postPreview }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: 640, alignment: .leading)
                DeckVisual()
                    .frame(width: 300)
                    .offset(y: drift ? -8 : 8)
                    .rotation3DEffect(.degrees(drift ? 4 : -4), axis: (x: 0, y: 1, z: 0))
                    .opacity(shown > 3 ? 1 : 0).scaleEffect(shown > 3 ? 1 : 0.9)
            }
            .padding(.horizontal, Space.huge)
            .padding(.vertical, Space.xl)
        }
        .clipped()
        .task {
            for i in 1...6 {
                try? await Task.sleep(for: .milliseconds(i == 1 ? 120 : 170))
                withAnimation(.spring(response: 0.6, dampingFraction: 0.7)) { shown = i }
            }
            withAnimation(.easeInOut(duration: 3.5).repeatForever(autoreverses: true)) { drift = true }
        }
    }

    private var glow: some View {
        ZStack {
            Circle().fill(Brand.hex(0xD62976).opacity(0.10)).frame(width: 520).blur(radius: 140)
                .offset(x: drift ? 260 : 200, y: drift ? -200 : -160)
            Circle().fill(Brand.violet.opacity(0.12)).frame(width: 460).blur(radius: 140)
                .offset(x: drift ? -320 : -260, y: drift ? 220 : 180)
        }
        .allowsHitTesting(false)
    }

    /// A compact card: a small live preview of the step, then its name and one line. No empty space.
    private func stepCard<P: View>(_ title: String, _ text: String, _ tint: Color, _ at: Int, @ViewBuilder preview: () -> P) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            preview()
                .frame(maxWidth: .infinity).frame(height: 78)
                .background(RoundedRectangle(cornerRadius: 10).fill(Brand.win.opacity(0.7)))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            Text(title).font(.gmfHeadline).foregroundStyle(tint)
            Text(text).font(.gmfCallout).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)
        }
        .padding(Space.m)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: Metric.cardRadius).fill(Brand.paper.opacity(0.85)))
        .overlay(RoundedRectangle(cornerRadius: Metric.cardRadius).stroke(LinearGradient(colors: [tint.opacity(0.5), Brand.line], startPoint: .topLeading, endPoint: .bottomTrailing)))
        .reveal(shown >= at)
    }

    private var magicPreview: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack { Spacer()
                Text("3 posts about tea").font(.system(size: 10, weight: .medium))
                    .padding(.horizontal, 7).padding(.vertical, 3).background(Capsule().fill(Brand.surface2))
            }
            HStack(spacing: 5) {
                AnimatedMark(size: 14, working: shown < 6)
                Text(shown >= 6 ? "Made 3 posts" : "Working…").font(.system(size: 10, weight: .semibold)).foregroundStyle(Brand.text)
            }
        }
        .padding(8)
    }

    private var swipePreview: some View {
        HStack(spacing: 6) {
            SampleSlide(colors: SampleGradients.coral, text: "", radius: 5, photo: 6).frame(height: 62).opacity(0.5).rotationEffect(.degrees(-6))
            SampleSlide(colors: SampleGradients.green, text: "", radius: 5, photo: 7).frame(height: 66)
                .overlay(alignment: .top) {
                    Text("KEEP").font(.system(size: 8, weight: .black)).foregroundStyle(Brand.green)
                        .padding(.horizontal, 3).overlay(RoundedRectangle(cornerRadius: 3).stroke(Brand.green, lineWidth: 1.2)).padding(4)
                }
        }
    }

    private var postPreview: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: "calendar").font(.system(size: 10, weight: .semibold)).foregroundStyle(Brand.sky)
                Text("Fri · 18:00").font(.system(size: 10, weight: .semibold)).foregroundStyle(Brand.text)
            }
            HStack(spacing: 4) {
                Text("TikTok").font(.system(size: 9, weight: .semibold)).padding(.horizontal, 5).padding(.vertical, 2).background(Capsule().fill(Brand.surface2))
                Text("Instagram").font(.system(size: 9, weight: .semibold)).padding(.horizontal, 5).padding(.vertical, 2).background(Capsule().fill(Brand.surface2))
            }
            Text("Best time from your stats").font(.system(size: 9)).foregroundStyle(Brand.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
    }
}

private extension View {
    func reveal(_ on: Bool) -> some View {
        opacity(on ? 1 : 0).offset(y: on ? 0 : 14).blur(radius: on ? 0 : 4)
    }
}


/// A phone playing a real slideshow (the user's own or Pinterest photos) with a climbing view count:
/// the "viral" promise, shown instead of told.
private struct PhoneVisual: View {
    @State private var slide = 0
    @State private var views = 12_400
    private let texts = ["Stop boiling your green tea", "3 mistakes ruining your morning", "Do this instead", "80°C. 3 minutes. That's it."]

    var body: some View {
        GeometryReader { geo in
            let h = min(geo.size.height * 0.86, 520)
            let w = h * 0.49
            ZStack {
                RoundedRectangle(cornerRadius: w * 0.16).fill(Color.black)
                    .shadow(color: Brand.green.opacity(0.25), radius: 40)
                    .shadow(color: .black.opacity(0.6), radius: 30, y: 20)
                screen(w: w - 12, h: h - 12)
                    .clipShape(RoundedRectangle(cornerRadius: w * 0.14))
                Capsule().fill(Color.black).frame(width: w * 0.32, height: 18).offset(y: -h / 2 + 18)
            }
            .frame(width: w, height: h)
            .overlay(RoundedRectangle(cornerRadius: w * 0.16).stroke(Color.white.opacity(0.14), lineWidth: 1.5))
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(2200))
                withAnimation(.easeInOut(duration: 0.45)) { slide += 1 }
                withAnimation(.easeOut(duration: 1.2)) { views = min(1_240_000, Int(Double(views) * 2.6)) }
            }
        }
    }

    private func screen(w: CGFloat, h: CGFloat) -> some View {
        ZStack {
            SampleSlide(colors: SampleGradients.green, text: "", radius: 0, photo: slide)
                .frame(width: w, height: h).id(slide).transition(.push(from: .trailing))
            Text(texts[slide % texts.count])
                .font(.system(size: w * 0.085, weight: .heavy))
                .multilineTextAlignment(.center).foregroundStyle(.black)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 4).fill(.white))
                .frame(width: w * 0.8).id("t\(slide)").transition(.opacity)
            VStack(spacing: 14) {
                Spacer()
                stat("heart.fill", short(views / 9), Brand.coral)
                stat("bubble.right.fill", short(views / 140), .white)
                stat("bookmark.fill", short(views / 30), Brand.amber)
                stat("arrowshape.turn.up.right.fill", short(views / 60), .white)
            }
            .padding(.bottom, h * 0.2).frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 8)
            VStack(alignment: .leading, spacing: 3) {
                Spacer()
                HStack(spacing: 4) {
                    ForEach(0..<4, id: \.self) { i in Capsule().fill(i == slide % 4 ? Color.white : Color.white.opacity(0.35)).frame(height: 2.5) }
                }
                Text("@yourbrand").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                HStack(spacing: 4) {
                    Image(systemName: "play.fill").font(.system(size: 9))
                    Text("\(short(views)) views").font(.system(size: 11, weight: .semibold)).contentTransition(.numericText())
                }
                .foregroundStyle(.white)
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(alignment: .bottom) { LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom).frame(height: h * 0.3) }
        }
        .frame(width: w, height: h)
    }

    private func stat(_ icon: String, _ value: String, _ tint: Color) -> some View {
        VStack(spacing: 2) {
            Image(systemName: icon).font(.system(size: 17)).foregroundStyle(tint).shadow(radius: 2)
            Text(value).font(.system(size: 9, weight: .bold)).foregroundStyle(.white).contentTransition(.numericText())
        }
    }

    private func short(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1_000_000) : n >= 1_000 ? String(format: "%.1fK", Double(n) / 1_000) : "\(n)"
    }
}


/// The Welcome deck: real-photo posts that play like TikTok slideshows (zoom, progress bars, changing text),
/// keep themselves, and can be dragged (right keeps, left skips). Hover fans the stack.
private struct DeckVisual: View {
    private struct Post { let title: String; let tiktok: Bool; let slides: [String] }
    private let posts = [
        Post(title: "3 tea mistakes", tiktok: true, slides: ["Stop boiling your green tea", "Old leaves taste flat", "3 minutes, not 10", "Do this instead"]),
        Post(title: "Slow mornings", tiktok: false, slides: ["Your phone can wait", "One pot, one cup", "80°C is the secret", "Try it tomorrow"]),
        Post(title: "Morning brew", tiktok: true, slides: ["The 4-minute ritual", "Warm the cup first", "Pour slowly", "Breathe. Sip."]),
    ]
    @State private var top = 0
    @State private var slide = 0
    @State private var zoom = false
    @State private var drag: CGFloat = 0
    @State private var flying: CGFloat = 0
    @State private var hover = false
    @State private var views = 3_200
    @State private var hearts: [Int] = []

    var body: some View {
        GeometryReader { geo in
            let w = min(240, geo.size.width * 0.8, geo.size.height * 0.5)
            ZStack {
                ForEach((0..<3).reversed(), id: \.self) { depth in
                    card(post: (top + depth) % posts.count, depth: depth, width: w)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .onHover { h in withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) { hover = h } }
        }
        .task(id: top) {
            slide = 0
            zoom = false
            views = 3_200
            withAnimation(.easeOut(duration: 6.5)) { views = [1_240_000, 486_000, 2_100_000][top % 3] }
            withAnimation(.linear(duration: 7)) { zoom = true }
            for i in 1...4 {
                try? await Task.sleep(for: .milliseconds(1700))
                if Task.isCancelled { return }
                if i < 4 { withAnimation(.easeInOut(duration: 0.35)) { slide = i } }
            }
            await swipe(keep: true)
        }
    }

    private func card(post p: Int, depth: Int, width: CGFloat) -> some View {
        let isTop = depth == 0
        let x = isTop ? drag + flying : (hover ? CGFloat(depth) * 46 : CGFloat(depth) * 10)
        return ZStack {
            SampleSlide(colors: SampleGradients.green, text: "", radius: 0, photo: p * 4 + (isTop ? slide : 0))
                .scaleEffect(isTop && zoom ? 1.12 : 1)
                .id("\(p)-\(isTop ? slide : 0)")
                .transition(.opacity)
            VStack(spacing: 8) {
                HStack(spacing: 3) {
                    ForEach(0..<4, id: \.self) { i in
                        Capsule().fill(Color.white.opacity(isTop && i <= slide ? 0.95 : 0.35)).frame(height: 2.5)
                    }
                }
                .padding(.horizontal, 10).padding(.top, 10)
                HStack { Spacer(); PlatformBadge(tiktok: posts[p].tiktok) }.padding(.horizontal, 10)
                Spacer()
                Text(posts[p].slides[isTop ? slide : 0])
                    .font(.system(size: width * 0.075, weight: .heavy)).multilineTextAlignment(.center)
                    .foregroundStyle(.black).padding(.horizontal, 8).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 4).fill(.white))
                    .frame(width: width * 0.82)
                    .id("t\(p)-\(isTop ? slide : 0)").transition(.opacity)
                Spacer()
                HStack {
                    Text(posts[p].title).font(.system(size: 12, weight: .bold)).foregroundStyle(.white).shadow(radius: 3)
                    Spacer()
                    if isTop {
                        HStack(spacing: 3) {
                            Image(systemName: "play.fill").font(.system(size: 8))
                            Text(Self.short(views)).font(.system(size: 11, weight: .bold)).contentTransition(.numericText())
                        }
                        .foregroundStyle(.white).shadow(radius: 3)
                    }
                }
                .padding(10)
                .background(LinearGradient(colors: [.clear, .black.opacity(0.45)], startPoint: .top, endPoint: .bottom))
            }
        }
        .frame(width: width, height: width * 16 / 9)
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.22), lineWidth: 1.5))
        .overlay(alignment: .topLeading) { stamp("KEEP", Brand.green, on: isTop && (drag + flying) > 40).rotationEffect(.degrees(-12)).padding(18) }
        .overlay(alignment: .topTrailing) { stamp("SKIP", Brand.coral, on: isTop && (drag + flying) < -40).rotationEffect(.degrees(12)).padding(18) }
        .shadow(color: .black.opacity(0.5), radius: 22, y: 12)
        .scaleEffect(1 - CGFloat(depth) * 0.06)
        .offset(x: x, y: CGFloat(depth) * (hover ? 6 : 16))
        .rotationEffect(.degrees(isTop ? Double(drag + flying) / 18 : Double(depth) * (hover ? 7 : 3)), anchor: .bottom)
        .opacity(depth == 2 ? 0.75 : 1)
        .zIndex(Double(3 - depth))
        .overlay(alignment: .bottom) {
            if isTop {
                ZStack { ForEach(hearts, id: \.self) { h in FloatingHeart(seed: h) } }
                    .frame(height: width * 1.2).allowsHitTesting(false)
            }
        }
        .gesture(isTop ? DragGesture()
            .onChanged { drag = $0.translation.width }
            .onEnded { v in
                if abs(v.translation.width) > 90 { Task { await swipe(keep: v.translation.width > 0) } }
                else { withAnimation(.spring) { drag = 0 } }
            } : nil)
    }

    private func stamp(_ t: String, _ c: Color, on: Bool) -> some View {
        Text(t).font(.system(size: 22, weight: .black)).foregroundStyle(c)
            .padding(.horizontal, 8).overlay(RoundedRectangle(cornerRadius: 6).stroke(c, lineWidth: 3))
            .opacity(on ? 1 : 0)
    }

    static func short(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1_000_000) : n >= 1_000 ? "\(n / 1_000)K" : "\(n)"
    }

    @MainActor private func swipe(keep: Bool) async {
        if keep {
            hearts = (0..<7).map { $0 + top * 10 }
            try? await Task.sleep(for: .milliseconds(450))
        }
        withAnimation(.easeIn(duration: 0.35)) { flying = keep ? 520 : -520 }
        try? await Task.sleep(for: .milliseconds(360))
        drag = 0; flying = 0
        withAnimation(.spring(response: 0.45, dampingFraction: 0.8)) { top = (top + 1) % posts.count }
    }
}


/// "TikTok" or "Instagram" in each platform's own colours, so the deck reads as social posts at a glance.
private struct PlatformBadge: View {
    let tiktok: Bool
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: tiktok ? "music.note" : "camera").font(.system(size: 9, weight: .bold))
            Text(tiktok ? "TikTok" : "Instagram").font(.system(size: 10, weight: .bold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(Capsule().fill(tiktok
            ? AnyShapeStyle(LinearGradient(colors: [Brand.hex(0x25F4EE), Brand.hex(0x111111), Brand.hex(0xFE2C55)], startPoint: .leading, endPoint: .trailing))
            : AnyShapeStyle(LinearGradient(colors: [Brand.hex(0xFEDA75), Brand.hex(0xD62976), Brand.hex(0x962FBF)], startPoint: .bottomLeading, endPoint: .topTrailing))))
        .shadow(color: .black.opacity(0.3), radius: 4)
    }
}

/// One like-heart that floats up and fades, like on TikTok and Instagram.
private struct FloatingHeart: View {
    let seed: Int
    @State private var up = false
    var body: some View {
        let dx = CGFloat((seed * 37) % 90 - 45)
        Image(systemName: "heart.fill").font(.system(size: CGFloat(16 + (seed * 13) % 14)))
            .foregroundStyle(seed % 3 == 0 ? Brand.hex(0xFE2C55) : seed % 3 == 1 ? Brand.coral : Brand.hex(0xD62976))
            .offset(x: up ? dx : dx * 0.2, y: up ? -260 : 0)
            .opacity(up ? 0 : 1)
            .scaleEffect(up ? 1.3 : 0.6)
            .onAppear { withAnimation(.easeOut(duration: 1.3).delay(Double(seed % 7) * 0.06)) { up = true } }
    }
}
