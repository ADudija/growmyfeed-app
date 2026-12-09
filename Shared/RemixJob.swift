import Foundation
import CryptoKit

/// Remakes a draft's Pinterest pictures as original images, in the background, then re-renders its slides.
/// Two engines: the user's OpenAI key (fast, pay per picture) or Codex signed in with ChatGPT (no key, about a minute a picture).
public enum RemixEngine: String, Sendable {
    case openai, codex

    /// Key first, then Codex; nil when neither is available.
    public static func available(storeRoot: URL) -> RemixEngine? {
        if ImageRedraw.apiKey(storeRoot: storeRoot) != nil { return .openai }
        if CodexRedraw.find() != nil { return .codex }
        return nil
    }
}

public struct RemixJob: Sendable {
    public let store: DraftStore
    public init(store: DraftStore) { self.store = store }

    /// Short, user-facing reason for a failed redraw.
    static func reason(_ error: Error) -> String {
        let m = "\(error)"
        if m.contains("key was refused") { return "OpenAI key refused" }
        if m.contains("signed in") || m.contains("codex login") { return "Codex isn't signed in" }
        if m.contains("Codex isn't on this Mac") { return "Codex isn't installed" }
        if m.contains("too long") { return "Remix took too long" }
        return String(m.prefix(80))
    }

    /// Runs in the detached `gmf remix <id>` process. Also the retry path: a failed state starts again.
    public func run(_ id: String) throws {
        var d = try store.get(id)
        guard var state = d.remix else { return }
        func fail(_ why: String) {
            guard var last = try? store.get(id), var st = last.remix else { return }
            st.failed = why
            last.remix = st
            try? store.save(last)
        }
        state.failed = nil
        state.startedAt = Date()
        d.remix = state
        try store.save(d)
        let original = Dictionary(uniqueKeysWithValues: state.slides.compactMap { i in d.slides.indices.contains(i) ? (i, d.slides[i].imagePath) : nil })
        let picked = original.keys.sorted()
        guard !picked.isEmpty else {
            d.remix = nil
            try store.save(d)
            return
        }
        guard let engine = RemixEngine(rawValue: state.engine) ?? RemixEngine.available(storeRoot: store.root) else {
            fail("No remix engine available")
            return
        }
        let folder = store.root.appendingPathComponent("Drafts/\(id)")
        let sources = picked.map { i -> URL in
            let p = d.slides[i].imagePath
            return p.hasPrefix("/") ? URL(fileURLWithPath: p) : folder.appendingPathComponent(p)
        }
        final class Out: @unchecked Sendable { let lock = NSLock(); var paths: [Int: URL] = [:]; var firstError: Error? }
        let out = Out()
        let hint = d.title
        let root = store.root
        // OpenAI handles several at once; Codex runs are heavier, two at a time.
        let width = engine == .openai ? picked.count : min(2, picked.count)
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = width
        for (n, src) in sources.enumerated() {
            queue.addOperation {
                do {
                    let made: URL
                    switch engine {
                    case .openai:
                        guard let key = ImageRedraw.apiKey(storeRoot: root) else { throw MCPToolError.bad("No OpenAI key") }
                        made = try ImageRedraw(storeRoot: root, key: key).redraw(src, hint: hint)
                    case .codex: made = try CodexRedraw(storeRoot: root).redraw(src, hint: hint)
                    }
                    out.lock.lock(); out.paths[picked[n]] = made; out.lock.unlock()
                } catch {
                    out.lock.lock(); if out.firstError == nil { out.firstError = error }; out.lock.unlock()
                }
            }
        }
        queue.waitUntilAllOperationsAreFinished()
        let why = out.firstError.map(Self.reason) ?? "Remix failed"
        guard !out.paths.isEmpty else { fail(why); return }
        // The user may have edited the draft meanwhile: reload and swap only the pictures still unchanged.
        d = try store.get(id)
        for (i, url) in out.paths where d.slides.indices.contains(i) && d.slides[i].imagePath == original[i] {
            d.slides[i].imagePath = url.path
        }
        let rest = state.slides.filter { out.paths[$0] == nil }
        if rest.isEmpty {
            d.remix = nil
        } else {
            var st = d.remix ?? state
            st.slides = rest
            st.failed = why
            d.remix = st
        }
        try store.update(d)
    }

    /// Starts `gmf remix <id>` in its own session so it outlives the agent that made the draft.
    @discardableResult
    public static func launch(gmf: String, storeRoot: URL, id: String) -> Bool {
        var pid: pid_t = 0
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID))
        var env = ProcessInfo.processInfo.environment
        env["GMF_HOME"] = env["GMF_HOME"] ?? storeRoot.path
        let args = [gmf, "remix", id]
        let cArgs = args.map { strdup($0) } + [nil]
        let cEnv = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        let rc = posix_spawn(&pid, gmf, nil, &attr, cArgs, cEnv)
        posix_spawnattr_destroy(&attr)
        cArgs.forEach { free($0) }
        cEnv.forEach { free($0) }
        return rc == 0
    }
}

/// Codex (bundled with the ChatGPT app, signed in with a ChatGPT plan) draws the picture with its image tool. No API key.
public struct CodexRedraw: Sendable {
    public let storeRoot: URL
    var timeout: TimeInterval = 480

    public static func find() -> URL? {
        let home = NSHomeDirectory()
        let env = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let dirs = env + ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin", "\(home)/.npm-global/bin", "\(home)/.bun/bin",
                          "/Applications/ChatGPT.app/Contents/Resources", "/Applications/Codex.app/Contents/Resources"]
        for dir in dirs where FileManager.default.isExecutableFile(atPath: "\(dir)/codex") { return URL(fileURLWithPath: "\(dir)/codex") }
        return nil
    }

    public init(storeRoot: URL) { self.storeRoot = storeRoot }

    public func redraw(_ source: URL, hint: String) throws -> URL {
        guard let codex = Self.find() else { throw MCPToolError.bad("Codex isn't on this Mac.") }
        let cache = storeRoot.appendingPathComponent("Sources/redrawn", isDirectory: true)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let digest = SHA256.hash(data: try Data(contentsOf: source)).prefix(8).map { String(format: "%02x", $0) }.joined()
        let out = cache.appendingPathComponent("codex-\(digest).png")
        if FileManager.default.fileExists(atPath: out.path) { return out }

        let work = FileManager.default.temporaryDirectory.appendingPathComponent("gmf-codex-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let ref = work.appendingPathComponent("reference.\(source.pathExtension.isEmpty ? "jpg" : source.pathExtension)")
        try FileManager.default.copyItem(at: source, to: ref)
        let started = Date()
        let prompt = ImageRedraw.prompt(hint) + " Use your image generation tool with the attached image as the reference. Portrait 2:3. Save the result as result.png in the current folder, then reply with its path only."

        let p = Process()
        p.executableURL = codex
        p.currentDirectoryURL = work
        p.arguments = ["exec", "--skip-git-repo-check", "--enable", "image_generation", "-s", "workspace-write",
                       "--color", "never", "-c", "web_search=\"disabled\"", "-o", work.appendingPathComponent("last.txt").path,
                       prompt, "-i", ref.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 1) }
        if p.isRunning { p.terminate(); throw MCPToolError.bad("Codex took too long.") }

        let made = Self.newestImage(in: work, after: started, skipping: ref)
            ?? Self.newestImage(in: URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".codex/generated_images"), after: started, skipping: nil)
        guard let made else { throw MCPToolError.bad("Codex didn't make a picture. Is it signed in? Run `codex login`.") }
        try FileManager.default.copyItem(at: made, to: out)
        return out
    }

    static func newestImage(in dir: URL, after: Date, skipping: URL?) -> URL? {
        guard let en = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return nil }
        var best: (URL, Date)?
        for case let u as URL in en where ["png", "jpg", "jpeg", "webp"].contains(u.pathExtension.lowercased()) && u.path != skipping?.path {
            let d = (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if d >= after, d > (best?.1 ?? .distantPast) { best = (u, d) }
        }
        return best?.0
    }
}
