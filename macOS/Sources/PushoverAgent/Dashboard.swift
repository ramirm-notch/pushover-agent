import PushoverCore
import SwiftUI

struct Panel<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(.primary.opacity(0.09), lineWidth: 1))
    }
}

extension Host {
    var icon: String {
        switch self {
        case .codex: "terminal.fill"
        case .claude: "sun.max.fill"
        case .cursor: "cursorarrow.rays"
        case .gemini: "sparkles"
        case .chatgpt: "bubble.left.and.bubble.right.fill"
        }
    }
    var color: Color {
        switch self {
        case .codex: .blue
        case .claude: .orange
        case .cursor: .indigo
        case .gemini: .purple
        case .chatgpt: .teal
        }
    }
}

struct Emblem: View {
    let symbol: String
    var color: Color = .blue
    var size: CGFloat = 34
    var body: some View {
        Image(systemName: symbol).font(.system(size: size * 0.48, weight: .semibold))
            .foregroundStyle(.white).frame(width: size, height: size)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: size * 0.26))
    }
}

struct Dashboard: View {
    @ObservedObject var model: AppModel
    private var heading: (String, String) {
        switch model.page {
        case .overview: ("Visão geral", "Gerencie os alertas e as integrações deste Mac.")
        case .host(let host): (host.title, host == .chatgpt
            ? "As sessões de código usam os hooks do Codex. Conversas comuns ficam de fora."
            : "Ajuste as notificações e gerencie os hooks do seu usuário.")
        case .credentials: ("Pushover", "Conecte seu celular aos hooks nativos deste Mac.")
        case .updates: ("Atualizações", "Gerencie o plugin do Codex distribuído pelo GitHub.")
        case .tailnet: ("Compartilhar pela Tailnet", "Instale o Pushover Agent em outros computadores da sua rede.")
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(spacing: 0) {
                HStack {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(heading.0).font(.system(size: 26, weight: .bold, design: .rounded))
                        Text(heading.1).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    if model.busy { ProgressView().controlSize(.small) }
                    Button(action: model.refresh) { Image(systemName: "arrow.clockwise") }
                        .help("Verificar novamente").disabled(model.busy).keyboardShortcut("r")
                }.padding(.horizontal, 28).padding(.top, 26).padding(.bottom, 18)
                if let warning = model.settingsError {
                    Text(warning).foregroundStyle(.orange).padding(.bottom)
                }
                if let notice = model.notice {
                    HStack {
                        Label(notice, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        Spacer()
                        Button { model.notice = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                    }.padding(.horizontal, 28).padding(.bottom, 14)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        switch model.page {
                        case .overview: overview
                        case .host(let host): IntegrationView(model: model, host: host.integration)
                        case .credentials:
                            CredentialView(keys: $model.keys, loaded: $model.loadedKeys, settings: model.preferences)
                        case .updates: UpdateView(model: model)
                        case .tailnet: ShareView(model: model)
                        }
                    }.padding(.horizontal, 28).padding(.bottom, 28)
                }.id(model.page)
            }.background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(minWidth: 850, minHeight: 595)
        .onChange(of: model.page) { _, _ in model.notice = nil }
        .alert("Não foi possível concluir", isPresented: Binding(
            get: { model.error != nil }, set: { if !$0 { model.error = nil } }
        )) { Button("OK") { model.error = nil } } message: { Text(model.error ?? "") }
        .confirmationDialog(model.confirmation?.title ?? "", isPresented: Binding(
            get: { model.confirmation != nil }, set: { if !$0 { model.confirmation = nil } }
        ), titleVisibility: .visible, presenting: model.confirmation) { dialog in
            Button(dialog.button, role: .destructive, action: dialog.action)
            Button("Cancelar", role: .cancel) {}
        } message: { dialog in Text(dialog.message) }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Emblem(symbol: "bell.fill", size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Pushover Agent").font(.headline)
                    Text("Neste Mac").font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.leading, 8).padding(.top, 12).padding(.bottom, 20)
            item(.overview, "Visão geral", "square.grid.2x2.fill")
            section("Integrações")
            ForEach(Host.allCases) { host in item(.host(host), host.title, host.icon, host.color) }
            section("Configurações")
            item(.credentials, "Pushover", "key.fill")
            item(.updates, "Atualizações", "arrow.triangle.2.circlepath")
            item(.tailnet, "Tailnet", "network")
            Spacer()
            Label(model.status.sharing ? "Link privado ativo" : "Compartilhamento inativo", systemImage: "circle.fill")
                .font(.caption).foregroundStyle(model.status.sharing ? Color.green : .secondary)
                .padding(8)
        }.padding(14).frame(width: 212).background(.thinMaterial)
    }

    private func section(_ title: String) -> some View {
        Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 9).padding(.top, 16).padding(.bottom, 2)
    }

    private func item(_ page: Page, _ title: String, _ icon: String, _ color: Color = .blue) -> some View {
        let selected = model.page == page
        return Button { model.page = page } label: {
            HStack(spacing: 10) {
                Image(systemName: icon).foregroundStyle(selected ? .white : color).frame(width: 18)
                Text(title).fontWeight(selected ? .semibold : .regular)
                Spacer()
            }.padding(.horizontal, 10).frame(height: 34)
                .foregroundStyle(selected ? Color.white : .primary)
                .background(selected ? Color.blue : .clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    @ViewBuilder private var overview: some View {
        Panel {
            HStack(spacing: 14) {
                Emblem(symbol: "iphone.radiowaves.left.and.right", color: .teal, size: 44)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Alertas no celular").font(.headline)
                    Text("Por padrão, só perguntas diretas e um aviso no fim de cada sessão.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("Configurar") { model.page = .credentials }.buttonStyle(.borderedProminent)
            }
        }
        Panel {
            Text("Integrações").font(.headline)
            ForEach(model.hosts) { host in
                Divider()
                Button { model.page = .host(host) } label: {
                    HStack(spacing: 12) {
                        Emblem(symbol: host.icon, color: host.color)
                        Text(host == .codex ? "Codex e ChatGPT" : host.title).fontWeight(.medium)
                        Spacer()
                        Text(summary(host)).foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
        Panel {
            HStack(spacing: 14) {
                Emblem(symbol: "network", color: .indigo)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Instalar em outro Mac").font(.headline)
                    Text("Compartilhe um link privado pela Tailnet.").foregroundStyle(.secondary)
                }
                Spacer()
                Button(model.status.sharing ? "Ver link" : "Compartilhar") { model.page = .tailnet }
            }
        }
    }

    private func summary(_ host: Host) -> String {
        if model.hookErrors[host] != nil || model.pluginErrors[host] != nil { return "Verificar integração" }
        if model.native(host) {
            if model.legacy(host) { return "Verificar duplicidade" }
            if !model.preferences.isActive(host) { return "Pausado" }
            let count = model.hookLists[host]?.filter { $0.enabled && $0.isManaged }.count ?? 0
            return "\(count) hooks nativos ativos"
        }
        if model.legacy(host) { return host == .cursor ? "Verificar plugin" : "Plugin ativo" }
        return model.pluginLists[host] == nil ? "Verificando…" : "Configurar"
    }
}
