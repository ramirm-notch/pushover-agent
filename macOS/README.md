# Pushover Agent para Mac

O aplicativo é escrito em Swift e SwiftUI. O mesmo executável processa os eventos em segundo plano e instala os hooks no perfil do usuário. A interface e os hooks nativos funcionam sem Node.js. O app é universal para Apple Silicon e Intel com macOS 14 ou posterior.

## Instalar pela Tailnet

1. **No Mac de origem**, abra **Tailnet → Criar link → Copiar link**. Envie o endereço somente aos destinatários desejados. Envie também o SHA-256 mostrado pelo app por um canal de confiança.
2. **No Mac de destino**, conecte o Tailscale e abra o link. Baixe o ZIP e confira o resultado de `shasum -a 256 ~/Downloads/Pushover-Agent-Mac.zip` com o remetente. Se houver qualquer diferença, pare.
3. Descompacte e mova **Pushover Agent.app** para **Aplicativos** ou **~/Applications**. A assinatura é local (ad hoc), sem notarização da Apple. Se o Gatekeeper bloquear a abertura, solicite uma distribuição assinada e notarizada ou compile o código revisado localmente.
4. **Pushover → Carregar ou configurar chaves** abre o Acesso às Chaves. Informe a chave do usuário, o token padrão e os tokens opcionais por agente. Clique em **Salvar chaves**. **Enviar teste** envia um alerta real.
5. Selecione o agente na barra lateral. Caso uma cópia anterior do plugin esteja ativa, desative-a primeiro. Clique em **Instalar hooks**. Revise pessoalmente os comandos no aplicativo de origem e inicie uma sessão nova. No Codex, procure **Configurações → Hooks** e revise **Stop** e **SessionEnd** para os alertas padrão. **PermissionRequest** é opcional.
6. Fechar a janela mantém o link na barra de menus, no ícone do sino. No Mac de origem, use o sino para copiar o endereço, reabrir o app, **Encerrar compartilhamento** ou **Sair do Pushover Agent**. As duas últimas opções interrompem o download. As instalações de destino continuam funcionando de forma independente.

O link requer que o Mac de origem permaneça ligado, acordado e conectado, com o app aberto. O Tailscale Serve usa HTTPS na porta 18443, o nome MagicDNS do Mac e as permissões da rede. A primeira conexão pode levar alguns segundos para obter o certificado. Qualquer dispositivo que já tenha acesso a essa porta na Tailnet pode baixar o pacote. O app não ativa o Funnel, não altera as regras da rede e não executa comandos nas máquinas de destino. O ZIP contém somente o app. Nunca inclua o endereço privado, credenciais ou arquivos de configuração em issues ou commits.

## Integrações locais

| Tela | Arquivo do usuário | Eventos do Pushover |
| --- | --- | --- |
| Codex e sessões de código do ChatGPT com Codex | `~/.codex/hooks.json` | Stop, SessionEnd, PermissionRequest |
| Claude Code | `~/.claude/settings.json` | Stop, SessionEnd, PermissionRequest |
| Cursor | `~/.cursor/hooks.json` | afterAgentResponse, sessionEnd |
| Gemini CLI | `~/.gemini/settings.json` | AfterAgent, SessionEnd, Notification |

Em cada tela, **Hooks do usuário** lista os comandos configurados no arquivo local, inclusive de terceiros, sem imprimir o conteúdo. É possível pausar, reativar ou restaurar a alteração anterior. Antes de editar um hook de terceiros, use **Mostrar arquivo** para identificar o comando. O app recusa uma restauração se detectar alterações externas conflitantes. O botão **Remover** na integração remove os hooks nativos do Pushover. Os arquivos de projetos, políticas administradas e hooks incluídos em outros plugins ficam sob controle do aplicativo de origem.

As sessões de código do ChatGPT compartilham os hooks do Codex. Conversas comuns do ChatGPT não estão integradas. O Cursor pode importar plugins do Claude Code. Confira as duas origens ao migrar. O app exibe as cópias detectadas no Cursor em modo de consulta.

Por padrão, o app só avisa quando a resposta final parece uma pergunta direta ou quando o agente sinaliza o fim da sessão. Eventos repetidos usam o identificador da sessão para evitar duplicações. A classificação depende do texto enviado pelo agente. As respostas de rotina e os pedidos de permissão ficam desligados. A entrega de alertas depende dos eventos e das permissões da versão instalada de cada agente.

**Conteúdo, som e destino** permite ocultar trechos da resposta, projeto e URL, configurar prefixo, dispositivo, som, prioridade e um modelo de URL. Links locais do Codex não são links públicos para o celular. A chave e os tokens são locais ao Mac. Campos vazios podem usar as variáveis de ambiente do processo, conforme o [guia de credenciais](../plugins/pushover-agent/README.md#requirements). As preferências não secretas e a cópia de segurança dos hooks ficam em `~/Library/Application Support/Pushover Agent/`. Os próprios comandos de terceiros podem conter dados privados. Não compartilhe essa pasta.

## Atualizar

- **App em Swift e hooks nativos** — obtenha o novo ZIP pela Tailnet após a atualização no Mac de origem. Confira a soma, encerre o app no destino e substitua-o no mesmo local. Se os eventos mudarem, use **Reinstalar** e revise os comandos. Verifique o acesso às chaves após substituir uma versão assinada localmente.
- **Plugin anterior do Codex** — a tela **Atualizações** instala ou atualiza a versão testada de `pushover-agent@personal` em `codex/stable`, opcionalmente a cada seis horas pelo launchd. Essa opção usa Git, Node.js 18+ e a CLI do Codex. O plugin usa variáveis de ambiente próprias. Desative o agendamento antes de trocar para os hooks nativos ou remover o app.
- **Outras plataformas** — a página privada também oferece instruções para o [instalador do plugin para Codex CLI](https://github.com/ramirm-notch/pushover-agent/releases/tag/v0.3.0). Use `node install.mjs install` e `node install.mjs update` para operações manuais. O app gráfico e o agendamento via launchd exigem macOS.

## Compilar e verificar com um agente local

Use uma cópia revisada deste repositório e Xcode com Swift 5.10 ou superior. Execute os comandos abaixo na raiz do repositório.

```sh
swift test --package-path macOS
swift macOS/Build.swift
codesign --verify --strict --all-architectures "macOS/dist/Pushover Agent.app"
```

O empacotador monta as duas arquiteturas e assina a versão local. Para instalar em um Mac novo, copie o bundle verificado para `~/Applications`. Preserve qualquer instalação existente até verificar o caminho e confirmar a substituição. Nunca aprove os hooks pelo usuário nem replique credenciais.

Com o app encerrado, inicie um compartilhamento autorizado diretamente na barra de menus com `open "$HOME/Applications/Pushover Agent.app" --args --share-in-menu`. O comando não cria uma tarefa de início de sessão. Se o app já estiver aberto, use **Tailnet → Criar link**.

Um pedido que pode ser enviado ao agente da máquina de destino segue abaixo.

> Compile o Pushover Agent pelo guia macOS/README.md desta revisão, rode os testes, verifique a assinatura e instale o app em ~/Applications. Se já existir uma instalação, confira a versão e os hooks antes de substituí-la. Abra o app e indique onde configurar o Pushover e revisar os hooks. Preserve as integrações de terceiros. Não envie notificações de teste nem compartilhe credenciais.

Para verificar a instalação do plugin opcional sem modificá-la, execute `"$HOME/Applications/Pushover Agent.app/Contents/MacOS/PushoverAgent" --plugin-status`.

Para testar a janela em uma sessão gráfica de desenvolvimento, execute `swift run --package-path macOS PushoverAgent --check-window` com a configuração de depuração. O teste usa uma URL fictícia sem abrir uma porta, fecha a janela e verifica se o sino continua ativo após seis segundos. Confira a saída `SHARING_AFTER_CLOSE`.
