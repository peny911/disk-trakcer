import Foundation
import AppKit
import CryptoKit
import UserNotifications

/// Release metadata & GitHub repository coordinates.
/// Update `githubRepository` (e.g. `"username/disk-tracker"`) once the remote GitHub repo is configured.
public enum AppReleaseConfig {
    public static let currentVersion: String = {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
    }()

    /// Format: `"owner/repo"`. Points to the official GitHub repository for release update checks.
    public static let githubRepository: String = "peny911/disk-trakcer"
}

public struct SemVer: Comparable, Equatable, Sendable {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init?(parsing raw: String) {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "^[vV]", with: "", options: .regularExpression)
            .split(separator: "-").first.map(String.init) ?? ""

        let parts = cleaned.split(separator: ".").compactMap { Int($0) }
        guard !parts.isEmpty else { return nil }
        self.major = parts[0]
        self.minor = parts.count > 1 ? parts[1] : 0
        self.patch = parts.count > 2 ? parts[2] : 0
    }

    public static func < (lhs: SemVer, rhs: SemVer) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

public struct ReleaseInfo: Equatable, Sendable {
    public let tagName: String
    public let versionString: String
    public let releaseName: String
    public let releaseNotes: String
    public let htmlURL: URL
    public let dmgDownloadURL: URL?
    public let sha256AssetURL: URL?
    public let publishedAt: String?

    public init(
        tagName: String,
        versionString: String,
        releaseName: String,
        releaseNotes: String,
        htmlURL: URL,
        dmgDownloadURL: URL?,
        sha256AssetURL: URL?,
        publishedAt: String?
    ) {
        self.tagName = tagName
        self.versionString = versionString
        self.releaseName = releaseName
        self.releaseNotes = releaseNotes
        self.htmlURL = htmlURL
        self.dmgDownloadURL = dmgDownloadURL
        self.sha256AssetURL = sha256AssetURL
        self.publishedAt = publishedAt
    }
}

public enum UpdateCheckState: Equatable, Sendable {
    case idle
    case checking
    case upToDate(checkedAt: Date)
    case updateAvailable(ReleaseInfo)
    case downloading(ReleaseInfo, progress: Double)
    case downloaded(ReleaseInfo, localURL: URL)
    case error(String)
}

/// Zero-dependency GitHub Releases update checker & DMG downloader with optional SHA-256 verification.
/// Never sends any user or hardware data — only performs a standard GET against GitHub's public Releases API.
@MainActor
public final class UpdateChecker {

    private struct GitHubReleaseResponse: Decodable {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: String
        }
        let tag_name: String
        let name: String?
        let body: String?
        let html_url: String
        let published_at: String?
        let draft: Bool?
        let prerelease: Bool?
        let assets: [Asset]?
    }

    public var repository: String
    public private(set) var state: UpdateCheckState = .idle
    public var onStateChanged: ((UpdateCheckState) -> Void)?

    private let session: URLSession
    private var lastNotifiedTag: String?

    public init(repository: String = AppReleaseConfig.githubRepository, session: URLSession = .shared) {
        self.repository = repository
        self.session = session
    }

    public func effectiveRepository(from settings: AppSettings) -> String {
        let override = settings.customGitHubRepo.trimmingCharacters(in: .whitespacesAndNewlines)
        return override.isEmpty ? repository : override
    }

    public func checkForUpdates(settings: AppSettings, manual: Bool) async {
        let repo = effectiveRepository(from: settings)
        guard !repo.isEmpty, repo.contains("/") else {
            if manual {
                updateState(.error("尚未配置 GitHub 仓库地址"))
            }
            return
        }

        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
            if manual { updateState(.error("GitHub 仓库地址格式无效")) }
            return
        }

        updateState(.checking)

        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("DiskTracker/\(AppReleaseConfig.currentVersion)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                throw URLError(.badServerResponse)
            }
            if http.statusCode == 404 {
                updateState(manual ? .upToDate(checkedAt: Date()) : .idle)
                return
            }
            guard (200..<300).contains(http.statusCode) else {
                if manual { updateState(.error("GitHub 接口返回 HTTP \(http.statusCode)")) }
                else { updateState(.idle) }
                return
            }

            let decoded = try JSONDecoder().decode(GitHubReleaseResponse.self, from: data)
            if decoded.draft == true || decoded.prerelease == true {
                updateState(.upToDate(checkedAt: Date()))
                return
            }

            let parsed = Self.parseRelease(decoded)
            guard let currentVer = SemVer(parsing: AppReleaseConfig.currentVersion),
                  let remoteVer = SemVer(parsing: parsed.versionString) else {
                updateState(.upToDate(checkedAt: Date()))
                return
            }

            if remoteVer > currentVer {
                if !manual && settings.ignoredUpdateVersion == parsed.versionString {
                    updateState(.idle)
                    return
                }
                updateState(.updateAvailable(parsed))
                if !manual && lastNotifiedTag != parsed.tagName {
                    lastNotifiedTag = parsed.tagName
                    postNewVersionNotification(for: parsed)
                }
            } else {
                updateState(.upToDate(checkedAt: Date()))
            }
        } catch {
            if manual {
                updateState(.error("检查更新失败：\(error.localizedDescription)"))
            } else {
                updateState(.idle)
            }
        }
    }

    /// Downloads the `.dmg` installer into `~/Downloads`, verifies SHA-256 if published alongside the release,
    /// and automatically opens the DMG so the user can drag-replace into `/Applications`.
    public func downloadAndOpenInstaller(for release: ReleaseInfo) async {
        guard let dmgURL = release.dmgDownloadURL else {
            NSWorkspace.shared.open(release.htmlURL)
            return
        }

        updateState(.downloading(release, progress: 0.15))

        do {
            // Optional expected SHA-256 lookup
            var expectedHash: String?
            if let shaURL = release.sha256AssetURL,
               let (shaData, shaResp) = try? await session.data(from: shaURL),
               (shaResp as? HTTPURLResponse)?.statusCode == 200,
               let shaText = String(data: shaData, encoding: .utf8) {
                expectedHash = shaText.split(whereSeparator: { $0.isWhitespace }).first.map { String($0).lowercased() }
            }

            updateState(.downloading(release, progress: 0.35))
            let (tempFileURL, response) = try await session.download(from: dmgURL)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }

            updateState(.downloading(release, progress: 0.85))
            if let expectedHash {
                let actualHash = try Self.sha256Hex(of: tempFileURL)
                guard actualHash == expectedHash else {
                    try? FileManager.default.removeItem(at: tempFileURL)
                    updateState(.error("安装包 SHA-256 校验不匹配，已中止打开"))
                    return
                }
            }

            let downloadsDir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            let destination = downloadsDir.appendingPathComponent(dmgURL.lastPathComponent)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: tempFileURL, to: destination)

            updateState(.downloaded(release, localURL: destination))
            // Mount / open the downloaded DMG directly in Finder
            NSWorkspace.shared.open(destination)
        } catch {
            updateState(.error("下载安装包失败：\(error.localizedDescription)"))
        }
    }

    public func openReleasePage(for release: ReleaseInfo) {
        NSWorkspace.shared.open(release.htmlURL)
    }

    public func dismissAvailableUpdate() {
        updateState(.idle)
    }

    // MARK: - Helpers

    private func updateState(_ newState: UpdateCheckState) {
        state = newState
        onStateChanged?(newState)
    }

    private static func parseRelease(_ raw: GitHubReleaseResponse) -> ReleaseInfo {
        let ver = raw.tag_name.replacingOccurrences(of: "^[vV]", with: "", options: .regularExpression)
        let html = URL(string: raw.html_url) ?? URL(string: "https://github.com")!

        let assets = raw.assets ?? []
        let dmgAsset = assets.first(where: { $0.name.lowercased().hasSuffix(".dmg") })
        let shaAsset = assets.first(where: { $0.name.lowercased().hasSuffix(".dmg.sha256") || $0.name.lowercased().hasSuffix(".sha256") })

        return ReleaseInfo(
            tagName: raw.tag_name,
            versionString: ver,
            releaseName: raw.name ?? raw.tag_name,
            releaseNotes: raw.body ?? "",
            htmlURL: html,
            dmgDownloadURL: dmgAsset.flatMap { URL(string: $0.browser_download_url) },
            sha256AssetURL: shaAsset.flatMap { URL(string: $0.browser_download_url) },
            publishedAt: raw.published_at
        )
    }

    public nonisolated static func sha256Hex(of fileURL: URL) throws -> String {
        let data = try Data(contentsOf: fileURL, options: .mappedIfSafe)
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func postNewVersionNotification(for release: ReleaseInfo) {
        guard Bundle.main.bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = "DiskTracker \(release.tagName) 已发布"
        content.body = "打开 DiskTracker 面板或偏好设置即可一键下载新版本安装包。"
        content.sound = .default
        let req = UNNotificationRequest(identifier: "disktracker-update-\(release.tagName)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }
}
