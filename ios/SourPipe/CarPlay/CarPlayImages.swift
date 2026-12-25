import CarPlay
import UIKit

/// Square pictures for the car's lists, cut from the videos' wide thumbnails.
@MainActor
final class CarPlayImages {
    private let cache = NSCache<NSURL, UIImage>()
    private var loading: [URL: Task<UIImage?, Never>] = [:]
    private let traits: UITraitCollection

    init(traits: UITraitCollection) {
        self.traits = traits
        cache.countLimit = 200
    }

    func cached(_ url: URL) -> UIImage? { cache.object(forKey: url as NSURL) }

    func image(_ url: URL) async -> UIImage? {
        if let known = cached(url) { return known }
        if let task = loading[url] { return await task.value }
        let side = CPListItem.maximumImageSize.width
        let scale = max(traits.displayScale, 1)
        let task = Task.detached(priority: .utility) { () -> UIImage? in
            var request = URLRequest(url: url)
            // A picture seen once is still there without a network.
            request.cachePolicy = .returnCacheDataElseLoad
            guard let (data, _) = try? await URLSession.shared.data(for: request),
                  let image = UIImage(data: data) else { return nil }
            return Self.square(image, side: side, scale: scale)
        }
        loading[url] = task
        let image = await task.value
        loading[url] = nil
        if let image { cache.setObject(image, forKey: url as NSURL) }
        return image
    }

    static func symbol(_ name: String) -> UIImage? {
        UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 22))
    }

    private nonisolated static func square(_ image: UIImage, side: CGFloat, scale: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        let size = CGSize(width: side, height: side)
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            let ratio = max(side / image.size.width, side / image.size.height)
            let drawn = CGSize(width: image.size.width * ratio, height: image.size.height * ratio)
            image.draw(in: CGRect(x: (side - drawn.width) / 2, y: (side - drawn.height) / 2,
                                  width: drawn.width, height: drawn.height))
        }
    }
}
