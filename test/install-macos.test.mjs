import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const INSTALL_SH = path.join(ROOT, 'scripts', 'install.sh');
const UNINSTALL_SH = path.join(ROOT, 'scripts', 'uninstall.sh');
const FAKE_AGENT = path.join(ROOT, 'test', 'fake-agent.sh');

test('install.sh and uninstall.sh manage macOS WorkBuddy MCP config and self-check', {
  skip: process.platform === 'win32',
}, () => {
  const tmpHome = fs.mkdtempSync(path.join(os.tmpdir(), 'wb-mac-install-'));
  const repoDir = path.join(tmpHome, 'my-repo');
  const installDir = path.join(tmpHome, 'installed');
  const stateDir = path.join(tmpHome, 'state');
  fs.mkdirSync(repoDir, { recursive: true });

  // Seed an existing WorkBuddy mcp.json to verify preservation and backup.
  const wbDir = path.join(tmpHome, '.workbuddy');
  const wbMcp = path.join(wbDir, 'mcp.json');
  fs.mkdirSync(wbDir, { recursive: true });
  fs.writeFileSync(
    wbMcp,
    JSON.stringify({ mcpServers: { existing: { type: 'stdio', command: '/bin/echo', args: [] } } }, null, 2),
    'utf8',
  );

  try {
    const installRes = spawnSync(
      'bash',
      [
        INSTALL_SH,
        '--workspace-roots', repoDir,
        '--cursor-bin', FAKE_AGENT,
        '--install-dir', installDir,
        '--state-dir', stateDir,
      ],
      {
        env: { ...process.env, HOME: tmpHome },
        encoding: 'utf8',
        timeout: 30000,
      },
    );
    assert.equal(installRes.status, 0, `install.sh failed:\n${installRes.stdout}\n${installRes.stderr}`);
    assert.match(installRes.stdout, /Self-check passed/);

    // Existing entry preserved + new entry registered + backup created.
    const parsed = JSON.parse(fs.readFileSync(wbMcp, 'utf8'));
    assert.ok(parsed.mcpServers.existing, 'existing MCP entry should be preserved');
    const entry = parsed.mcpServers['wb-cursor-bridge'];
    assert.ok(entry, 'wb-cursor-bridge should be registered');
    assert.equal(entry.type, 'stdio');
    assert.equal(entry.env.CURSOR_BIN, FAKE_AGENT);
    assert.equal(entry.env.CURSOR_BRIDGE_WORKSPACE_ROOTS, fs.realpathSync(repoDir));
    assert.equal(entry.env.CURSOR_BRIDGE_EXTRA_ARGS, '--trust');

    const backups = fs.readdirSync(wbDir).filter((f) => f.startsWith('mcp.json.bak.'));
    assert.ok(backups.length >= 1, 'original mcp.json should be backed up');

    // Uninstall with --purge removes entry, installDir, and stateDir while preserving existing MCP.
    const uninstallRes = spawnSync(
      'bash',
      [
        UNINSTALL_SH,
        '--install-dir', installDir,
        '--state-dir', stateDir,
        '--purge',
      ],
      {
        env: { ...process.env, HOME: tmpHome },
        encoding: 'utf8',
        timeout: 15000,
      },
    );
    assert.equal(uninstallRes.status, 0, `uninstall.sh failed:\n${uninstallRes.stdout}\n${uninstallRes.stderr}`);

    const after = JSON.parse(fs.readFileSync(wbMcp, 'utf8'));
    assert.ok(after.mcpServers.existing, 'existing MCP entry should remain after uninstall');
    assert.equal(after.mcpServers['wb-cursor-bridge'], undefined, 'wb-cursor-bridge should be removed');
    assert.equal(fs.existsSync(installDir), false, 'installDir should be removed');
    assert.equal(fs.existsSync(stateDir), false, 'stateDir should be purged');
  } finally {
    fs.rmSync(tmpHome, { recursive: true, force: true });
  }
});
