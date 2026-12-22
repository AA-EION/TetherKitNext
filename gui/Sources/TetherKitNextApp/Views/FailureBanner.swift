import SwiftUI
import TetherKitNextIPC
import TetherKitNextUIModel

/// The one way a failed session is presented, in the simple view, the status
/// card and the menu bar panel.
///
/// A red symbol marks it as an error; the sentence that says what to do is in
/// the primary text color (red body text is hard to read and reads as alarm,
/// not guidance). The raw message sits behind "Details" (selectable, for bug
/// reports) and Dismiss is always the same bordered button.
struct FailureBanner: View {
    enum Style {
        /// Centered column for the simple view.
        case centered
        /// Leading-aligned, for the detailed status card.
        case leading
        /// Small and without the disclosure (the raw message is a tooltip);
        /// the menu bar panel has little room.
        case menuBar
    }

    let failure: SessionFailure
    var style: Style = .leading
    /// The warning symbol's color; on a colored panel (the simple view's red status panel) the text color.
    var iconTint: Color = .red
    let onDismiss: () -> Void

    @State private var showsDetails = false

    private var alignment: HorizontalAlignment { style == .centered ? .center : .leading }
    private var textAlignment: TextAlignment { style == .centered ? .center : .leading }

    var body: some View {
        VStack(alignment: alignment, spacing: Design.Spacing.tight) {
            HStack(alignment: .firstTextBaseline, spacing: Design.Spacing.tight) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(iconTint)
                    .accessibilityHidden(true)
                Text(failure.cause.headline)
                    .font(style == .menuBar ? .callout : .body)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(textAlignment)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .help(style == .menuBar ? failure.message : "")

            if style != .menuBar {
                DisclosureGroup(L(.detailsLabel), isExpanded: $showsDetails) {
                    ScrollView {
                        Text(failure.message)
                            .font(.caption.monospaced())
                            // On the simple view's colored panel secondary text falls below 4.5:1.
                            .foregroundStyle(style == .centered ? .primary : .secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    // The simple window is fixed-size, so its expanded details stay short and scroll.
                    .frame(maxHeight: style == .centered ? 40 : 80)
                }
                .font(.footnote)
                .frame(maxWidth: style == .centered ? 300 : .infinity)
            }

            Button(L(.dismiss), action: onDismiss)
                .buttonStyle(.bordered)
        }
        .accessibilityElement(children: .contain)
    }
}

extension SessionFailureCause {
    /// What the user should do next, in a sentence.
    var headline: String {
        switch self {
        case .disconnected: return L(.sessionFailureDisconnected)
        case .accessDenied: return L(.sessionFailureAccessDenied)
        case .busy: return L(.sessionFailureBusy)
        case .timedOut: return L(.sessionFailureTimedOut)
        case .other: return L(.sessionFailedTitle)
        }
    }
}
