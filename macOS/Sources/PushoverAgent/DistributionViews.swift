import PushoverCore
import SwiftUI

struct UpdateView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let plugin = model.pluginLists[.codex]?.first { $0.id == "pushover-agent@personal" }
        let allowed = !model.native(.codex) && model.hookErrors[.codex] == nil && !model.busy
        Panel {
            Label("Plugin do Codex", systemImage: "shippingbox.fill").font(.headline)
            Text("Esta opção usa o plugin de linha de comando e requer Git, Node.js 18+ e a CLI do Codex. Para usar somente Swift, instale os hooks pela seção Codex.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let issue = model.pluginErrors[.codex] { Text(issue).foregroundStyle(.orange) }
            if let plugin {
                LabeledContent("Versão", value: plugin.version + (plugin.enabled ? " · Ativo" : " · Inativo"))
            }
            HStack {
                Button(plugin?.enabled == true ? "Atualizar agora" : "Instalar e ativar") {
                    model.perform("Versão verificada. Revise os hooks no Codex.") { [hooks = model.hookStore] in
                        guard try !hooks.list(.codex).contains(where: \.isManaged) else {
                            throw AppIssue("Remova os hooks nativos antes de instalar o plugin.")
                        }
                        try PluginManager().installCodex()
                    }
                }.buttonStyle(.borderedProminent).disabled(!allowed)
                Link("Ver canal estável", destination: URL(string: "https://github.com/ramirm-notch/pushover-agent/tree/codex/stable")!)
            }
        }
        Panel {
            Toggle("Verificar o plugin a cada 6 horas", isOn: Binding(get: { model.scheduled }, set: schedule))
                .toggleStyle(.switch).font(.headline)
                .disabled(model.busy || !model.scheduled && (plugin?.enabled != true || !allowed))
            if model.scheduled && !model.nativeSchedule {
                Button("Usar o atualizador em Swift") { schedule(true) }.disabled(!allowed)
            }
            Text("O macOS executa a verificação mesmo com a janela fechada. O Codex pode solicitar nova revisão dos hooks.")
                .foregroundStyle(.secondary)
        }
        Panel {
            Label("Atualizar o app em Swift", systemImage: "desktopcomputer").font(.headline)
            Text("Baixe a nova versão pelo link da Tailnet, encerre o app e substitua a cópia em Aplicativos. Mantenha o mesmo caminho para preservar os hooks.")
                .foregroundStyle(.secondary)
        }
    }

    private func schedule(_ enabled: Bool) {
        model.perform(enabled ? "Verificação agendada." : "Verificação desativada.") {
            try configureUpdates(enabled)
        }
    }
}

struct ShareView: View {
    @ObservedObject var model: AppModel
    @State private var copied = false

    var body: some View {
        let status = model.status
        Panel {
            HStack(spacing: 14) {
                Emblem(symbol: "network", color: status.sharing ? .teal : .indigo, size: 44)
                VStack(alignment: .leading, spacing: 5) {
                    Text(status.sharing ? "Link privado ativo" : "Link de instalação").font(.title3.bold())
                    Text(status.message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if status.sharing {
                    Button("Encerrar") { Task { await model.setSharing(false) } }.disabled(model.busy)
                } else {
                    Button("Criar link") { Task { await model.setSharing(true) } }.buttonStyle(.borderedProminent)
                        .disabled(model.busy || !status.available)
                }
            }
            if let url = status.url {
                Divider()
                HStack(spacing: 12) {
                    Text(url.absoluteString).font(.body.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                    Button {
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(url.absoluteString, forType: .string)
                    } label: {
                        Label(copied ? "Copiado" : "Copiar link", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }.buttonStyle(.borderedProminent)
                }
                if let digest = status.sha256 {
                    Text("SHA-256 do ZIP").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    Text(digest).font(.caption.monospaced()).textSelection(.enabled)
                }
            }
        }.onChange(of: status.url) { _, _ in copied = false }
        Panel {
            Text("No Mac de destino").font(.headline)
            step(1, "Abra o link com o Tailscale conectado", "Use um dispositivo autorizado a acessar este Mac na porta 18443.")
            Divider()
            step(2, "Baixe e descompacte o app", "Confira o SHA-256 do ZIP e mova Pushover Agent para Aplicativos. Requer macOS 14 ou posterior.")
            Divider()
            step(3, "Escolha as integrações", "Configure o Pushover, clique em Instalar hooks no agente desejado e revise os comandos.")
        }
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lock.shield.fill").foregroundStyle(.teal).font(.title2)
            Text("Só o app vai no ZIP. Mantenha o Mac acordado. Após fechar a janela, use o sino na barra de menus para copiar o link, encerrar o compartilhamento ou sair.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(.horizontal, 6)
    }

    private func step(_ number: Int, _ title: String, _ caption: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)").font(.headline).foregroundStyle(.blue)
                .frame(width: 26, height: 26).background(.blue.opacity(0.10), in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                Text(title).fontWeight(.medium)
                Text(caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
