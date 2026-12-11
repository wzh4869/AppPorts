import Combine
import Foundation

// MARK: - 贡献者数据

struct Contributor: Identifiable, Codable, Equatable {
    let name: String
    let github: String
    let url: String
    let avatarURL: String?

    var id: String { github }
    var profileURL: URL? { URL(string: url) }

    init(name: String, github: String, url: String? = nil, avatarURL: String? = nil) {
        self.name = name
        self.github = github
        self.url = url ?? "https://github.com/\(github)"
        self.avatarURL = avatarURL
    }
}

private let fallbackContributors: [Contributor] = [
    Contributor(name: "wzh4869", github: "wzh4869"),
    Contributor(name: "sulimu2", github: "sulimu2"),
    Contributor(name: "2han9wen71an", github: "2han9wen71an"),
]

private struct GitHubContributorResponse: Decodable {
    let login: String
    let htmlURL: String
    let avatarURL: String

    enum CodingKeys: String, CodingKey {
        case login
        case htmlURL = "html_url"
        case avatarURL = "avatar_url"
    }
}

private struct ContributorsCache: Codable {
    let contributors: [Contributor]
}

struct ContributorsService {
    private let fileManager = FileManager.default
    private let endpoint = URL(string: "https://api.github.com/repos/wzh4869/AppPorts/contributors?per_page=100")!

    func loadCachedContributors() -> [Contributor]? {
        guard let cacheURL,
              let data = try? Data(contentsOf: cacheURL),
              let cache = try? JSONDecoder().decode(ContributorsCache.self, from: data),
              !cache.contributors.isEmpty else {
            return nil
        }
        return cache.contributors
    }

    func saveContributorsToCache(_ contributors: [Contributor]) {
        guard let cacheURL, !contributors.isEmpty else { return }

        do {
            let parentURL = cacheURL.deletingLastPathComponent()
            try fileManager.createDirectory(at: parentURL, withIntermediateDirectories: true)
            let cache = ContributorsCache(contributors: contributors)
            let data = try JSONEncoder().encode(cache)
            try data.write(to: cacheURL, options: .atomic)
        } catch {
            AppLogger.shared.logError(
                "保存贡献者缓存失败",
                error: error,
                errorCode: "ABOUT-CONTRIBUTORS-CACHE-WRITE-FAILED"
            )
        }
    }

    func fetchContributors() async throws -> [Contributor] {
        var request = URLRequest(url: endpoint)
        request.timeoutInterval = 10
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("AppPorts", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            throw NSError(
                domain: "AppPorts.AboutView",
                code: httpResponse.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "GitHub API returned status \(httpResponse.statusCode)"]
            )
        }

        let payload = try JSONDecoder().decode([GitHubContributorResponse].self, from: data)
        return payload.map {
            Contributor(
                name: $0.login,
                github: $0.login,
                url: $0.htmlURL,
                avatarURL: $0.avatarURL
            )
        }
    }

    private var cacheURL: URL? {
        guard let appSupportURL = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return appSupportURL
            .appendingPathComponent("AppPorts", isDirectory: true)
            .appendingPathComponent("contributors-cache.json")
    }
}

@MainActor
final class ContributorsViewModel: ObservableObject {
    @Published private(set) var contributors: [Contributor] = fallbackContributors

    private let service = ContributorsService()
    private var hasLoaded = false

    func loadIfNeeded() {
        guard !hasLoaded else { return }
        hasLoaded = true

        if let cachedContributors = service.loadCachedContributors() {
            contributors = cachedContributors
        }

        Task {
            do {
                let fetchedContributors = try await service.fetchContributors()
                guard !fetchedContributors.isEmpty else { return }
                contributors = fetchedContributors
                service.saveContributorsToCache(fetchedContributors)
            } catch {
                AppLogger.shared.logError(
                    "加载 GitHub 贡献者失败，已回退到缓存或内置列表",
                    error: error,
                    errorCode: "ABOUT-CONTRIBUTORS-FETCH-FAILED"
                )
            }
        }
    }
}

// MARK: - 赞助者数据

struct Sponsor: Identifiable, Codable, Equatable {
    let name: String
    let link: String
    let amount: Double
    let date: String

    var id: String { link.isEmpty ? name : link }
    var profileURL: URL? {
        let value = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, let url = URL(string: value),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    init(name: String, link: String, amount: Double = 0, date: String = "") {
        self.name = name
        self.link = link
        self.amount = amount
        self.date = date
    }

    private enum CodingKeys: String, CodingKey {
        case name
        case link
        case amount
        case date
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        link = try container.decodeIfPresent(String.self, forKey: .link) ?? ""
        amount = try container.decodeIfPresent(Double.self, forKey: .amount) ?? 0
        date = try container.decodeIfPresent(String.self, forKey: .date) ?? ""
    }
}

extension Array where Element == Sponsor {
    func rankedBySponsorship() -> [Sponsor] {
        sorted { lhs, rhs in
            if lhs.amount != rhs.amount {
                return lhs.amount > rhs.amount
            }
            return Self.compareDates(lhs.date, rhs.date)
        }
    }

    private static func compareDates(_ lhs: String, _ rhs: String) -> Bool {
        switch (parsedYMD(lhs), parsedYMD(rhs)) {
        case let (.some(a), .some(b)):
            if a != b { return a < b }
            return lhs < rhs
        case (.some, .none):
            return true
        case (.none, .some):
            return false
        case (.none, .none):
            return lhs < rhs
        }
    }

    private static func parsedYMD(_ raw: String) -> (Int, Int, Int)? {
        let parts = raw.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]) else {
            return nil
        }
        return (year, month, day)
    }
}

struct SponsorsPayload: Codable {
    let updatedAt: String?
    let sponsors: [Sponsor]
}

struct SponsorsService {
    private let fileManager = FileManager.default
    private let endpoint = URL(string: "https://docs-appports.shimoko.com/sponsors.json")!
    private let session: URLSession
    private let cacheURL: URL?

    init(session: URLSession = .shared, cacheURL: URL? = SponsorsService.defaultCacheURL) {
        self.session = session
        self.cacheURL = cacheURL
    }

    func loadSponsors() async -> SponsorsPayload? {
        do {
            let payload = try await fetchSponsors()
            saveSponsorsToCache(payload)
            return payload
        } catch {
            AppLogger.shared.logError(
                "加载赞助者列表失败，已回退到缓存或内置列表",
                error: error,
                errorCode: "ABOUT-SPONSORS-FETCH-FAILED"
            )
            return loadCachedSponsors() ?? loadBundledSponsors()
        }
    }

    func loadBundledSponsors(bundle: Bundle = .main) -> SponsorsPayload? {
        guard let url = bundle.url(forResource: "sponsors", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SponsorsPayload.self, from: data)
    }

    func loadCachedSponsors() -> SponsorsPayload? {
        guard let cacheURL,
              let data = try? Data(contentsOf: cacheURL),
              let cache = try? JSONDecoder().decode(SponsorsPayload.self, from: data) else {
            return nil
        }
        return cache
    }

    func saveSponsorsToCache(_ payload: SponsorsPayload) {
        guard let cacheURL else { return }

        do {
            let parentURL = cacheURL.deletingLastPathComponent()
            try fileManager.createDirectory(at: parentURL, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(payload)
            try data.write(to: cacheURL, options: .atomic)
        } catch {
            AppLogger.shared.logError(
                "保存赞助者缓存失败",
                error: error,
                errorCode: "ABOUT-SPONSORS-CACHE-WRITE-FAILED"
            )
        }
    }

    func fetchSponsors() async throws -> SponsorsPayload {
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData)
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("AppPorts", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            throw NSError(
                domain: "AppPorts.AboutView",
                code: httpResponse.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "Sponsors endpoint returned status \(httpResponse.statusCode)"]
            )
        }

        return try JSONDecoder().decode(SponsorsPayload.self, from: data)
    }

    private static var defaultCacheURL: URL? {
        guard let appSupportURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return appSupportURL
            .appendingPathComponent("AppPorts", isDirectory: true)
            .appendingPathComponent("sponsors-cache.json")
    }
}

@MainActor
final class SponsorsViewModel: ObservableObject {
    @Published private(set) var sponsors: [Sponsor] = []
    @Published private(set) var isLoading = true

    private let service = SponsorsService()
    private var hasLoaded = false

    func loadIfNeeded() {
        guard !hasLoaded else { return }
        hasLoaded = true

        Task {
            let payload = await service.loadSponsors()
            sponsors = payload?.sponsors.rankedBySponsorship() ?? []
            isLoading = false
        }
    }
}
