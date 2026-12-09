import SwiftUI

/// Key entry and the four license states, with a key that formats itself. Used in onboarding and Settings.
struct LicensePanel: View {
    @Environment(AppModel.self) private var model
    @Binding var key: String
    /// Settings shows its own Activate button; onboarding uses the bottom bar.
    var showsActivate = true
    @State private var confirmRemove = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            if model.license.isActivated {
                activatedCard
            } else {
                entry
                stateView
            }
            buy
            Text("The key is checked once with our server, then works offline. Nothing else is sent.")
                .font(.gmfCallout).foregroundStyle(Brand.muted)
        }
        .onAppear { if let k = model.settings.licenseKey, key.isEmpty { key = k } }
        .onChange(of: key) {
            let f = LicenseKeyFormat.format(key)
            if f != key { key = f }
        }
    }

    private var entry: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                TextField("Paste your license key", text: $key)
                    .font(.system(size: 15, weight: .medium, design: .monospaced))
                    .inputField()
                    .onSubmit { model.activate(key: key) }
                Button { paste() } label: { Label("Paste", systemImage: "doc.on.clipboard") }
                    .buttonStyle(.gmf(.secondary, large: true))
                    .help("Paste the key from your clipboard")
                if showsActivate {
                    Button("Activate") { model.activate(key: key) }
                        .buttonStyle(.gmf(.primary, large: true))
                        .disabled(!LicenseKeyFormat.isComplete(key) || model.licenseBusy)
                }
            }
            Text(model.licenseBusy ? "Checking your key..." : "From your receipt email. Paste it as it is.").font(.gmfCallout).foregroundStyle(Brand.muted)
        }
    }

    private func paste() {
        if let s = NSPasteboard.general.string(forType: .string) { key = LicenseKeyFormat.format(s) }
    }

    private var activatedCard: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            banner(.ok, "Activated on this Mac", "Thanks for buying GrowMyFeed. Updates are included.")
            if case .activated(_, let macs) = model.license {
                VStack(spacing: Space.s) {
                    ForEach(macs) { mac in
                        macRow(mac.isThisMac ? "\(mac.name) (this Mac)" : mac.name) {
                            Text("Active").font(.gmfCallout).foregroundStyle(Brand.green)
                        }
                    }
                    if macs.count < licenseMaxMacs {
                        macRow("\(licenseMaxMacs - macs.count) more Mac free") { Text("—").foregroundStyle(Brand.muted) }
                    }
                }
            }
            Button("Remove license from this Mac") { confirmRemove = true }.buttonStyle(.gmf(.plain))
                .confirmationDialog("Remove the license from this Mac?", isPresented: $confirmRemove) {
                    Button("Remove license", role: .destructive) { model.clearLicense(); key = "" }
                    Button("Cancel", role: .cancel) {}
                } message: { Text("GrowMyFeed closes until a key is added again. Your posts stay on this Mac.") }
        }
    }

    @ViewBuilder private var stateView: some View {
        switch model.license {
        case .wrongKey:
            banner(.err, "That key didn't work", "Check it matches the email from Dodo Payments. If you were refunded, the key stops working.")
        case .offline:
            banner(.warn, "Can't reach the license server", "Check your internet connection and try again. Once activated, GrowMyFeed also works offline for 14 days.")
        case .tooManyMacs(_, let macs) where macs.isEmpty:
            banner(.warn, "This key is already on \(licenseMaxMacs) Macs", "Open GrowMyFeed on one of them and use Settings > License > Remove license, then try again here.")
        case .tooManyMacs(_, let macs):
            banner(.warn, "This key is already on \(licenseMaxMacs) Macs", "Free one up to use it here.")
            VStack(spacing: Space.s) {
                ForEach(macs) { mac in
                    macRow(mac.name) {
                        Button("Deactivate") { model.deactivateOther(mac) }.buttonStyle(.gmf(.secondary))
                    }
                }
            }
        default:
            EmptyView()
        }
    }

    private enum Tone { case ok, err, warn }

    private func banner(_ tone: Tone, _ title: String, _ text: String) -> some View {
        let color: Color = tone == .ok ? Brand.green : tone == .err ? Brand.coral : Brand.violet
        return HStack(alignment: .top, spacing: Space.m) {
            Image(systemName: tone == .ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: 18)).foregroundStyle(color)
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(title).font(.gmfBody.weight(.semibold))
                Text(text).font(.gmfCallout).foregroundStyle(Brand.text.opacity(0.8)).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(Space.l)
        .background(RoundedRectangle(cornerRadius: Metric.cardRadius).fill(color.opacity(tone == .warn ? 0.18 : 0.12)))
    }

    private func macRow<T: View>(_ name: String, @ViewBuilder trailing: () -> T) -> some View {
        HStack {
            Text(name).font(.gmfCallout)
            Spacer()
            trailing()
        }
        .padding(.horizontal, Space.m).frame(minHeight: Metric.large)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Brand.line))
    }

    private var buy: some View {
        HStack {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text("€99").font(.gmfTitle)
                Text("once · all updates · 2 Macs · 14-day refund").font(.gmfCallout).foregroundStyle(Brand.muted)
            }
            Spacer()
            Button("Buy a license") {}.buttonStyle(.gmf).disabled(true).help("Checkout opens here once the shop is live.")
        }
        .card()
    }
}

/// The panel with its own key state, for Settings.
struct LicenseSettingsPane: View {
    @State private var key = ""
    var body: some View { LicensePanel(key: $key) }
}
