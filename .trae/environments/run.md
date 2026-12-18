# Project run notes

Use the matching action in run.json for the current command, cwd and env.
Links are relative to this document; execution uses the action's cwd.

## Common prerequisites

- pnpm workspaces; run `pnpm install` before the first launch.
- package.json declares the Node engine `^24.22.3 || >=26.13.1`. Node v24.15.0
  prints an "Unsupported engine" warning but builds and serves correctly; the
  warning is not a hard failure.

## Action: web

- `pnpm run dev:web` runs `scripts/dev-web.ts --poll`: it executes
  `pnpm run build:artifacts` once, starts the TypeScript/tsdown/vite watchers,
  then serves through `dsh web` on port 3080. The forwarded `--no-open` flag
  keeps the launcher from opening a browser tab.
- A clean first build takes roughly 6–8 minutes before the server listens;
  later starts reuse incremental build caches.

### Evidence and interaction

- Readiness signal in the command output:
  `dsh web: http://127.0.0.1:3080/?token=<rotating-token>`. The token changes
  on every launch and is not recorded here.
- Opening the authenticated URL returns HTTP 200 with page title
  `DSH Local Build`; the bare root without a token returns HTTP 401.

### Cleanup

- Stop the tracked background command (or Ctrl-C in its terminal); the dev-web
  supervisor forwards the signal to every watcher and `dsh web`, releasing
  port 3080.
