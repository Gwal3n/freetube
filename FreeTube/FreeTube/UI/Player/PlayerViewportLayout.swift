import CoreGraphics
import UIKit

/// Stateless viewport geometry for the expanded player.
enum PlayerViewportLayout {
    static func compactSurfaceHeight(
        width: CGFloat,
        presentationSize: CGSize
    ) -> CGFloat {
        guard width > 0 else { return 0 }
        let sixteenByNine = width * 9 / 16
        guard presentationSize.width > 0, presentationSize.height > 0 else {
            return sixteenByNine
        }
        let naturalHeight = width * presentationSize.height / presentationSize.width
        guard naturalHeight < sixteenByNine else { return sixteenByNine }
        return max(naturalHeight, width * 9 / 21)
    }

    static func timelineBottomPadding(
        availableSize: CGSize,
        isLandscape: Bool
    ) -> CGFloat {
        // 28pt keeps the timeline clear of the home indicator.
        if isLandscape { return 28 }
        let aspectHeight = availableSize.width * 9 / 16
        if availableSize.height < aspectHeight - 1 { return 8 }
        return max(8, aspectHeight - availableSize.height + 16)
    }

    /// Landscape chrome sits inside the fitted picture; portrait uses the whole surface.
    static func controlFrame(
        surfaceSize: CGSize,
        isLandscape: Bool,
        hasChapterSidebar: Bool,
        presentationSize: CGSize,
        safeAreaInsets: UIEdgeInsets
    ) -> CGRect {
        let full = CGRect(origin: .zero, size: surfaceSize)
        guard isLandscape, surfaceSize.width > 0, surfaceSize.height > 0 else { return full }

        let safeMinX = min(surfaceSize.width, safeAreaInsets.left)
        let safeMaxX = max(
            safeMinX,
            surfaceSize.width - (hasChapterSidebar ? 0 : safeAreaInsets.right)
        )
        let safeWidth = safeMaxX - safeMinX
        let isTallVideo = presentationSize.width > 0
            && presentationSize.height > 0
            && presentationSize.height > presentationSize.width
        guard !isTallVideo else {
            return CGRect(x: safeMinX, y: 0, width: safeWidth, height: surfaceSize.height)
        }

        let aspect = presentationSize.width > 0 && presentationSize.height > 0
            ? presentationSize.width / presentationSize.height
            : 16 / 9
        let fittedWidth = min(safeWidth, surfaceSize.height * aspect)
        let fittedHeight = min(surfaceSize.height, fittedWidth / aspect)
        return CGRect(
            x: safeMinX + (safeWidth - fittedWidth) / 2,
            y: (surfaceSize.height - fittedHeight) / 2,
            width: fittedWidth,
            height: fittedHeight
        )
    }

    /// Follows the video's aspect; very tall videos shrink to fit.
    static func floatingWindowSize(
        baseWidth: CGFloat,
        presentationSize: CGSize,
        maximumHeight: CGFloat
    ) -> CGSize {
        let aspect = presentationSize.width > 0 && presentationSize.height > 0
            ? presentationSize.width / presentationSize.height
            : 16 / 9
        let height = min(baseWidth / aspect, max(1, maximumHeight))
        return CGSize(width: height * aspect, height: height)
    }

    /// Uses display-correct dimensions for tall media, bounded below the viewport.
    static func expandedSurfaceHeight(
        width: CGFloat,
        viewportHeight: CGFloat,
        isLandscape: Bool,
        presentationSize: CGSize
    ) -> CGFloat {
        guard width > 0 else { return 0 }
        let compactHeight = compactSurfaceHeight(
            width: width,
            presentationSize: presentationSize
        )
        guard !isLandscape,
              presentationSize.width > 0,
              presentationSize.height > 0 else { return compactHeight }
        let naturalHeight = width * presentationSize.height / presentationSize.width
        return min(max(naturalHeight, compactHeight), viewportHeight * 0.72)
    }

    /// Tracks the thumb without letting the preview slide over the end labels.
    static func storyboardPreviewX(
        time: TimeInterval,
        duration: TimeInterval,
        surfaceWidth: CGFloat,
        previewWidth: CGFloat = 116,
        edgeClearance: CGFloat = 8
    ) -> CGFloat {
        guard duration.isFinite, duration > 0, time.isFinite, surfaceWidth > 0 else {
            return surfaceWidth / 2
        }
        let fraction = min(max(time / duration, 0), 1)
        let trackX = 12 + (surfaceWidth - 24) * CGFloat(fraction)
        let minimumCenterX = previewWidth / 2 + edgeClearance
        guard surfaceWidth >= minimumCenterX * 2 else { return surfaceWidth / 2 }
        return min(max(trackX, minimumCenterX), surfaceWidth - minimumCenterX)
    }
}
