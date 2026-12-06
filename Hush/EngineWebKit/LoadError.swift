import Foundation
import HushCore

// Hush's page for a load that failed, which keeps the id of Chromium's reload button.
@MainActor
enum LoadError {
    static let retry = "\(CertWarning.scheme):retry"

    static let noPage = "Hush's own pages are \(ExtensionsPage.address) and \(HushEngine.historyPage)."

    // Trying again can't make a page Hush doesn't serve, so this one has no button.
    static func html(missing url: URL) -> String {
        let address = HTML.escape(url.absoluteString)
        return """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width">
        <title>\(address)</title>
        <style>
        \(CertWarning.style)
        </style>
        </head>
        <body>
        <main>
        <h1>Hush has no page at this address</h1>
        <p><b>\(address)</b></p>
        <p id="cause">\(HTML.escape(noPage))</p>
        </main>
        </body>
        </html>
        """
    }

    static func html(host: String, cause: LoadFailure) -> String {
        let name = HTML.escape(host)
        return """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width">
        <title>\(name)</title>
        <style>
        \(CertWarning.style)
        </style>
        </head>
        <body>
        <main>
        <h1>This page didn't load</h1>
        <p><b>\(name)</b></p>
        <p id="cause">\(cause.sentence)</p>
        <div class="row">
        <button id="reload-button">Try Again</button>
        </div>
        </main>
        <script>
        document.getElementById("reload-button").onclick = () => { location.href = "\(retry)"; };
        </script>
        </body>
        </html>
        """
    }
}
