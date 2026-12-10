import Foundation

/// Новая сборка, найденная на GitHub Releases.
struct UpdateInfo: Equatable {
    let build: Int
    let ipaURL: URL
    let pageURL: URL
}

/// Проверка новых сборок. Установка остаётся ручной: скачать IPA и открыть в LiveContainer.
enum UpdateChecker {
    static let repo = "doxoni/tg-cleanup-ios"

    /// Номер текущей сборки (CFBundleVersion выставляет CI по номеру запуска).
    static var currentBuild: Int {
        Int((Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "") ?? 0
    }

    /// Возвращает новую сборку, если она есть. nil: новых нет или не удалось проверить.
    static func latest() async -> UpdateInfo? {
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else { return nil }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            return nil
        }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String,
              let build = Int(tag.replacingOccurrences(of: "build-", with: "")),
              let page = (json["html_url"] as? String).flatMap(URL.init(string:)),
              let assets = json["assets"] as? [[String: Any]],
              let ipa = assets.first(where: { ($0["name"] as? String) == "TgCleanup.ipa" }),
              let download = (ipa["browser_download_url"] as? String).flatMap(URL.init(string:))
        else { return nil }

        return build > currentBuild
            ? UpdateInfo(build: build, ipaURL: download, pageURL: page)
            : nil
    }
}
