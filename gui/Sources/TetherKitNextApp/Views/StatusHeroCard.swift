import SwiftUI
import TetherKitNextIPC
import TetherKitNextUIModel

/// The main status card: the visual and operational focus of the entire UI.
///
/// Answers three questions at a glance: is it connected, to which device, and for how long.
/// All other details go into the cards below; users spend most of their time looking only at this block.
struct StatusHeroCard: View {
    @Bindable var model: AppModel

    private var accent: Color { Design.accent(for: model.status.runState) }

    var body: some View {
        // The hero is status chrome, not content: it floats on Liquid Glass
        // tinted with the connection state. Connect/Disconnect is here as the
        // obvious primary action; the other pages have it in the toolbar.
        HStack(alignment: .center, spacing: Design.Spacing.large) {
            StatusRing(status: model.status, accent: accent)

            VStack(alignment: .leading, spacing: Design.Spacing.small) {
                headline
                subline
                sessionTime
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            ConnectButton(model: model)
                .controlSize(.large)
        }
        .padding(Design.Spacing.large)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(cornerRadius: Design.Radius.hero,
                      tint: model.status.runState == .idle ? nil : accent)
    }

    private var headline: some View {
        HStack(spacing: Design.Spacing.small) {
            Text(model.statusLabel)
                .font(.system(.title2, design: .rounded).weight(.semibold))

            if model.status.paused {
                StatusBadge(text: L(.transferPaused), color: .orange)
            }
        }
    }

    @ViewBuilder
    private var subline: some View {
        if let failure = model.lastFailure, model.status.runState != .running, !model.status.runState.isTransitional {
            FailureBanner(failure: failure, style: .leading) { model.dismissFailure() }
        } else if !model.status.deviceDescription.isEmpty {
            Text(deviceSummary)
                .font(.callout)
                .foregroundStyle(.secondary)
        } else if let device = model.selectedDevice {
            Text(L(.pendingDevice, device.displayName))
                .font(.callout)
                .foregroundStyle(.secondary)
        } else {
            Text(L(.noRNDISDeviceDetected))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var deviceSummary: String {
        var parts: [String] = []
        if !model.status.vendorDescription.isEmpty {
            parts.append(model.status.vendorDescription)
        }
        parts.append(model.status.deviceDescription)
        if model.status.mtu > 0 {
            parts.append("MTU \(model.status.mtu)")
        }
        if model.status.linkSpeedMbps > 0 {
            parts.append("\(model.status.linkSpeedMbps) Mbps")
        }
        return parts.joined(separator: " · ")
    }

    /// Session time only: the interface and its addresses are in the network card right below.
    @ViewBuilder
    private var sessionTime: some View {
        if model.status.runState == .running, let duration = model.connectedDuration {
            Label(Format.duration(duration), systemImage: "clock")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}

/// The status ring.
///
/// While running the outer ring rotates slowly and the inner ring breathes. This is the only animation in the
/// UI and expresses "it is alive and working". All other states are static, to avoid spending attention on
/// animation that carries no information. With Reduce Motion nothing moves: the arc and the colors still tell
/// the states apart.
private struct StatusRing: View {
    let status: SessionStatus
    let accent: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rotation: Double = 0
    @State private var breathing = false

    private var isActive: Bool { status.runState == .running && status.linkUp }
    private var isWorking: Bool { status.runState.isTransitional }

    var body: some View {
        ZStack {
            Circle()
                .fill(accent.opacity(0.12))
                .frame(width: 64, height: 64)
                .scaleEffect(breathing && isActive ? 1.08 : 1.0)

            Circle()
                .stroke(accent.opacity(0.25), lineWidth: 3)
                .frame(width: 64, height: 64)

            // The transitional state uses a rotating arc to mean "in progress, progress unknown".
            Circle()
                .trim(from: 0, to: isWorking ? 0.25 : (isActive ? 1.0 : 0.0))
                .stroke(accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .frame(width: 64, height: 64)
                .rotationEffect(.degrees(isWorking ? rotation : -90))

            Image(systemName: Design.statusSymbol(for: status))
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(accent)
                .symbolRenderingMode(.hierarchical)
        }
        .frame(width: 72, height: 72)
        .onAppear { restartAnimations() }
        .onChange(of: status.runState) { _, _ in restartAnimations() }
        .onChange(of: status.linkUp) { _, _ in restartAnimations() }
        .onChange(of: reduceMotion) { _, _ in restartAnimations() }
    }

    private func restartAnimations() {
        if isWorking, !reduceMotion {
            withAnimation(.linear(duration: 1.1).repeatForever(autoreverses: false)) {
                rotation = 360
            }
        } else {
            rotation = 0
        }
        if isActive, !reduceMotion {
            withAnimation(.easeInOut(duration: 1.8).repeatForever(autoreverses: true)) { breathing = true }
        } else {
            withAnimation(.easeOut(duration: 0.2)) { breathing = false }
        }
    }
}
