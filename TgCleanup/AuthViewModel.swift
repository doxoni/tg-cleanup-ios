import Foundation
import SwiftUI

@MainActor
final class AuthViewModel: ObservableObject {
    enum Step {
        case settings, connecting, code, password, ready
    }

    @Published var step: Step = .settings
    @Published var apiId = UserDefaults.standard.string(forKey: "apiId") ?? ""
    @Published var apiHash = UserDefaults.standard.string(forKey: "apiHash") ?? ""
    @Published var phone = UserDefaults.standard.string(forKey: "phone") ?? ""
    @Published var code = ""
    @Published var password = ""
    @Published var log = ""
    @Published var myName = ""

    private var tg: TDLibClient?
    private(set) var myId = 0

    var client: TDLibClient? { tg }
    private var numericApiId = 0

    func connect() {
        guard let id = Int(apiId.trimmingCharacters(in: .whitespaces)),
              !apiHash.trimmingCharacters(in: .whitespaces).isEmpty,
              let normalized = normalizedPhone(phone) else {
            append("Проверь API ID (число), API Hash и телефон. Телефон должен начинаться с + и содержать код страны.")
            return
        }
        phone = normalized
        numericApiId = id
        UserDefaults.standard.set(apiId, forKey: "apiId")
        UserDefaults.standard.set(apiHash, forKey: "apiHash")
        UserDefaults.standard.set(phone, forKey: "phone")

        let client = TDLibClient()
        client.onUpdate = { [weak self] update in
            Task { @MainActor in
                self?.handle(update)
            }
        }
        tg = client
        step = .connecting
        client.startReceiving()
        client.send(["@type": "setLogVerbosityLevel", "new_verbosity_level": 1])
    }

    func submitCode() {
        tg?.send(["@type": "checkAuthenticationCode", "code": code])
    }

    func submitPassword() {
        tg?.send(["@type": "checkAuthenticationPassword", "password": password])
    }

    private func handle(_ update: [String: Any]) {
        switch update["@type"] as? String {
        case "updateAuthorizationState":
            guard let state = update["authorization_state"] as? [String: Any],
                  let type = state["@type"] as? String else { return }
            authorizationChanged(type)
        case "user":
            myName = (update["first_name"] as? String) ?? ""
            myId = (update["id"] as? NSNumber)?.intValue ?? 0
            append("Вошли как \(myName).")
        case "error":
            append("Ошибка: \(update["message"] as? String ?? "неизвестная")")
        default:
            break
        }
    }

    private func authorizationChanged(_ type: String) {
        switch type {
        case "authorizationStateWaitTdlibParameters":
            tg?.send(tdlibParameters())
        case "authorizationStateWaitPhoneNumber":
            tg?.send(["@type": "setAuthenticationPhoneNumber", "phone_number": phone])
        case "authorizationStateWaitCode":
            step = .code
            append("Код отправлен в Telegram.")
        case "authorizationStateWaitPassword":
            step = .password
            append("Нужен пароль двухэтапной проверки.")
        case "authorizationStateReady":
            step = .ready
            tg?.send(["@type": "getMe"])
        case "authorizationStateClosed":
            step = .settings
        default:
            break
        }
    }

    private func tdlibParameters() -> [String: Any] {
        let dir = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("tdlib", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return [
            "@type": "setTdlibParameters",
            "use_test_dc": false,
            "database_directory": dir.path,
            "files_directory": dir.path,
            "use_file_database": false,
            "use_chat_info_database": true,
            "use_message_database": false,
            "use_secret_chats": false,
            "api_id": numericApiId,
            "api_hash": apiHash,
            "system_language_code": "ru",
            "device_model": "iPhone",
            "system_version": "iOS",
            "application_version": "1.0",
            "enable_storage_optimizer": true,
        ]
    }

    /// Принимает номер с пробелами, скобками, дефисами и точками, например "+380 (67) 123-45-67".
    /// Возвращает номер в формате "+380671234567" или nil, если номер не похож на настоящий.
    private func normalizedPhone(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("+") else { return nil }
        let digits = trimmed.dropFirst().filter { $0.isASCII && $0.isNumber }
        guard (7...15).contains(digits.count) else { return nil }
        return "+" + String(digits)
    }

    private func append(_ text: String) {
        log += text + "\n"
    }
}
