import Foundation
import SwiftUI
import UniformTypeIdentifiers

enum OPMLService {
    static let maximumFileSize = 8_000_000

    static func feedURLs(from data: Data) throws -> [String] {
        guard data.count <= maximumFileSize else {
            throw AppFailure.message("The OPML file is too large.")
        }

        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse(), reader.rootElement == "opml" else {
            throw parser.parserError ?? AppFailure.message("This is not a valid OPML file.")
        }
        guard !reader.feedURLs.isEmpty else {
            throw AppFailure.message("The OPML file contains no podcast feeds.")
        }
        return reader.feedURLs
    }

    static func export(subscriptions: [(title: String, feedURL: String)]) -> Data {
        let outlines = subscriptions.map { subscription in
            let title = escape(subscription.title)
            let url = escape(subscription.feedURL)
            return #"  <outline text="\#(title)" title="\#(title)" type="rss" xmlUrl="\#(url)"/>"#
        }.joined(separator: "\n")
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <opml version="2.0">
          <head><title>Podcasts subscriptions</title></head>
          <body>
        \(outlines)
          </body>
        </opml>
        """
        return Data(xml.utf8)
    }

    private static func escape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var rootElement: String?
        var feedURLs: [String] = []

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String]) {
            if rootElement == nil {
                rootElement = elementName.lowercased()
            }
            guard elementName.lowercased() == "outline",
                  let url = attributeDict.first(where: { $0.key.lowercased() == "xmlurl" })?.value
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                  !url.isEmpty else { return }
            feedURLs.append(url)
        }
    }
}

struct OPMLDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.opml, .xml] }
    static var contentType: UTType { .opml }

    var data: Data

    init(data: Data = Data()) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw AppFailure.message("The OPML file could not be read.")
        }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private extension UTType {
    static var opml: UTType {
        UTType(filenameExtension: "opml", conformingTo: .xml) ?? .xml
    }
}
