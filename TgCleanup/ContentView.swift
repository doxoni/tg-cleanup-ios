import SwiftUI

struct ContentView: View {
    @StateObject private var vm = AuthViewModel()
    @StateObject private var cleanup = CleanupRunner()
    @State private var opts = CleanupRunner.Options()
    @State private var skipText = ""
    @State private var showConfirm = false
    @State private var showLog = false

    var body: some View {
        NavigationStack {
            Form {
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
            .alert("Подтверждение", isPresented: $showConfirm) {
                Button("Выполнить", role: .destructive) { runNow() }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("Очистка будет выполнена НАСТОЯЩИМ образом, часть действий необратима. Ты сделал экспорт данных Telegram?")
            }
        }
    }

    private var logText: String {
        if vm.step == .ready && !cleanup.log.isEmpty {
            return cleanup.log
        }
        return vm.log
    }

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
                Toggle("Контакты", isOn: $opts.contacts)
                Toggle("Заблокированные", isOn: $opts.blocked)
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

    private func start() {
        showLog = true
        opts.skip = skipText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        guard opts.anySelected, vm.client != nil else { return }

        if opts.run {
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
