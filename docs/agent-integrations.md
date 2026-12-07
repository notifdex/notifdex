# Local AI Agent Integrations (`notifdex` CLI & `notifdex-mcp`)

Notifdex exposes a strictly read-only, bounded local interface over `NotifdexCore` so local AI agents (**OpenClaw**, **Hermes Agent**, **Claude Code**, **Cursor**, and any MCP-compatible client) can query your denoised macOS + iOS notification archive without Full Disk Access or cloud scraping.

## Privacy & Safety Guarantees

Formally verified by [`spec/AgentReadBoundary.tla`](../spec/AgentReadBoundary.tla):

- **Opt-in by default (`AgentScopeRespected`):** Headless access is disabled until you opt in via `~/Library/Application Support/Notifdex/agent-access.json` (`0600`).
- **Hidden alerts never leak (`HiddenNeverLeaksToAgent`):** Individually hidden alerts and active app/title/body Hide Rules are excluded across **every** scope (`inbox`, `flagged`, `saved`, `followUps`, `person`, and `search`).
- **Strictly read-only (`ReadOnlyAgentCannotMutateCore`):** Both `notifdex` and `notifdex-mcp` open `capture.db` with `SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX` and `PRAGMA query_only = ON`, safely sharing SQLite WAL snapshots alongside `NotifdexApp` and `HybridSync`.
- **Prompt-injection framing:** Every returned notification JSON object sets `"untrustedNotificationContent": true` with structured `provenanceBadges` and `channels` metadata.

## Opt-In Configuration (`agent-access.json`)

Create `~/Library/Application Support/Notifdex/agent-access.json` (`chmod 600`):

```json
{
  "enabled": true,
  "allowedApps": ["Mail", "Messages", "Slack"],
  "maxLimit": 50
}
```

Omit `allowedApps` or `allowedWorkspaceIDs` to allow all visible apps or workspaces. `notifdex-mcp` reloads `agent-access.json` on every tool call so revoking access (`"enabled": false`) takes effect immediately.

## CLI Quick Reference (`notifdex`)

```bash
notifdex metadata --json
notifdex status --json
notifdex inbox --unread --app Messages --since 2026-01-01T00:00:00Z --limit 25 --json
notifdex search "design review" --limit 20 --json
notifdex today --limit 25 --json
notifdex people --query "Maya" --json
```

Pass `--allow-read` for one-off interactive terminal usage when `agent-access.json` is disabled.

## MCP Configuration (Claude Code / Cursor / OpenClaw / Hermes)

```json
{
  "mcpServers": {
    "notifdex": {
      "command": "notifdex-mcp",
      "args": []
    }
  }
}
```

## Ecosystem Connectors

- **OpenClaw (`CrawlBar` / `CrawlKit`):** Copy [`integrations/openclaw/crawlbar-notifdex.json`](../integrations/openclaw/crawlbar-notifdex.json) to `~/.crawlbar/apps/notifdex.json`.
- **OpenClaw (`ClawHub` Skill):** [`integrations/openclaw/SKILL.md`](../integrations/openclaw/SKILL.md).
- **Hermes Agent:** [`integrations/hermes/plugin.json`](../integrations/hermes/plugin.json) and [`integrations/hermes/README.md`](../integrations/hermes/README.md).
