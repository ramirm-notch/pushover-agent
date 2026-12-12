import SwiftUI
import PushoverCore

struct CredentialView: View {
    @Binding var keys: LocalKeys
    @Binding var loaded: Bool
    let settings: Preferences

    @State private var host: Host = .codex
    @State private var sending = false
    @State private var confirmRemoval = false
    @State private var keyStatus = ""
    @State private var testStatus = ""

    private let integrations = Host.allCases.filter { $0.integration == $0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Panel {
                Label("Chaves deste Mac", systemImage: "key.fill").font(.headline)
                Text("As credenciais ficam no Acesso às Chaves deste Mac e servem apenas aos hooks em Swift. O link de instalação não inclui as chaves. O plugin de linha de comando continua usando variáveis de ambiente.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if loaded {
                    fields
                } else {
                    Button("Carregar ou configurar chaves", action: load)
                        .buttonStyle(.borderedProminent)
                }
                if !keyStatus.isEmpty { Text(keyStatus) }
            }
            if loaded { testPanel }
        }
        .disabled(sending)
        .confirmationDialog("Remover as credenciais deste Mac?", isPresented: $confirmRemoval, titleVisibility: .visible) {
            Button("Remover chaves", role: .destructive, action: remove)
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("A chave de usuário e todos os tokens salvos serão removidos do Acesso às Chaves. As variáveis de ambiente continuarão disponíveis.")
        }
    }

    @ViewBuilder private var fields: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
            secureRow("Chave de usuário", text: $keys.userKey)
            secureRow("Token padrão", text: $keys.token)
        }
        DisclosureGroup("Tokens por integração") {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                ForEach(integrations) { integration in
                    secureRow(label(integration), text: Binding(
                        get: { keys.overrides[integration.rawValue] ?? "" },
                        set: { keys.overrides[integration.rawValue] = $0.isEmpty ? nil : $0 }
                    ))
                }
            }
            .padding(.top, 10)
        }
        HStack {
            Button("Salvar chaves", action: save).buttonStyle(.borderedProminent)
            Spacer()
            Button("Remover chaves…", role: .destructive) { confirmRemoval = true }
        }
    }

    private func secureRow(_ title: String, text: Binding<String>) -> some View {
        GridRow {
            Text(title)
            SecureField(title, text: text, prompt: Text("Opcional"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .onChange(of: text.wrappedValue) {
                    keyStatus = ""
                    testStatus = ""
                }
        }
    }

    private func label(_ host: Host) -> String {
        host == .codex ? "Codex e ChatGPT Work" : host.title
    }

    private var testPanel: some View {
        Panel {
            Label("Notificação de teste", systemImage: "bell.badge").font(.headline)
            Text("O teste envia um alerta real com as opções da integração e os valores do formulário, mesmo antes de salvar. Campos vazios podem usar variáveis de ambiente.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Picker("Integração", selection: $host) {
                    ForEach(integrations) { integration in
                        Text(label(integration)).tag(integration)
                    }
                }
                .onChange(of: host) { testStatus = "" }
                if sending {
                    ProgressView().controlSize(.small).accessibilityLabel("Enviando teste")
                }
                Button("Enviar teste", action: sendTest)
            }
            if !testStatus.isEmpty { Text(testStatus) }
        }
    }

    private func load() {
        do {
            keys = try Keychain.read(interactive: true)
            loaded = true
            keyStatus = ""
        } catch {
            keyStatus = "Não foi possível ler as chaves. Verifique a permissão do macOS e tente novamente."
        }
    }

    private func save() {
        let values = [keys.userKey, keys.token] + keys.overrides.values
        guard values.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            keyStatus = "Preencha uma chave ou token. Para apagar os dados salvos, escolha Remover chaves."
            return
        }
        do {
            try Keychain.save(keys)
            keyStatus = "Chaves salvas neste Mac."
        } catch {
            keyStatus = "O macOS não permitiu salvar as chaves."
        }
    }

    private func remove() {
        do {
            try Keychain.delete()
            keys = LocalKeys()
            loaded = false
            testStatus = ""
            keyStatus = "Chaves removidas deste Mac."
        } catch {
            keyStatus = "O macOS não permitiu remover as chaves."
        }
    }

    private func sendTest() {
        guard !sending else { return }
        let selected = host
        let pair = keys.resolve(selected)
        sending = true
        testStatus = ""
        Task {
            defer { sending = false }
            do {
                try await notifier.sendTest(host: selected, settings: settings[selected], token: pair.token, userKey: pair.userKey)
                testStatus = "O Pushover aceitou o teste de \(label(selected))."
            } catch {
                testStatus = error.localizedDescription
            }
        }
    }
}
