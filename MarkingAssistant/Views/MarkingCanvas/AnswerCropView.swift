import SwiftUI
import UIKit

/// One student's answer to one question, cut out of their page.
///
/// The page is drawn at full card width and clipped to the band, so every
/// coordinate inside (the mark's anchor, the ink's offsets, the drag
/// translation) stays in ordinary page space — nothing is rescaled, and the
/// handwriting appears at roughly the size it was written. Zooming the feed
/// redraws the band wider and lets the card pan horizontally, so the answer
/// and its ink magnify together without touching the rest of the feed.
struct AnswerCropView: View {
    let page: SubmissionPage
    let band: CropBand
    let results: [QuestionResult]
    let flashMarkID: UUID?
    let flashToken: Int
    @ObservedObject var controller: CanvasToolController
    var zoom: CGFloat = 1
    let onInkChanged: () -> Void
    let onMarkGesture: (MarkGestureClassifier.Verdict, CGPoint) -> Void
    let onWrittenMark: (Double, CGPoint) -> Void
    let onStateChange: () -> Void
    let onRequestDecision: (QuestionResult, CGRect) -> Void
    let onDragCommit: () -> Void

    @State private var dragStarts: [UUID: CGPoint] = [:]

    private var pageAspect: CGFloat {
        page.height / max(page.width, 1)
    }

    private var aspect: CGFloat {
        max(CGFloat(band.height) * pageAspect * max(zoom, 1), 0.02)
    }

    var body: some View {
        GeometryReader { geo in
            let viewportWidth = geo.size.width
            let contentWidth = viewportWidth * max(zoom, 1)
            let pageHeight = contentWidth * pageAspect
            let cropHeight = max(CGFloat(band.height) * pageHeight, 1)

            Group {
                if zoom > 1.001 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        content(width: contentWidth, pageHeight: pageHeight, cropHeight: cropHeight)
                    }
                } else {
                    content(width: contentWidth, pageHeight: pageHeight, cropHeight: cropHeight)
                }
            }
            .frame(width: viewportWidth, height: cropHeight)
        }
        .aspectRatio(1 / aspect, contentMode: .fit)
    }

    private func content(width: CGFloat, pageHeight: CGFloat, cropHeight: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            CropImageView(page: page, band: band, width: width)
                .frame(width: width, height: cropHeight)
                .clipped()

            inkLayer(width: width, pageHeight: pageHeight)

            ForEach(results, id: \.id) { result in
                AISuggestionBadgeView(
                    result: result,
                    pageWidth: width,
                    pageHeight: pageHeight,
                    onStateChange: onStateChange,
                    cropTop: band.top,
                    visibleHeight: cropHeight,
                    externalDecision: true,
                    onRequestDecision: { frame in onRequestDecision(result, frame) },
                    onDragMark: { translation in
                        move(result, by: translation, pageWidth: width, pageHeight: pageHeight)
                    },
                    onDragEnded: {
                        dragStarts[result.id] = nil
                        onDragCommit()
                    },
                    identifierSuffix: "-\(page.submission?.studentName ?? "")"
                )
            }

            if let flashMarkID,
               let target = results.first(where: { $0.id == flashMarkID }) {
                MarkFlashRing(token: flashToken, diameter: 92)
                    .position(
                        x: CGFloat(target.anchorX) * width,
                        y: (CGFloat(target.anchorY) - CGFloat(band.top)) * pageHeight
                    )
            }
        }
        .frame(width: width, height: cropHeight, alignment: .topLeading)
        .clipped()
    }

    /// Ink belongs to the page, not to the crop: the canvas is the whole
    /// page's canvas, slid up so the band is what shows. A tick drawn here
    /// lands in exactly the same coordinates as on the Full Paper screen (and
    /// in the exported PDF). In scroll mode a rendered image stands in for
    /// the live canvas.
    @ViewBuilder
    private func inkLayer(width: CGFloat, pageHeight: CGFloat) -> some View {
        let logical = CGSize(width: page.width, height: page.height)
        let scale = width / max(page.width, 1)
        if !controller.isPanMode && !controller.isBookmarkToolActive {
            CanvasPageView(
                page: page,
                controller: controller,
                onDrawingChanged: { data in
                    page.pkDrawingData = data
                    onInkChanged()
                },
                onMarkGesture: { verdict, normalized, _ in
                    onMarkGesture(verdict, normalized)
                },
                onWrittenMark: { value, normalized, _ in
                    onWrittenMark(value, normalized)
                },
                fingerDrawing: false
            )
            .frame(width: logical.width, height: logical.height)
            .scaleEffect(scale, anchor: .topLeading)
            .offset(y: -CGFloat(band.top) * pageHeight)
        } else {
            PageInkPreview(page: page, logicalSize: logical)
                .frame(width: logical.width, height: logical.height)
                .scaleEffect(scale, anchor: .topLeading)
                .offset(y: -CGFloat(band.top) * pageHeight)
        }
    }

    /// Marks move inside their own crop: the band is what the teacher can see,
    /// so dragging one out of it would hide it.
    private func move(
        _ result: QuestionResult,
        by translation: CGSize,
        pageWidth: CGFloat,
        pageHeight: CGFloat
    ) {
        if dragStarts[result.id] == nil {
            dragStarts[result.id] = CGPoint(x: result.anchorX, y: result.anchorY)
        }
        guard let start = dragStarts[result.id] else { return }
        let dx = translation.width / max(pageWidth, 1)
        let dy = translation.height / max(pageHeight, 1)
        result.anchorX = min(max(start.x + Double(dx), 0.03), 0.97)
        result.anchorY = min(
            max(start.y + Double(dy), band.top + 0.004),
            band.bottom - 0.004
        )
    }
}

/// The band's pixels: the soft stored-JPEG cut first, the rendered crop when
/// it arrives. Cards therefore never show an empty hole while a class loads.
private struct CropImageView: View {
    let page: SubmissionPage
    let band: CropBand
    let width: CGFloat

    @State private var image: UIImage?

    private var key: String {
        "\(page.id.uuidString)-\(Int(band.top * 1000))-\(Int(band.bottom * 1000))-\(Int(width))"
    }

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            } else {
                Rectangle()
                    .fill(MAColor.surfaceContainer)
                    .overlay {
                        ProgressView().controlSize(.small)
                    }
            }
        }
        .clipped()
        .onAppear(perform: loadQuick)
        .task(id: key) { await loadRendered() }
    }

    private func loadQuick() {
        guard image == nil else { return }
        image = CropImageCache.shared.quickImage(for: page, band: band)
    }

    private func loadRendered() async {
        loadQuick()
        let rendered = await CropImageCache.shared.image(for: page, band: band, width: width)
        guard !Task.isCancelled, let rendered, rendered.size.width >= (image?.size.width ?? 0) else { return }
        withAnimation(.easeOut(duration: 0.18)) {
            image = rendered
        }
    }
}
