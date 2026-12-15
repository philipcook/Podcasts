import Foundation

struct FeedEpisode: Sendable {
    var key: String
    var title: String
    var enclosureURL: String
    var artworkURL: String? = nil
    var published: Date
    var duration: Double?
    var fileSize: Int64? = nil
    var notes: String
    var chapterURL: String? = nil
}

struct PodcastFeed: Sendable {
    var url: String
    var title: String
    var publisher: String
    var artworkURL: String?
    var language: String
    var episodes: [FeedEpisode]
    var summary: String = ""
    var validators: [String: String] = [:]
}

struct CatalogPodcast: Decodable, Identifiable, Sendable {
    var collectionId: Int
    var collectionName: String
    var artistName: String?
    var artworkUrl600: String?
    var feedUrl: String?
    var id: Int { collectionId }
}

final class PodcastRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let maximumBytes: Int

    init(maximumBytes: Int) {
        self.maximumBytes = maximumBytes
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(task.countOfBytesReceived < maximumBytes &&
                          FeedService.allowsRedirect(from: task.currentRequest?.url, to: request.url) ? request : nil)
    }
}

enum FeedService {
    static let maximumFeedSize = 32_000_000

    static func isSupportedURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else { return false }
        return true
    }

    static func allowsRedirect(from source: URL?, to destination: URL?) -> Bool {
        guard let source, let destination,
              isSupportedURL(source), isSupportedURL(destination) else { return false }
        return source.scheme?.lowercased() != "https" || destination.scheme?.lowercased() == "https"
    }

    static func canonicalURL(_ input: String) throws -> URL {
        let error = AppFailure.message("Enter a valid HTTP or HTTPS podcast feed URL.")
        guard var components = URLComponents(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil else {
            throw error
        }
        components.scheme = scheme
        components.host = host.lowercased()
        components.fragment = nil
        if (scheme == "https" && components.port == 443) || (scheme == "http" && components.port == 80) {
            components.port = nil
        }
        if components.path.isEmpty { components.path = "/" }
        guard let url = components.url else { throw AppFailure.message("The feed URL is invalid.") }
        return url
    }

    static func isURLQuery(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.contains("://") || text.lowercased().hasPrefix("www.")
    }

    static func fetchData(_ url: URL, maximumBytes: Int = 8_000_000,
                          accept: String = "application/rss+xml, application/xml, application/json, text/xml") async throws -> (Data, URL) {
        let (data, response) = try await fetchResponse(url, maximumBytes: maximumBytes, accept: accept, validators: [:])
        return (data, response.url ?? url)
    }

    private static func fetchResponse(_ url: URL, maximumBytes: Int, accept: String,
                                      validators: [String: String]) async throws -> (Data, HTTPURLResponse) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        let session = URLSession(configuration: configuration, delegate: PodcastRedirects(maximumBytes: maximumBytes),
                                 delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        for (name, value) in validators { request.setValue(value, forHTTPHeaderField: name) }
        let (bytes, response) = try await session.bytes(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode == 304, http.url == url, !validators.isEmpty { return (Data(), http) }
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let finalURL = response.url, isSupportedURL(finalURL) else {
            throw AppFailure.message("The server did not return a successful HTTP or HTTPS response.")
        }
        guard response.expectedContentLength <= maximumBytes else {
            throw AppFailure.message("The server response is too large.")
        }
        var data = Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            guard data.count < maximumBytes else { throw AppFailure.message("The server response is too large.") }
            data.append(byte)
        }
        return (data, http)
    }

    static func load(_ input: String) async throws -> PodcastFeed {
        guard let feed = try await refresh(input, validators: [:]) else { throw AppFailure.message("Missing feed response.") }
        return feed
    }

    static func refresh(_ input: String, validators: [String: String]) async throws -> PodcastFeed? {
        let work = Task.detached(priority: .utility) { () throws -> PodcastFeed? in
            let url = try canonicalURL(input)
            let (data, response) = try await fetchResponse(url, maximumBytes: maximumFeedSize,
                accept: "application/rss+xml, application/xml, text/xml", validators: validators)
            try Task.checkCancellation()
            if response.statusCode == 304 { return nil }
            var feed = try RSSReader.parse(data, url: response.url ?? url)
            if response.url == url {
                feed.validators["If-None-Match"] = response.value(forHTTPHeaderField: "ETag")
                feed.validators["If-Modified-Since"] = response.value(forHTTPHeaderField: "Last-Modified")
            }
            return feed
        }
        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }

    static func search(_ query: String) async throws -> [CatalogPodcast] {
        struct Response: Decodable { var results: [CatalogPodcast] }
        var components = URLComponents(string: "https://itunes.apple.com/search")!
        components.queryItems = [
            URLQueryItem(name: "term", value: query),
            URLQueryItem(name: "media", value: "podcast"),
            URLQueryItem(name: "entity", value: "podcast"),
            URLQueryItem(name: "limit", value: "30"),
            URLQueryItem(name: "country", value: Locale.current.region?.identifier ?? "US")
        ]
        guard let url = components.url else { throw AppFailure.message("The search term is invalid.") }
        let (data, _) = try await fetchData(url)
        return try JSONDecoder().decode(Response.self, from: data).results
    }
}

final class RSSReader: NSObject, XMLParserDelegate {
    private var stack: [String] = []
    private var buffers: [String] = []
    private var channel: [String: String] = [:]
    private var item: [String: String]?
    private var items: [[String: String]] = []
    private var sawRSS = false
    private var sawChannel = false
    private var parseError: Error?

    static func parse(_ data: Data, url: URL) throws -> PodcastFeed {
        guard data.count <= FeedService.maximumFeedSize else { throw AppFailure.message("The feed is too large.") }
        let reader = RSSReader()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        let parsed = parser.parse()
        try Task.checkCancellation()
        guard parsed, reader.parseError == nil, reader.sawRSS, reader.sawChannel else {
            throw reader.parseError ?? parser.parserError ?? AppFailure.message("This URL is not a valid RSS podcast feed.")
        }
        let title = reader.channel["title"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !title.isEmpty else { throw AppFailure.message("The feed has no podcast title.") }
        let episodes = try reader.items.compactMap { fields -> FeedEpisode? in
            try Task.checkCancellation()
            guard let rawURL = fields["enclosure"], let audio = URL(string: rawURL, relativeTo: url)?.absoluteURL,
                  FeedService.isSupportedURL(audio) else { return nil }
            let mime = fields["mime"] ?? ""
            guard mime.hasPrefix("audio/") ||
                    ["mp3", "m4a", "aac", "wav", "aiff", "flac", "ogg"].contains(audio.pathExtension.lowercased()) else { return nil }
            let key = fields["guid"].flatMap { $0.isEmpty ? nil : $0 } ?? audio.absoluteString
            let title = fields["title"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !title.isEmpty else { return nil }
            return FeedEpisode(key: key, title: title, enclosureURL: audio.absoluteString,
                               artworkURL: artworkURL(fields["artwork"], relativeTo: url),
                               published: parseDate(fields["pubdate"]) ?? .distantPast,
                               duration: parseDuration(fields["itunes:duration"]),
                               fileSize: fields["length"].flatMap(Int64.init).flatMap { $0 > 0 ? $0 : nil },
                               notes: fields["content:encoded"] ?? fields["description"] ?? "",
                               chapterURL: artworkURL(fields["chapters"], relativeTo: url))
        }.sorted { $0.published > $1.published }
        guard !episodes.isEmpty else {
            throw AppFailure.message("This feed has no supported HTTP or HTTPS audio episodes.")
        }
        let artwork = [reader.channel["artwork"], reader.channel["url"]]
            .compactMap { artworkURL($0, relativeTo: url) }.first
        return PodcastFeed(url: try FeedService.canonicalURL(url.absoluteString).absoluteString,
                           title: title, publisher: reader.channel["itunes:author"] ?? reader.channel["managingeditor"] ?? "",
                           artworkURL: artwork,
                           language: reader.channel["language"] ?? "en", episodes: episodes,
                           summary: plainText(reader.channel["description"] ?? reader.channel["itunes:summary"] ?? ""))
    }

    private static func artworkURL(_ raw: String?, relativeTo url: URL) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              let imageURL = URL(string: raw, relativeTo: url)?.absoluteURL,
              FeedService.isSupportedURL(imageURL) else { return nil }
        return imageURL.absoluteString
    }

    static func plainText(_ html: String) -> String {
        var text = html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        for (entity, value) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""),
                                ("&apos;", "'"), ("&nbsp;", " ")] {
            text = text.replacingOccurrences(of: entity, with: value)
        }
        let numericEntities = text.matches(of: /&#(x[0-9a-fA-F]+|[0-9]+);/)
        for match in numericEntities.reversed() {
            let digits = String(match.1)
            let value = digits.hasPrefix("x")
                ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
            if let value, let scalar = UnicodeScalar(value) {
                text.replaceSubrange(match.range, with: String(scalar))
            }
        }
        return text.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String]) {
        guard !Task.isCancelled else { parser.abortParsing(); return }
        let name = elementName.lowercased()
        let qualifiedName = (qName ?? elementName).lowercased()
        let parentName = stack.last
        if stack.isEmpty { sawRSS = name == "rss" }
        if name == "channel", parentName == "rss" { sawChannel = true }
        if name == "item", parentName == "channel" { item = [:] }
        stack.append(name)
        buffers.append("")
        if name == "enclosure", item != nil {
            item?["enclosure"] = attributeDict["url"]
            item?["mime"] = attributeDict["type"]?.lowercased()
            item?["length"] = attributeDict["length"]
        }
        if item != nil, parentName == "item" {
            if qualifiedName == "podcast:chapters" {
                item?["chapters"] = attributeDict["url"]
            } else if qualifiedName == "itunes:image" {
                item?["artwork"] = attributeDict["href"]
            } else if qualifiedName == "media:thumbnail" {
                item?["artwork"] = attributeDict["url"]
            }
        }
        if name == "itunes:image", item == nil { channel["artwork"] = attributeDict["href"] }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard !buffers.isEmpty else { return }
        buffers[buffers.count - 1] += string
    }
    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if let text = String(data: CDATABlock, encoding: .utf8) { self.parser(parser, foundCharacters: text) }
    }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        guard let name = stack.popLast(), let text = buffers.popLast() else { return }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if name == "item" {
            if let item { items.append(item) }
            item = nil
        } else if item != nil, stack.last == "item", name != "enclosure" {
            item?[name] = value
        } else if item == nil, stack.last == "channel" || (name == "url" && stack.last == "image") {
            channel[name] = value
        }
        if !buffers.isEmpty { buffers[buffers.count - 1] += text }
    }
    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) { self.parseError = parseError }

    static func parseDuration(_ raw: String?) -> Double? {
        guard let raw else { return nil }
        let parts = raw.split(separator: ":").compactMap { Double($0) }
        guard parts.count == raw.split(separator: ":").count, (1...3).contains(parts.count),
              parts.allSatisfy({ $0.isFinite && $0 >= 0 }) else { return nil }
        let seconds = parts.reduce(0) { $0 * 60 + $1 }
        return seconds > 0 ? seconds : nil
    }
    private static let dateFormatters: [DateFormatter] = ["EEE, dd MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm:ss Z", "dd MMM yyyy HH:mm:ss Z"].map { format in
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter
    }
    static func parseDate(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        for formatter in dateFormatters {
            if let value = formatter.date(from: raw) { return value }
        }
        return ISO8601DateFormatter().date(from: raw)
    }
}

extension FeedService {
    struct CatalogEpisode: Decodable, Sendable {
        var collectionId: Int?
        var trackId: Int?
        var episodeGuid: String?
        var episodeUrl: String?
        var trackViewUrl: String?
    }

    static func matchingAppleEpisodeURL(_ results: [CatalogEpisode], catalogID: Int,
                                        guid: String, audioURL: String) -> URL? {
        for result in results {
            guard result.collectionId == catalogID,
                  (!guid.isEmpty && result.episodeGuid == guid) || result.episodeUrl == audioURL,
                  let trackID = result.trackId, trackID > 0,
                  let rawURL = result.trackViewUrl, let url = URL(string: rawURL),
                  isSupportedURL(url), url.scheme == "https", url.host == "podcasts.apple.com",
                  url.lastPathComponent == "id\(catalogID)",
                  URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                    .contains(where: { $0.name == "i" && $0.value == String(trackID) }) == true else { continue }
            return url
        }
        return nil
    }

    static func applePodcastURL(catalogID: Int?, feedURL: String,
                                podcastTitle: String) async throws -> URL {
        let unavailable = AppFailure.message(String(localized: "This podcast could not be found on Apple Podcasts."))
        var resolvedID = catalogID
        if resolvedID == nil {
            let feed = try canonicalURL(feedURL)
            let podcasts = try await search(podcastTitle)
            resolvedID = podcasts.first(where: {
                guard let candidate = $0.feedUrl else { return false }
                return (try? canonicalURL(candidate)) == feed
            })?.id
        }
        guard let id = resolvedID, id > 0,
              let url = URL(string: "https://podcasts.apple.com/podcast/id\(id)") else {
            throw unavailable
        }
        return url
    }

    static func appleEpisodeURL(catalogID: Int?, feedURL: String, podcastTitle: String,
                                episodeTitle: String, guid: String, audioURL: String) async throws -> URL {
        let unavailable = AppFailure.message(String(localized: "This episode could not be found on Apple Podcasts."))
        var resolvedID = catalogID
        if resolvedID == nil {
            let feed = try canonicalURL(feedURL)
            let podcasts = try await search(podcastTitle)
            resolvedID = podcasts.first(where: {
                guard let candidate = $0.feedUrl else { return false }
                return (try? canonicalURL(candidate)) == feed
            })?.id
        }
        guard let id = resolvedID, id > 0 else { throw unavailable }
        struct Response: Decodable { var results: [CatalogEpisode] }
        func episodes(at endpoint: String, items: [URLQueryItem]) async throws -> [CatalogEpisode] {
            var components = URLComponents(string: endpoint)!
            components.queryItems = items + [
                URLQueryItem(name: "entity", value: "podcastEpisode"),
                URLQueryItem(name: "limit", value: "200"),
                URLQueryItem(name: "country", value: Locale.current.region?.identifier ?? "US")
            ]
            guard let url = components.url else { throw unavailable }
            let (data, _) = try await fetchData(url, accept: "application/json")
            return try JSONDecoder().decode(Response.self, from: data).results
        }
        let recent = try await episodes(at: "https://itunes.apple.com/lookup", items: [
            URLQueryItem(name: "id", value: String(id))
        ])
        if let url = matchingAppleEpisodeURL(recent, catalogID: id, guid: guid, audioURL: audioURL) { return url }
        // Search also gives older episodes a chance to match beyond the lookup window.
        let searched = try await episodes(at: "https://itunes.apple.com/search", items: [
            URLQueryItem(name: "term", value: "\(podcastTitle) \(episodeTitle)"),
            URLQueryItem(name: "media", value: "podcast")
        ])
        guard let url = matchingAppleEpisodeURL(searched, catalogID: id, guid: guid, audioURL: audioURL) else {
            throw unavailable
        }
        return url
    }

    static func subscriptionURL(_ url: URL) throws -> URL {
        let invalid = AppFailure.message(String(localized: "This podcast link is invalid."))
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.user == nil, parts.password == nil else { throw invalid }
        switch parts.scheme?.lowercased() {
        case "podium", "org.philipcook.podcasts":
            guard parts.host?.lowercased() == "subscribe", parts.port == nil,
                  ["", "/"].contains(parts.path), parts.fragment == nil,
                  let items = parts.queryItems, items.count == 1,
                  items.first?.name == "url", let value = items.first?.value else { throw invalid }
            return try canonicalURL(value)
        case "feed", "podcast":
            let nested = String(url.absoluteString.dropFirst((parts.scheme?.count ?? 0) + 1))
            if nested.lowercased().hasPrefix("https://") || nested.lowercased().hasPrefix("http://") {
                return try canonicalURL(nested)
            }
            parts.scheme = "https"
            guard let value = parts.url else { throw invalid }
            return try canonicalURL(value.absoluteString)
        default:
            return try canonicalURL(url.absoluteString)
        }
    }

    static func subscriptionSource(_ input: String) async throws -> (url: String, catalogID: Int?) {
        guard let link = URL(string: input) else { throw AppFailure.message(String(localized: "Invalid podcast URL.")) }
        let url = try subscriptionURL(link)
        guard url.host == "podcasts.apple.com" else { return (url.absoluteString, nil) }
        let component = url.lastPathComponent
        guard component.hasPrefix("id"), let id = Int(component.dropFirst(2)), id > 0,
              var lookup = URLComponents(string: "https://itunes.apple.com/lookup") else {
            throw AppFailure.message(String(localized: "Enter an Apple Podcasts show link."))
        }
        var items = [URLQueryItem(name: "id", value: String(id))]
        if let country = url.pathComponents.dropFirst().first, country.count == 2, country.allSatisfy(\.isLetter) {
            items.append(URLQueryItem(name: "country", value: country))
        }
        lookup.queryItems = items
        struct Response: Decodable { let results: [CatalogPodcast] }
        guard let endpoint = lookup.url else { throw AppFailure.message(String(localized: "Invalid podcast URL.")) }
        let (data, _) = try await fetchData(endpoint)
        let response = try JSONDecoder().decode(Response.self, from: data)
        guard let feed = response.results.first(where: { $0.id == id })?.feedUrl else {
            throw AppFailure.message(String(localized: "This podcast has no RSS feed."))
        }
        return (try canonicalURL(feed).absoluteString, id)
    }
}

extension FeedService {
    // Only send the show title to Apple. Never infer identity from title or publisher alone.
    static func monitoringID(title: String, feedURL: String) async throws -> Int? {
        let feed = try canonicalURL(feedURL)
        return try await search(title).first { show in
            guard show.id > 0, let candidate = show.feedUrl else { return false }
            return (try? canonicalURL(candidate)) == feed
        }?.id
    }

    // A show UUID alone is not proof of public availability. Check the public directory
    // without cookies or redirects before sharing its canonical URL with the monitor.
    static func acastDirectoryURL(for input: String) -> URL? {
        let prefix = "https://access.acast.com/rss/"
        guard input.hasPrefix(prefix), let id = UUID(uuidString: String(input.dropFirst(prefix.count))) else { return nil }
        return URL(string: "https://feeds.acast.com/public/shows/" + id.uuidString.lowercased())
    }

    static func verifiedAcastFeed(_ input: String) async throws -> String? {
        guard let directory = acastDirectoryURL(for: input) else { return nil }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: directory, timeoutInterval: 10)
        request.httpMethod = "HEAD"
        let (_, response) = try await session.data(for: request, delegate: MonitorTransport())
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 429 || http.statusCode >= 500 { throw URLError(.resourceUnavailable) }
        guard [301, 302, 303, 307, 308].contains(http.statusCode),
              http.value(forHTTPHeaderField: "Location") == input else { return nil }
        return directory.absoluteString
    }

    // Keep these links out of Apple searches and the public registration list.
    static func patreonMonitoringFeed(_ input: String) -> Bool {
        guard input.utf8.count <= 2048,
              input.wholeMatch(of: #/https://(?:www\.)?patreon\.com/rss(?:/[A-Za-z0-9_-]+)?/?\?(?:show=[0-9]+&)?auth=[A-Za-z0-9._~%+=-]+(?:&show=[0-9]+)?/#) != nil,
              let items = URLComponents(string: input)?.queryItems else { return false }
        return items.count <= 2
    }

    static func privateMonitoringFeed(_ input: String, title: String = "") -> Bool {
        guard let parts = URLComponents(string: input), let host = parts.host,
              parts.user == nil, parts.password == nil else { return true }
        let location = (host + parts.path).lowercased()
        if location.contains("patreon") || title.lowercased().contains("patreon") { return true }
        if acastDirectoryURL(for: input) != nil { return false }
        if location.firstMatch(of: #/(?:^|[./_-])(?:private|premium|members?|subscribers?|secret|password|token|auth|paid|exclusive|access|secure|personal)(?:[./_-]|$)/#) != nil { return true }
        if title.lowercased().firstMatch(of: #/\b(private feed|subscriber.only|members.only|premium feed)\b|@|:///#) != nil { return true }
        return parts.queryItems?.contains { item in
            !["format=rss", "format=xml", "output=rss", "feed=rss", "feed=rss2", "feed=podcast"]
                .contains(item.name + "=" + (item.value ?? ""))
        } == true
    }

    static func publicMonitoringCandidate(_ input: String) -> Bool {
        guard input.utf8.count <= 2048, !privateMonitoringFeed(input),
              let url = URL(string: input), let host = url.host?.lowercased(),
              input.wholeMatch(of: #/https?://[a-zA-Z0-9.-]+(?:/[a-zA-Z0-9._~/-]*)?(?:\?(?:format=rss|format=xml|output=rss|feed=rss2?|feed=podcast))?/#) != nil,
              host.wholeMatch(of: /(?:[a-z0-9-]+\.)+[a-z]{2,63}/) != nil,
              host.firstMatch(of: /(?:^|\.)(?:local|internal|localhost|home|lan|test|invalid|example|arpa|onion|workers\.dev)$/) == nil
        else { return false }
        // Public directories use UUIDs as show identifiers. Opaque paths elsewhere may be credentials.
        let path = url.path.lowercased()
        if host == "access.acast.com" { return false }
        if host == "feeds.acast.com" { return path.hasPrefix("/public/shows/") }
        // Nick Abbot – The Whole Show publishes this UUID as its public RSS address.
        // Keep this exception in sync with publicFeed in FeedMonitor/worker.js.
        let wholeShow = "https://feeds.captivate.fm/b293ecf7-a4de-4662-9e5b-3a609afd75b4"
        if input == wholeShow || input == wholeShow + "/" { return true }
        if host == "www.omnycontent.com" || host == "omnycontent.com" {
            return path.hasPrefix("/d/playlist/") && path.hasSuffix("/podcast.rss")
        }
        return (host + path).firstMatch(of: /[a-z0-9_]{32,}|[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}/) == nil
    }
}
