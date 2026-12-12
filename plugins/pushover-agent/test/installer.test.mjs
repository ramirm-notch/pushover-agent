import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";
import { manage } from "../../../install.mjs";

const installer = fileURLToPath(new URL("../../../install.mjs", import.meta.url));
const remote = "https://github.com/ramirm-notch/pushover-agent.git";
const id = "pushover-agent@personal";

function scenario(name, run) {
  test(name, () => {
    const home = fs.mkdtempSync(path.join(os.tmpdir(), "test agent & user-"));
    const codexHome = path.join(home, ".codex");
    const root = path.join(codexHome, ".tmp", "marketplaces", "personal");
    const state = { calls: [], installed: [], marketplaces: [], loaded: false };
    function write(file, value) {
      fs.mkdirSync(path.dirname(file), { recursive: true });
      fs.writeFileSync(file, JSON.stringify(value));
    }
    function catalog(sourceType, source, ref = "codex/stable") {
      state.marketplaces = [{ name: "personal", root, marketplaceSource: { sourceType, source } }];
      write(path.join(root, ".agents/plugins/marketplace.json"), {
        name: "personal", plugins: [{ name: "pushover-agent", source: { source: "local", path: "./plugins/pushover-agent" } }],
      });
      if (sourceType === "git") write(path.join(root, ".codex-marketplace-install.json"), { source, ref_name: ref });
    }
    function install(version) {
      state.installed = [{ pluginId: id, name: "pushover-agent", installed: true, enabled: true, version }];
      const dir = path.join(codexHome, "plugins/cache/personal/pushover-agent", version);
      write(path.join(dir, ".codex-plugin/plugin.json"), { name: "pushover-agent", version });
      write(path.join(dir, "scripts/pushover-notify.mjs"), {});
    }
    function exec(bin, args, options) {
      const cmd = args.filter(a => a !== "--json").join(" ");
      state.calls.push(cmd);
      if (bin === "/bin/launchctl") {
        if (args[0] === "print" && !state.loaded) throw new Error("Not loaded");
        if (args[0] === "bootstrap" && state.noGui) throw new Error("No GUI domain");
        if (args[0] === "bootstrap") state.loaded = true;
        if (args[0] === "bootout") state.loaded = false;
        return "";
      }
      assert.equal(options.cwd, home);
      assert.equal(options.env.CODEX_HOME, codexHome);
      assert.ok(args.includes("--json"));
      if (cmd === "plugin marketplace list") return JSON.stringify({ marketplaces: state.marketplaces });
      if (cmd === "plugin list") return JSON.stringify({ installed: state.installed });
      if (cmd === "plugin marketplace add " + remote + " --ref codex/stable") {
        catalog("git", remote);
        return JSON.stringify({ marketplaceName: "personal" });
      }
      if (cmd === "plugin add " + id) {
        install("0.3.0");
        return JSON.stringify({ pluginId: id, version: "0.3.0" });
      }
      if (cmd === "plugin marketplace upgrade personal") {
        const changed = !state.failure && !state.noRefresh && state.installed[0]?.version !== "0.3.1";
        if (changed) install("0.3.1");
        return JSON.stringify({
          selectedMarketplaces: state.noRefresh ? [] : ["personal"],
          errors: state.failure ? ["private-sentinel"] : [], upgradedRoots: changed ? [root] : [],
        });
      }
      throw new Error("Unexpected call " + cmd);
    }
    try {
      run({ home, state, catalog, install, root, call: (...args) => manage(args, { home, codexHome, exec, platform: "darwin" }) });
    } finally {
      fs.rmSync(home, { recursive: true, force: true });
    }
  });
}

scenario("first install pins the Git marketplace, verifies the cache and supports repeat updates", ({ call, state }) => {
  const result = call("install");
  assert.equal(result.version, "0.3.0");
  assert.equal(result.enabled, true);
  assert.equal(result.autoUpdates, false);
  assert.equal(call("update").version, "0.3.1");
  assert.equal(call("install").version, "0.3.1");
  assert.equal(state.calls.filter(c => c === "plugin add " + id).length, 1);
  assert.equal(call("status").version, "0.3.1");
});

scenario("only install migrates a compatible local catalog", ({ catalog, call, state, root, install }) => {
  catalog("local", root);
  install("0.2.4");
  assert.throws(() => call("update"), /install/i);
  assert.equal(call("install").version, "0.3.0");
  assert.equal(state.marketplaces[0].marketplaceSource.source, remote);
});

scenario("Codex 0.172 exposes the tracked branch through Git without a snapshot metadata file", ({ call, root }) => {
  call("install");
  fs.unlinkSync(path.join(root, ".codex-marketplace-install.json"));
  fs.mkdirSync(path.join(root, ".git"));
  const head = path.join(root, ".git/HEAD");
  fs.writeFileSync(head, "ref: refs/heads/codex/stable\n");
  assert.equal(call("update").version, "0.3.1");
  fs.writeFileSync(head, "ref: refs/heads/main\n");
  assert.throws(() => call("update"), /stable/);
});

scenario("unrelated catalogs, wrong Git refs and duplicate enabled copies are protected", ({ catalog, call, state, root }) => {
  catalog("local", root);
  fs.writeFileSync(path.join(root, ".agents/plugins/marketplace.json"), '{"name":"personal","plugins":[{"name":"other"}]}');
  assert.throws(() => call("install"), /personal/);
  catalog("git", "https://example.org/other.git");
  assert.throws(() => call("install"), /personal/);
  catalog("git", remote, "main");
  assert.throws(() => call("install"), /stable/);
  catalog("git", remote);
  state.installed = [{ name: "pushover-agent", pluginId: "pushover-agent@other", enabled: true }];
  assert.throws(() => call("install"), /another|duplicate/i);
  assert.ok(state.calls.every(c => c.endsWith("list")));
});

scenario("background updates never reinstall or enable a removed or disabled plugin", ({ call, state, install, catalog }) => {
  catalog("git", remote);
  assert.throws(() => call("update"), /install/i);
  install("0.3.0");
  state.installed[0].enabled = false;
  assert.throws(() => call("update"), /disabled/i);
  assert.ok(state.calls.every(c => c.endsWith("list")));
});

scenario("upgrade errors fail closed without echoing server data", ({ call, state }) => {
  call("install");
  state.failure = true;
  assert.throws(() => call("update"), e => /upgrade|update/i.test(e.message) && !e.message.includes("private-sentinel"));
  assert.equal(call("status").version, "0.3.0");
  state.failure = false;
  state.noRefresh = true;
  assert.throws(() => call("update"), /upgrade|refresh/i);
});

scenario("a failed launchd bootstrap leaves no persistent job", ({ call, home, state }) => {
  state.noGui = true;
  assert.throws(() => call("install", "--auto"), /launchd/);
  assert.deepEqual(fs.readdirSync(path.join(home, "Library/LaunchAgents")), []);
  assert.equal(call("status").autoUpdates, false);
});

scenario("macOS auto-updates are per-user, removable, and independent from the checkout", ({ call, home, state }) => {
  assert.equal(call("install", "--auto").autoUpdates, true);
  assert.equal(call("install", "--auto").autoUpdates, true);
  const agents = path.join(home, "Library/LaunchAgents");
  const jobs = fs.readdirSync(agents);
  assert.equal(jobs.length, 1);
  const plist = fs.readFileSync(path.join(agents, jobs[0]), "utf8");
  assert.match(plist, /<integer>21600<\/integer>/);
  assert.match(plist, /<key>RunAtLoad<\/key>\s*<true\/>/);
  assert.match(plist, /<string>update<\/string>/);
  assert.match(plist, /&amp;/);
  assert.doesNotMatch(plist, /PUSHOVER_|trusted_hash/);
  assert.equal(fs.readFileSync(path.join(home, "Library/Application Support/Pushover Agent/install.mjs"), "utf8"),
    fs.readFileSync(installer, "utf8"));
  assert.equal(state.loaded, true);
  assert.equal(call("disable-auto").autoUpdates, false);
  assert.equal(state.loaded, false);
  assert.equal(call("disable-auto").version, "0.3.1");
});

test("unknown operations fail with JSON and no secret reflection", () => {
  const result = spawnSync(process.execPath, [installer, "install", "--private-sentinel"], { encoding: "utf8", env: {} });
  assert.notEqual(result.status, 0);
  assert.match(JSON.parse(result.stderr).error, /usage/i);
  assert.doesNotMatch(result.stderr, /private-sentinel/);
});
