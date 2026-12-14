import SwiftUI
import TetherKitNextIPC
import TetherKitNextUIModel

/// The simple layout: a device chip, one round power button, a status line
/// with live speed, and a gear for settings.
///
/// What it leaves to the detailed view: charts, logs, MTU/MAC, the static-IP form, "route all traffic",
/// interface names and the advanced tools. What it must still handle, because otherwise the simple view
/// would be a dead end:
///   * several devices (the chip becomes a picker),
///   * failures (plain-language headline + Dismiss),
///   * local devices without DHCP (one-click session-only address, or a way
///     to the detailed view when no address can be suggested),
///   * auto-connect holding back because the Mac is already online,
///   * a pending app update or background-component restart (dot on the gear),
///   * after a feature update, a one-line, dismissible support link (`SupportFooter`).
struct SimpleView: View {
    @Bindable var model: AppModel
    let requestHelperUpdate: () -> Void
    @State private var showingSettings = false

    static let windowSize = CGSize(width: 380, height: 460)

    private var runState: RunState { model.status.runState }
    private var isRunning: Bool { runState == .running }

    var body: some View {
        VStack(spacing: Design.Spacing.large) {
            // Equal springs center the group; the minimum keeps clear of the
            // transparent title bar and the gear.
            Spacer(minLength: 28)
            deviceChip
            PowerButton(model: model)
            statusBlock
            Spacer(minLength: 28)
        }
        .padding(.horizontal, Design.Spacing.large)
        .padding(.bottom, Design.Spacing.large)
        .frame(width: Self.windowSize.width, height: Self.windowSize.height)
        .overlay(alignment: .topTrailing) { gearButton }
        .overlay(alignment: .bottom) {
            // Below the centered group's minimum spacing, so it never covers the status; a failure banner is
            // taller, so the line waits until it is dismissed.
            if model.lastFailure == nil {
                SupportFooter(model: model)
                    .padding(.bottom, Design.Spacing.small)
            }
        }
        .animation(.smooth(duration: 0.25), value: model.supportAppearance)
        .sheet(isPresented: $showingSettings) {
            SimpleSettingsSheet(model: model, requestHelperUpdate: requestHelperUpdate)
        }
        .onChange(of: model.statusLabel) { _, label in
            // VoiceOver users hear connect/disconnect/failure without moving focus.
            AccessibilityNotification.Announcement(label).post()
        }
    }

    // MARK: Device

    @ViewBuilder
    private var deviceChip: some View {
        VStack(spacing: Design.Spacing.tight) {
            if isRunning || runState.isTransitional {
                chip(icon: "iphone", title: connectedDeviceName,
                     detail: isRunning ? L(.simpleDeviceConnected) : nil, tint: .green)
            } else if model.devices.isEmpty {
                chip(icon: "iphone.slash", title: L(.simpleNoDevice), detail: nil, tint: nil)
                Text(L(.simpleNoDeviceHint))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            } else if model.devices.count == 1, let device = model.devices.first {
                chip(icon: "iphone", title: device.displayName,
                     detail: L(.simpleDeviceReady), tint: .accentColor)
            } else {
                devicePicker
            }
        }
    }

    /// Same name as the "ready" chip shows (`DeviceDescriptor.displayName`).
    /// The session's own description is only the model ("Pixel 8"), so it is
    /// a fallback, with the vendor put back in front.
    private var connectedDeviceName: String {
        if let name = model.selectedDevice?.displayName, !name.isEmpty { return name }
        let combined = [model.status.vendorDescription, model.status.deviceDescription]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return combined.isEmpty ? L(.simpleDeviceConnected) : combined
    }

    private func chip(icon: String, title: String, detail: String?, tint: Color?) -> some View {
        HStack(spacing: Design.Spacing.tight) {
            Image(systemName: icon)
            Text(title).fontWeight(.medium).lineLimit(1)
            if let detail {
                Text("·").foregroundStyle(.tertiary)
                Text(detail).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .font(.callout)
        .padding(.horizontal, Design.Spacing.medium)
        .padding(.vertical, Design.Spacing.tight)
        .glassCapsule(tint: tint)
        .accessibilityElement(children: .combine)
    }

    /// Several devices: the same chip as for one device (name · ready), plus a
    /// small menu button to switch. A menu's own label shows only plain text on
    /// macOS, so the chip is not put inside the menu.
    private var devicePicker: some View {
        HStack(spacing: Design.Spacing.tight) {
            chip(icon: "iphone",
                 title: model.selectedDevice?.displayName ?? L(.simpleChooseDevice),
                 detail: L(.simpleDeviceReady), tint: .accentColor)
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

    @ViewBuilder
    private var statusBlock: some View {
        VStack(spacing: Design.Spacing.small) {
            if let failure = model.lastFailure, !isRunning, !runState.isTransitional {
                FailureBanner(failure: failure, style: .centered) { model.dismissFailure() }
            } else {
                HStack(spacing: Design.Spacing.tight) {
                    Circle()
                        .fill(Design.accent(for: runState))
                        .frame(width: 9, height: 9)
                    Text(model.statusLabel).font(.headline)
                }
                .accessibilityElement(children: .combine)

                if isRunning {
                    HStack(spacing: Design.Spacing.medium) {
                        Label(Format.bitrate(model.throughput.receiveBitsPerSecond),
                              systemImage: "arrow.down")
                        Label(Format.bitrate(model.throughput.transmitBitsPerSecond),
                              systemImage: "arrow.up")
                    }
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
                }
            }

            linkHint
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
                    Button(L(.simpleOpenFull)) { model.setInterfaceStyle(.full) }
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
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Settings

    private var needsAttention: Bool {
        model.availableUpdate != nil || model.helperVersionMismatch != nil
    }

    private var gearButton: some View {
        Button { showingSettings = true } label: {
            Image(systemName: "gearshape")
                .font(.title3)
                .frame(minWidth: 28, minHeight: 28)
                .overlay(alignment: .topTrailing) {
                    if needsAttention {
                        Circle().fill(.red).frame(width: 8, height: 8)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(L(.paneSettings))
        .accessibilityLabel(L(.paneSettings))
        .keyboardShortcut(",", modifiers: .command)
        .padding(.top, 8)
        .padding(.trailing, 10)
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
                                      : AnyShapeStyle(.quaternary))
                Circle()
                    .strokeBorder(isWorking ? Color.orange
                                  : isRunning ? Design.connectedGreen.opacity(0.35)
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

/// The gear's sheet: only what a simple-view user needs, plus a way to
/// everything else.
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
                Button(L(.simpleAllSettings)) {
                    dismiss()
                    UserDefaults.standard.set(Pane.settings.rawValue, forKey: PreferenceKey.selectedPane)
                    model.setInterfaceStyle(.full)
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
