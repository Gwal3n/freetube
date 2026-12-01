import SwiftUI
import UIKit

import Kingfisher

struct CommentRow: View {
    /// Layout values the comment tree shares so its rails line up with the avatars they belong to.
    static func avatarSize(isReply: Bool) -> CGFloat { isReply ? 20 : 30 }
    static let contentSpacing: CGFloat = 10
    static let replyVerticalPadding: CGFloat = 6
    static let topLevelVerticalPadding: CGFloat = 10
    /// Line height of the author row. The tree uses it to centre the elbow on the handle when
    /// commenter photos are hidden and there is no avatar to aim at.
    static let authorLineHeight: CGFloat = 16

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let comment: Comment
    var isReply = false
    /// Zero when the row sits beside a `CommentTreeGuide` rail so the avatar clears the indent.
    var horizontalPadding: CGFloat = 16
    /// Extra leading space before the row's content. The comment tree uses it to keep the
    /// hidden-photo text clear of the rail column that would otherwise run through it.
    var leadingGutter: CGFloat = 0
    var repliesTitle: String? = nil
    var repliesExpanded = false
    var onToggleReplies: (() -> Void)? = nil
    var onSeek: ((TimeInterval) -> Void)? = nil
    var onOpenAuthor: (() -> Void)? = nil
    @AppStorage("showCommentAuthorPhotos") private var showAuthorPhotos = true
    @State private var isBodyExpanded = false

    private var isLongComment: Bool {
        comment.bodyText.count > 240 || comment.bodyText.filter(\.isNewline).count >= 3
    }

    private var avatarSize: CGFloat { Self.avatarSize(isReply: isReply) }

    var body: some View {
        HStack(alignment: .top, spacing: Self.contentSpacing) {
            if showAuthorPhotos {
                if let onOpenAuthor {
                    Button(action: onOpenAuthor) { authorAvatar }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Open \(comment.authorName)'s channel")
                } else {
                    authorAvatar
                        .accessibilityHidden(true)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    if let onOpenAuthor {
                        Button(action: onOpenAuthor) { authorIdentity }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Open \(comment.authorName)'s channel")
                    } else {
                        authorIdentity
                    }
                    Text(comment.publishedRelative).appFont(.caption2).foregroundStyle(.secondary)
                }
                SelectableCommentText(
                    text: comment.bodyText,
                    maximumNumberOfLines: isLongComment && !isBodyExpanded ? 3 : 0,
                    onSeek: onSeek
                )

                if isLongComment {
                    Button(isBodyExpanded ? "Show less" : "Read more") {
                        withAnimation(reduceMotion ? nil : InterfaceMotion.content) {
                            isBodyExpanded.toggle()
                        }
                    }
                    .appFont(.caption, weight: .medium)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }

                HStack(spacing: 16) {
                    // Tight ~3-digit slot keeps the replies control steady for common counts
                    // without a wide empty gap beside single-digit likes.
                    HStack(spacing: 4) {
                        Image(systemName: "hand.thumbsup")
                        Text(verbatim: Video.compactNumber(comment.likeCount))
                            .monospacedDigit()
                            .frame(minWidth: 22, alignment: .leading)
                    }
                    .appFont(.caption)

                    if let repliesTitle, let onToggleReplies {
                        Button(action: onToggleReplies) {
                            HStack(spacing: 4) {
                                DisclosureChevron(isExpanded: repliesExpanded, font: .caption2.weight(.semibold))
                                Text(repliesTitle)
                            }
                            .appFont(.caption)
                        }
                        .foregroundStyle(.primary)
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
            .padding(.leading, leadingGutter)
        }
        .padding(.horizontal, horizontalPadding)
        // Top-level threads get a consistent gap between them; replies stay tight under their parent.
        .padding(.vertical, isReply ? Self.replyVerticalPadding : Self.topLevelVerticalPadding)
    }

    private var authorIdentity: some View {
        Text(comment.authorName)
            .appFont(.caption, weight: .semibold)
            .contentShape(Rectangle())
    }

    private var authorAvatar: some View {
        ZStack {
            Circle().fill(MediaStyle.placeholderFill)
            Text(comment.authorName.prefix(1).uppercased())
                .font(.system(size: isReply ? 10 : 12, weight: .semibold))
                .foregroundStyle(.secondary)
            if let url = comment.authorThumbnailURL {
                KFImage(url)
                    .thumbnail(size: CGSize(width: avatarSize, height: avatarSize)) {
                        Color.clear
                    }
                    .resizable()
                    .scaledToFill()
                    .frame(width: avatarSize, height: avatarSize)
            }
        }
        .frame(width: avatarSize, height: avatarSize)
        .clipShape(Circle())
    }
}

/// UIKit-backed text is used deliberately here: SwiftUI's `.textSelection` on iPhone presents a
/// whole-value Copy/Share menu, while a non-editable `UITextView` provides the familiar selection
/// handles for choosing an exact sentence. Scrolling remains owned by the surrounding player feed.
private struct SelectableCommentText: UIViewRepresentable {
    @Environment(\.appFontPreset) private var preset
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let text: String
    let maximumNumberOfLines: Int
    let onSeek: ((TimeInterval) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.backgroundColor = .clear
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.adjustsFontForContentSizeCategory = true
        view.dataDetectorTypes = []
        view.linkTextAttributes = [.foregroundColor: UIColor.systemBlue]
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.required, for: .vertical)
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.onSeek = onSeek
        let contentChanged = context.coordinator.lastText != text || context.coordinator.lastPreset != preset
            || context.coordinator.lastDynamicTypeSize != dynamicTypeSize
            || context.coordinator.lastHasSeek != (onSeek != nil)
        let lineLimitChanged = context.coordinator.lastMaximumNumberOfLines != maximumNumberOfLines
        if contentChanged {
            let font = preset.uiFont(style: .subheadline, size: 15)
            let rendered = NSMutableAttributedString(string: text, attributes: [
                .font: font,
                .foregroundColor: UIColor.label
            ])
            if onSeek != nil {
                for match in CommentTimestampLinks.matches(in: text) {
                    guard let url = URL(string: "freetube-seek://\(Int(match.seconds))") else { continue }
                    rendered.addAttributes([
                        .link: url,
                        .foregroundColor: UIColor.systemBlue
                    ], range: match.range)
                }
            }
            view.attributedText = rendered
            context.coordinator.lastText = text
            context.coordinator.lastPreset = preset
            context.coordinator.lastDynamicTypeSize = dynamicTypeSize
            context.coordinator.lastHasSeek = onSeek != nil
        }
        if contentChanged || lineLimitChanged {
            view.textContainer.maximumNumberOfLines = maximumNumberOfLines
            view.textContainer.lineBreakMode = maximumNumberOfLines == 0
                ? .byWordWrapping
                : .byTruncatingTail
            context.coordinator.lastMaximumNumberOfLines = maximumNumberOfLines
            // The player updates during scrolling and minimization. Invalidating unchanged
            // comment text on every update forces avoidable UIKit layout work on each frame.
            view.invalidateIntrinsicContentSize()
        }
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView: UITextView,
        context: Context
    ) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        let measured = uiView.sizeThatFits(
            CGSize(width: width, height: .greatestFiniteMagnitude)
        )
        return CGSize(width: width, height: ceil(measured.height))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var onSeek: ((TimeInterval) -> Void)?
        var lastText: String?
        var lastPreset: AppFontPreset?
        var lastDynamicTypeSize: DynamicTypeSize?
        var lastHasSeek = false
        var lastMaximumNumberOfLines: Int?

        func textView(
            _ textView: UITextView,
            shouldInteractWith url: URL,
            in characterRange: NSRange,
            interaction: UITextItemInteraction
        ) -> Bool {
            guard url.scheme == "freetube-seek",
                  let seconds = TimeInterval(url.host ?? "") else { return true }
            onSeek?(seconds)
            return false
        }
    }
}
