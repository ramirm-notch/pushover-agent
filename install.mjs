#!/usr/bin/env node
import { execFileSync } from "node:child_process";
import { randomUUID } from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const SOURCE = "https://github.com/ramirm-notch/pushover-agent.git";
const REF = "codex/stable";
const NAME = "pushover-agent";
const ID = NAME + "@personal";
const LABEL = "com.github.ramirm-notch.pushover-agent.update";
const SELF = fileURLToPath(import.meta.url);
const USAGE = "Usage: node install.mjs install [--auto] | update | status | disable-auto";

function readJson(file) {
  try {
    return JSON.parse(fs.readFileSync(file, "utf8"));
  } catch {
    return null;
  }
}

function sourceOf(market) {
  if (!market) return "absent";
  const { sourceType, source } = market.marketplaceSource ?? {};
  if (sourceType === "git" && source === SOURCE) {
    // The CLI list response omits the ref. Never upgrade an unverified branch.
    const metadata = path.join(market.root, ".codex-marketplace-install.json");
    const info = readJson(metadata);
    if (info?.source === SOURCE && info.ref_name === REF) return "stable";
    // Older CLI releases keep the branch only in the marketplace checkout.
    const head = path.join(market.root, ".git/HEAD");
    if (!fs.existsSync(metadata) && fs.existsSync(head) &&
        fs.readFileSync(head, "utf8").trim() === "ref: refs/heads/" + REF) return "stable";
    throw new Error("Cannot verify the codex/stable ref for personal. Check the Codex marketplace.");
  }
  if (sourceType === "local") {
    const catalog = readJson(path.join(market.root, ".agents/plugins/marketplace.json"));
    const entry = catalog?.plugins?.[0];
    if (catalog?.name === "personal" && catalog.plugins?.length === 1 && entry.name === NAME
      && entry.source?.source === "local" && entry.source.path === "./plugins/pushover-agent") return "local";
  }
  throw new Error("The personal marketplace belongs to another source. No changes made.");
}

function verifyCache(codexHome, plugin) {
  if (!plugin?.installed || !plugin.enabled || !/^\d+\.\d+\.\d+$/.test(plugin.version)) {
    throw new Error("Codex did not report an enabled, versioned pushover-agent@personal.");
  }
  const root = path.join(codexHome, "plugins/cache/personal", NAME, plugin.version);
  const manifest = readJson(path.join(root, ".codex-plugin/plugin.json"));
  if (manifest?.version !== plugin.version || manifest.name !== NAME ||
      !fs.existsSync(path.join(root, "scripts/pushover-notify.mjs"))) {
    throw new Error("Installed files do not match the reported version. Run install to repair.");
  }
}

function writePrivate(file, content) {
  fs.mkdirSync(path.dirname(file), { recursive: true, mode: 0o700 });
  const temp = file + "." + randomUUID();
  fs.writeFileSync(temp, content, { flag: "wx", mode: 0o600 });
  fs.renameSync(temp, file);
}

function xml(value) {
  return value.replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll(">", "&gt;");
}

function schedule({ home, codexHome, exec, platform }, action) {
  if (platform !== "darwin") return false;
  const domain = "gui/" + process.getuid();
  const target = domain + "/" + LABEL;
  const file = path.join(home, "Library/LaunchAgents", LABEL + ".plist");
  const copy = path.join(home, "Library/Application Support/Pushover Agent/install.mjs");
  const launch = (...args) => exec("/bin/launchctl", args, { stdio: "pipe", timeout: 15000 });
  let loaded = false;
  if (fs.existsSync(file) || action) {
    try {
      launch("print", target);
      loaded = true;
    } catch {
      // launchctl returns nonzero for a job that has not been loaded.
    }
  }
  if (!action) return loaded && fs.existsSync(file);
  if (action === "disable-auto") {
    if (loaded) launch("bootout", target);
    fs.rmSync(file, { force: true });
    fs.rmSync(copy, { force: true });
    return false;
  }
  // Keep only explicit executable directories. Never persist credentials or shell startup files.
  const bins = [path.dirname(process.execPath), "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"];
  const codexDir = process.env.PATH?.split(":").find(dir => path.isAbsolute(dir) && fs.existsSync(path.join(dir, "codex")));
  if (codexDir) bins.unshift(codexDir);
  const plist = `<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>Label</key><string>${LABEL}</string>
  <key>ProgramArguments</key><array>
    <string>${xml(process.execPath)}</string><string>${xml(copy)}</string><string>update</string>
  </array>
  <key>EnvironmentVariables</key><dict>
    <key>PATH</key><string>${xml([...new Set(bins)].join(":"))}</string>
    <key>CODEX_HOME</key><string>${xml(codexHome)}</string>
    <key>GIT_TERMINAL_PROMPT</key><string>0</string>
  </dict>
  <key>RunAtLoad</key><true/>
  <key>StartInterval</key><integer>21600</integer>
</dict></plist>\n`;
  const helper = fs.readFileSync(SELF);
  const previousJob = fs.existsSync(file) ? fs.readFileSync(file) : null;
  const previousHelper = fs.existsSync(copy) ? fs.readFileSync(copy) : null;
  if (loaded && previousJob?.toString() === plist && previousHelper?.equals(helper)) return true;
  if (loaded) launch("bootout", target);
  let started = false;
  try {
    writePrivate(copy, helper);
    writePrivate(file, plist);
    launch("bootstrap", domain, file);
    started = true;
    launch("print", target);
    return true;
  } catch {
    if (started) launch("bootout", target);
    for (const [dest, original] of [[file, previousJob], [copy, previousHelper]]) {
      if (original) writePrivate(dest, original);
      else fs.rmSync(dest, { force: true });
    }
    if (loaded && previousJob) launch("bootstrap", domain, file);
    throw new Error("Plugin installed, but launchd could not confirm the job. Retry install --auto from a logged-in Mac.");
  }
}

export function manage(args, {
  home = os.homedir(),
  codexHome = path.resolve(process.env.CODEX_HOME || path.join(home, ".codex")),
  platform = process.platform,
  exec = execFileSync,
} = {}) {
  const [action, flag] = args;
  const auto = action === "install" && flag === "--auto";
  if (!["install", "status", "update", "disable-auto"].includes(action) || args.length !== (auto ? 2 : 1)) {
    throw new Error(USAGE);
  }
  if ((auto || action === "disable-auto") && platform !== "darwin") {
    throw new Error("Automatic scheduling requires macOS. Use install and update for manual operation.");
  }
  const context = { home, codexHome, exec, platform };
  if (action === "disable-auto") schedule(context, action);
  function codex(...parts) {
    try {
      const data = exec("codex", ["plugin", ...parts, "--json"], {
        cwd: home, timeout: 90000, encoding: "utf8", stdio: "pipe", maxBuffer: 8 * 1024 * 1024,
        env: { HOME: home, CODEX_HOME: codexHome, PATH: process.env.PATH, GIT_TERMINAL_PROMPT: "0" },
      });
      const result = JSON.parse(data);
      if (result.errors?.length) throw new Error();
      return result;
    } catch {
      throw new Error("Codex plugin " + parts.slice(0, 2).join(" ") + " failed. Check the CLI, Git and network.");
    }
  }
  function inspect() {
    const { marketplaces } = codex("marketplace", "list");
    const { installed } = codex("list");
    if (!Array.isArray(marketplaces) || !Array.isArray(installed)) throw new Error("Unsupported Codex CLI response.");
    if (installed.some(p => p.name === NAME && p.enabled && p.pluginId !== ID)) {
      throw new Error("Another Pushover Agent copy is active. Resolve the duplicate in Codex first.");
    }
    const source = sourceOf(marketplaces.find(m => m.name === "personal"));
    return { source, plugin: installed.find(p => p.pluginId === ID) };
  }
  let { source, plugin } = inspect();
  if (action === "install" || action === "update") {
    if (action === "update" && (source !== "stable" || !plugin?.installed)) {
      throw new Error("No stable installation found. Run install first.");
    }
    if (action === "update" && !plugin.enabled) throw new Error("Plugin disabled. Update skipped.");
    if (source !== "stable") {
      codex("marketplace", "add", SOURCE, "--ref", REF);
    } else if (plugin?.enabled) {
      const result = codex("marketplace", "upgrade", "personal");
      // An up-to-date marketplace has no upgradedRoots.
      if (!result.selectedMarketplaces?.includes("personal")) throw new Error("Codex did not confirm the marketplace refresh.");
    }
    if (source !== "stable" || !plugin?.enabled) codex("add", ID);
    ({ source, plugin } = inspect());
    if (source !== "stable") throw new Error("Codex did not select the stable marketplace.");
    verifyCache(codexHome, plugin);
  }
  const autoUpdates = schedule(context, auto ? "install" : null);
  return { action, pluginId: ID, source, version: plugin?.version ?? null, enabled: Boolean(plugin?.enabled), autoUpdates };
}

if (process.argv[1] && fs.realpathSync(process.argv[1]) === SELF) {
  try {
    console.log(JSON.stringify(manage(process.argv.slice(2))));
  } catch (error) {
    console.error(JSON.stringify({ error: error.message }));
    process.exitCode = 1;
  }
}
