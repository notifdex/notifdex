import re
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
WEBSITE = ROOT / "website"
INFRA = ROOT / "infra" / "cloudflare"
WORKFLOWS = ROOT / ".github" / "workflows"


class WebsiteAndCloudflareInfraContractTests(unittest.TestCase):
    def test_website_build_and_check_scripts_pass(self):
        build = subprocess.run(
            ["npm", "run", "build"],
            cwd=WEBSITE,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(build.returncode, 0, msg=build.stdout + build.stderr)

        check = subprocess.run(
            ["npm", "run", "check"],
            cwd=WEBSITE,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(check.returncode, 0, msg=check.stdout + check.stderr)

    def test_website_avoids_rolodex_branding_and_includes_required_links(self):
        src_dir = WEBSITE / "src"
        text_suffixes = {".html", ".css", ".js", ".svg", ".txt", ".xml", ""}
        combined = "\n".join(
            path.read_text(encoding="utf-8")
            for path in sorted(src_dir.iterdir())
            if path.is_file() and path.suffix in text_suffixes
        )
        self.assertIsNone(re.search(r"\brolodex\b", combined, re.IGNORECASE))
        self.assertIsNone(re.search(r"@gmail\.com\b", combined, re.IGNORECASE))

        self.assertTrue((src_dir / "app-icon.png").is_file())
        self.assertTrue((src_dir / "favicon.png").is_file())

        index_html = (src_dir / "index.html").read_text(encoding="utf-8")
        self.assertIn('rel="canonical" href="https://notifdex.com/"', index_html)
        self.assertIn("/app-icon.png", index_html)
        self.assertIn("https://github.com/notifdex/notifdex#run-the-menu-bar-app", index_html)
        self.assertIn("https://github.com/notifdex/notifdex/issues", index_html)
        self.assertIn('id="update-command"', index_html)
        self.assertIn("brew update &amp;&amp; brew upgrade --cask notifdex", index_html)
        self.assertIn('id="copy-update-btn"', index_html)
        self.assertIn("https://apps.apple.com/us/app/notifdex/id6840114374", index_html)
        self.assertIn("Requires iOS 27 / iPadOS 27 or later", index_html)
        self.assertIn('id="ios-setup"', index_html)
        self.assertIn('href="/ios-setup"', index_html)
        self.assertIn('id="demo-ios-stage"', index_html)
        self.assertIn('id="demo-ipad-stage"', index_html)
        self.assertIn('id="demo-watch-stage"', index_html)
        self.assertIn('data-preview-platform="ios"', index_html)
        self.assertIn('data-preview-platform="ipad"', index_html)
        self.assertIn('data-preview-platform="watchos"', index_html)
        self.assertIn('id="mac-menubar-popover"', index_html)
        self.assertIn('id="watch-complications-strip"', index_html)
        self.assertIn('id="watch-wrist-down-toggle"', index_html)
        self.assertIn("Includes Apple Watch app &amp; complications", index_html)
        self.assertIn("watchOS (Companion)", index_html)
        self.assertNotIn('id="ios-walkthrough-video"', index_html)
        self.assertIn('id="how-it-works-diagram"', index_html)
        self.assertIn("arch-privacy-boundary", index_html)
        self.assertIn("CaptureNotificationIntent", index_html)
        self.assertIn("notifdex-mcp", index_html)
        self.assertIn('href="/privacy.html"', index_html)
        self.assertIn('href="mailto:support@notifdex.com"', index_html)

        ios_setup_html = (src_dir / "ios-setup.html").read_text(encoding="utf-8")
        self.assertIn('rel="canonical" href="https://notifdex.com/ios-setup"', ios_setup_html)
        self.assertIn("https://apps.apple.com/us/app/notifdex/id6840114374", ios_setup_html)
        self.assertIn("https://www.icloud.com/shortcuts/0ab793f12ebe4879a276d377e8cf3666", ios_setup_html)
        self.assertIn("Requires iOS 27 / iPadOS 27 or later", ios_setup_html)
        self.assertIn('id="ios-walkthrough-video"', ios_setup_html)
        self.assertIn('src="/ios-setup-walkthrough.mp4"', ios_setup_html)
        self.assertIn('poster="/ios-setup-poster.jpg"', ios_setup_html)
        self.assertIn('id="theme-toggle"', ios_setup_html)
        self.assertIn('id="watchos-setup"', ios_setup_html)
        self.assertIn('href="mailto:support@notifdex.com"', ios_setup_html)
        cta_pos = ios_setup_html.find('class="shortcut-cta-box"')
        video_slot_pos = ios_setup_html.find('id="ios-setup-video-slot"')
        steps_pos = ios_setup_html.find('class="walkthrough-steps"')
        fallback_pos = ios_setup_html.find('class="setup-fallback"')
        self.assertGreater(cta_pos, -1)
        self.assertLess(cta_pos, video_slot_pos)
        self.assertLess(video_slot_pos, steps_pos)
        self.assertLess(steps_pos, fallback_pos)

        styles_css = (src_dir / "styles.css").read_text(encoding="utf-8")
        self.assertIn("scroll-margin-top:", styles_css)
        self.assertIn(".site-header.is-hidden", styles_css)
        self.assertIn(".site-header.is-hidden:has(:focus-visible)", styles_css)
        self.assertIn('html[data-theme="dark"]', styles_css)
        app_js = (src_dir / "app.js").read_text(encoding="utf-8")
        self.assertIn('classList.toggle("is-hidden"', app_js)
        self.assertIn('id="theme-toggle"', index_html)
        community_copy_rule = re.search(r"\.community-strip-copy\s*\{([^}]*)\}", styles_css)
        self.assertIsNotNone(community_copy_rule, "styles.css missing .community-strip-copy rule")
        self.assertIn("flex:", community_copy_rule.group(1))
        self.assertIn("min-width: 0;", community_copy_rule.group(1))

        headers = (src_dir / "_headers").read_text(encoding="utf-8")
        self.assertIn("https://notifdex.pages.dev/*", headers)
        self.assertIn("https://*.notifdex.pages.dev/*", headers)
        self.assertIn("X-Robots-Tag: noindex, nofollow", headers)

        redirects = (src_dir / "_redirects").read_text(encoding="utf-8")
        self.assertIn("/slack https://join.slack.com/t/notifdex/shared_invite/", redirects)
        self.assertIn("/x https://x.com/notifdex", redirects)
        self.assertIn("/mcp /agents 301", redirects)
        agents_html = (src_dir / "agents.html").read_text(encoding="utf-8")
        self.assertIn('rel="canonical" href="https://notifdex.com/agents"', agents_html)
        self.assertIn("Trusted Execution Environment (TEE)", agents_html)
        self.assertIn("Google Drive", agents_html)
        self.assertIn("notifdex-mcp", agents_html)
        self.assertIn('id="theme-toggle"', agents_html)
        self.assertIn('href="mailto:support@notifdex.com"', agents_html)
        for page_html in (index_html, ios_setup_html, agents_html):
            self.assertIn('href="/slack"', page_html)
            self.assertIn('href="/x"', page_html)
            self.assertIn("data-setup-dropdown", page_html)
            self.assertIn('href="/agents"', page_html)

        privacy_html = (src_dir / "privacy.html").read_text(encoding="utf-8")
        for required in (
            "iCloud.com.notifdex.shared",
            "Private Database",
            "Off by default",
            "Hidden",
            "One-tap revocation",
            'href="mailto:support@notifdex.com"',
            'href="mailto:hello@notifdex.com"',
        ):
            self.assertIn(required, privacy_html)

        faq_html = (src_dir / "faq.html").read_text(encoding="utf-8")
        self.assertIn("iOS companion", faq_html)
        self.assertIn("Apple Watch companion app", faq_html)
        self.assertIn("iCloud.com.notifdex.shared", faq_html)
        self.assertIn('href="/ios-setup"', faq_html)
        self.assertIn('href="mailto:support@notifdex.com"', faq_html)

        updates_html = (src_dir / "updates.html").read_text(encoding="utf-8")
        self.assertIn('href="mailto:support@notifdex.com"', updates_html)
        self.assertIn('href="/ios-setup"', updates_html)
        self.assertIn("Storage &amp; Cleanup", updates_html)
        self.assertIn("platform-watchos", updates_html)
        self.assertIn("swipe-to-delete", updates_html)

        # Consistency guards (#288): no stale iOS 18 / iOS 26 strings on landing/setup pages,
        # no stale UI navigation paths, and OG/Twitter metadata across all public pages.
        macos_setup_html = (src_dir / "macos-setup.html").read_text(encoding="utf-8")
        for page_name, html in (
            ("index.html", index_html),
            ("macos-setup.html", macos_setup_html),
            ("ios-setup.html", ios_setup_html),
        ):
            self.assertIsNone(
                re.search(r"\b(?:iOS|iPadOS)\s*(?:18|26)\b", html, re.IGNORECASE),
                f"{page_name} contains stale iOS 18 / iOS 26 reference (#288)",
            )
        for page_name, html in (
            ("index.html", index_html),
            ("macos-setup.html", macos_setup_html),
            ("ios-setup.html", ios_setup_html),
            ("faq.html", faq_html),
            ("privacy.html", privacy_html),
        ):
            self.assertIsNone(
                re.search(r"Recovery\s*(?:&rarr;|→)\s*iOS\s*(?:&amp;|&)\s*iCloud Sync", html, re.IGNORECASE),
                f"{page_name} contains stale 'Recovery → iOS & iCloud Sync' path",
            )
            self.assertIsNone(
                re.search(r"Setup\s*(?:&rarr;|→)\s*iCloud Sync", html, re.IGNORECASE),
                f"{page_name} contains stale 'Setup → iCloud Sync' path",
            )
        for page_name, html in (
            ("index.html", index_html),
            ("macos-setup.html", macos_setup_html),
            ("ios-setup.html", ios_setup_html),
            ("agents.html", agents_html),
            ("updates.html", updates_html),
            ("faq.html", faq_html),
            ("privacy.html", privacy_html),
        ):
            self.assertIn('property="og:title"', html, f"{page_name} missing og:title")
            self.assertIn('name="twitter:card"', html, f"{page_name} missing twitter:card")

        readme = (ROOT / "README.md").read_text(encoding="utf-8")
        self.assertNotIn("Recovery → Local Agent Access", readme)
        self.assertNotIn("relationship templates are planned", readme)
        ios_readme = (ROOT / "ios" / "README.md").read_text(encoding="utf-8")
        self.assertNotIn("Recovery → iOS & iCloud Sync", ios_readme)

    def test_opentofu_versions_lockfile_and_r2_backend_contract(self):
        version_pin = (INFRA / ".opentofu-version").read_text(encoding="utf-8").strip()
        self.assertRegex(version_pin, r"^\d+\.\d+\.\d+$")

        lockfile = (INFRA / ".terraform.lock.hcl").read_text(encoding="utf-8")
        self.assertIn('provider "registry.opentofu.org/cloudflare/cloudflare"', lockfile)

        backend_example = (INFRA / "backend.hcl.example").read_text(encoding="utf-8")
        self.assertIn('bucket                      = "notifdex-tfstate"', backend_example)
        self.assertNotIn("ie-tfstate", backend_example)
        self.assertIn("use_lockfile                = true", backend_example)

        main_tf = (INFRA / "main.tf").read_text(encoding="utf-8")
        for required_snippet in (
            'resource "cloudflare_pages_project" "website"',
            'resource "cloudflare_pages_domain" "apex"',
            'resource "cloudflare_dns_record" "apex"',
            'resource "cloudflare_dns_record" "www"',
            'resource "cloudflare_ruleset" "canonical_redirects"',
            'phase       = "http_request_dynamic_redirect"',
            "preserve_query_string = true",
            "status_code           = 301",
            'setting_id = "ssl"',
            'setting_id = "always_use_https"',
            'setting_id = "min_tls_version"',
            'path_includes                  = ["website/*"]',
        ):
            self.assertIn(required_snippet, main_tf)
        # Cloudflare Pages watch paths use single-* wildcards (matching '/'); '**' silently skips all builds.
        self.assertNotIn('"website/**"', main_tf)

    def test_workflows_and_gitignore_isolate_website_and_protect_infra_applies(self):
        version_pin = (INFRA / ".opentofu-version").read_text(encoding="utf-8").strip()

        website_ci = (WORKFLOWS / "website-ci.yml").read_text(encoding="utf-8")
        self.assertIn('"website/**"', website_ci)
        self.assertIn("npm run build", website_ci)
        self.assertIn("npm run check", website_ci)

        infra_ci = (WORKFLOWS / "cloudflare-infra.yml").read_text(encoding="utf-8")
        self.assertIn(f'tofu_version: "{version_pin}"', infra_ci)
        self.assertIn("tofu fmt -check", infra_ci)
        self.assertIn("tofu validate", infra_ci)
        self.assertIn("environment: cloudflare-prod", infra_ci)
        self.assertIn("github.ref == 'refs/heads/main'", infra_ci)
        self.assertIn("group: cloudflare-infra", infra_ci)
        self.assertIn("cancel-in-progress: false", infra_ci)
        self.assertIn("confirm_commit", infra_ci)
        self.assertEqual(infra_ci.count('TF_VAR_enable_email_routing: "true"'), 2)
        self.assertEqual(
            infra_ci.count(
                "TF_VAR_email_routing_destination: ${{ secrets.EMAIL_ROUTING_DESTINATION }}"
            ),
            2,
        )
        self.assertIn('test -n "${TF_VAR_email_routing_destination}"', infra_ci)

        gitignore = (ROOT / ".gitignore").read_text(encoding="utf-8")
        for ignored in (
            "website/dist/",
            "infra/**/.terraform/",
            "infra/**/*.tfstate",
            "infra/**/backend.hcl",
            "infra/**/*.tfvars",
        ):
            self.assertIn(ignored, gitignore)

    def test_cloudflare_email_routing_infra_contract_and_privacy(self):
        email_tf = (INFRA / "email_routing.tf").read_text(encoding="utf-8")
        for required_snippet in (
            'resource "cloudflare_email_routing_settings"',
            'resource "cloudflare_email_routing_dns"',
            'resource "cloudflare_email_routing_address"',
            'resource "cloudflare_email_routing_rule"',
            'resource "cloudflare_email_routing_catch_all"',
            'resource "cloudflare_dns_record" "dmarc"',
            "enabled = false",
            '_dmarc.${var.canonical_domain}',
            'type    = "TXT"',
            "v=DMARC1; p=none;",
            "proxied = false",
            "ttl     = 1",
        ):
            self.assertIn(required_snippet, email_tf)

        # Cloudflare's POST /zones/{zone_id}/email/routing/dns rejects `name` for the zone apex
        # (422 code 2007: must be a subdomain); omit `name` when targeting the apex.
        dns_block_match = re.search(
            r'resource "cloudflare_email_routing_dns" "apex" \{(.*?)\n\}',
            email_tf,
            re.DOTALL,
        )
        self.assertIsNotNone(dns_block_match)
        self.assertNotIn("name", dns_block_match.group(1))

        # Cloudflare DNS record comments must be <= 100 characters (400 code 9313).
        dmarc_block_match = re.search(
            r'resource "cloudflare_dns_record" "dmarc" \{(.*?)\n\}',
            email_tf,
            re.DOTALL,
        )
        self.assertIsNotNone(dmarc_block_match)
        dmarc_comment_match = re.search(r'comment\s*=\s*"([^"]*)"', dmarc_block_match.group(1))
        self.assertIsNotNone(dmarc_comment_match)
        self.assertLessEqual(
            len(dmarc_comment_match.group(1)),
            100,
            msg=f"DMARC DNS record comment exceeds 100 chars ({len(dmarc_comment_match.group(1))})",
        )

        variables_tf = (INFRA / "variables.tf").read_text(encoding="utf-8")
        for required_var in (
            'variable "enable_email_routing"',
            'variable "email_routing_destination"',
            "sensitive   = true",
            'variable "email_routing_aliases"',
            '"support"',
            '"hello"',
        ):
            self.assertIn(required_var, variables_tf)

        outputs_tf = (INFRA / "outputs.tf").read_text(encoding="utf-8")
        self.assertIn('output "email_routing_aliases"', outputs_tf)
        self.assertNotIn("email_routing_destination", outputs_tf)

        tfvars_example = (INFRA / "terraform.tfvars.example").read_text(encoding="utf-8")
        self.assertIn("enable_email_routing", tfvars_example)
        self.assertIn("email_routing_aliases", tfvars_example)
        self.assertIn("TF_VAR_email_routing_destination", tfvars_example)

        for path in sorted(INFRA.iterdir()):
            if path.is_file() and path.suffix in {".tf", ".hcl", ".example", ".md"}:
                content = path.read_text(encoding="utf-8")
                self.assertIsNone(
                    re.search(r"@gmail\.com\b", content, re.IGNORECASE),
                    msg=f"Hardcoded @gmail.com address found in {path.name}",
                )
