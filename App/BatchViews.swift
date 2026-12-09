import SwiftUI

/// "How many": 1, 3, 5 or 10 posts for the next request.
struct CountChips: View {
    @Binding var count: Int
    var label = "How many"

    var body: some View {
        HStack(spacing: Space.xs) {
            Text(label).font(.gmfCaption).foregroundStyle(Brand.muted).fixedSize()
            ForEach(BatchRun.counts, id: \.self) { n in
                Button { count = n } label: {
                    Text("\(n)").font(.gmfCallout.weight(count == n ? .semibold : .regular)).monospacedDigit()
                        .frame(minWidth: 26).frame(height: Metric.regular - 4)
                        .foregroundStyle(count == n ? Brand.onGreen : Brand.text)
                        .background(Capsule().fill(count == n ? Brand.green : Brand.win))
                        .overlay(Capsule().stroke(Brand.line))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(n) post\(n == 1 ? "" : "s")")
                .accessibilityAddTraits(count == n ? .isSelected : [])
            }
        }
    }
}

/// Sidebar pill while a batch is being made: progress, and a button to cancel the rest.
struct BatchPill: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let text = model.batchProgress {
            HStack(spacing: Space.s) {
                ProgressView().controlSize(.small)
                Text(text).font(.gmfCallout.weight(.medium)).lineLimit(1).monospacedDigit()
                Spacer(minLength: 0)
                Button { model.cancelRun() } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                        .frame(width: 20, height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Cancel the rest")
                .accessibilityLabel("Cancel")
            }
            .padding(.horizontal, Space.m).frame(height: Metric.regular + 4)
            .background(Capsule().fill(Brand.green.opacity(0.14)))
            .overlay(Capsule().stroke(Brand.green.opacity(0.4)))
            .onTapGesture { model.screen = .ask }
            .accessibilityElement(children: .combine)
        } else if let line = model.batchSummary {
            Text(line).font(.gmfCaption).foregroundStyle(Brand.muted).lineLimit(3)
                .padding(.horizontal, Space.m)
        }
    }
}
