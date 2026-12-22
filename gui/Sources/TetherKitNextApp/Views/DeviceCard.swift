import SwiftUI
import TetherKitNextIPC

/// Device selection and session parameters.
///
/// Once the session is running the whole block is read-only: changing the MTU or switching devices requires
/// reconnecting, and "changeable but ineffective" would be more confusing than disabled.
struct DeviceCard: View {
    @Bindable var model: AppModel
    @State private var showsAdvanced = false

    private var isLocked: Bool {
        model.status.runState == .running || model.status.runState.isTransitional
    }

    var body: some View {
        Card(title: L(.usbDeviceSectionTitle),
             systemImage: "cable.connector",
             accessory: AnyView(refreshButton)) {
            if model.devices.isEmpty {
                emptyState
            } else {
                VStack(alignment: .leading, spacing: Design.Spacing.medium) {
                    devicePicker
                    Divider()
                    DisclosureGroup(L(.deviceAdvancedOptions), isExpanded: $showsAdvanced) {
                        tuningControls
                            .padding(.top, Design.Spacing.small)
                    }
                }
            }
        }
    }

    private var refreshButton: some View {
        Button {
            Task { await model.refreshDevices() }
        } label: {
            Image(systemName: "arrow.clockwise")
        }
        .buttonStyle(.borderless)
        .disabled(isLocked)
        .help(L(isLocked ? .cannotRescanWhileRunning : .rescanUSBDevices))
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label(L(.noDeviceDetected), systemImage: "cable.connector.slash")
        } description: {
            // These three are the common reasons RNDIS cannot connect on macOS, ordered by hit rate.
            VStack(alignment: .leading, spacing: 4) {
                Text(L(.deviceChecklistCable))
                Text(L(.deviceChecklistTethering))
                Text(L(.deviceChecklistUnlocked))
            }
            .font(.callout)
        }
        .frame(maxWidth: .infinity)
    }

    private var devicePicker: some View {
        VStack(alignment: .leading, spacing: Design.Spacing.small) {
            ForEach(model.devices) { device in
                DeviceRow(device: device,
                          isSelected: (model.selectedDevice?.id == device.id),
                          isLocked: isLocked) {
                    model.selectedDeviceID = device.id
                }
            }
        }
    }

    // Behind "Advanced options", with the long explanations in hover tooltips: these two parameters are tuned maybe
    // once a year.
    private var tuningControls: some View {
        VStack(alignment: .leading, spacing: Design.Spacing.small) {
            HStack {
                Text("MTU")
                    .font(.callout)
                    .frame(width: 92, alignment: .leading)
                // Step by 100 rather than 1: the MTU is negotiated with the peer, so byte-by-byte tuning is
                // meaningless, and round numbers like 1500 / 1400 / 2000 are what users really try.
                Stepper(value: $model.requestedMTU, in: 576...2048, step: 100) {
                    Text(L(.mtuBytes, String(model.requestedMTU)))
                        .font(.system(.callout, design: .monospaced))
                }
                .disabled(isLocked)
                Spacer()
            }
            // The upper limit is known only after the environment preflight, so these are two independent messages
            // rather than a concatenation: the half sentence "(this Mac's limit N)" lands in another position in
            // the English sentence.
            Text(model.environment.map { L(.mtuHelpWithLimit, Int($0.fethMaxMTU)) }
                 ?? L(.mtuHelp))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .help(L(.mtuTooltip))

            Toggle(isOn: $model.adoptDeviceMAC) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(L(.adoptDeviceMAC))
                    Text(L(.adoptDeviceMACHelp))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(isLocked)
            .help(L(.adoptDeviceMACTooltip))
            .padding(.top, 2)
        }
    }
}

/// One row in the device list.
private struct DeviceRow: View {
    let device: DeviceDescriptor
    let isSelected: Bool
    let isLocked: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: Design.Spacing.small) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)

                VStack(alignment: .leading, spacing: 1) {
                    Text(device.displayName)
                        .font(.callout)
                        .foregroundStyle(.primary)
                    HStack(spacing: Design.Spacing.tight) {
                        Text(device.summary)
                            .font(.system(.caption, design: .monospaced))
                        if !device.serial.isEmpty {
                            Text("SN \(device.serial)")
                                .font(.system(.caption, design: .monospaced))
                        }
                    }
                    .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)

                if device.usedAndroidQuirk {
                    // Useful for troubleshooting: taking the fallback path means the device's CDC descriptor is not
                    // standard, and if problems arise later this is the first clue to look at.
                    StatusBadge(text: L(.compatibilityMode), color: .orange)
                        .help(L(.compatibilityModeTooltip))
                }
            }
            .padding(Design.Spacing.small)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? Color.accentColor.opacity(0.10) : Color.clear,
                        in: RoundedRectangle(cornerRadius: Design.Radius.control))
            .overlay(
                RoundedRectangle(cornerRadius: Design.Radius.control)
                    .strokeBorder(isSelected ? Color.accentColor.opacity(0.4) : .clear,
                                  lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isLocked)
    }
}
