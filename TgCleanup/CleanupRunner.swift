import Foundation
import SwiftUI

/// Очистка аккаунта через TDLib. Логика повторяет cleanup.py из версии для ПК.
@MainActor
final class CleanupRunner: ObservableObject {
    struct Options {
        var privateChats = false
        var groups = false
        var channels = false
        var owned = false
        var contacts = false
        var blocked = false
        var run = false
        var skip: [String] = []

        var anySelected: Bool {
            privateChats || groups || channels || contacts || blocked
        }
    }

    @Published var log = ""
    @Published var isRunning = false

    func run(client: TDLibClient, myId: Int, options: Options) async {
        guard !isRunning else { return }
        isRunning = true
        log = ""
        append(options.run ? "РЕЖИМ: РЕАЛЬНОЕ выполнение" : "РЕЖИМ: тест (ничего не меняется)")
        do {
            if options.privateChats || options.groups || options.channels {
                try await cleanChats(client: client, myId: myId, options: options)
            }
            if options.contacts {
                try await cleanContacts(client: client, options: options)
            }
            if options.blocked {
                try await cleanBlocked(client: client, options: options)
            }
            append("Готово.")
        } catch let e as TDError {
            append("Ошибка \(e.code): \(e.message)")
        } catch {
            append("Ошибка: \(error.localizedDescription)")
        }
        isRunning = false
    }

    private func append(_ text: String) {
        log += text + "\n"
        // Храним только последние строки, чтобы длинный журнал не тормозил экран
        let lines = log.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.count > 300 {
            log = lines.suffix(300).joined(separator: "\n")
        }
    }

    // MARK: - Запросы к TDLib

    /// Запрос с повтором при FloodWait (ошибка 429 «retry after N»).
    private func call(_ client: TDLibClient, _ request: [String: Any]) async throws -> [String: Any] {
        var attempts = 0
        while true {
            do {
                let result = try await withCheckedThrowingContinuation { cont in
                    client.send(request) { result in
                        cont.resume(with: result)
                    }
                }
                // Короткая пауза между запросами, чтобы не грузить телефон
                try await Task.sleep(nanoseconds: 150_000_000)
                return result
            } catch let e as TDError where e.code == 429 && attempts < 5 {
                attempts += 1
                let seconds = Int(e.message.filter { $0.isNumber }) ?? 30
                append("  FloodWait: жду \(seconds) сек")
                try await Task.sleep(nanoseconds: UInt64(seconds + 1) * 1_000_000_000)
            }
        }
    }

    // MARK: - Чаты

    private func loadAllChatIds(client: TDLibClient) async throws -> [Int] {
        // Загружаем все чаты в кэш, пока TDLib не ответит 404 (чатов больше нет)
        while true {
            do {
                _ = try await call(client, ["@type": "loadChats", "chat_list": ["@type": "chatListMain"], "limit": 100])
            } catch let e as TDError where e.code == 404 {
                break
            }
        }
        let res = try await call(client, ["@type": "getChats", "chat_list": ["@type": "chatListMain"], "limit": 10000])
        return (res["chat_ids"] as? [NSNumber])?.map { $0.intValue } ?? []
    }

    private struct ChatInfo {
        let title: String
        let kind: String      // private, group, channel, other
        let owner: Bool
        let userId: Int?
    }

    private func describeChat(client: TDLibClient, id: Int) async throws -> ChatInfo {
        let chat = try await call(client, ["@type": "getChat", "chat_id": id])
        let title = (chat["title"] as? String) ?? "без названия"
        guard let type = chat["type"] as? [String: Any], let typeName = type["@type"] as? String else {
            return ChatInfo(title: title, kind: "other", owner: false, userId: nil)
        }
        switch typeName {
        case "chatTypePrivate", "chatTypeSecret":
            let userId = (type["user_id"] as? NSNumber)?.intValue
            return ChatInfo(title: title, kind: "private", owner: false, userId: userId)
        case "chatTypeBasicGroup":
            let gid = (type["basic_group_id"] as? NSNumber)?.intValue ?? 0
            let g = try await call(client, ["@type": "getBasicGroup", "basic_group_id": gid])
            let status = (g["status"] as? [String: Any])?["@type"] as? String
            return ChatInfo(title: title, kind: "group", owner: status == "chatMemberStatusCreator", userId: nil)
        case "chatTypeSupergroup":
            let sid = (type["supergroup_id"] as? NSNumber)?.intValue ?? 0
            let isChannel = (type["is_channel"] as? Bool) ?? false
            let s = try await call(client, ["@type": "getSupergroup", "supergroup_id": sid])
            let status = (s["status"] as? [String: Any])?["@type"] as? String
            return ChatInfo(title: title,
                            kind: isChannel ? "channel" : "group",
                            owner: status == "chatMemberStatusCreator",
                            userId: nil)
        default:
            return ChatInfo(title: title, kind: "other", owner: false, userId: nil)
        }
    }

    private func cleanChats(client: TDLibClient, myId: Int, options: Options) async throws {
        append("== Чаты ==")
        let ids = try await loadAllChatIds(client: client)
        var handled = 0

        for id in ids {
            let info = try await describeChat(client: client, id: id)

            if options.skip.contains(where: { info.title.localizedCaseInsensitiveContains($0) }) {
                continue
            }

            let label: String
            switch info.kind {
            case "private":
                if info.userId == myId { continue }          // «Избранное» не трогаем
                guard options.privateChats else { continue }
                label = "чат"
            case "group":
                guard options.groups else { continue }
                label = "группа"
            case "channel":
                guard options.channels else { continue }
                label = "канал"
            default:
                continue
            }

            if info.owner && !options.owned {
                append("  пропуск (твоя): \(info.title)")
                continue
            }

            append("  \(label): \(info.title)")
            handled += 1
            guard options.run else { continue }

            if info.kind == "private" {
                // remove_from_chat_list + без revoke: удаляется только у меня
                _ = try await call(client, [
                    "@type": "deleteChatHistory",
                    "chat_id": id,
                    "remove_from_chat_list": true,
                    "revoke": false,
                ])
            } else {
                _ = try await call(client, ["@type": "leaveChat", "chat_id": id])
            }
        }
        append("Чатов к обработке: \(handled)")
    }

    // MARK: - Контакты

    private func cleanContacts(client: TDLibClient, options: Options) async throws {
        append("== Контакты ==")
        let res = try await call(client, ["@type": "getContacts"])
        let ids = (res["user_ids"] as? [NSNumber])?.map { $0.intValue } ?? []
        append("Контактов к удалению: \(ids.count)")
        guard options.run, !ids.isEmpty else { return }

        for start in stride(from: 0, to: ids.count, by: 100) {
            let part = Array(ids[start..<min(start + 100, ids.count)])
            _ = try await call(client, ["@type": "removeContacts", "user_ids": part])
        }
    }

    // MARK: - Заблокированные

    private func cleanBlocked(client: TDLibClient, options: Options) async throws {
        append("== Заблокированные ==")

        // Сначала собираем ВЕСЬ список страницами (а не только первые 100)
        var senderIds: [Int] = []
        var offset = 0
        while true {
            let res = try await call(client, [
                "@type": "getBlockedMessageSenders",
                "block_list": ["@type": "blockListMain"],
                "offset": offset,
                "limit": 100,
            ])
            let senders = (res["senders"] as? [[String: Any]]) ?? []
            if senders.isEmpty { break }
            offset += senders.count
            for s in senders where (s["@type"] as? String) == "messageSenderUser" {
                if let uid = (s["user_id"] as? NSNumber)?.intValue {
                    senderIds.append(uid)
                }
            }
        }
        append("Найдено заблокированных: \(senderIds.count)")

        var total = 0
        for uid in senderIds {
            let user = try await call(client, ["@type": "getUser", "user_id": uid])
            let name = (user["first_name"] as? String) ?? ""
            append("  разблокировать: \(name) (\(uid))")
            total += 1
            if options.run {
                // block_list = null снимает блокировку (в TDLib 1.8 вместо toggleMessageSenderIsBlocked)
                _ = try await call(client, [
                    "@type": "setMessageSenderBlockList",
                    "sender_id": ["@type": "messageSenderUser", "user_id": uid],
                    "block_list": NSNull(),
                ])
            }
        }

        if options.run {
            let left = try await call(client, [
                "@type": "getBlockedMessageSenders",
                "block_list": ["@type": "blockListMain"],
                "offset": 0,
                "limit": 1,
            ])
            let remaining = (left["total_count"] as? NSNumber)?.intValue ?? 0
            append("Разблокировано: \(total). Осталось заблокированных: \(remaining)")
        } else {
            append("Заблокированных к разблокировке: \(total)")
        }
    }
}
