# Notifdex Plugin for Hermes Agent

Connects [Hermes Agent](https://github.com/NousResearch/hermes-agent) to your local-first macOS + iOS [Notifdex](https://notifdex.com/) notification archive over stdio MCP (`notifdex-mcp`).

## Requirements

1. macOS 14+ with Notifdex installed via Homebrew (`brew install --cask notifdex/tap/notifdex`), which installs both `Notifdex.app` and the `notifdex` / `notifdex-mcp` binaries on your `PATH`.
2. Explicitly enable Local Agent Access in `~/Library/Application Support/Notifdex/agent-access.json` (`chmod 600`):

```json
{
  "enabled": true,
  "maxLimit": 50
}
```

You can optionally restrict scope with `"allowedApps": ["Mail", "Messages"]` or `"allowedWorkspaceIDs": ["<workspace-uuid>"]`.

## Capabilities (Strictly Read-Only)

- `get_status`: Archive counts, schema version, and iCloud sync status (no private text).
- `list_notifications`: Bounded, cross-device-collapsed inbox/flagged/saved/follow-up alerts (excludes hidden alerts and Hide Rule matches).
- `search_notifications`: Local search across visible notifications.
- `list_today_followups`: Open follow-ups ordered by due date.
- `search_people`: People, workspace memberships, and handles.

All queries open `capture.db` with `SQLITE_OPEN_READONLY` and `PRAGMA query_only = ON`, so Hermes Agent can read safely while Notifdex captures and syncs in WAL mode without ever mutating your database.
