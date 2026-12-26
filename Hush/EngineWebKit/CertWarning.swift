import CryptoKit
import Foundation
import HushCore
import Security

// The certificates a profile's pages take past the Mac's own check: the ones the user proceeded on, and a test instance's own.
@MainActor
final class CertTrust {
    // A test server's certificate is made for its run, so a test instance trusts the public keys its launch names.
    static var testKeys: Set<String> = []
    private var proceeded: [String: Set<Data>] = [:]

    static func site(_ host: String, _ port: Int) -> String { "\(host.lowercased()):\(port == 0 ? 443 : port)" }

    static func site(of url: URL?) -> String? {
        guard let url, url.scheme == "https", let host = url.host() else { return nil }
        return site(host, url.port ?? 443)
    }

    static func leaf(of trust: SecTrust) -> SecCertificate? {
        (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first
    }

    static func print(of leaf: SecCertificate) -> Data {
        Data(SHA256.hash(data: SecCertificateCopyData(leaf) as Data))
    }

    func accepts(_ trust: SecTrust, at site: String) -> Bool {
        // The Mac checks the whole chain before it hands out the leaf, which once held the main thread for 554 ms, so a site with nothing to match skips that.
        guard proceeded[site] != nil || !Self.testKeys.isEmpty, let leaf = Self.leaf(of: trust) else { return false }
        if proceeded[site]?.contains(Self.print(of: leaf)) == true { return true }
        guard !Self.testKeys.isEmpty, let key = Self.keyHash(leaf) else { return false }
        return Self.testKeys.contains(key)
    }

    func proceeded(at url: URL?) -> Bool {
        Self.site(of: url).map { proceeded[$0] != nil } ?? false
    }

    func proceed(at site: String, with print: Data) {
        proceeded[site, default: []].insert(print)
    }

    // Chromium's switch names a key by the SHA-256 of its SubjectPublicKeyInfo, and the Mac hands out an RSA key without that wrapper.
    private static func keyHash(_ leaf: SecCertificate) -> String? {
        guard let key = SecCertificateCopyKey(leaf), let attributes = SecKeyCopyAttributes(key) as? [CFString: Any],
              attributes[kSecAttrKeyType] as? String == kSecAttrKeyTypeRSA as String,
              let raw = SecKeyCopyExternalRepresentation(key, nil) as Data? else { return nil }
        let rsa: [UInt8] = [0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01, 0x05, 0x00]
        let info = der(0x30, der(0x30, rsa) + der(0x03, [0] + raw))
        return Data(SHA256.hash(data: Data(info))).base64EncodedString()
    }

    private static func der(_ tag: UInt8, _ body: [UInt8]) -> [UInt8] {
        var length = [UInt8]()
        var left = body.count
        while left > 0 {
            length.insert(UInt8(left & 0xff), at: 0)
            left >>= 8
        }
        return [tag] + (body.count < 128 ? [UInt8(body.count)] : [0x80 | UInt8(length.count)] + length) + body
    }
}

// Hush's page for a certificate the Mac doesn't trust. Its element ids are the ones on Chromium's warning page.
enum CertWarning {
    static let scheme = "hush-warning"

    static func isCertificate(_ error: NSError) -> Bool {
        error.domain == NSURLErrorDomain && codes.contains(error.code)
    }

    private static let codes = [NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateUntrusted,
                                NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid]

    // Hush's page for a failed load takes the same look, so both read as one browser's pages.
    static let style = """
    :root { color-scheme: light dark; --text: #1d1d1f; --dim: #5f6368; --line: rgba(0, 0, 0, 0.16); --accent: #1a73e8; --on: white; }
    @media (prefers-color-scheme: dark) {
      :root { --text: #f5f5f7; --dim: #a1a1a6; --line: rgba(255, 255, 255, 0.2); --accent: #8ab4f8; --on: #202124; }
    }
    body { margin: 0; font: 15px/1.6 -apple-system, system-ui, sans-serif; color: var(--dim); background: Canvas; }
    main { max-width: 600px; margin: 14vh auto 0; padding: 0 24px 48px; }
    h1 { margin: 0 0 16px; font-size: 24px; font-weight: 500; line-height: 1.25; color: var(--text); }
    p { margin: 0 0 12px; }
    b { font-weight: 600; color: var(--text); }
    .row { display: flex; justify-content: space-between; margin-top: 36px; }
    button { font: inherit; font-weight: 500; padding: 7px 16px; border-radius: 8px; border: 1px solid var(--line); background: none; color: var(--accent); }
    #primary-button, #reload-button { border-color: var(--accent); background: var(--accent); color: var(--on); }
    #details { margin-top: 32px; }
    a { color: var(--dim); }
    """

    static func html(host: String, code: Int, proceeds: Bool) -> String {
        let name = HTML.escape(host)
        let why = switch code {
        case NSURLErrorServerCertificateHasBadDate: "its security certificate has expired, or your Mac's clock is wrong"
        case NSURLErrorServerCertificateNotYetValid: "its security certificate is not valid yet, or your Mac's clock is wrong"
        default: "your Mac does not trust its security certificate"
        }
        let proceed = proceeds ? "<p><a id=\"proceed-link\" href=\"\(scheme):proceed\">Proceed to \(name) (unsafe)</a></p>" : ""
        return """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width">
        <title>Privacy error</title>
        <style>
        \(style)
        </style>
        </head>
        <body>
        <main>
        <h1>Your connection is not private</h1>
        <p>Attackers might be trying to steal your information from <b>\(name)</b>, for example passwords, messages or credit cards.</p>
        <div class="row">
        <button id="details-button">Advanced</button>
        <button id="primary-button">Back to safety</button>
        </div>
        <div id="details" hidden>
        <p>This server could not prove that it is <b>\(name)</b>: \(why). This may be caused by a misconfiguration or by an attacker intercepting your connection.</p>
        \(proceed)
        </div>
        </main>
        <script>
        document.getElementById("primary-button").onclick = () => { location.href = "\(scheme):back"; };
        document.getElementById("details-button").onclick = event => {
          const details = document.getElementById("details");
          details.hidden = !details.hidden;
          event.target.textContent = details.hidden ? "Advanced" : "Hide advanced";
        };
        </script>
        </body>
        </html>
        """
    }
}
