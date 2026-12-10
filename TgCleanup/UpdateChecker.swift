import Foundation

/// Новая сборка, найденная на GitHub Releases.
struct UpdateInfo: Equatable {
    let build: Int
    let ipaURL: URL
}

enum UpdateCheckResult {
    case newer(UpdateInfo)
    case upToDate
    case failed(String)
}

/// Проверка новых сборок. Установка остаётся ручной: скачать IPA и открыть в LiveContainer.
enum UpdateChecker {
    static let repo = "doxoni/tg-cleanup-ios"

    /// Номер текущей сборки (CFBundleVersion выставляет CI по номеру запуска).
    static var currentBuild: Int {
        Int((Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "") ?? 0
    }

    static var versionText: String {
        let short = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "?"
        return "\(short), сборка \(currentBuild)"
    }

    static func check() async -> UpdateCheckResult {
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
            return .failed("плохой адрес")
        }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("TgCleanup-iOS", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            return .failed("нет связи с GitHub")
        }
        guard let http = response as? HTTPURLResponse else {
            return .failed("нет ответа от GitHub")
        }
        guard http.statusCode == 200 else {
            return .failed("код ответа \(http.statusCode)")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String,
              let build = Int(tag.replacingOccurrences(of: "build-", with: "")),
              let assets = json["assets"] as? [[String: Any]],
              let ipa = assets.first(where: { ($0["name"] as? String) == "TgCleanup.ipa" }),
              let download = (ipa["browser_download_url"] as? String).flatMap(URL.init(string:))
        else {
            return .failed("в последнем релизе нет IPA")
        }

        if build > currentBuild {
            return .newer(UpdateInfo(build: build, ipaURL: download))
        }
        return .upToDate
    }
}
