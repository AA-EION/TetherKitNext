import SwiftUI
import TetherKitNextCore
import TetherKitNextIPC

/// Connectivity method configuration: DHCP or static IP.
///
/// The "currently in effect" column is separate because it shows the state read back from the system, not the
/// value we applied, and the two may differ. The typical case is DNS in static mode: IPConfiguration
/// publishes DNS only in DHCP mode, so we can only add a key on a best-effort basis, and whether the system
/// adopts it depends on IPMonitor. Showing the real state beats promising a result that may not hold.
///
/// The height of this card decides whether the left column fits on one screen (the tallest state is "static
/// form + currently in effect" both expanded), so input cells and readback values are arranged in two columns
/// and long explanations go into hover tooltips.
struct NetworkCard: View {
    @Bindable var model: AppModel

    /// Before a session there is no interface to apply to, but the settings stay editable: they are saved as they
    /// change and applied automatically on connect, so only Apply/Clear wait for it.
    private var interfaceReady: Bool { !model.status.systemInterface.isEmpty }

    private var canAddDNS: Bool {
        // The upper limit matches the C ABI's TK_DNS_MAX; extra entries would be dropped, so do not let them be added.
        model.networkConfiguration.dnsServers.count < 4
    }

    /// The hover explanation of static DNS. It is "when you need to care" information and does not deserve a
    /// permanent row. A computed property rather than `static let`, which is evaluated once and would not update
    /// after a language switch.
    private static var dnsHint: String { L(.dnsEffectivenessTooltip) }

    var body: some View {
        Card(title: L(.ipModeLabel), systemImage: "network", accessory: AnyView(interfaceBadge)) {
            VStack(alignment: .leading, spacing: Design.Spacing.small) {
                modePicker

                switch model.networkConfiguration.mode {
                case .dhcp:
                    dhcpExplanation
                case .manual:
                    manualForm
                case .none:
                    EmptyView()
                }

                defaultRouteToggle
                actionRow
                if model.hasPendingNetworkChanges {
                    Label {
                        Text(L(.networkPendingChanges))
                    } icon: {
                        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                    }
                    .font(.callout)
                }

                if interfaceReady {
                    Divider()
                    EffectiveStateView(state: model.networkState,
                                       interface: model.status.systemInterface)
                }
            }
        }
    }

    @ViewBuilder
    private var interfaceBadge: some View {
        if interfaceReady {
            StatusBadge(text: model.status.systemInterface, color: .accentColor)
        }
    }

    private var modePicker: some View {
        Picker(L(.ipModeLabel), selection: $model.networkConfiguration.mode) {
            // "Do not configure" is not in the picker: it is an action (revoke), not a connectivity method, and mixing
            // them would suggest that choosing it already takes effect.
            Text(IPMode.dhcp.displayName).tag(IPMode.dhcp)
            Text(IPMode.manual.displayName).tag(IPMode.manual)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private var dhcpExplanation: some View {
        VStack(alignment: .leading, spacing: Design.Spacing.tight) {
            Label(L(.dhcpHelp), systemImage: "wand.and.stars")
                .font(.callout)
            Text(L(.dhcpTooltip))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The static form. The four address cells are arranged in a two-column grid: IPv4 is short, so half-column
    /// width is enough and the height is halved.
    private var manualForm: some View {
        Grid(alignment: .leading,
             horizontalSpacing: Design.Spacing.medium,
             verticalSpacing: Design.Spacing.small) {
            GridRow {
                AddressField(label: L(.ipAddress),
                             placeholder: "192.168.42.100",
                             text: $model.networkConfiguration.address,
                             isValid: NetworkValidator.isValidIPv4(model.networkConfiguration.address))
                AddressField(label: L(.netmask),
                             placeholder: "255.255.255.0",
                             text: $model.networkConfiguration.netmask,
                             isValid: NetworkValidator.isValidNetmask(model.networkConfiguration.netmask))
            }
            GridRow {
                AddressField(label: L(.router),
                             placeholder: L(.routerOptional),
                             text: $model.networkConfiguration.router,
                             isValid: model.networkConfiguration.router.isEmpty
                                 || NetworkValidator.isValidIPv4(model.networkConfiguration.router))
                if model.networkConfiguration.dnsServers.isEmpty {
                    emptyDNSCell
                } else {
                    dnsField(at: 0)
                }
            }
            // DNS entries from the 2nd on each occupy the right cell of a row, with the left cell empty, aligned with
            // the DNS above.
            ForEach(Array(model.networkConfiguration.dnsServers.indices.dropFirst()),
                    id: \.self) { index in
                GridRow {
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    dnsField(at: index)
                }
            }
        }
    }

    /// One DNS entry: input cell + delete, and the last one also carries an "Add".
    private func dnsField(at index: Int) -> some View {
        // Bounds-checked binding: after a row is removed SwiftUI can still evaluate the old row's binding once before
        // rebuilding, and a plain array subscript would trap.
        let text = Binding<String>(
            get: {
                let servers = model.networkConfiguration.dnsServers
                return servers.indices.contains(index) ? servers[index] : ""
            },
            set: { newValue in
                if model.networkConfiguration.dnsServers.indices.contains(index) {
                    model.networkConfiguration.dnsServers[index] = newValue
                }
            })
        return HStack(spacing: Design.Spacing.tight) {
            AddressField(label: index == 0 ? "DNS" : "",
                         placeholder: "1.1.1.1",
                         text: text,
                         isValid: text.wrappedValue.isEmpty
                             || NetworkValidator.isValidIPv4(text.wrappedValue))

            Button {
                if model.networkConfiguration.dnsServers.indices.contains(index) {
                    model.networkConfiguration.dnsServers.remove(at: index)
                }
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .help(L(.deleteThisEntry))

            if index == model.networkConfiguration.dnsServers.count - 1, canAddDNS {
                Button {
                    model.networkConfiguration.dnsServers.append("")
                } label: {
                    Image(systemName: "plus.circle")
                }
                .buttonStyle(.borderless)
                .help(L(.addDNSServer))
            }
        }
        .help(Self.dnsHint)
    }

    /// The "Add" that holds the cell when there is no DNS entry at all.
    private var emptyDNSCell: some View {
        HStack(spacing: Design.Spacing.tight) {
            Text("DNS")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: AddressField.labelWidth, alignment: .leading)
            Button {
                model.networkConfiguration.dnsServers.append("")
            } label: {
                Label(L(.add), systemImage: "plus.circle")
            }
            .buttonStyle(.borderless)
            .font(.callout)
            Spacer(minLength: 0)
        }
        .help(Self.dnsHint)
    }

    private var defaultRouteToggle: some View {
        Toggle(isOn: $model.networkConfiguration.setDefaultRoute) {
            VStack(alignment: .leading, spacing: 1) {
                Text(L(.setDefaultRoute))
                Text(L(.setDefaultRouteHelp))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .help(L(.setDefaultRouteTooltip))
    }

    private var actionRow: some View {
        HStack(spacing: Design.Spacing.small) {
            Button {
                Task { await model.applyNetworkConfiguration() }
            } label: {
                HStack(spacing: Design.Spacing.tight) {
                    if model.isBusy {
                        ProgressView().controlSize(.small)
                    }
                    Text(L(.apply))
                }
                .frame(minWidth: 56)
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.isBusy || !interfaceReady)

            Button(L(.clearConfiguration)) {
                Task { await model.clearNetworkConfiguration() }
            }
            .disabled(model.isBusy || !interfaceReady || !model.networkState.hasAddress)
            .help(L(.clearConfigurationTooltip))

            if !interfaceReady, model.networkConfiguration.mode != .none {
                Text(L(.connectBeforeConfiguring))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer()
        }
    }
}

/// A compact address input box with immediate validation feedback: the label on the left, and the validation
/// icon overlaid on the inner side of the input box (every bit of width is precious in a two-column layout).
///
/// Validation runs while typing rather than at submit: a wrongly entered address is the most common mistake,
/// and an error reported only after clicking "Apply" would make the user guess which cell is wrong.
private struct AddressField: View {
    /// Label column width. The readback area's labels use it too, so the two blocks share one vertical alignment line.
    static let labelWidth: CGFloat = 56

    let label: String
    let placeholder: String
    @Binding var text: String
    let isValid: Bool

    var body: some View {
        HStack(spacing: Design.Spacing.tight) {
            Text(label)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: Self.labelWidth, alignment: .leading)

            TextField(placeholder, text: $text)
                .textFieldStyle(.roundedBorder)
                .font(.system(.callout, design: .monospaced))
                .overlay(alignment: .trailing) {
                    // Empty input is not marked red: not finished filling in does not count as wrong.
                    if !text.isEmpty {
                        Image(systemName: isValid ? "checkmark.circle.fill"
                                                  : "exclamationmark.circle.fill")
                            .foregroundStyle(isValid ? Color.green : Color.orange)
                            .font(.caption)
                            .padding(.trailing, 4)
                            .allowsHitTesting(false)
                    }
                }
        }
    }
}

/// The real in-effect state read back from the system.
private struct EffectiveStateView: View {
    let state: NetworkState
    let interface: String

    var body: some View {
        VStack(alignment: .leading, spacing: Design.Spacing.tight) {
            HStack(spacing: Design.Spacing.small) {
                Text(L(.currentlyEffective))
                    .font(.subheadline.weight(.medium))
                if !state.method.isEmpty {
                    StatusBadge(text: state.method, color: .accentColor)
                }
                if !state.serviceState.isEmpty {
                    StatusBadge(text: state.serviceState,
                                color: state.serviceState == "BOUND" ? .green : .orange)
                }
                if state.isPrimaryDefaultRoute {
                    StatusBadge(text: L(.primaryDefaultRoute), color: .green)
                }
            }

            if state.hasAddress {
                // Two columns of four cells rather than four rows: this is a pure display area, so compactness comes
                // first.
                // Values that do not fit (multiple DNS) are truncated in the middle, and hovering shows the whole
                // value, which can also be selected and copied.
                Grid(alignment: .leading,
                     horizontalSpacing: Design.Spacing.medium,
                     verticalSpacing: Design.Spacing.tight) {
                    // Four columns (label, value, label, value) so the labels size to
                    // their text ("Subnet mask" must not wrap) and the values still align.
                    GridRow {
                        readbackLabel(L(.ipAddress))
                        readbackValue(state.address)
                        readbackLabel(L(.netmask))
                        readbackValue(state.netmask)
                    }
                    GridRow {
                        readbackLabel(L(.router))
                        readbackValue(state.router)
                        readbackLabel("DNS")
                        readbackValue(state.dnsServers.isEmpty
                                      ? L(.notEffective)
                                      : state.dnsServers.joined(separator: L(.listSeparator)))
                    }
                }
            } else {
                Text(L(.noAddressYet, interface))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func readbackLabel(_ label: String) -> some View {
        Text(label)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }

    private func readbackValue(_ value: String) -> some View {
        Text(value.isEmpty ? "—" : value)
            .font(.system(.caption, design: .monospaced))
            .textSelection(.enabled)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(value)
    }
}
