import UIKit

/// Prepares picked photos for sending: downscales large images so a full-res
/// photo doesn't get shipped over the WebSocket as multi-MB base64.
enum ImagePayload {
    private static let maxDimension: CGFloat = 1600
    private static let jpegQuality: CGFloat = 0.7

    /// Returns downscaled JPEG bytes and the file extension, or nil if the data
    /// isn't a decodable image.
    static func downscaled(_ data: Data) -> (data: Data, ext: String)? {
        guard let image = UIImage(data: data) else { return nil }
        let scaled = resize(image, maxDimension: maxDimension)
        guard let jpeg = scaled.jpegData(compressionQuality: jpegQuality) else { return nil }
        return (jpeg, "jpg")
    }

    private static func resize(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let size = image.size
        let longest = max(size.width, size.height)
        guard longest > maxDimension else { return image }
        let scale = maxDimension / longest
        let target = CGSize(width: size.width * scale, height: size.height * scale)
        let renderer = UIGraphicsImageRenderer(size: target)
        return renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
    }
}
