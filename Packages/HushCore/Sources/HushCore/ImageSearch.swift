import Foundation

// The page menu's Search Google for Image opens Google's search by image in a tab, the way Chrome's does.
public enum ImageSearch {
    // A query item keeps an image address's & and = as they are, which would cut the address short, so all but the unreserved characters are encoded.
    private static let kept = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

    public static func url(for image: URL) -> URL? {
        guard let value = image.absoluteString.addingPercentEncoding(withAllowedCharacters: kept) else { return nil }
        return URL(string: "https://lens.google.com/uploadbyurl?url=\(value)")
    }
}
