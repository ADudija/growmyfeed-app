import SwiftUI

enum FeedbackConfig {
    static let fallbackEmail = "hello@growmyfeed.app"
    static let minLength = 10
    static let maxLength = 4000
}

enum FeedbackKind: String, CaseIterable, Identifiable {
    case idea, bug, other
    var id: String { rawValue }

    var title: String {
        switch self {
        case .idea: "Idea"
        case .bug: "Something broke"
        case .other: "Love it / other"
        }
    }

    var symbol: String {
        switch self {
        case .idea: "lightbulb"
        case .bug: "ant"
        case .other: "heart"
        }
    }

    var placeholder: String {
        switch self {
        case .idea: "What would make GrowMyFeed better for you?"
        case .bug: "What happened, and what did you expect? Steps help."
        case .other: "Tell us anything. We read every message."
        }
    }
}

/// What the app tells about itself when the toggle is on. Never posts, drafts, tokens or file paths.
struct FeedbackInfo: Equatable {
    var appVersion: String
    var osVersion: String
    var model: String

    static var current: FeedbackInfo {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var buffer = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("hw.model", &buffer, &size, nil, 0)
        return FeedbackInfo(
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            model: String(cString: buffer))
    }
}

enum FeedbackClient {
    enum Failure: Error { case limited, failed }

    static func body(kind: FeedbackKind, message: String, email: String, info: FeedbackInfo?) -> [String: String] {
        var b = ["kind": kind.rawValue, "message": message.trimmingCharacters(in: .whitespacesAndNewlines)]
        let mail = email.trimmingCharacters(in: .whitespaces)
        if !mail.isEmpty { b["email"] = mail }
        if let info { b["appVersion"] = info.appVersion; b["osVersion"] = info.osVersion; b["model"] = info.model }
        return b
    }

    static func send(_ body: [String: String]) async throws {
        guard let url = URL(string: ServerConfig.defaultBase + "/feedback") else { throw Failure.failed }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (_, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 429 { throw Failure.limited }
        guard (200..<300).contains(status) else { throw Failure.failed }
    }

    static func mailto(kind: FeedbackKind, message: String, info: FeedbackInfo?) -> URL? {
        var text = message
        if let info { text += "\n\n--\nGrowMyFeed \(info.appVersion), \(info.osVersion), \(info.model)" }
        var c = URLComponents()
        c.scheme = "mailto"
        c.path = FeedbackConfig.fallbackEmail
        c.queryItems = [URLQueryItem(name: "subject", value: "GrowMyFeed feedback: \(kind.title)"), URLQueryItem(name: "body", value: text)]
        return c.url
    }
}

struct FeedbackSettings: View {
    private enum Phase: Equatable { case writing, sending, sent, failed(String) }

    @State private var kind: FeedbackKind = .idea
    @State private var message = ""
    @State private var email = ""
    @State private var includeInfo = true
    @State private var phase: Phase = .writing

    private var count: Int { message.trimmingCharacters(in: .whitespacesAndNewlines).count }
    private var canSend: Bool { count >= FeedbackConfig.minLength && message.count <= FeedbackConfig.maxLength && phase != .sending }

    var body: some View {
        SettingsSection("Send feedback", "Ideas, bugs, or just hello. A person reads every message.") {
            if phase == .sent { sentView } else { form }
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            HStack(spacing: Space.m) {
                ForEach(FeedbackKind.allCases) { k in kindCard(k) }
            }
            VStack(alignment: .leading, spacing: Space.s) {
                TextEditor(text: $message)
                    .editorField(height: 150)
                    .overlay(alignment: .topLeading) {
                        if message.isEmpty {
                            Text(kind.placeholder).font(.gmfBody).foregroundStyle(Brand.muted.opacity(0.7))
                                .padding(.horizontal, Space.m + 4).padding(.vertical, Space.m).allowsHitTesting(false)
                        }
                    }
                    .onChange(of: message) { if message.count > FeedbackConfig.maxLength { message = String(message.prefix(FeedbackConfig.maxLength)) } }
                HStack {
                    Text(count < FeedbackConfig.minLength && !message.isEmpty ? "A little more, please (at least \(FeedbackConfig.minLength) characters)." : " ")
                        .font(.gmfCaption).foregroundStyle(Brand.muted)
                    Spacer()
                    Text("\(message.count)/\(FeedbackConfig.maxLength)").font(.gmfCaption).foregroundStyle(Brand.muted)
                }
            }
            VStack(alignment: .leading, spacing: Space.s) {
                Text("Reply email (optional)").font(.gmfBody.weight(.semibold))
                TextField("you@example.com", text: $email).inputField()
            }
            HStack(spacing: Space.m) {
                GMFToggle(on: $includeInfo, label: "Include app version and Mac model")
                VStack(alignment: .leading, spacing: 2) {
                    Text("Include app version and Mac model").font(.gmfBody)
                    Text("Never your posts, drafts, accounts or files.").font(.gmfCallout).foregroundStyle(Brand.muted)
                }
            }
            if case .failed(let text) = phase { failure(text) }
            HStack {
                Spacer()
                Button { Task { await send() } } label: {
                    HStack(spacing: Space.s) {
                        if phase == .sending { ProgressView().controlSize(.small) }
                        Text(phase == .sending ? "Sending…" : "Send")
                    }
                }
                .buttonStyle(.gmf(.primary)).disabled(!canSend)
            }
        }
        .padding(Space.l)
    }

    private func kindCard(_ k: FeedbackKind) -> some View {
        let on = kind == k
        return Button { kind = k } label: {
            VStack(spacing: Space.s) {
                Image(systemName: k.symbol).font(.system(size: 22)).foregroundStyle(on ? Brand.green : Brand.muted)
                Text(k.title).font(.gmfCallout.weight(on ? .semibold : .regular)).foregroundStyle(on ? Brand.text : Brand.muted)
            }
            .frame(maxWidth: .infinity).padding(.vertical, Space.m)
            .background(RoundedRectangle(cornerRadius: 10).fill(on ? Brand.green.opacity(0.10) : Brand.soft))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(on ? Brand.green : Brand.line, lineWidth: on ? 1.5 : 1))
            .hoverFill(radius: 10)
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(k.title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func failure(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(text).font(.gmfCallout).foregroundStyle(Brand.amber).fixedSize(horizontal: false, vertical: true)
            Button("Email instead") {
                if let url = FeedbackClient.mailto(kind: kind, message: message, info: includeInfo ? .current : nil) { NSWorkspace.shared.open(url) }
            }
            .buttonStyle(.gmf(.secondary))
        }
    }

    private var sentView: some View {
        VStack(spacing: Space.m) {
            SentCheck()
            Text("Thank you").font(.gmfHeadline)
            Text("Your message is in. We read every one.").font(.gmfCallout).foregroundStyle(Brand.muted)
            Button("Send another") {
                message = ""
                phase = .writing
            }
            .buttonStyle(.gmf(.secondary))
        }
        .frame(maxWidth: .infinity).padding(.vertical, Space.xxl)
    }

    private func send() async {
        phase = .sending
        let body = FeedbackClient.body(kind: kind, message: message, email: email, info: includeInfo ? .current : nil)
        do {
            try await FeedbackClient.send(body)
            phase = .sent
        } catch FeedbackClient.Failure.limited {
            phase = .failed("That's a lot of messages for one hour. Try again later, or email us instead.")
        } catch {
            phase = .failed("Couldn't send. Your text is still here. Try again, or email us instead.")
        }
    }
}

/// A green check that pops in.
private struct SentCheck: View {
    @State private var shown = false

    var body: some View {
        Image(systemName: "checkmark.circle.fill")
            .font(.system(size: 44)).foregroundStyle(Brand.green)
            .scaleEffect(shown ? 1 : 0.3).opacity(shown ? 1 : 0)
            .onAppear { withAnimation(.spring(response: 0.45, dampingFraction: 0.55)) { shown = true } }
            .accessibilityLabel("Sent")
    }
}
