import SwiftUI
import TetherKitNextIPC
import TetherKitNextUIModel

/// The simple layout: a device chip, one round power button, a status line
/// with live speed, and a gear for settings.
///
/// What it leaves to the settings window ("All Settings…", the same pages as the detailed view, without leaving
/// this layout): charts, logs, MTU/MAC, the static-IP form, "route all traffic", interface names and the advanced
/// tools. What it must still handle, because otherwise the simple view would be a dead end:
///   * several devices (the chip becomes a picker),
///   * failures (plain-language headline + Dismiss),
///   * local devices without DHCP (one-click session-only address, or the network settings when no address can
///     be suggested),
///   * auto-connect holding back because the Mac is already online,
///   * a pending app update or background-component restart (dot on the gear),
///   * after an update, a one-line, dismissible support link (`SupportFooter`).
///
/// It should feel alive without costing anything while hidden: the light around the button takes the state's color
/// and, while connected, brightens with the traffic; the window carries a faint wash of the same color; the state
/// sits in a contrasting panel along the bottom (at least a third of the window), which while connected also shows
/// both speeds, the last minute of traffic and the session time. The title bar holds the app name and the gear.
struct SimpleView: View {
    @Bindable var model: AppModel
    let requestHelperUpdate: () -> Void
    @State private var showingSettings = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    /// Content size; the title bar with the gear sits on top of it.
    static let windowSize = CGSize(width: 380, height: 440)

    private var runState: RunState { model.status.runState }
    private var isRunning: Bool { runState == .running }

    var body: some View {
        VStack(spacing: 0) {
            // The device sits right below the title bar; the button is centered in what is left above the panel.
            VStack(spacing: 0) {
                Spacer(minLength: 0).frame(maxHeight: 20)
                deviceChip
                Spacer(minLength: 12)
                PowerButton(model: model)
                    .background { StateGlow(color: mood.color, intensity: mood.intensity) }
                Spacer(minLength: 0)
                // A failure or a running session needs a taller panel, so the support line waits.
                if model.lastFailure == nil, !isRunning {
                    SupportFooter(model: model)
                }
            }
            .padding(.horizontal, Design.Spacing.large)
            .padding(.vertical, Design.Spacing.small)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            statusPanel
        }
        .frame(width: Self.windowSize.width, height: Self.windowSize.height)
        .background {
            // The window takes on a faint wash of the state color, so the state reads from across the room.
            LinearGradient(colors: [mood.color.opacity(0.14), mood.color.opacity(0.02)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.8), value: mood)
        .animation(.smooth(duration: 0.25), value: model.supportAppearance)
        // The window title is the app's name; without one it would keep the last detailed-layout page title.
        .navigationTitle(Text(verbatim: "TetherKitNext"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) { gearButton }
        }
        .sheet(isPresented: $showingSettings) {
            SimpleSettingsSheet(model: model, requestHelperUpdate: requestHelperUpdate)
        }
        .onChange(of: panelTitle) { _, label in
            // VoiceOver users hear connect/disconnect/failure without moving focus.
            AccessibilityNotification.Announcement(label).post()
        }
    }

    // MARK: Mood

    /// The color and strength of the light around the power button. While connected the strength follows the
    /// traffic, so the window visibly breathes with use without running an animation of its own.
    private struct Mood: Equatable {
        var color: Color
        var intensity: Double
    }

    private var mood: Mood {
        let working = runState.isTransitional || model.isStartingSession
        if working { return Mood(color: .orange, intensity: 0.8) }
        if isRunning {
            let total = model.throughput.receiveBitsPerSecond + model.throughput.transmitBitsPerSecond
            // log scale: idle keep-alives give a soft glow, a busy link (hundreds of Mbps) a full one.
            let activity = min(1, log10(1 + total) / 9)
            return Mood(color: Design.connectedGreenLight, intensity: 0.45 + 0.55 * activity)
        }
        if model.lastFailure != nil { return Mood(color: .red, intensity: 0.45) }
        if !model.devices.isEmpty { return Mood(color: .accentColor, intensity: 0.6) }
        return Mood(color: .gray, intensity: 0.3)
    }

    // MARK: Device

    @ViewBuilder
    private var deviceChip: some View {
        VStack(spacing: Design.Spacing.tight) {
            if isRunning || runState.isTransitional {
                chip(title: connectedDeviceName, tint: isRunning ? .green : .orange)
            } else if model.devices.isEmpty {
                plugInIllustration
            } else if model.devices.count == 1, let device = model.devices.first {
                chip(title: device.displayName, tint: .accentColor)
            } else {
                devicePicker
            }
        }
    }

    /// Mac, cable, phone: what to do, drawn instead of a "No device" label. The cable pulses gently (not with
    /// Reduce Motion).
    private var plugInIllustration: some View {
        HStack(spacing: Design.Spacing.small) {
            Image(systemName: "laptopcomputer")
            Image(systemName: "cable.connector.horizontal")
                .foregroundStyle(.tint)
                .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
            Image(systemName: "iphone")
        }
        .font(.system(size: 26, weight: .light))
        .foregroundStyle(.secondary)
        .accessibilityElement()
        .accessibilityLabel(L(.simpleNoDevice))
    }

    /// Same name as the "ready" chip shows (`DeviceDescriptor.displayName`).
    /// The session's own description is only the model ("Pixel 8"), so it is
    /// a fallback, with the vendor put back in front.
    private var connectedDeviceName: String {
        if let name = model.selectedDevice?.displayName, !name.isEmpty { return name }
        let combined = [model.status.vendorDescription, model.status.deviceDescription]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return combined.isEmpty ? L(.usbDeviceSectionTitle) : combined
    }

    /// The device's name only; its state is the status panel's job.
    private func chip(title: String, tint: Color) -> some View {
        HStack(spacing: Design.Spacing.tight) {
            Image(systemName: "iphone")
            Text(title).fontWeight(.medium).lineLimit(1)
        }
        .font(.callout)
        .padding(.horizontal, Design.Spacing.medium)
        .padding(.vertical, Design.Spacing.tight)
        .glassCapsule(tint: tint)
        .accessibilityElement(children: .combine)
    }

    /// Several devices: the same chip as for one device, plus a
    /// small menu button to switch. A menu's own label shows only plain text on
    /// macOS, so the chip is not put inside the menu.
    private var devicePicker: some View {
        HStack(spacing: Design.Spacing.tight) {
            chip(title: model.selectedDevice?.displayName ?? L(.simpleChooseDevice), tint: .accentColor)
            Menu {
                Picker(L(.simpleChooseDevice), selection: $model.selectedDeviceID) {
                    ForEach(model.devices) { device in
                        Text(device.displayName).tag(Optional(device.id))
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.callout.weight(.semibold))
                    .frame(minWidth: 28, minHeight: 28)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L(.simpleChooseDevice))
            .accessibilityLabel(L(.simpleChooseDevice))
        }
    }

    // MARK: Status

    /// The state, in a panel along the bottom (at least a third of the window) filled with a color that
    /// contrasts with the window: a deep shade of the state color, or with no device the inverse of the
    /// window (dark in light mode, light in dark mode). The panel forces the matching color scheme, so its
    /// text and controls stay readable. Text in it uses the primary style only: secondary text drops to about
    /// 3:1 on the deep shades, below the 4.5:1 minimum; size sets the hierarchy instead.
    private var statusPanel: some View {
        let style = panelStyle
        return VStack(spacing: Design.Spacing.small) {
            Spacer(minLength: 0)
            statusBlock
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Design.Spacing.large)
        .padding(.vertical, Design.Spacing.medium)
        .frame(maxWidth: .infinity, minHeight: Self.windowSize.height / 3)
        .fixedSize(horizontal: false, vertical: true)
        .background(style.color,
                    in: UnevenRoundedRectangle(topLeadingRadius: Design.Radius.hero,
                                               topTrailingRadius: Design.Radius.hero, style: .continuous))
        .environment(\.colorScheme, style.scheme)
        .animation(reduceMotion ? nil : .smooth(duration: 0.4), value: style.color)
    }

    private var panelStyle: (color: Color, scheme: ColorScheme) {
        if runState.isTransitional || model.isStartingSession {
            return (Design.panelOrange, .dark)
        }
        if isRunning { return (Design.connectedGreen, .dark) }
        if model.lastFailure != nil { return (Design.panelRed, .dark) }
        if !model.devices.isEmpty { return (Design.panelBlue, .dark) }
        return colorScheme == .dark ? (Color(white: 0.9), .light) : (Color(white: 0.16), .dark)
    }

    @ViewBuilder
    private var statusBlock: some View {
        VStack(spacing: Design.Spacing.small) {
            if let failure = model.lastFailure, !isRunning, !runState.isTransitional {
                FailureBanner(failure: failure, style: .centered, iconTint: .primary) { model.dismissFailure() }
            } else {
                Label(panelTitle, systemImage: Design.statusSymbol(for: model.status))
                    .font(.title3.weight(.semibold))
                    .accessibilityElement(children: .combine)

                if isRunning {
                    // The window is fixed-size: with an address hint below, only the speeds fit.
                    LiveTrafficCard(model: model, compact: showsAddressHint)
                } else if model.devices.isEmpty, !runState.isTransitional {
                    hint(L(.simpleNoDeviceHint))
                } else if isReady, !(model.autoConnectEnabled && model.autoConnectWaiting) {
                    hint(L(.simpleReadyHint))
                }
            }

            linkHint
        }
    }

    /// A device is plugged in and nothing is connected or in progress.
    private var isReady: Bool {
        !model.devices.isEmpty && !isRunning && !runState.isTransitional && !model.isStartingSession
    }

    private var panelTitle: String {
        isReady ? L(.simpleDeviceReady) : model.statusLabel
    }

    private var showsAddressHint: Bool {
        switch model.linkAssessment {
        case .waitingForAddress, .noAddress: return true
        case .notConnected, .notConfigured, .internet, .localLink: return false
        }
    }

    /// One line for the cases the simple view must not leave unexplained.
    @ViewBuilder
    private var linkHint: some View {
        if isRunning {
            switch model.linkAssessment {
            case .waitingForAddress:
                hint(L(.linkWaitingTitle))
            case .noAddress(_, let suggestion?):
                VStack(spacing: Design.Spacing.tight) {
                    hint(L(.simpleNoAddressHint))
                    Button(L(.simpleUseAddress, suggestion)) {
                        Task { await model.useSessionOnlyAddress(suggestion) }
                    }
                    .controlSize(.small)
                    .disabled(model.isBusy)
                }
            case .noAddress(_, nil):
                VStack(spacing: Design.Spacing.tight) {
                    hint(L(.simpleNeedsAddress))
                    Button(L(.simpleOpenNetworkSettings)) {
                        SettingsWindowController.show(model: model, pane: .network)
                    }
                        .controlSize(.small)
                }
            case .notConnected, .notConfigured, .internet, .localLink:
                EmptyView()
            }
        } else if model.autoConnectEnabled, model.autoConnectWaiting {
            hint(L(.autoConnectWaiting))
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Settings

    private var needsAttention: Bool {
        model.availableUpdate != nil || model.helperVersionMismatch != nil
    }

    private var gearButton: some View {
        Button { showingSettings = true } label: {
            // A toolbar item in the title bar, so the content starts right below it.
            Image(systemName: "gearshape")
                .overlay(alignment: .topTrailing) {
                    if needsAttention {
                        Circle().fill(.red).frame(width: 7, height: 7).offset(x: 3, y: -3)
                    }
                }
        }
        .help(L(.paneSettings))
        .accessibilityLabel(L(.paneSettings))
    }
}

/// The big round button. Shape, icon and label change with the state, so it
/// does not rely on color alone.
private struct PowerButton: View {
    var model: AppModel

    private static let diameter: CGFloat = 150

    /// "Connecting…" / "Disconnecting…" while a transition is in flight; nil
    /// otherwise. A start request runs a moment before the session reports
    /// `.starting` (`isStartingSession`); other busy work (restarting the
    /// background component, applying the network setup) keeps the normal label.
    private var workingLabel: L10nKey? {
        switch model.status.runState {
        case .stopping: return .powerDisconnecting
        case .starting: return .powerConnecting
        case .running: return nil
        case .idle, .stopped, .failed: return model.isStartingSession ? .powerConnecting : nil
        }
    }

    var body: some View {
        let state = model.status.runState
        let isRunning = state == .running
        let working = workingLabel
        let isWorking = working != nil
        let canStart = !model.devices.isEmpty
        let label: L10nKey = working ?? (isRunning ? .disconnect : .connect)

        Button {
            // Not `.disabled`: that dims the label, and "Connecting…" must stay readable.
            guard !isWorking, !model.isBusy else { return }
            Task {
                if isRunning {
                    await model.stopSession()
                } else {
                    await model.startSession()
                }
            }
        } label: {
            ZStack {
                Circle()
                    .fill(isWorking ? AnyShapeStyle(Color.orange.opacity(0.12))
                          : isRunning ? AnyShapeStyle(Design.connectedGradient)
                          : canStart ? AnyShapeStyle(Color.accentColor.opacity(0.12))
                                     : AnyShapeStyle(.quaternary))
                Circle()
                    .strokeBorder(isWorking ? Color.orange
                                  : isRunning ? Design.connectedGreen.opacity(0.35)
                                  : canStart ? Color.accentColor.opacity(0.6)
                                             : Color.secondary.opacity(0.25),
                                  lineWidth: isWorking ? 4 : 3)
                if isWorking {
                    PulsingRing(diameter: Self.diameter)
                }
                VStack(spacing: 6) {
                    Image(systemName: "power")
                        .font(.system(size: 46, weight: .semibold))
                    Text(L(label))
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, Design.Spacing.small)
                }
                .foregroundStyle(isRunning && !isWorking ? AnyShapeStyle(.white)
                                                         : AnyShapeStyle(.primary))
            }
            .frame(width: Self.diameter, height: Self.diameter)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .shadow(color: isRunning && !isWorking ? Design.connectedGreen.opacity(0.35) : .clear,
                radius: 16)
        .opacity(!isRunning && !canStart ? 0.45 : 1)
        .disabled(!isRunning && !canStart)
        .animation(.smooth(duration: 0.3), value: isRunning)
        .animation(.smooth(duration: 0.3), value: isWorking)
        .keyboardShortcut(.return, modifiers: .command)
        .help(!isRunning && !canStart ? L(.connectDisabledHint) : "")
        .accessibilityLabel(L(.powerButtonLabel))
        .accessibilityValue(model.statusLabel)
        .accessibilityHint(L(isRunning ? .disconnect : .connect))
    }
}

/// An expanding ring while connecting or disconnecting.
private struct PulsingRing: View {
    let diameter: CGFloat

    var body: some View {
        Circle()
            .stroke(Color.orange, lineWidth: 5)
            .phaseAnimator([false, true]) { ring, expanded in
                ring
                    .scaleEffect(expanded ? 1.16 : 1)
                    .opacity(expanded ? 0 : 1)
            } animation: { expanded in
                expanded ? .easeOut(duration: 1.1) : .linear(duration: 0.01)
            }
            .frame(width: diameter, height: diameter)
    }
}

/// Soft light behind the power button (see `SimpleView.mood`).
private struct StateGlow: View {
    let color: Color
    let intensity: Double

    var body: some View {
        Circle()
            .fill(RadialGradient(colors: [color.opacity(0.42 * intensity), color.opacity(0)],
                                 center: .center, startRadius: 60, endRadius: 165))
            .frame(width: 330, height: 330)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// While connected: both speeds, the last minute of traffic and how long the session has been up.
private struct LiveTrafficCard: View {
    var model: AppModel
    var compact = false

    var body: some View {
        VStack(spacing: Design.Spacing.tight) {
            HStack {
                speed(model.throughput.receiveBitsPerSecond, symbol: "arrow.down", tint: .primary,
                      caption: L(.downstreamShort))
                Spacer(minLength: Design.Spacing.small)
                speed(model.throughput.transmitBitsPerSecond, symbol: "arrow.up", tint: .primary,
                      caption: L(.upstreamShort))
            }
            if !compact {
                TrafficSparkline(samples: model.throughputHistory)
                    .frame(height: 30)
            }
            if !compact, model.connectedDuration != nil {
                // Ticks on its own: between polls nothing else redraws the card.
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Label(Format.duration(model.connectedDuration ?? 0), systemImage: "clock")
                        .font(.caption.monospacedDigit())
                        .accessibilityLabel(L(.statusConnected) + " " + Format.duration(model.connectedDuration ?? 0))
                }
            }
        }
        .padding(.horizontal, Design.Spacing.medium)
        .padding(.vertical, Design.Spacing.small)
        .frame(maxWidth: 300)
    }

    private func speed(_ bitsPerSecond: Double, symbol: String, tint: Color, caption: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.caption.weight(.bold))
                .foregroundStyle(tint)
            Text(Format.bitrate(bitsPerSecond))
                .font(.callout.weight(.medium).monospacedDigit())
                .contentTransition(.numericText())
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(caption + " " + Format.bitrate(bitsPerSecond))
    }
}

/// The last minute of traffic as two small area lines (down in the text color, up dimmer, so they read on the
/// colored status panel), scaled to the busiest sample.
private struct TrafficSparkline: View {
    let samples: [ThroughputSample]

    var body: some View {
        GeometryReader { geometry in
            let down = samples.map(\.receiveBitsPerSecond)
            let up = samples.map(\.transmitBitsPerSecond)
            let peak = max(down.max() ?? 0, up.max() ?? 0, 1)
            ZStack {
                area(down, peak: peak, in: geometry.size, color: .primary)
                area(up, peak: peak, in: geometry.size, color: .primary.opacity(0.5))
            }
        }
        .accessibilityHidden(true)
    }

    private func points(_ values: [Double], peak: Double, in size: CGSize) -> [CGPoint] {
        let step = size.width / CGFloat(max(values.count - 1, 1))
        return values.enumerated().map { index, value in
            CGPoint(x: CGFloat(index) * step, y: size.height * (1 - CGFloat(value / peak)))
        }
    }

    @ViewBuilder
    private func area(_ values: [Double], peak: Double, in size: CGSize, color: Color) -> some View {
        let line = points(values, peak: peak, in: size)
        if let first = line.first, let last = line.last, line.count > 1 {
            Path { path in
                path.move(to: CGPoint(x: first.x, y: size.height))
                line.forEach { path.addLine(to: $0) }
                path.addLine(to: CGPoint(x: last.x, y: size.height))
                path.closeSubpath()
            }
            .fill(LinearGradient(colors: [color.opacity(0.28), color.opacity(0.02)],
                                 startPoint: .top, endPoint: .bottom))
            Path { path in
                path.move(to: first)
                line.dropFirst().forEach { path.addLine(to: $0) }
            }
            .stroke(color.opacity(0.9), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        } else {
            // Before the second sample: a flat baseline instead of an empty box.
            Path { path in
                path.move(to: CGPoint(x: 0, y: size.height))
                path.addLine(to: CGPoint(x: size.width, y: size.height))
            }
            .stroke(color.opacity(0.3), lineWidth: 1)
        }
    }
}

/// The gear's sheet: only what a simple-view user needs, plus "All Settings…", which opens the settings window
/// (every page of the detailed layout, without leaving the simple one).
struct SimpleSettingsSheet: View {
    @Bindable var model: AppModel
    let requestHelperUpdate: () -> Void
    @Environment(\.dismiss) private var dismiss

    /// Switching to the detailed layout also closes the sheet (the window is
    /// about to change size).
    private var layoutBinding: Binding<InterfaceStyle> {
        Binding(
            get: { model.interfaceStyle ?? .simple },
            set: { style in
                guard style != model.interfaceStyle else { return }
                if style == .full { dismiss() }
                model.setInterfaceStyle(style)
            })
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section(L(.settingsLayoutSection)) {
                    Picker(L(.settingsLayoutSection), selection: layoutBinding) {
                        ForEach(InterfaceStyle.allCases, id: \.self) { style in
                            Text(style.displayName).tag(style)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                Section(L(.settingsGeneralSection)) {
                    Toggle(isOn: $model.autoConnectEnabled) {
                        Text(L(.autoConnectToggle))
                        Text(L(.autoConnectHelp))
                    }
                    .help(L(.autoConnectHelpDetail))
                    LanguagePicker(model: model)
                }
                if let mismatch = model.helperVersionMismatch {
                    Section {
                        LabeledContent {
                            Button(L(.updateHelperButton)) {
                                dismiss()
                                requestHelperUpdate()
                            }
                        } label: {
                            Text(L(.helperVersionMismatch, mismatch.installed, mismatch.expected))
                        }
                    }
                }
                Section {
                    Button { model.openDonationPage() } label: {
                        Label(L(.donationTitle), systemImage: "heart")
                    }
                    .buttonStyle(.link)
                }
                Section(L(.settingsUpdatesSection)) {
                    LabeledContent {
                        HStack {
                            if let update = model.availableUpdate {
                                Button(L(.helperUpdateBadge, update.version)) {
                                    Task { await model.checkForUpdates() }
                                }
                                .buttonStyle(.link)
                            }
                            Button(L(.checkNow)) {
                                Task { await model.checkForUpdates() }
                            }
                        }
                    } label: {
                        Text(L(.currentVersion, UpdateChecker.currentVersion ?? "dev"))
                    }
                }
            }
            .formStyle(.grouped)

            HStack {
                // More options, same layout: a settings window with every page of the detailed layout.
                Button(L(.simpleAllSettings)) {
                    dismiss()
                    SettingsWindowController.show(model: model)
                }
                Spacer()
                Button(L(.done)) { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(Design.Spacing.medium)
        }
        .frame(width: 360, height: 520)
    }
}
