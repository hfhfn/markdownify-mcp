# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Package manager

Use **Bun**, not pnpm/npm/yarn (`bun install`, `bun run build`, `bun test`).

## Setup

`bun install` runs `preinstall.js`, which shells out to `setup.sh` / `setup.bat` to create `.venv` and install `markitdown[all]>=0.1.5`. The Python venv is required at runtime — `markitdown` (a Python CLI) is the actual conversion engine; this project is a thin MCP wrapper around it. If the venv is missing, `_markitdown` falls back to `markitdown` on `PATH`, or to `MARKITDOWN_PATH` if set.

## Common commands

- `bun run build` — `tsc` to `dist/` then `chmod +x dist/*.js`
- `bun run dev` — `tsc --watch`
- `bun start` — runs `bun dist/index.js` (build first)
- `bun test` — runs all `*.test.ts` files via `bun:test`
- `bun test src/utils.test.ts` — run a single test file
- `bun test --test-name-pattern "fromRepo"` — filter by test name
- Several `Markdownify.fromRepo` tests hit real GitHub repos with 60–120 s timeouts; they require network and will fail offline.
- The image-to-markdown test asserts `result.text.trim() === ""` because `markitdown` returns whitespace for images without an LLM vision config — this is expected, not a bug.

## Architecture

**Request flow.** `src/index.ts` boots a `StdioServerTransport` and connects an MCP `Server` from `src/server.ts`. The server registers two handlers:

1. `ListToolsRequestSchema` returns every export of `src/tools.ts` (each is a `ToolSchema.parse(...)` literal).
2. `CallToolRequestSchema` parses args with a single shared Zod schema (`{ filepath?, url?, branch?, compress? }`) and **dispatches by tool name in a switch statement** (`src/server.ts:43-93`). All file-input tools share one branch that calls `Markdownify.toMarkdown({ filePath })`; all url-input tools share another that calls `Markdownify.toMarkdown({ url })`. `git-repo-to-markdown` and `get-markdown-file` are the two special cases.

**This means adding a new conversion tool is a two-step change**: export it from `src/tools.ts`, then add its `name` to the appropriate `case` group in `src/server.ts`. There's no per-tool handler file.

**Markdownify class** (`src/Markdownify.ts`) is static-only and has three entry points:

- `toMarkdown({ filePath?, url? })` — for URLs, fetches with `safeFetch` (manual redirect handling, max 10 hops, validates each hop), saves to `os.tmpdir()`, runs `markitdown`, deletes the temp file. For files, calls `assertPathAllowed` then `markitdown`.
- `fromRepo({ repoUrl, branch?, compress? })` — shells out to `repomix --remote ... --stdout`. Resolves the binary via `resolveRepomixPath` (env var → `node_modules/.bin/repomix` → PATH).
- `get({ filePath })` — reads a `.md`/`.markdown` file directly, no conversion.

`_markitdown` uses `execFile` (not `exec`) — no shell, so arguments aren't interpreted. It also detects unconverted HTML output (a JS-rendered SPA that markitdown couldn't parse) via `isUnconvertedHtml` and rejects it as an error rather than returning raw HTML.

**Security boundary** (`src/utils.ts`):

- `validateUrl` blocks non-http(s) schemes and private/loopback/link-local IPs (via `private-ip`) — SSRF guard. Called on every redirect hop in `safeFetch`.
- `validateRepoUrl` blocks shell metacharacters, flag injection (`--help`), and non-http(s) schemes via `repomix.isValidRemoteValue`.
- `assertPathAllowed` enforces `MD_ALLOWED_PATHS` (path-delimiter list, `:` POSIX / `;` Windows). When unset, no restriction. `MD_SHARE_DIR` is a deprecated single-dir fallback. Path checks normalize and resolve before comparing, so `..` traversal is blocked.

When adding any new tool that takes a filepath, **call `assertPathAllowed` after `expandHome`** before touching the file — both `toMarkdown` and `get` already do this.

## Environment variables

| Var | Default | Purpose |
|---|---|---|
| `MARKITDOWN_PATH` | `<root>/.venv/bin/markitdown` (or `Scripts\markitdown.exe` on Windows), then `markitdown` on PATH | Override for system-wide installs (`pipx install "markitdown[pdf]"`). |
| `REPOMIX_PATH` | `<root>/node_modules/.bin/repomix`, then PATH | Override for `git-repo-to-markdown`. |
| `MD_ALLOWED_PATHS` | unset | Sandbox file-input tools to a delimiter-separated list of dirs. |
| `MD_SHARE_DIR` | unset | Deprecated single-dir alias of `MD_ALLOWED_PATHS`. |

## Docker note

The published `mcp/markdownify` image installs only `markitdown[pdf]` (see `Dockerfile`). `audio-to-markdown` and `image-to-markdown` need the `[all]` extras and **will fail in the slim image** — use a local install for the full feature set. Pass container paths (e.g. `/data/foo.pdf`) to tools when running in Docker, not host paths.