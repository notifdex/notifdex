# macOS ↔ iOS Feature Parity Audit

This matrix compares user-facing workflows across Notifdex for macOS (`Sources/NotifdexApp/`) and Notifdex for iOS (`ios/NotifdexiOS/`), tracking parity as of issue [#278](https://github.com/notifdex/notifdex/issues/278).

> **Legend:** `Parity` = full workflow available and synced; `Partial` = core read/write works with specific follow-up gaps noted; `Platform-specific` = intentionally unique to one OS.

## 1. People, Workspaces & Relationship Map

| Capability | macOS | iOS | Status & Notes |
| --- | --- | --- | --- |
| Workspace filtering (`All People` + workspaces) | Sidebar / workspace switcher | Scroll-away horizontal workspace chips + counts (`PeopleView`) | **Parity** (composes with `.searchable` + 1-tap `All People` reset) |
| Create workspaces | `ContactWorkspacesControl` / People bar | People `+` menu, `+ Workspace` chip, and inline in person sheets | **Parity** (syncs via CloudKit) |
| Assign / edit person workspaces | `ContactWorkspacesControl` | `PersonWorkspacesSheet` from `PersonProfileView` & Alert Detail | **Parity** (auto-selects active workspace when creating a person while filtered) |
| `List \| Map` toggle & People Map | `PeopleMapView` | Touch-friendly `PeopleMapView` (pinch/pan/tap-to-inspect, `7d`/`30d`/`90d`/`1y`, activity & category filters) | **Parity** (reuses `RelationshipNetwork` & `RelationshipMapLayout`) |
| Relationship profile controls (Pin, Manual Ring, Category, Exclude) | People inspector & Map | `PersonProfileView` & Map inspector sheet | **Parity** (syncs via `person_relationship_profiles`) |
| Alert-to-Person smart linking | `ContactSuggestions` banner + searchable picker + unified New Person | `ContactSuggestions` banner + `LinkExistingPersonSheet` + `NewPersonSheet` (workspaces + handle + "Remember this match") | **Parity** |
| Unified Channels (Handles + Auto-Match Rules + Conflicts) | `PersonChannelsSection` | `PersonProfileView` Channels section + `AddPersonHandleSheet` | **Parity** (reuses `PersonChannels.groups`) |
| Rename & Delete person | People section / profile | Swipe/context menu + `PersonProfileView` toolbar Rename & Delete | **Parity** |
| Relationship Templates (stages & milestones) | `PeopleSectionView` | Not yet surfaced on iOS | **Follow-up** (data syncs via CloudKit) |

## 2. Inbox

| Capability | macOS | iOS | Status & Notes |
| --- | --- | --- | --- |
| Scopes (`All`, `Unread`, `Flagged`, `Saved`, `Hidden`) | Sidebar sections + filter bar | Segmented scope picker in scroll-away header (`InboxView`) | **Parity** |
| App filtering | App filter pills / grouping | Scroll-away horizontal app chips with counts | **Parity** |
| Read / Unread, Flag, Save, Hide, Restore | Row actions, shortcuts, detail pane | Swipe actions, context menu, detail sheet | **Parity** |
| Hide Rules management & Undo banner | Hide Rules modal + undo banner | `HideRulesSheet` + undo banner | **Parity** |
| Linked-person display on rows | `InboxListView` | `HybridInboxRowView` & `TodayView` (#258) | **Parity** |
| Multi-select & bulk triage actions | Top-left bulk action bar (#276) | Not yet on iOS | **Follow-up** (candidate for iOS Edit Mode multi-select) |
| Open in source app | `InboxDestination` (Messages, WhatsApp, web URLs) | Not yet on iOS | **Follow-up** |

## 3. Today (Follow-ups)

| Capability | macOS | iOS | Status & Notes |
| --- | --- | --- | --- |
| Schedule / update / complete follow-ups | Alert detail & Today list | `HybridNotificationDetailSheet` + `TodayView` swipe/tap to complete | **Parity** |
| Linked-person display & overdue styling | Today list | `TodayView` | **Parity** |
| Quick Snooze presets (`+1h`, `Tomorrow`, `Next Week`) | Today quick actions (#172) | DatePicker in detail sheet only | **Follow-up** (add swipe/menu snooze presets on iOS) |
| Bulk Today actions | Multi-select bulk bar (#237, #276) | Not yet on iOS | **Follow-up** |

## 4. Notes

| Capability | macOS | iOS | Status & Notes |
| --- | --- | --- | --- |
| Create / edit / delete / search Personal Notes | `NotesSectionView` | `NotesView` | **Parity** |
| Personal Note folders (create/filter/assign/delete) | One-level folders + Unfiled | Folder badge displayed read-only; no folder filter/picker/CRUD yet | **Follow-up** (high-value quick win for iOS) |
| People Notes access | Dedicated People Notes view + Person profile | Accessible via `PersonProfileView` | **Partial** (consider a Personal / People Notes filter in `NotesView`) |

## 5. Sync, Capture & Settings

| Capability | macOS | iOS | Status & Notes |
| --- | --- | --- | --- |
| Opt-in CloudKit Sync (Pair, Auto-Sync, Sync Now, Devices, Revoke) | Settings modal | `SettingsView` ("Desktop ↔ iOS Sync") | **Parity** |
| Storage & Cleanup (usage breakdown, per-app, sample, selective, compact) | `StorageManagementView` | `StorageManagementView` | **Parity** |
| Community & Support links | User Guide & menus | `SettingsView` (`CommunitySupportLinks`) | **Parity** |
| Capture source | Accessibility Notification Center + optional FDA | iOS Shortcuts (`CaptureNotificationIntent`) + `CaptureSetupView` | **Platform-specific** |
| Appearance Studio & Local Agent Access (MCP) | macOS App Center | Not applicable on iOS | **Platform-specific** |
