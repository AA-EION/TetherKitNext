import SwiftUI
import TetherKitNextIPC
import TetherKitNextUIModel

/// The small "support development" card at the bottom of the overview. When it shows, and for how long, is
/// decided by `SupportPrompt`; this view only draws it. It sits below everything that matters for the
/// connection, uses the quiet content surface rather than a colored banner, and the ✕ is always there.
struct SupportCard: View {
    var model: AppModel

    var body: some View {
        if model.supportAppearance != .hidden {
            HStack(alignment: .center, spacing: Design.Spacing.medium) {
                Image(systemName: "heart.fill")
                    .font(.title2)
                    .foregroundStyle(.pink)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: Design.Spacing.small)

                Button {
                    model.openDonationPage(fromCard: true)
                } label: {
                    Label(L(.donateViaPayPal), systemImage: "heart")
                }
                .buttonStyle(.bordered)
                .tint(.pink)
            }
            .padding(Design.Spacing.section)
            .padding(.trailing, Design.Spacing.small)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentSurface()
            .overlay(alignment: .topTrailing) {
                SupportDismissButton { model.dismissSupportPrompt() }
                    .padding(Design.Spacing.tight)
            }
            .accessibilityElement(children: .contain)
            .transition(.opacity)
        }
    }

    private var title: String {
        if case .afterUpdate(let version) = model.supportAppearance {
            return L(.supportUpdatedTitle, version)
        }
        return L(.supportTitle)
    }

    private var message: String {
        if case .afterUpdate = model.supportAppearance { return L(.supportUpdatedBody) }
        return L(.supportBody)
    }
}

/// The simple layout's version: one line, shown only after a feature update.
struct SupportFooter: View {
    var model: AppModel

    var body: some View {
        if case .afterUpdate(let version) = model.supportAppearance {
            HStack(spacing: Design.Spacing.tight) {
                Button {
                    model.openDonationPage(fromCard: true)
                } label: {
                    Label(L(.supportFooter, version), systemImage: "heart.fill")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.link)
                .tint(.pink)
                SupportDismissButton { model.dismissSupportPrompt() }
            }
            .font(.footnote)
            .transition(.opacity)
        }
    }
}

private struct SupportDismissButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(L(.supportHide))
        .accessibilityLabel(L(.supportHide))
    }
}
