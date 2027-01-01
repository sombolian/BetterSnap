import AVFoundation

enum MovieFrame {
    /// The movie's first picture, on the main thread.
    static func first(of movie: URL, done: @escaping (CGImage?) -> Void) {
        let maker = AVAssetImageGenerator(asset: AVURLAsset(url: movie))
        maker.appliesPreferredTrackTransform = true
        maker.maximumSize = CGSize(width: 880, height: 600)
        maker.generateCGImageAsynchronously(for: .zero) { image, _, _ in DispatchQueue.main.async { done(image) } }
    }
}
