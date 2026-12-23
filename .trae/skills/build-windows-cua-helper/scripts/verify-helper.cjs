#!/usr/bin/env node
// Direct-protocol verifier for a DSH Windows CUA helper exe.
//
// It spawns `<exe> --serve` (the mode that owns the lifetime Job and starts the
// shared server), reads the first stdout ready frame to obtain the named-pipe
// endpoint, completes the protocol hello, then runs:
//   listApps -> getApp -> listWindows -> getState -> screenshot
// for matching on-screen windows and writes the PNGs to <outDir>.
//
// The flow is read-only: no clicks, no keyboard input, no window mutation.
//
// Usage:
//   node verify-helper.cjs <helperExe> <outDir> [maxTargets=4] [nameRegex]
//
// Exit codes:
//   0 - protocol flow completed; individual screenshots may still have failed
//       (useful for A/B comparison against an official helper that rejects them)
//   1 - startup, handshake, or argument/harness failure

const { spawn, spawnSync } = require('node:child_process');
const { createHash, randomUUID } = require('node:crypto');
const net = require('node:net');
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');

const exe = process.argv[2];
if (!exe) {
  console.error('ERROR: missing <helperExe> argument');
  console.error('Usage: node verify-helper.cjs <helperExe> <outDir> [maxTargets=4] [nameRegex]');
  process.exit(1);
}
if (!fs.existsSync(exe)) {
  console.error(`ERROR: helper exe not found: ${exe}`);
  process.exit(1);
}

const outDir = process.argv[3] || path.join(os.tmpdir(), 'dsh-cua-verify');
const maxTargets = Math.max(1, Number.parseInt(process.argv[4] || '4', 10) || 4);
const patternSource = process.argv[5]
  || 'edge|bilibili|哔哩|trae|chrome|explorer|资源管理|firefox|electron';
let targetRegex;
try {
  targetRegex = new RegExp(patternSource, 'i');
} catch (error) {
  console.error(`ERROR: invalid nameRegex ${JSON.stringify(patternSource)}: ${error.message}`);
  process.exit(1);
}

fs.mkdirSync(outDir, { recursive: true });

const runtimeKey = createHash('sha256').update(fs.readFileSync(exe)).digest('hex');
const instanceId = randomUUID().replace(/-/g, ''); // 32 lowercase hex chars

const serve = spawn(exe, [
  '--serve',
  '--instance-id', instanceId,
  '--runtime-key', runtimeKey,
  '--connect-timeout-ms', '120000',
  '--grace-ms', '5000',
], { stdio: ['pipe', 'pipe', 'pipe'], windowsHide: true });

let fatal = false;
serve.stderr.on('data', (chunk) => process.stderr.write(`[serve-stderr] ${chunk}`));
serve.on('exit', (code, signal) => console.log(`[serve exit] code=${code} signal=${signal}`));

let serveStdout = '';
let readyFrame = null;
serve.stdout.on('data', (chunk) => {
  serveStdout += chunk.toString('utf8');
  const newline = serveStdout.indexOf('\n');
  if (newline >= 0 && !readyFrame) {
    const line = serveStdout.slice(0, newline).trim();
    try {
      readyFrame = JSON.parse(line);
    } catch {
      console.log(`[serve stdout] ${line}`);
    }
  }
});

function waitForReady(timeoutMs = 30000) {
  return new Promise((resolve, reject) => {
    const started = Date.now();
    const timer = setInterval(() => {
      if (readyFrame && readyFrame.endpoint) {
        clearInterval(timer);
        resolve(readyFrame);
      } else if (Date.now() - started > timeoutMs) {
        clearInterval(timer);
        reject(new Error(`serve ready timeout; stdout=${serveStdout.slice(0, 500)}`));
      }
    }, 100);
  });
}

// Mirrors the hello config used by the production TypeScript runtime.
const helloConfig = {
  maxRequestBytes: 1048576,
  maxResponseBytes: 67108864,
  axTimeoutMs: 30000,
  textEventIntervalMs: 0,
  screenshotTimeoutMs: 30000,
  timeoutMs: 30000,
  graceMs: 5000,
  pollIntervalMs: 25,
  maxClickHoldMs: 1000,
  maxDiffNotifications: 50,
  recentActivityWindowMs: 30000,
  inputGap: {
    show: 'off',
    activate: { quietForMs: 1000, maxWaitMs: 4000, events: 'keyboard' },
    useSystemInput: { quietForMs: 500, maxWaitMs: 1000, events: 'all' },
  },
};

function connectPipe(endpoint) {
  return new Promise((resolve, reject) => {
    const socket = net.createConnection(endpoint);
    let buffer = '';
    const waiters = [];

    socket.on('connect', () => resolve({
      request(value) {
        socket.write(`${JSON.stringify(value)}\n`);
        return new Promise((res, rej) => waiters.push({ res, rej }));
      },
      end() {
        try { socket.end(); } catch { /* already closed */ }
      },
    }));
    socket.on('data', (chunk) => {
      buffer += chunk.toString('utf8');
      let newline;
      while ((newline = buffer.indexOf('\n')) >= 0) {
        const line = buffer.slice(0, newline).trim();
        buffer = buffer.slice(newline + 1);
        if (!line) continue;
        const message = JSON.parse(line);
        const waiter = waiters.shift();
        if (!waiter) {
          console.log(`[unsolicited] ${line.slice(0, 200)}`);
        } else if (message.error) {
          waiter.rej(Object.assign(
            new Error(message.error.message || JSON.stringify(message.error)),
            { code: message.error.code },
          ));
        } else {
          waiter.res(message.result ?? message);
        }
      }
    });
    socket.on('error', reject);
  });
}

function killTree(pid) {
  if (!pid) return;
  try {
    spawnSync('taskkill', ['/PID', String(pid), '/T', '/F'], { stdio: 'ignore' });
  } catch { /* best effort */ }
}

let seq = 0;

async function main() {
  const ready = await waitForReady();
  console.log(`SERVE_READY pid=${ready.pid} endpoint=${ready.endpoint}`);
  const pipe = await connectPipe(ready.endpoint);

  const hello = await pipe.request({
    type: 'hello', protocol: 1, runtimeKey, config: helloConfig,
  });
  console.log(`HELLO ${JSON.stringify(hello).slice(0, 200)}`);

  const request = (method, params = {}) =>
    pipe.request({ id: String(++seq), method, params });

  const caps = await request('getCapabilities');
  console.log(`CAPS ${JSON.stringify(caps).slice(0, 400)}`);

  const apps = await request('listApps');
  console.log(`APPS ${apps
    .map((app) => `${app.name}(${app.id ?? app.pid})`)
    .slice(0, 20)
    .join(' | ')}`);

  const targets = [];
  for (const app of apps) {
    const selector = app.id
      ?? (app.bundleId || (app.isRunning && app.pid !== undefined ? String(app.pid) : app.name));
    let appRes;
    try {
      appRes = await request('getApp', { selector });
    } catch {
      continue;
    }
    let windows = [];
    try {
      windows = await request('listWindows', { appHandle: appRes.appHandle });
    } catch {
      continue;
    }
    for (const win of windows) {
      if (win.isOnScreen && win.title && targetRegex.test(`${app.name} ${win.title}`)) {
        targets.push({ appName: app.name, appHandle: appRes.appHandle, win });
      }
    }
  }

  console.log(`TARGETS\n  ${targets
    .map((t) => `${t.appName}:${t.win.windowId}:${t.win.title.slice(0, 42)}@${t.win.bounds?.width}x${t.win.bounds?.height}`)
    .join('\n  ')}`);

  const results = [];
  for (const target of targets.slice(0, maxTargets)) {
    const { appHandle, win } = target;
    let shot;
    let lastError;
    for (let attempt = 1; attempt <= 3; attempt += 1) {
      try {
        await request('getState', {
          appHandle, windowId: win.windowId, maxElements: 50, maxDepth: 4,
        });
        shot = await request('screenshot', { appHandle, windowId: win.windowId });
        break;
      } catch (error) {
        lastError = error;
        console.log(`SHOT ${win.windowId} attempt ${attempt} failed: [${error.code || ''}] ${String(error.message).slice(0, 180)}`);
        await new Promise((resolve) => setTimeout(resolve, 1000));
      }
    }

    if (shot) {
      const file = path.join(outDir, `dsh-verify-shot-${win.windowId}.png`);
      fs.writeFileSync(file, Buffer.from(shot.data, 'base64'));
      const info = {
        windowId: win.windowId,
        title: win.title.slice(0, 60),
        dims: `${shot.pixelWidth}x${shot.pixelHeight}`,
        bounds: `${shot.bounds.width}x${shot.bounds.height}@${shot.bounds.x},${shot.bounds.y}`,
        bytes: fs.statSync(file).size,
        file,
      };
      results.push(info);
      console.log(`SHOT_OK ${JSON.stringify(info)}`);
    } else {
      results.push({
        windowId: win.windowId,
        error: `${lastError?.code || ''} ${String(lastError?.message || '').slice(0, 180)}`,
      });
    }
  }

  console.log(`SUMMARY ${JSON.stringify(results)}`);
  pipe.end();
}

main().catch((error) => {
  fatal = true;
  console.error(`FAILED ${error.code || ''} ${error.message}`);
}).finally(() => {
  killTree(serve.pid);
  setTimeout(() => process.exit(fatal ? 1 : 0), 1500);
});
