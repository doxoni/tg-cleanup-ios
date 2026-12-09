import SwiftUI

struct ContentView: View {
    @StateObject private var vm = AuthViewModel()

    var body: some View {
        NavigationStack {
            Form {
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

                Section("Журнал") {
                    Text(vm.log)
                        .font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .navigationTitle("Очистка Telegram")
        }
    }

    private var settingsSection: some View {
        Section("Аккаунт") {
            Link("Где взять API ID и API Hash", destination: URL(string: "https://my.telegram.org")!)
            TextField("API ID (число)", text: $vm.apiId)
                .keyboardType(.numberPad)
            TextField("API Hash", text: $vm.apiHash)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            TextField("Телефон, например +380...", text: $vm.phone)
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
        Section {
            Text("Вход выполнен: \(vm.myName)")
            Text("Очистка появится на следующем этапе.")
                .foregroundStyle(.secondary)
        }
    }
}
