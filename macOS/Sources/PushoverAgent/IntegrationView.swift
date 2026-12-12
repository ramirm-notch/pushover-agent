import PushoverCore
import SwiftUI

struct IntegrationView: View {
    @ObservedObject var model: AppModel
    let host: Host
    private var installed: Bool { model.native(host) }
    private var plugins: [PluginEntry] { model.pluginLists[host] ?? [] }
    private var canInstall: Bool {
        !model.legacy(host) && model.pluginErrors[host] == nil && model.hookErrors[host] == nil && !model.busy
    }

    var body: some View {
        installation
        Panel {
            Text("Quando avisar").font(.headline)
            alertOption("Perguntas diretas", \.questions)
            Divider()
            alertOption("Fim da sessão · uma vez", \.sessionEnd)
            Divider()
            alertOption("Conclusão de cada resposta", \.completions)
            if host != .cursor {
                Divider()
                alertOption("Pedidos de permissão", \.permissions)
                if model.preferences[host].permissions {
                    Text("O agente pode emitir eventos mesmo sem exibir uma pergunta.").foregroundStyle(.secondary)
                }
            }
        }.toggleStyle(.switch).disabled(model.settingsError != nil)
        Panel {
            DisclosureGroup {
                delivery.padding(.top, 10)
            } label: {
                Label("Conteúdo, som e destino", systemImage: "slider.horizontal.3").font(.headline)
            }
        }.disabled(model.settingsError != nil)
        hookList
        if !plugins.isEmpty { legacy }
    }

    private func alertOption(_ name: String, _ path: WritableKeyPath<NotificationSettings, Bool>) -> some View {
        Toggle(isOn: model.setting(host, path)) {
            Text(name).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var installation: some View {
        Panel {
            HStack(spacing: 14) {
                Emblem(symbol: host.icon, color: host.color, size: 42)
                VStack(alignment: .leading, spacing: 4) {
                    Text(installed ? "Hooks nativos instalados" : "Hooks nativos do Pushover").font(.headline)
                    Text(installed ? "As alterações são salvas neste Mac." : "As opções abaixo valem para a instalação em Swift.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if installed {
                    Toggle("Alertas", isOn: Binding(get: { model.preferences.isActive(host) },
                        set: { active in model.commit { $0.setActive(active, for: host) } }))
                        .toggleStyle(.switch).disabled(model.settingsError != nil)
                } else {
                    Button("Instalar hooks") { model.install(host) }.buttonStyle(.borderedProminent)
                        .disabled(!canInstall)
                }
            }
            if model.legacy(host) {
                Text(host == .cursor
                     ? "Confira o plugin local do Cursor e a importação do Claude Code antes de instalar."
                     : "Desative o plugin anterior no fim desta página para evitar alertas em duplicidade.")
                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if let error = model.pluginErrors[host] { Text(error).foregroundStyle(.orange) }
            if let error = model.hookErrors[host] { Text(error).foregroundStyle(.orange) }
            if host == .codex {
                Text("Após instalar, revise os comandos em Configurações → Hooks do Codex e abra uma nova conversa.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if installed {
                HStack {
                    Button("Reinstalar") { model.install(host) }.disabled(!canInstall)
                    Button("Remover…", role: .destructive) { model.remove(host) }.disabled(model.busy)
                }
            }
        }
    }

    private var delivery: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Incluir projeto, texto da resposta e link disponível", isOn: model.setting(host, \.includeMessage))
            if model.preferences[host].includeMessage {
                TextField("URL da conversa", text: model.setting(host, \.urlTemplate),
                          prompt: Text("https://exemplo.com/{session_id}"))
                Text("Use {session_id}, {thread_id}, {turn_id} ou {host}. Um link local do Codex pode funcionar só neste Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            TextField("Prefixo do título", text: model.setting(host, \.titlePrefix))
            TextField("Dispositivo", text: model.setting(host, \.device), prompt: Text("Todos"))
            TextField("Som", text: model.setting(host, \.sound), prompt: Text("Padrão do Pushover"))
            Picker("Prioridade", selection: model.setting(host, \.priority)) {
                Text("Mínima").tag(-2)
                Text("Baixa").tag(-1)
                Text("Normal").tag(0)
                Text("Alta").tag(1)
            }.pickerStyle(.segmented)
        }.textFieldStyle(.roundedBorder)
    }

    private var hookList: some View {
        let file = model.hookStore.fileURL(for: host)
        let rows = model.hookLists[host] ?? []
        return Panel {
            HStack {
                Text("Hooks do usuário").font(.headline)
                Spacer()
                if model.backup.contains(host) {
                    Button("Restaurar anterior…") { model.restore(host) }.disabled(model.busy)
                }
                Button("Mostrar arquivo") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                    .disabled(!FileManager.default.fileExists(atPath: file.path))
            }
            Text("~/" + file.pathComponents.suffix(2).joined(separator: "/")).font(.caption.monospaced()).foregroundStyle(.secondary)
            if rows.isEmpty { Text("Nenhum hook neste arquivo.").foregroundStyle(.secondary) }
            ForEach(rows) { entry in
                Divider()
                Toggle(isOn: Binding(get: { entry.enabled }, set: { _ in model.toggle(entry) })) {
                    HStack {
                        Text(entry.event).font(.body.monospaced())
                        Spacer()
                        Text(entry.title).foregroundStyle(.secondary)
                    }
                }.toggleStyle(.switch).disabled(model.busy)
            }
        }
    }

    private var legacy: some View {
        Panel {
            Text("Plugins do Pushover").font(.headline)
            Text("Os plugins de linha de comando usam variáveis de ambiente. As opções de alerta acima se aplicam aos hooks nativos.")
                .foregroundStyle(.secondary)
            ForEach(plugins) { plugin in
                Divider()
                HStack {
                    Text(plugin.id).font(.body.monospaced())
                    Text(plugin.version).foregroundStyle(.secondary)
                    Spacer()
                    if host == .cursor {
                        Text(plugin.enabled ? "Detectado" : "Inativo")
                    } else {
                        Button(plugin.enabled ? "Desativar" : "Ativar") { model.changePlugin(plugin) }
                            .disabled(model.busy || (!plugin.enabled && (installed || model.legacy(host))))
                    }
                }
            }
        }
    }
}
