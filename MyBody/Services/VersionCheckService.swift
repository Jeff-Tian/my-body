import Foundation

struct AppStoreVersionInfo: Equatable {
    let latestVersion: String
    let storeURL: URL
}

enum VersionCheckError: Error {
    case missingBundleIdentifier
    case noResults
    case invalidResponse
}

protocol VersionCheckServiceProtocol: AnyObject {
    func fetchLatestVersion() async throws -> AppStoreVersionInfo
}

final class VersionCheckService: VersionCheckServiceProtocol {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    static func lookupURL() -> URL? {
        guard let bundle = Bundle.main.bundleIdentifier else { return nil }
        var comp = URLComponents(string: "https://itunes.apple.com/lookup")
        comp?.queryItems = [URLQueryItem(name: "bundleId", value: bundle)]
        return comp?.url
    }

    static func isVersion(_ latest: String, newerThan current: String) -> Bool {
        let latestParts = latest.split(separator: ".").compactMap { Int($0) }
        let currentParts = current.split(separator: ".").compactMap { Int($0) }
        let count = max(latestParts.count, currentParts.count)

        for index in 0..<count {
            let latestPart = index < latestParts.count ? latestParts[index] : 0
            let currentPart = index < currentParts.count ? currentParts[index] : 0
            if latestPart > currentPart { return true }
            if latestPart < currentPart { return false }
        }

        return false
    }

    // Exposed for unit tests
    static func parseLookup(data: Data) throws -> AppStoreVersionInfo {
        struct LookupResult: Decodable {
            let version: String?
            let trackViewUrl: String?
        }
        struct LookupResponse: Decodable {
            let resultCount: Int
            let results: [LookupResult]
        }

        let decoded = try JSONDecoder().decode(LookupResponse.self, from: data)
        guard decoded.resultCount > 0, let first = decoded.results.first, let version = first.version, let urlString = first.trackViewUrl, let url = URL(string: urlString) else {
            throw VersionCheckError.noResults
        }

        return AppStoreVersionInfo(latestVersion: version, storeURL: url)
    }

    func fetchLatestVersion() async throws -> AppStoreVersionInfo {
        guard let url = Self.lookupURL() else { throw VersionCheckError.missingBundleIdentifier }

        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw VersionCheckError.invalidResponse
        }

        return try Self.parseLookup(data: data)
    }
}
