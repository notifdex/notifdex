import pathlib
import re
import sqlite3
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]


def strip_line_comments(text: str) -> list[tuple[int, str]]:
    result: list[tuple[int, str]] = []
    for idx, line in enumerate(text.splitlines(), start=1):
        stripped = line.lstrip()
        if stripped.startswith("//"):
            continue
        result.append((idx, line))
    return result


class ArchivePlaneGuardrailsContractTests(unittest.TestCase):
    """Structural security & isolation guardrails for Epic #432 (Archive Plane + Phase 2 Unified Reply Plane)."""

    def test_cloudkit_and_capture_sync_never_reference_archive_plane(self):
        protected_files = [
            ROOT / "Sources" / "NotifdexCore" / "CloudKitSyncTransport.swift",
            ROOT / "Sources" / "NotifdexCore" / "CaptureStoreSync.swift",
        ]
        forbidden_tokens = [
            "archive.sqlite",
            "ArchiveStore",
            "ArchiveDatabase",
            "NotifdexArchive",
        ]
        violations: list[str] = []
        for path in protected_files:
            self.assertTrue(path.is_file(), f"Missing protected sync file: {path.relative_to(ROOT)}")
            rel = path.relative_to(ROOT)
            for lineno, line in strip_line_comments(path.read_text(encoding="utf-8")):
                for token in forbidden_tokens:
                    if token in line:
                        violations.append(f"{rel}:{lineno}: forbidden Archive Plane reference '{token}' -> {line.strip()}")
        self.assertEqual(violations, [], "\n".join(violations))

    def test_archive_schema_contains_zero_secret_or_credential_columns(self):
        schema_path = ROOT / "Sources" / "NotifdexArchive" / "archive-schema.sql"
        self.assertTrue(schema_path.is_file(), "Missing Sources/NotifdexArchive/archive-schema.sql")
        sql = schema_path.read_text(encoding="utf-8")

        conn = sqlite3.connect(":memory:")
        try:
            conn.executescript(sql)
            tables = sorted(
                row[0]
                for row in conn.execute(
                    "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'"
                ).fetchall()
            )
            expected_tables = sorted([
                "connector_accounts",
                "archive_conversations",
                "archive_messages",
                "archive_participants",
                "connector_cursors",
                "observation_archive_links",
                "writing_style_profiles",
                "reply_outbox",
            ])
            self.assertEqual(tables, expected_tables)

            forbidden_substrings = (
                "token",
                "secret",
                "password",
                "passwd",
                "credential",
                "api_key",
                "private_key",
                "bearer",
                "oauth",
                "pat",
            )
            allowed_exact = {("connector_cursors", "cursor_token")}
            violations: list[str] = []
            for table in tables:
                for row in conn.execute(f"PRAGMA table_info({table})").fetchall():
                    col = str(row[1]).lower()
                    if (table, col) in allowed_exact:
                        continue
                    for sub in forbidden_substrings:
                        if sub in col:
                            violations.append(f"{table}.{col} matches forbidden secret/credential pattern '{sub}'")
            self.assertEqual(violations, [], "\n".join(violations))
        finally:
            conn.close()

    def test_mcp_protocol_and_server_expose_zero_archive_write_or_mutation_tools(self):
        mcp_proto = (ROOT / "Sources" / "NotifdexCore" / "AgentMCPProtocol.swift").read_text(encoding="utf-8")
        mcp_main = (ROOT / "Sources" / "NotifdexMCP" / "main.swift").read_text(encoding="utf-8")
        package_swift = (ROOT / "Package.swift").read_text(encoding="utf-8")

        # Verify expected read-only archive tools are present.
        self.assertIn('"list_conversations"', mcp_proto)
        self.assertIn('"get_conversation_thread"', mcp_proto)

        # Extract all tool names declared in AgentMCPProtocol.swift dictionary schemas ("name": "<tool>").
        declared_tools = re.findall(r'"name"\s*:\s*"([a-z0-9_]+)"', mcp_proto)
        self.assertTrue(declared_tools, "Expected MCP tool declarations in AgentMCPProtocol.swift")
        self.assertIn("list_conversations", declared_tools)
        self.assertIn("get_conversation_thread", declared_tools)

        forbidden_verbs = (
            "send",
            "reply",
            "draft",
            "write",
            "post",
            "delete",
            "remove",
            "mutate",
            "update",
            "create",
            "connect",
            "disconnect",
            "sync",
        )
        violations: list[str] = []
        for tool in declared_tools:
            parts = tool.split("_")
            if any(part in forbidden_verbs for part in parts):
                violations.append(f"Forbidden write/mutation MCP tool declared: '{tool}'")
        self.assertEqual(violations, [], "\n".join(violations))

        # Ensure Package.swift's NotifdexMCP target NEVER depends on NotifdexConnectors.
        mcp_target_match = re.search(
            r'\.executableTarget\s*\(\s*name:\s*"NotifdexMCP"\s*,\s*dependencies:\s*\[([^\]]*)\]',
            package_swift,
            re.DOTALL,
        )
        self.assertIsNotNone(mcp_target_match, "Expected NotifdexMCP executableTarget in Package.swift")
        self.assertNotIn("NotifdexConnectors", mcp_target_match.group(1))

        # Ensure Sources/NotifdexMCP/ and AgentMCPProtocol.swift NEVER reference connectors or write paths.
        mcp_forbidden_refs = (
            "NotifdexConnectors",
            "GitHubReplyConnector",
            "NativeReplyConnector",
            "ReplyRouter",
            "readOnly: false",
            "upsertAccount",
            "upsertMessages",
            "deleteAccount",
            "insertOptimisticReply",
            "recordHandoffReply",
        )
        mcp_ref_violations: list[str] = []
        mcp_files = sorted((ROOT / "Sources" / "NotifdexMCP").rglob("*.swift")) + [
            ROOT / "Sources" / "NotifdexCore" / "AgentMCPProtocol.swift"
        ]
        for swift_file in mcp_files:
            rel = swift_file.relative_to(ROOT)
            for lineno, line in strip_line_comments(swift_file.read_text(encoding="utf-8")):
                for token in mcp_forbidden_refs:
                    if token in line:
                        mcp_ref_violations.append(f"{rel}:{lineno}: forbidden MCP reference '{token}' -> {line.strip()}")
        self.assertEqual(mcp_ref_violations, [], "\n".join(mcp_ref_violations))

    def test_connectors_keychain_only_and_github_write_boundary(self):
        connectors_dir = ROOT / "Sources" / "NotifdexConnectors"
        self.assertTrue(connectors_dir.is_dir(), "Missing Sources/NotifdexConnectors")

        keychain_path = connectors_dir / "KeychainTokenStore.swift"
        self.assertTrue(keychain_path.is_file(), "Missing KeychainTokenStore.swift")
        keychain_src = keychain_path.read_text(encoding="utf-8")
        self.assertIn(
            "kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly",
            keychain_src,
            "KeychainTokenStore must pin kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly",
        )

        # Connectors must never persist tokens in UserDefaults or SQLite directly.
        connector_violations: list[str] = []
        for swift_file in sorted(connectors_dir.rglob("*.swift")):
            rel = swift_file.relative_to(ROOT)
            for lineno, line in strip_line_comments(swift_file.read_text(encoding="utf-8")):
                if re.search(r"\bUserDefaults\b", line):
                    connector_violations.append(f"{rel}:{lineno}: UserDefaults is forbidden in connectors -> {line.strip()}")
                if re.search(r"\bsqlite3_", line):
                    connector_violations.append(f"{rel}:{lineno}: direct SQLite access is forbidden in connectors -> {line.strip()}")
        self.assertEqual(connector_violations, [], "\n".join(connector_violations))

        # GitHub read-only files (all files EXCEPT GitHubReplyConnector.swift) MUST remain strictly GET-only.
        github_dir = connectors_dir / "Providers" / "GitHub"
        self.assertTrue(github_dir.is_dir(), "Missing Sources/NotifdexConnectors/Providers/GitHub")
        github_files = sorted(github_dir.rglob("*.swift"))
        self.assertTrue(github_files, "Expected Swift files in Providers/GitHub")

        forbidden_any_write_re = re.compile(r'"\s*(POST|PATCH|PUT|DELETE)\s*"')
        forbidden_reply_write_re = re.compile(r'"\s*(PATCH|PUT|DELETE)\s*"')
        http_violations: list[str] = []
        saw_reply_connector = False
        for swift_file in github_files:
            rel = swift_file.relative_to(ROOT)
            src = swift_file.read_text(encoding="utf-8")
            if swift_file.name == "GitHubReplyConnector.swift":
                saw_reply_connector = True
                # GitHubReplyConnector allows ONLY POST for /issues/ comments; zero PATCH/PUT/DELETE.
                self.assertIn("/issues/", src, "GitHubReplyConnector must target /issues/ comment creation")
                self.assertIn("/comments", src, "GitHubReplyConnector must target /comments endpoint")
                for lineno, line in strip_line_comments(src):
                    if forbidden_reply_write_re.search(line):
                        http_violations.append(
                            f"{rel}:{lineno}: PATCH/PUT/DELETE forbidden in GitHubReplyConnector -> {line.strip()}"
                        )
            else:
                for lineno, line in strip_line_comments(src):
                    if forbidden_any_write_re.search(line):
                        http_violations.append(
                            f"{rel}:{lineno}: non-GET HTTP method forbidden in read-only GitHub file -> {line.strip()}"
                        )
        self.assertTrue(saw_reply_connector, "Expected GitHubReplyConnector.swift in Providers/GitHub")
        self.assertEqual(http_violations, [], "\n".join(http_violations))

    def test_reply_drafting_is_strictly_on_device_with_zero_network_calls(self):
        drafting_targets = [
            ROOT / "Sources" / "NotifdexConnectors" / "ReplyDraftEngine.swift",
            *sorted((ROOT / "Sources" / "NotifdexConnectors" / "Drafting").rglob("*.swift")),
        ]
        self.assertGreaterEqual(len(drafting_targets), 2, "Expected ReplyDraftEngine.swift and Drafting/*.swift")

        forbidden_network_patterns = [
            (re.compile(r"\bURLSession\b"), "URLSession is forbidden in on-device drafting"),
            (re.compile(r"\bURLRequest\b"), "URLRequest is forbidden in on-device drafting"),
            (re.compile(r"\bNSURLConnection\b"), "NSURLConnection is forbidden in on-device drafting"),
            (re.compile(r"\bNWConnection\b"), "NWConnection is forbidden in on-device drafting"),
            (re.compile(r"\bCFHTTPMessage\b"), "CFHTTPMessage is forbidden in on-device drafting"),
        ]
        violations: list[str] = []
        for swift_file in drafting_targets:
            self.assertTrue(swift_file.is_file(), f"Missing drafting source: {swift_file}")
            rel = swift_file.relative_to(ROOT)
            for lineno, line in strip_line_comments(swift_file.read_text(encoding="utf-8")):
                for regex, reason in forbidden_network_patterns:
                    if regex.search(line):
                        violations.append(f"{rel}:{lineno}: {reason} -> {line.strip()}")
        self.assertEqual(violations, [], "\n".join(violations))

    def test_archive_and_connectors_follow_zero_pii_logging_guardrails(self):
        banned_patterns = [
            (re.compile(r"\bNSLog\s*\("), "NSLog() is banned"),
            (re.compile(r"\bos_log\s*\("), "os_log() is banned"),
            (re.compile(r"\bdebugPrint\s*\("), "debugPrint() is banned"),
            (re.compile(r"\bdump\s*\("), "dump() is banned"),
            (re.compile(r"(?<![A-Za-z0-9_])print\s*\("), "print() is banned"),
            (re.compile(r"privacy\s*:\s*\.public\b"), "privacy: .public is banned"),
            (re.compile(r"\btry!"), "try! is banned"),
            (re.compile(r"\bsqlite3_errmsg\b"), "raw sqlite3_errmsg() is banned in Archive Plane"),
            (re.compile(r"\bCloudKitSyncTransport\b"), "CloudKitSyncTransport is forbidden in Archive Plane"),
        ]
        violations: list[str] = []
        for base in (ROOT / "Sources" / "NotifdexArchive", ROOT / "Sources" / "NotifdexConnectors"):
            for swift_file in sorted(base.rglob("*.swift")):
                rel = swift_file.relative_to(ROOT)
                for lineno, line in strip_line_comments(swift_file.read_text(encoding="utf-8")):
                    for regex, reason in banned_patterns:
                        if regex.search(line):
                            violations.append(f"{rel}:{lineno}: {reason} -> {line.strip()}")
        self.assertEqual(violations, [], "\n".join(violations))

    def test_local_collectors_strict_sandbox_isolation_from_ios_core_mcp_and_connectors(self):
        # 1. Zero references to NotifdexLocalCollectors, chat.db, or ChatStorage.sqlite anywhere under ios/.
        ios_dir = ROOT / "ios"
        self.assertTrue(ios_dir.is_dir(), "Missing ios/ directory")
        forbidden_ios_tokens = ("NotifdexLocalCollectors", "chat.db", "ChatStorage.sqlite")
        ios_violations: list[str] = []
        for path in sorted(ios_dir.rglob("*")):
            if not path.is_file():
                continue
            if path.suffix not in {".swift", ".pbxproj", ".plist", ".entitlements", ".xcconfig"}:
                continue
            rel = path.relative_to(ROOT)
            text = path.read_text(encoding="utf-8", errors="ignore")
            for lineno, line in enumerate(text.splitlines(), start=1):
                for token in forbidden_ios_tokens:
                    if token in line:
                        ios_violations.append(f"{rel}:{lineno}: forbidden iOS local-collector reference '{token}'")
        self.assertEqual(ios_violations, [], "\n".join(ios_violations))

        # 2. Package.swift: NotifdexLocalCollectors MUST NEVER appear in products, NotifdexCore deps,
        #    NotifdexMCP deps, or NotifdexConnectors deps, and MUST be excluded from NotifdexCore.
        package_swift = (ROOT / "Package.swift").read_text(encoding="utf-8")

        products_match = re.search(r"products:\s*\[(.*?)\]\s*,\s*targets:", package_swift, re.DOTALL)
        self.assertIsNotNone(products_match, "Expected products block in Package.swift")
        self.assertNotIn("NotifdexLocalCollectors", products_match.group(1))

        core_match = re.search(
            r'\.target\s*\(\s*name:\s*"NotifdexCore"\s*,\s*dependencies:\s*\[([^\]]*)\](.*?)\bsources:',
            package_swift,
            re.DOTALL,
        )
        self.assertIsNotNone(core_match, "Expected NotifdexCore target in Package.swift")
        self.assertNotIn("NotifdexLocalCollectors", core_match.group(1))
        self.assertIn('"Sources/NotifdexLocalCollectors"', core_match.group(2))

        for target_name in ("NotifdexMCP", "NotifdexConnectors"):
            target_match = re.search(
                rf'name:\s*"{target_name}"\s*,\s*dependencies:\s*\[([^\]]*)\]',
                package_swift,
                re.DOTALL,
            )
            self.assertIsNotNone(target_match, f"Expected {target_name} target in Package.swift")
            self.assertNotIn(
                "NotifdexLocalCollectors",
                target_match.group(1),
                f"{target_name} must never depend on NotifdexLocalCollectors",
            )

    def test_linear_connector_is_strictly_read_only_graphql_queries_only(self):
        linear_dir = ROOT / "Sources" / "NotifdexConnectors" / "Providers" / "Linear"
        self.assertTrue(linear_dir.is_dir(), "Missing Sources/NotifdexConnectors/Providers/Linear")
        linear_files = sorted(linear_dir.rglob("*.swift"))
        self.assertTrue(linear_files, "Expected Swift files in Providers/Linear")

        mutation_re = re.compile(r"mutation", re.IGNORECASE)
        forbidden_http_re = re.compile(r'"\s*(PATCH|PUT|DELETE)\s*"')
        http_url_re = re.compile(r"https?://[^\s\"']+")
        violations: list[str] = []
        saw_graphql_endpoint = False

        for swift_file in linear_files:
            rel = swift_file.relative_to(ROOT)
            for lineno, line in strip_line_comments(swift_file.read_text(encoding="utf-8")):
                if mutation_re.search(line):
                    violations.append(f"{rel}:{lineno}: GraphQL mutation reference forbidden in read-only Linear pilot -> {line.strip()}")
                if forbidden_http_re.search(line):
                    violations.append(f"{rel}:{lineno}: PATCH/PUT/DELETE forbidden in read-only Linear pilot -> {line.strip()}")
                for url_match in http_url_re.finditer(line):
                    url = url_match.group(0)
                    if url.startswith("https://api.linear.app/graphql"):
                        saw_graphql_endpoint = True
                    elif not url.startswith("https://linear.app/"):
                        violations.append(f"{rel}:{lineno}: unexpected non-GraphQL endpoint '{url}'")

        self.assertTrue(saw_graphql_endpoint, "Expected https://api.linear.app/graphql endpoint in Linear provider")
        self.assertEqual(violations, [], "\n".join(violations))

    def test_local_collectors_strictly_macos_readonly_and_zero_pii(self):
        local_dir = ROOT / "Sources" / "NotifdexLocalCollectors"
        self.assertTrue(local_dir.is_dir(), "Missing Sources/NotifdexLocalCollectors")
        swift_files = sorted(local_dir.rglob("*.swift"))
        self.assertTrue(swift_files, "Expected Swift files in Sources/NotifdexLocalCollectors")

        banned_patterns = [
            (re.compile(r"\bSQLITE_OPEN_READWRITE\b"), "SQLITE_OPEN_READWRITE is forbidden in passive local collectors"),
            (re.compile(r"\bSQLITE_OPEN_CREATE\b"), "SQLITE_OPEN_CREATE is forbidden in passive local collectors"),
            (re.compile(r"\bNSLog\s*\("), "NSLog() is banned"),
            (re.compile(r"\bos_log\s*\("), "os_log() is banned"),
            (re.compile(r"\bdebugPrint\s*\("), "debugPrint() is banned"),
            (re.compile(r"\bdump\s*\("), "dump() is banned"),
            (re.compile(r"(?<![A-Za-z0-9_])print\s*\("), "print() is banned"),
            (re.compile(r"privacy\s*:\s*\.public\b"), "privacy: .public is banned"),
            (re.compile(r"\btry!"), "try! is banned"),
            (re.compile(r"\bsqlite3_errmsg\b"), "raw sqlite3_errmsg() is banned"),
            (re.compile(r"\bCloudKitSyncTransport\b"), "CloudKitSyncTransport is forbidden"),
        ]
        saw_readonly_flag = False
        violations: list[str] = []

        for swift_file in swift_files:
            rel = swift_file.relative_to(ROOT)
            src = swift_file.read_text(encoding="utf-8")
            non_empty_lines = [ln.strip() for ln in src.splitlines() if ln.strip()]
            if not non_empty_lines or non_empty_lines[0] != "#if os(macOS)" or non_empty_lines[-1] != "#endif":
                violations.append(f"{rel}: every file in NotifdexLocalCollectors must be wrapped in #if os(macOS) ... #endif")
            for lineno, line in strip_line_comments(src):
                if "SQLITE_OPEN_READONLY" in line:
                    saw_readonly_flag = True
                for regex, reason in banned_patterns:
                    if regex.search(line):
                        violations.append(f"{rel}:{lineno}: {reason} -> {line.strip()}")

        self.assertTrue(saw_readonly_flag, "Expected SQLITE_OPEN_READONLY in Sources/NotifdexLocalCollectors")
        self.assertEqual(violations, [], "\n".join(violations))


if __name__ == "__main__":
    unittest.main()
