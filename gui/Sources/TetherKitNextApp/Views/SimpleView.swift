import SwiftUI
import TetherKitNextIPC
import TetherKitNextUIModel

/// The simple layout: a device chip, one round power button, a status line
/// with live speed, and a gear for settings.
///
/// What it deliberately leaves to the detailed view: charts, logs, MTU/MAC,
/// the static-IP form, "route all traffic", interface names and the advanced
/// tools. What it must still handle, because otherwise the simple view would
/// be a dead end:
///   * several devices (the chip becomes a picker),
///   * failures (plain-language headline + Dismiss),
///   * local devices without DHCP (one-click session-only address, or a way
///     to the detailed view when no address can be suggested),
///   * auto-connect holding back because the Mac is already online,
///   * a pending app update or background-component restart (dot on the gear).
struct SimpleView: View {
    @Bindable var model: AppModel
    let requestHelperUpdate: () -> Void
    @State private var showingSettings = false

    static let windowSize = CGSize(width: 380, height: 500)

    private var runState: RunState { model.status.runState }
    private var isRunning: Bool { runState == .running }

    var body: some View {
        VStack(spacing: Design.Spacing.large) {
            Spacer(minLength: 28)  // the transparent title bar
            deviceChip
            PowerButton(model: model)
            statusBlock
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Design.Spacing.large)
        .padding(.bottom, Design.Spacing.large)
        .frame(width: Self.windowSize.width, height: Self.windowSize.height)
        .overlay(alignment: .topTrailing) { gearButton }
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

    private var connectedDeviceName: String {
        if !model.status.deviceDescription.isEmpty { return model.status.deviceDescription }
        return model.selectedDevice?.displayName ?? L(.simpleDeviceConnected)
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
                    .padding(6)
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
                VStack(spacing: Design.Spacing.tight) {
                    Text(failure.cause.headline)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(failure.message)
                    Button(L(.dismiss)) { model.dismissFailure() }
                        .controlSize(.small)
                }
                .font(.callout)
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
                Button(L(.simpleUseAddress, suggestion)) {
                    Task { await model.useSessionOnlyAddress(suggestion) }
                }
                .controlSize(.small)
                .disabled(model.isBusy)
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
            .font(.caption)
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
                .padding(6)
                .overlay(alignment: .topTrailing) {
                    if needsAttention {
                        Circle().fill(.red).frame(width: 8, height: 8)
                    }
                }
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

    var body: some View {
        let state = model.status.runState
        let isRunning = state == .running
        let isWorking = state.isTransitional || model.isBusy
        let canStart = !model.devices.isEmpty

        Button {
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
                    .fill(isRunning ? AnyShapeStyle(Color.green.gradient)
                                    : AnyShapeStyle(.quaternary))
                Circle()
                    .strokeBorder(isWorking ? Color.orange
                                  : isRunning ? Color.green.opacity(0.35) : Color.secondary.opacity(0.25),
                                  lineWidth: isWorking ? 4 : 3)
                if isWorking {
                    PulsingRing(diameter: Self.diameter)
                }
                VStack(spacing: 6) {
                    Image(systemName: "power")
                        .font(.system(size: 46, weight: .semibold))
                    Text(L(isRunning ? .disconnect : .connect))
                        .font(.callout.weight(.medium))
                }
                .foregroundStyle(isRunning ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            }
            .frame(width: Self.diameter, height: Self.diameter)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .shadow(color: isRunning ? .green.opacity(0.35) : .clear, radius: 16)
        .opacity(!isRunning && !canStart ? 0.45 : 1)
        .disabled(isWorking || (!isRunning && !canStart))
        .animation(.smooth(duration: 0.3), value: isRunning)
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

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section(L(.settingsLayoutSection)) {
                    LayoutChoiceCards(selection: model.interfaceStyle, onSelect: { style in
                        dismiss()
                        model.setInterfaceStyle(style)
                    }, compact: true)
                }
                Section(L(.settingsGeneralSection)) {
                    Toggle(isOn: $model.autoConnectEnabled) {
                        Text(L(.autoConnectToggle))
                        Text(L(.autoConnectHelp))
                    }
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
