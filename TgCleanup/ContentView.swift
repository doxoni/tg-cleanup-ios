import SwiftUI

struct ContentView: View {
    @StateObject private var vm = AuthViewModel()
    @StateObject private var cleanup = CleanupRunner()
    @State private var opts = CleanupRunner.Options()
    @State private var skipText = ""
    @State private var showConfirm = false
    @State private var confirmWord = ""
    @State private var onlyOld = false
    @State private var showLog = false
    @State private var update: UpdateInfo?
    @State private var updateStatus: String?

    var body: some View {
        NavigationStack {
            Form {
                updateSection

                if !vm.accounts.isEmpty {
                    accountSection
                }

                switch vm.step {
                case .settings:
                    settingsSection
                case .connecting:
                    Section {
                        ProgressView("Подключаемся...")
                    }
                case .code:
                    codeSection
                case .password:
                    passwordSection
                case .ready:
                    readySection
                }

                Section {
                    DisclosureGroup("Журнал", isExpanded: $showLog) {
                        Text(logText)
                            .font(.system(.caption, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .navigationTitle("Очистка Telegram")
            .task {
                await checkUpdates(manual: false)
            }
            .sheet(isPresented: $showConfirm) {
                confirmSheet
            }
        }
    }

    private var logText: String {
        if vm.step == .ready && !cleanup.log.isEmpty {
            return cleanup.log
        }
        return vm.log
    }

    // MARK: - Обновления

    private var updateSection: some View {
        Section("Обновление") {
            Text("Версия приложения: \(UpdateChecker.versionText)")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let update {
                Text("Вышла новая сборка \(update.build).")
                Link("Скачать IPA", destination: update.ipaURL)
                Text("Скачай файл и открой его в LiveContainer вместо старого. Если вход слетит, войди заново.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button("Проверить обновления") {
                Task { await checkUpdates(manual: true) }
            }
            if let updateStatus {
                Text(updateStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func checkUpdates(manual: Bool) async {
        if manual { updateStatus = "Проверяем..." }
        switch await UpdateChecker.check() {
        case .newer(let info):
            update = info
            updateStatus = nil
        case .upToDate:
            update = nil
            updateStatus = "У тебя последняя версия."
        case .failed(let reason):
            update = nil
            updateStatus = "Не удалось проверить: \(reason)."
        }
    }

    // MARK: - Аккаунты

    private var accountSection: some View {
        Section("Аккаунты") {
            ForEach(vm.accounts) { acc in
                Button {
                    vm.select(acc.id)
                } label: {
                    HStack {
                        Text(acc.phone)
                        Spacer()
                        if acc.id == vm.activeId {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.blue)
                        }
                    }
                }
                .disabled(vm.step == .connecting || cleanup.isRunning)
            }
            Button("Добавить аккаунт") {
                vm.startNewAccount()
            }
            .disabled(cleanup.isRunning)
        }
    }

    private var settingsSection: some View {
        Section("Вход") {
            Link("Где взять API ID и API Hash", destination: URL(string: "https://my.telegram.org")!)
            TextField("API ID (число)", text: $vm.apiId)
                .keyboardType(.numberPad)
            TextField("API Hash", text: $vm.apiHash)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            TextField("Телефон, например +380 (67) 123-45-67", text: $vm.phone)
                .keyboardType(.phonePad)
            Button("Войти") {
                vm.connect()
            }
        }
    }

    private var codeSection: some View {
        Section("Код из Telegram") {
            TextField("Код", text: $vm.code)
                .keyboardType(.numberPad)
            Button("Отправить код") {
                vm.submitCode()
            }
            Button("Отправить код повторно") {
                vm.resendCode()
            }
            Text("Если кода нет, подожди минуту: Telegram ограничивает частоту запросов. Код приходит в приложение Telegram на других устройствах или по SMS.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var passwordSection: some View {
        Section("Пароль двухэтапной проверки") {
            SecureField("Пароль", text: $vm.password)
            Button("Отправить пароль") {
                vm.submitPassword()
            }
        }
    }

    // MARK: - Очистка

    private var readySection: some View {
        Group {
            Section {
                Text("Вход выполнен: \(vm.myName)")
            }

            Section("Что чистить") {
                Toggle("Личные чаты и боты", isOn: $opts.privateChats)
                Toggle("Группы: выйти", isOn: $opts.groups)
                Toggle("Каналы: выйти", isOn: $opts.channels)
                Toggle("Мои группы и каналы", isOn: $opts.owned)
                Toggle("Включая архив", isOn: $opts.includeArchive)
                Toggle("Контакты", isOn: $opts.contacts)
                Toggle("Заблокированные", isOn: $opts.blocked)
                if opts.blocked {
                    Toggle("Не трогать ботов (останутся в ЧС)", isOn: $opts.keepBotsBlocked)
                        .padding(.leading, 12)
                }
                Toggle("Подозрительные боты (фарси/арабский)", isOn: $opts.blockBots)
                if opts.blockBots {
                    Text("Блокирует и удаляет переписку не со всеми ботами, а только с непроверенными, у которых имя или последнее сообщение на арабском или фарси.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Toggle("Удалять, даже если переписка недавняя", isOn: $opts.deleteEvenIfRecent)
                        .padding(.leading, 12)
                }
            }

            Section("Старые чаты (только для чатов, групп и каналов)") {
                Toggle("Трогать только давно неактивные", isOn: $onlyOld)
                if onlyOld {
                    Stepper("Нет сообщений больше \(opts.olderThanMonths) мес.",
                            value: $opts.olderThanMonths, in: 1...60)
                }
            }

            Section("Скорость") {
                Picker("Скорость", selection: $opts.speed) {
                    ForEach(CleanupRunner.Speed.allCases) { speed in
                        Text(speed.title).tag(speed)
                    }
                }
                .pickerStyle(.segmented)
                Text(opts.speed.hint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Режим") {
                Toggle("Реально выполнить", isOn: $opts.run)
                    .tint(.red)
                Text(opts.run ? "Изменения будут сохранены в аккаунте" : "Без галочки только показ, ничего не меняется")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Не трогать диалоги, где в названии (через запятую)") {
                TextField("например: мама, работа", text: $skipText)
            }

            Section("Итоги года") {
                Button("Посчитать итоги года") {
                    if let client = vm.client {
                        cleanup.startYearReport(client: client, myId: vm.myId, speed: opts.speed)
                    }
                }
                .disabled(cleanup.isRunning)
                Text("Считает по личным чатам за текущий год. Может занять несколько минут, если чатов много.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let lines = cleanup.yearReport {
                    ForEach(lines, id: \.self) { line in
                        Text(line)
                            .font(.subheadline)
                    }
                }
            }

            Section("Кэш и подсчёт") {
                if let n = cleanup.matchCount {
                    Text("Подходит чатов под фильтры: \(n)")
                        .font(.headline)
                }
                Button("Посчитать подходящие чаты") {
                    prepareOptions()
                    if let client = vm.client {
                        cleanup.countChats(client: client, myId: vm.myId, options: opts)
                    }
                }
                .disabled(cleanup.isRunning)
                Button("Очистить кэш медиа") {
                    if let client = vm.client {
                        cleanup.clearMediaCache(client: client)
                    }
                }
                .disabled(cleanup.isRunning)
                Text("Удаляет только локальные копии фото и видео. Переписка и аккаунт не меняются, файлы скачаются снова при открытии.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Button(cleanup.isRunning ? "Работает..." : "Старт") {
                    start()
                }
                .disabled(cleanup.isRunning)
                .frame(maxWidth: .infinity)

                if cleanup.isRunning {
                    Button("Стоп", role: .destructive) {
                        cleanup.stop()
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    /// Окно подтверждения: нужно ввести слово, чтобы выполнить реальную чистку.
    private var confirmSheet: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Очистка выполнится НАСТОЯЩИМ образом. Часть действий необратима: выход из чатов и групп, удаление переписки у тебя, разблокировка людей.")
                    Text("Если ещё не делал экспорт данных Telegram, сделай его сначала.")
                        .foregroundStyle(.secondary)
                }
                Section("Чтобы продолжить, напиши УДАЛИТЬ") {
                    TextField("УДАЛИТЬ", text: $confirmWord)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                }
                Section {
                    Button("Выполнить") {
                        showConfirm = false
                        runNow()
                    }
                    .tint(.red)
                    .disabled(confirmWord.trimmingCharacters(in: .whitespaces).uppercased() != "УДАЛИТЬ")
                    Button("Отмена", role: .cancel) {
                        showConfirm = false
                    }
                }
            }
            .navigationTitle("Подтверждение")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
    }

    /// Переносит настройки из полей экрана в opts.
    private func prepareOptions() {
        opts.olderThanMonths = onlyOld ? opts.olderThanMonths : 0
        opts.skip = skipText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private func start() {
        showLog = true
        prepareOptions()

        guard opts.anySelected, vm.client != nil else { return }

        if opts.run {
            confirmWord = ""
            showConfirm = true
        } else {
            runNow()
        }
    }

    private func runNow() {
        guard let client = vm.client else { return }
        cleanup.start(client: client, myId: vm.myId, options: opts)
    }
}
