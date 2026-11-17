import PencilKit
import SwiftUI
import UIKit

/// Saved ink drawn as a plain image for scroll mode.
///
/// A `PKCanvasView` carries a drawing, a gesture recogniser and a tiled layer
/// for every card it is mounted on. That is the right cost for the one page
/// being written on, and the wrong cost for the thirty cards being scrolled
/// past. In scroll mode the ink is static, so it is rendered once into a
/// cached image; the real canvas is mounted only when a tool is picked.
struct PageInkPreview: View {
    let page: SubmissionPage
    let logicalSize: CGSize

    @State private var image: UIImage?

    private var key: String {
        "\(page.id.uuidString)-\(page.pkDrawingData?.hashValue ?? 0)"
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: logicalSize.width, height: logicalSize.height)
            } else {
                Color.clear
            }
        }
        .allowsHitTesting(false)
        .task(id: key) { await load() }
    }

    private func load() async {
        guard let data = page.pkDrawingData, !data.isEmpty else {
            image = nil
            return
        }
        image = await InkImageCache.shared.image(
            pageID: page.id,
            logicalSize: logicalSize,
            data: data
        )
    }
}

/// One rendered ink image per (page, drawing) pair. Ink changes are rare
/// outside a stroke, so a small cache covers the visible cards several times
/// over without pinning a full class in memory.
@MainActor
final class InkImageCache {
    static let shared = InkImageCache()

    private let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]

    func image(pageID: UUID, logicalSize: CGSize, data: Data) async -> UIImage? {
        let key = "\(pageID.uuidString)-\(data.hashValue)"
        if let cached = cache.object(forKey: key as NSString) { return cached }
        if let task = inFlight[key] { return await task.value }

        let task = Task.detached(priority: .utility) { () -> UIImage? in
            guard let drawing = try? PKDrawing(data: data) else { return nil }
            // Half resolution is plenty under a scaled-down page, and keeps
            // the cache cheap enough for a whole class.
            return drawing.image(
                from: CGRect(origin: .zero, size: logicalSize),
                scale: 0.5
            )
        }
        inFlight[key] = task
        let image = await task.value
        inFlight[key] = nil
        if let image {
            let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
            cache.setObject(image, forKey: key as NSString, cost: cost)
        }
        return image
    }
}
