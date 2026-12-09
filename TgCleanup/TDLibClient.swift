import Foundation

/// Тонкая обёртка над TDLib JSON-интерфейсом (td_json_client_*).
/// Запросы и ответы передаются как словари, которые превращаются в JSON.
final class TDLibClient {
    private let client: UnsafeMutableRawPointer
    private var running = true
    var onUpdate: (([String: Any]) -> Void)?

    init() {
        client = td_json_client_create()
    }

    func send(_ request: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: request),
              let text = String(data: data, encoding: .utf8) else { return }
        td_json_client_send(client, text)
    }

    /// Фоновый цикл, который читает ответы и обновления от TDLib.
    func startReceiving() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            while true {
                guard let self = self, self.running else { break }
                guard let raw = td_json_client_receive(self.client, 1.0) else { continue }
                let text = String(cString: raw)
                guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
                    continue
                }
                DispatchQueue.main.async {
                    self.onUpdate?(object)
                }
            }
        }
    }

    func stop() {
        running = false
    }
}
