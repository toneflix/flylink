# flyylink-cli

The admin CLI for the FlyLink server: `npm install -g @toneflix/flyylink-cli`. Setup and commands are in [docs/ADMIN.md](../../docs/ADMIN.md), releasing in [docs/RELEASING.md](../../docs/RELEASING.md#admin-cli).

```sh
npm install
npm run build      # dist/index.js
npm link           # this checkout as flyylink-cli, for trying changes
npm test           # builds, then runs it against the worker with an in-memory database
```

Command definitions are shared with the worker, in `web/worker/admin/protocol`.
