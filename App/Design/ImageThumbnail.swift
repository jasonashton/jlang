import ImageIO
import JlangReader
import SwiftUI
import UIKit

enum ImageThumbnail {
    static func decode(fromFile url: URL, maxPixelSize: Int = 360) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return thumbnail(from: source, maxPixelSize: maxPixelSize)
    }

    static func decode(from data: Data, maxPixelSize: Int = 360) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return thumbnail(from: source, maxPixelSize: maxPixelSize)
    }

    private static func thumbnail(from source: CGImageSource, maxPixelSize: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceCreateThumbnailWithTransform: true
        ] as CFDictionary)
    }
}

struct BookCover: View {
    let url: URL?
    let width: CGFloat
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4)
                .fill(Paper.background)
            Image(systemName: "book.closed")
                .font(.system(size: width * 0.30, weight: .light))
                .foregroundStyle(Paper.accent)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            }
        }
        .frame(width: width, height: width * 1.42)
        .clipShape(.rect(cornerRadius: 4))
        .overlay {
            if image == nil {
                RoundedRectangle(cornerRadius: 4).strokeBorder(Paper.rule, lineWidth: 0.5)
            }
        }
        .accessibilityHidden(true)
        .task(id: url) {
            guard let url else {
                image = nil
                return
            }
            let thumbnail = await runDetached(priority: .utility) {
                ImageThumbnail.decode(fromFile: url)
            }
            if !Task.isCancelled { image = thumbnail.map { UIImage(cgImage: $0) } }
        }
    }
}

struct RemoteBookCover: View {
    let url: URL?
    let width: CGFloat
    @State private var thumbnail: UIImage?

    private static let thumbnails: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.countLimit = 80
        return cache
    }()

    var body: some View {
        Group {
            if let thumbnail {
                Image(uiImage: thumbnail).resizable().scaledToFit()
            } else {
                Image(systemName: "book.closed")
                    .font(.system(size: width * 0.3))
                    .foregroundStyle(Paper.accent)
            }
        }
        .frame(width: width, height: width * 1.42)
        .background(Paper.background)
        .clipShape(.rect(cornerRadius: 4))
        .accessibilityHidden(true)
        .task(id: url) {
            thumbnail = nil
            guard let url else { return }
            if let cached = Self.thumbnails.object(forKey: url as NSURL) {
                thumbnail = cached
                return
            }
            guard let (data, response) = try? await URLSession.shared.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return }
            let image = await runDetached(priority: .utility) {
                ImageThumbnail.decode(from: data)
            }
            guard !Task.isCancelled, let image else { return }
            let loaded = UIImage(cgImage: image)
            Self.thumbnails.setObject(loaded, forKey: url as NSURL)
            thumbnail = loaded
        }
    }
}
