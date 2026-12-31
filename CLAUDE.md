# PDF Studio

Setup, checks and rules for changes are in [CONTRIBUTING.md](CONTRIBUTING.md). Follow them here too.

## Checks

The line below is the command that coding tools run to check a change. It covers the web app, the React viewer, the MCP
server and the Python server. It needs `npm install` in `web/`, `packages/react-viewer/` and `packages/mcp/`, and the Python
server's packages in `server/.venv`.
The Android and iOS tests are not part of it: see CONTRIBUTING.md.

gstack:verify: (cd web && npm run lint && npm run i18n:check && npm run build) && node mobile/i18n/build.mjs --check && (cd packages/react-viewer && npm run typecheck && npm test) && (cd packages/mcp && npm run typecheck && npm test) && (cd server && .venv/bin/python -m pytest -q)
