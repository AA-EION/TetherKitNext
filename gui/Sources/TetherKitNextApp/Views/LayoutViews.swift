import SwiftUI
import TetherKitNextIPC
import TetherKitNextUIModel

/// A miniature drawing of a layout, used wherever the user picks one (the
/// chooser after setup, the announcement for updated installs, Settings).
///
/// Drawn with shapes rather than screenshots: it follows light/dark mode and
/// the accent color, needs no per-language images, and cannot go stale when a
/// card changes.
struct LayoutPreview: View {
    let style: InterfaceStyle

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.background)
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(.quaternary)
            switch style {
            case .simple: simple
            case .full: full
            }
        }
        .aspectRatio(1.35, contentMode: .fit)
        .accessibilityHidden(true)
    }

    private var simple: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height)
            VStack(spacing: 0) {
                VStack(spacing: side * 0.05) {
                    Capsule().fill(.quaternary)
                        .frame(width: side * 0.42, height: side * 0.07)
                    ZStack {
                        Circle().fill(Design.connectedGradient)
                        Image(systemName: "power")
                            .font(.system(size: side * 0.13, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    .frame(width: side * 0.34, height: side * 0.34)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // The status panel along the bottom.
                VStack(spacing: side * 0.04) {
                    Capsule().fill(.white.opacity(0.85)).frame(width: side * 0.32, height: side * 0.05)
                    Capsule().fill(.white.opacity(0.45)).frame(width: side * 0.5, height: side * 0.04)
                }
                .frame(maxWidth: .infinity)
                .frame(height: geometry.size.height * 0.3)
                .background(Design.connectedGreen,
                            in: UnevenRoundedRectangle(topLeadingRadius: 8, topTrailingRadius: 8))
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(alignment: .topTrailing) {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: side * 0.08))
                    .foregroundStyle(.tertiary)
                    .padding(side * 0.06)
            }
        }
    }

    private var full: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            HStack(spacing: width * 0.03) {
                // Sidebar
                VStack(alignment: .leading, spacing: height * 0.05) {
                    ForEach(0..<5, id: \.self) { index in
                        Capsule().fill(index == 0 ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary))
                            .frame(height: height * 0.05)
                    }
                    Spacer()
                }
                .padding(width * 0.03)
                .frame(width: width * 0.24)
                .background(.quinary)
                // Cards
                VStack(spacing: height * 0.04) {
                    HStack(spacing: width * 0.03) {
                        card
                        card
                    }
                    ZStack(alignment: .bottomLeading) {
                        card
                        Path { path in
                            let w = width * 0.62, h = height * 0.22
                            path.move(to: CGPoint(x: 0, y: h))
                            for step in 1...8 {
                                let x = w * CGFloat(step) / 8
                                let y = h * (0.35 + 0.5 * abs(sin(CGFloat(step) * 1.3)))
                                path.addLine(to: CGPoint(x: x, y: y))
                            }
                        }
                        .stroke(Color.accentColor, lineWidth: 1.5)
                        .padding(width * 0.03)
                    }
                    card
                }
                .padding(.vertical, height * 0.06)
                .padding(.trailing, width * 0.04)
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    private var card: some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous).fill(.quaternary.opacity(0.7))
    }
}

/// Two selectable cards, one per layout.
struct LayoutChoiceCards: View {
    let selection: InterfaceStyle?
    let onSelect: (InterfaceStyle) -> Void
    var compact = false

    var body: some View {
        HStack(alignment: .top, spacing: Design.Spacing.medium) {
            ForEach(InterfaceStyle.allCases, id: \.self) { style in
                Button { onSelect(style) } label: { card(style) }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(selection == style ? [.isSelected] : [])
            }
        }
    }

    private func card(_ style: InterfaceStyle) -> some View {
        let selected = selection == style
        return VStack(alignment: .leading, spacing: Design.Spacing.small) {
            LayoutPreview(style: style)
            HStack(spacing: Design.Spacing.tight) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                Text(style.displayName).font(.headline)
            }
            if !compact {
                Text(style.summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(Design.Spacing.small)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Design.Radius.card, style: .continuous)
            .fill(selected ? AnyShapeStyle(.tint.opacity(0.12)) : AnyShapeStyle(.quinary)))
        .overlay(RoundedRectangle(cornerRadius: Design.Radius.card, style: .continuous)
            .strokeBorder(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.clear), lineWidth: 2))
        .contentShape(RoundedRectangle(cornerRadius: Design.Radius.card))
    }
}

extension InterfaceStyle {
    var displayName: String {
        switch self {
        case .simple: return L(.layoutSimpleName)
        case .full: return L(.layoutFullName)
        }
    }

    var summary: String {
        switch self {
        case .simple: return L(.layoutSimpleDescription)
        case .full: return L(.layoutFullDescription)
        }
    }
}

/// Shown once, right after the setup assistant: the new user picks a layout
/// (simple preselected) before seeing the main window.
struct LayoutChooserView: View {
    var model: AppModel
    @State private var selection: InterfaceStyle = .simple

    var body: some View {
        ScrollView {
            VStack(spacing: Design.Spacing.large) {
                VStack(spacing: Design.Spacing.small) {
                    Text(L(.layoutChooserTitle))
                        .font(.system(.largeTitle, design: .rounded).weight(.semibold))
                    Text(L(.layoutChooserSubtitle))
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)

                LayoutChoiceCards(selection: selection) { selection = $0 }
                    .frame(maxWidth: 620)

                Button {
                    model.setInterfaceStyle(selection)
                } label: {
                    Text(L(.layoutContinue)).frame(minWidth: 140)
                }
                .primaryActionButtonStyle()
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
            }
            .padding(Design.Spacing.large)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

/// One-time announcement for installs updated from a version without layouts.
/// They keep the detailed view; this only shows the new one and how to switch.
struct LayoutAnnouncementSheet: View {
    var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: Design.Spacing.medium) {
            Label(L(.layoutAnnouncementTitle), systemImage: "sparkles")
                .font(.title2.weight(.semibold))
            Text(L(.layoutAnnouncementBody))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            // Choosing a card acts at once: Simple switches, Detailed keeps the
            // current layout and closes the announcement.
            LayoutChoiceCards(selection: model.interfaceStyle, onSelect: { style in
                switch style {
                case .simple: model.setInterfaceStyle(.simple)
                case .full: model.dismissInterfaceStyleAnnouncement()
                }
            }, compact: true)
            HStack {
                Spacer()
                Button(L(.dismiss)) { model.dismissInterfaceStyleAnnouncement() }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Button(L(.layoutTrySimple)) { model.setInterfaceStyle(.simple) }
                    .keyboardShortcut(.defaultAction)
                    .primaryActionButtonStyle()
            }
        }
        .padding(Design.Spacing.large)
        .frame(width: 520)
    }
}
