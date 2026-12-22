import AppKit
import SwiftUI
import TetherKitNextIPC
import TetherKitNextUIModel

/// The resident label in the menu bar: status icon + real-time rate.
///
/// The rate text is shown only while a session is running: "0K" when idle is just noise, and the icon already
/// makes the state clear. Digits are monospaced so a changing rate does not push the other menu bar items around.
struct MenuBarLabel: View {
    var model: AppModel
    @AppStorage(PreferenceKey.menuBarShowsSpeed) private var showsSpeed = true

    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: Design.statusSymbol(for: model.status))
            if model.status.runState == .running, showsSpeed {
                // Fully monospaced + fixed-width RateFormat: the status item keeps one width whatever the rate.
                Text(speedText)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
            }
        }
    }

    private var speedText: String {
        "↓\(Format.compactBitrate(model.throughput.receiveBitsPerSecond))"
            + " ↑\(Format.compactBitrate(model.throughput.transmitBitsPerSecond))"
    }
}

/// The small panel shown after clicking the menu bar item.
///
/// Content is what you need to know at a glance: status, rate, interface and address, plus two actions (open
/// the main window, quit). Configuration, charts and logs stay in the main window; the panel is not a second UI.
struct MenuBarPanel: View {
    var model: AppModel
    @Environment(\.dismiss) private var dismiss

    private var status: SessionStatus { model.status }

    var body: some View {
        VStack(alignment: .leading, spacing: Design.Spacing.small) {
            header

            if status.runState == .running {
                runningDetails
            } else if let failure = model.lastFailure, !status.runState.isTransitional {
                FailureBanner(failure: failure, style: .menuBar) { model.dismissFailure() }
            } else {
                idleHint
            }

            Divider()
            ConnectButton(model: model)
                .controlSize(.large)
                .frame(maxWidth: .infinity)
            actions
        }
        .padding(Design.Spacing.medium)
        .frame(width: 280)
        // Same reason as the main window: messages come from a global table that SwiftUI cannot observe, so an
        // explicit identity forces a rebuild. The panel would catch up on the next poll anyway, but when the user
        // changes the language from the panel they are looking at it, and a lag would read as "did not take effect".
        .id(model.languageRevision)
        // While the panel is open the app polls at the foreground pace (PollingPolicy).
        .onAppear { model.menuPanelDidAppear() }
        .onDisappear { model.menuPanelDidDisappear() }
    }

    private var header: some View {
        HStack(spacing: Design.Spacing.tight) {
            Circle()
                .fill(Design.accent(for: status.runState))
                .frame(width: 8, height: 8)
            Text(model.statusLabel)
                .font(.headline)
            Spacer()
            if let duration = model.connectedDuration {
                Text(Format.duration(duration))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var runningDetails: some View {
        speedRow(symbol: "arrow.down", caption: L(.downstreamShort),
                 bitsPerSecond: model.throughput.receiveBitsPerSecond, tint: .blue)
        speedRow(symbol: "arrow.up", caption: L(.upstreamShort),
                 bitsPerSecond: model.throughput.transmitBitsPerSecond, tint: .purple)

        if !status.systemInterface.isEmpty {
            Text("\(status.systemInterface) · "
                 + (model.networkState.hasAddress ? model.networkState.address
                                                  : L(.noIPConfigured)))
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
        }
    }

    private var idleHint: some View {
        Text(model.devices.isEmpty
             ? L(.menuBarNoDevice)
             : L(.menuBarReady, (model.selectedDevice ?? model.devices.first)?.displayName ?? ""))
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: Design.Spacing.tight) {
            HStack {
                Button(L(.openMainWindow)) {
                    dismiss()
                    MainWindowController.shared?.present()
                }
                .secondaryActionButtonStyle()
                .controlSize(.small)

                Spacer()

                // In menu-bar-only mode this panel is the sole entry point, so the language switch must be reachable
                // here
                // too; otherwise a user who cannot read the UI would first have to know to go to the App menu, which is
                // visible only when the window is open.
                languageMenu

                Button(L(.quit)) {
                    NSApp.terminate(nil)
                }
                .controlSize(.small)
            }

            if status.runState == .running {
                // The session belongs to the helper, and quitting the app does not affect it. Say so, or users would
                // think "quit = disconnect" and not dare to click.
                Text(L(.quitTooltip))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The language switch. Options are written as native-language names and are not translated; see LanguageMenu.
    private var languageMenu: some View {
        Menu {
            LanguagePicker(model: model)
                .pickerStyle(.inline)
                .labelsHidden()
        } label: {
            Image(systemName: "globe")
                .frame(minWidth: 24, minHeight: 24)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L(.languageLabel))
        .accessibilityLabel(L(.languageMenuTitle))
    }

    private func speedRow(symbol: String, caption: String, bitsPerSecond: Double,
                          tint: Color) -> some View {
        HStack(spacing: Design.Spacing.small) {
            Image(systemName: symbol)
                .font(.caption)
                .foregroundStyle(tint)
                .frame(width: 14)
            Text(caption)
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            Text(Format.bitrate(bitsPerSecond))
                .font(.callout.monospacedDigit())
                .foregroundStyle(tint)
        }
    }
}
