# PluginPushover

[Pushover Agent](plugins/pushover-agent/README.md) sends mobile alerts when Codex asks for input or ends a session. It also supports Claude Code, Cursor, and other agents with lifecycle hooks.

- [Install in Codex and enable automatic updates on macOS](plugins/pushover-agent/README.md#install-in-codex)
- [Configure Pushover credentials](plugins/pushover-agent/README.md#requirements)
- [Develop and verify a change](CONTRIBUTING.md)
- [Coding agent instructions](AGENTS.md)

## Set up another Mac

You can give a local coding agent this prompt once on each Mac.

```text
Install Pushover Agent for Codex from https://github.com/ramirm-notch/pushover-agent/tree/codex/stable
using node install.mjs install --auto. Keep only pushover-agent@personal active in Codex.
Stop and report any conflicting installation. Never copy secrets or automatically trust hooks.
Run node install.mjs status, report the installed version, and show me how to review the hooks.
```

Review `Stop` and `SessionEnd` yourself in **Settings → Hooks** after installation and whenever Codex requests a new review.

### Single-file installer for agents

[Download the latest installer and SHA256SUMS](https://github.com/ramirm-notch/pushover-agent/releases/latest) into a fresh directory. On a Mac with Node.js 18+, Git and the Codex CLI, run the following from that directory.

```sh
shasum -a 256 -c SHA256SUMS &&
  node install.mjs install --auto &&
  node install.mjs status
```

Use `node install.mjs update` for an immediate refresh or `node install.mjs disable-auto` to stop scheduled checks. The scheduler keeps a private copy of the installer. Run the latest installer again to update the scheduler itself. See the [agent setup guide](plugins/pushover-agent/README.md#install-in-codex) for manual installation and hook review.
