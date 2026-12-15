import { createHash } from "node:crypto";
import { existsSync, readFileSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const rootDir = path.resolve(__dirname, "..");
const distDir = path.join(rootDir, "dist");

const failures = [];

function assert(condition, message) {
  if (!condition) {
    failures.push(message);
  }
}

const requiredFiles = [
  "index.html",
  "macos-setup.html",
  "ios-setup.html",
  "agents.html",
  "updates.html",
  "faq.html",
  "privacy.html",
  "404.html",
  "styles.css",
  "app.js",
  "app-icon.png",
  "apple-touch-icon.png",
  "favicon.png",
  "macos-setup-1-launch.jpg",
  "macos-setup-2-accessibility.jpg",
  "macos-setup-3-apps.jpg",
  "macos-setup-4-iphone-forwarding.jpg",
  "macos-setup-5-silent-recovery.jpg",
  "macos-setup-6-agents.jpg",
  "ios-setup-walkthrough.mp4",
  "ios-setup-poster.jpg",
  "og-card.svg",
  "_headers",
  "_redirects",
  "robots.txt",
  "sitemap.xml",
];

for (const rel of requiredFiles) {
  assert(existsSync(path.join(distDir, rel)), `Missing built file: dist/${rel}`);
}

if (failures.length === 0) {
  const indexHtml = readFileSync(path.join(distDir, "index.html"), "utf8");
  const macosSetupHtml = readFileSync(path.join(distDir, "macos-setup.html"), "utf8");
  const iosSetupHtml = readFileSync(path.join(distDir, "ios-setup.html"), "utf8");
  const agentsHtml = readFileSync(path.join(distDir, "agents.html"), "utf8");
  const updatesHtml = readFileSync(path.join(distDir, "updates.html"), "utf8");
  const faqHtml = readFileSync(path.join(distDir, "faq.html"), "utf8");
  const privacyHtml = readFileSync(path.join(distDir, "privacy.html"), "utf8");
  const notFoundHtml = readFileSync(path.join(distDir, "404.html"), "utf8");
  const headers = readFileSync(path.join(distDir, "_headers"), "utf8");
  const redirects = readFileSync(path.join(distDir, "_redirects"), "utf8");
  const robots = readFileSync(path.join(distDir, "robots.txt"), "utf8");
  const sitemap = readFileSync(path.join(distDir, "sitemap.xml"), "utf8");
  const appJs = readFileSync(path.join(distDir, "app.js"), "utf8");
  const stylesCss = readFileSync(path.join(distDir, "styles.css"), "utf8");

  // Branding compliance (#38): avoid "Rolodex" in public website assets.
  const publicBundle = `${indexHtml}\n${macosSetupHtml}\n${iosSetupHtml}\n${agentsHtml}\n${updatesHtml}\n${faqHtml}\n${privacyHtml}\n${notFoundHtml}\n${appJs}`;
  assert(!/\brolodex\b/i.test(publicBundle), "Public website must not use the term 'Rolodex' (see issue #38)");

  // Public contact info compliance (#109): use @notifdex.com aliases and never expose @gmail.com addresses.
  assert(!/@gmail\.com\b/i.test(publicBundle), "Public website must not contain hardcoded @gmail.com addresses (see issue #109)");
  assert(indexHtml.includes('href="mailto:support@notifdex.com"'), "index.html missing mailto:support@notifdex.com link");
  assert(macosSetupHtml.includes('href="mailto:support@notifdex.com"'), "macos-setup.html missing mailto:support@notifdex.com link");
  assert(iosSetupHtml.includes('href="mailto:support@notifdex.com"'), "ios-setup.html missing mailto:support@notifdex.com link");
  assert(agentsHtml.includes('href="mailto:support@notifdex.com"'), "agents.html missing mailto:support@notifdex.com link");
  assert(updatesHtml.includes('href="mailto:support@notifdex.com"'), "updates.html missing mailto:support@notifdex.com link");
  assert(faqHtml.includes('href="mailto:support@notifdex.com"'), "faq.html missing mailto:support@notifdex.com link");
  assert(privacyHtml.includes('href="mailto:support@notifdex.com"'), "privacy.html missing mailto:support@notifdex.com link");
  assert(privacyHtml.includes('href="mailto:hello@notifdex.com"'), "privacy.html missing mailto:hello@notifdex.com link");

  // Canonical host, bundled icon, and required links (#57, #195, #244)
  assert(indexHtml.includes('rel="canonical" href="https://notifdex.com/"'), "index.html missing canonical link for https://notifdex.com/");
  assert(macosSetupHtml.includes('rel="canonical" href="https://notifdex.com/macos-setup"'), "macos-setup.html missing canonical link for https://notifdex.com/macos-setup");
  assert(iosSetupHtml.includes('rel="canonical" href="https://notifdex.com/ios-setup"'), "ios-setup.html missing canonical link for https://notifdex.com/ios-setup");
  assert(agentsHtml.includes('rel="canonical" href="https://notifdex.com/agents"'), "agents.html missing canonical link for https://notifdex.com/agents");
  assert(updatesHtml.includes('rel="canonical" href="https://notifdex.com/updates.html"'), "updates.html missing canonical link");
  assert(faqHtml.includes('rel="canonical" href="https://notifdex.com/faq.html"'), "faq.html missing canonical link");
  assert(privacyHtml.includes('rel="canonical" href="https://notifdex.com/privacy.html"'), "privacy.html missing canonical link");
  assert(indexHtml.includes("/app-icon.png"), "index.html should reference the bundled app icon (/app-icon.png)");
  assert(indexHtml.includes("/favicon.png"), "index.html should reference /favicon.png");
  assert(indexHtml.includes("https://github.com/notifdex/notifdex"), "index.html missing GitHub repository link");
  assert(indexHtml.includes("https://github.com/notifdex/notifdex#run-the-menu-bar-app"), "index.html missing install guide link");
  assert(indexHtml.includes("https://github.com/notifdex/notifdex/issues"), "index.html missing support link");
  assert(indexHtml.includes('id="update-command"'), "index.html missing #update-command block for Homebrew updates");
  assert(indexHtml.includes("brew update &amp;&amp; brew upgrade --cask notifdex"), "index.html missing Homebrew update command");
  assert(indexHtml.includes('id="copy-update-btn"'), "index.html missing #copy-update-btn button");
  assert(appJs.includes("data-copy-target"), "app.js missing generic [data-copy-target] copy handler");
  assert(indexHtml.includes('href="/macos-setup"'), "index.html missing link to /macos-setup");
  assert(indexHtml.includes('href="/ios-setup"'), "index.html missing link to /ios-setup");
  assert(indexHtml.includes('href="/agents"'), "index.html missing link to /agents");
  assert(indexHtml.includes('href="/updates.html"'), "index.html missing link to /updates.html");
  assert(indexHtml.includes('href="/faq.html"'), "index.html missing link to /faq.html");
  assert(indexHtml.includes('href="/privacy.html"'), "index.html missing link to /privacy.html");
  assert(faqHtml.includes('href="/macos-setup"'), "faq.html missing link to /macos-setup");
  assert(faqHtml.includes('href="/ios-setup"'), "faq.html missing link to /ios-setup");
  assert(sitemap.includes("https://notifdex.com/macos-setup"), "sitemap.xml missing /macos-setup");
  assert(sitemap.includes("https://notifdex.com/agents"), "sitemap.xml missing /agents");

  // Unified Setup dropdown & /agents page checks
  assert(/\.nav-dropdown-menu\b/.test(stylesCss), "styles.css missing .nav-dropdown-menu styles");
  assert(appJs.includes("data-setup-dropdown"), "app.js missing Setup navigation dropdown controller");
  assert(appJs.includes('data-setup-platform="ios"'), "app.js missing iOS-first Setup dropdown ordering");
  assert(redirects.includes("/mcp /agents 301"), "_redirects missing /mcp -> /agents 301 redirect");
  assert(agentsHtml.includes("Trusted Execution Environment (TEE)"), "agents.html missing TEE framing for Notifdex Cloud MCP");
  assert(agentsHtml.includes("Google Drive"), "agents.html missing Google Drive Bring Your Own Cloud option");
  assert(agentsHtml.includes("notifdex-mcp"), "agents.html missing notifdex-mcp config");
  assert(agentsHtml.includes('id="copy-agents-mcp-btn"'), "agents.html missing #copy-agents-mcp-btn copy button");

  // Sticky header scroll offset protection, auto-hide on scroll, & dark mode toggle
  assert(/scroll-margin-top\s*:/.test(stylesCss), "styles.css should set scroll-margin-top so anchored sections clear the sticky header");
  assert(/\.site-header\.is-hidden\b/.test(stylesCss), "styles.css missing .site-header.is-hidden auto-hide rule");
  assert(/\.site-header\.is-hidden:has\(:focus-visible\)/.test(stylesCss), "styles.css missing keyboard :focus-visible reveal rule for hidden header");
  assert(appJs.includes('classList.toggle("is-hidden"'), "app.js missing scroll-direction auto-hide header controller");
  assert(indexHtml.includes('id="theme-toggle"'), "index.html missing visible #theme-toggle button for dark/light mode");
  assert(macosSetupHtml.includes('id="theme-toggle"'), "macos-setup.html missing visible #theme-toggle button");
  assert(iosSetupHtml.includes('id="theme-toggle"'), "ios-setup.html missing visible #theme-toggle button");
  assert(agentsHtml.includes('id="theme-toggle"'), "agents.html missing visible #theme-toggle button");
  assert(updatesHtml.includes('id="theme-toggle"'), "updates.html missing visible #theme-toggle button");
  assert(faqHtml.includes('id="theme-toggle"'), "faq.html missing visible #theme-toggle button");
  assert(privacyHtml.includes('id="theme-toggle"'), "privacy.html missing visible #theme-toggle button");
  assert(stylesCss.includes('html[data-theme="dark"]'), "styles.css missing dark theme styling");

  const allHtmlPages = [
    ["index.html", indexHtml],
    ["macos-setup.html", macosSetupHtml],
    ["ios-setup.html", iosSetupHtml],
    ["agents.html", agentsHtml],
    ["updates.html", updatesHtml],
    ["faq.html", faqHtml],
    ["privacy.html", privacyHtml],
    ["404.html", notFoundHtml],
  ];

  // CSP hygiene: no inline event handlers, inline styles, or inline scripts in HTML pages
  for (const [name, html] of allHtmlPages) {
    assert(!/\son[a-z]+\s*=/i.test(html), `${name} contains an inline event handler that violates CSP`);
    assert(!/\sstyle\s*=/i.test(html), `${name} contains an inline style attribute that violates strict style-src 'self' CSP`);
    assert(!/<script(?![^>]*\bsrc=)[^>]*>/i.test(html), `${name} contains an inline <script> tag that violates CSP`);
  }

  // Centralized /slack and /x community redirects (#198, #222)
  assert(
    redirects.includes("/slack https://join.slack.com/t/notifdex/shared_invite/"),
    "_redirects missing /slack community invite redirect"
  );
  assert(
    redirects.includes("/x https://x.com/notifdex"),
    "_redirects missing /x redirect"
  );
  const redirectSources = new Set(
    redirects
      .split(/\r?\n/)
      .map((line) => line.trim())
      .filter((line) => line && !line.startsWith("#"))
      .map((line) => line.split(/\s+/)[0].replace(/^\//, ""))
      .filter(Boolean)
  );
  for (const [name, html] of [
    ["index.html", indexHtml],
    ["macos-setup.html", macosSetupHtml],
    ["ios-setup.html", iosSetupHtml],
    ["agents.html", agentsHtml],
    ["updates.html", updatesHtml],
    ["faq.html", faqHtml],
    ["privacy.html", privacyHtml],
  ]) {
    assert(html.includes('href="/slack"'), `${name} missing /slack community link`);
    assert(html.includes('href="/x"'), `${name} missing /x link`);
    assert(html.includes("data-setup-dropdown"), `${name} missing unified Setup dropdown in top nav`);
    assert(html.includes('href="/agents"'), `${name} missing /agents link`);
  }

  // Local static asset links referenced from all HTML pages exist in dist/ (supporting Cloudflare Pages clean URLs & _redirects)
  for (const [name, html] of allHtmlPages) {
    const assetRefs = [...html.matchAll(/(?:href|src|poster)="\/([^"#?]+)(?:[?#][^"]*)?"/g)].map((m) => m[1]);
    for (const ref of assetRefs) {
      const exactPath = path.join(distDir, ref);
      const cleanHtmlPath = path.join(distDir, `${ref}.html`);
      assert(
        existsSync(exactPath) || existsSync(cleanHtmlPath) || redirectSources.has(ref),
        `Broken local asset/link in ${name}: /${ref}`
      );
    }
  }

  // iOS 27 walkthrough video embed & poster live on dedicated /ios-setup page (#176, #195)
  assert(!indexHtml.includes('id="ios-walkthrough-video"'), "index.html should keep the homepage lightweight and link to /ios-setup instead of embedding #ios-walkthrough-video");
  assert(indexHtml.includes('id="demo-ios-stage"'), "index.html missing #demo-ios-stage interactive iPhone preview");
  assert(indexHtml.includes('id="demo-ipad-stage"'), "index.html missing #demo-ipad-stage interactive iPad preview");
  assert(indexHtml.includes('id="demo-watch-stage"'), "index.html missing #demo-watch-stage interactive Apple Watch preview");
  assert(indexHtml.includes('data-preview-platform="ios"'), "index.html missing iPhone preview switcher button");
  assert(indexHtml.includes('data-preview-platform="ipad"'), "index.html missing iPad preview switcher button");
  assert(indexHtml.includes('data-preview-platform="watchos"'), "index.html missing Apple Watch preview switcher button");
  assert(indexHtml.includes('id="mac-menubar-popover"'), "index.html missing #mac-menubar-popover Hybrid Menu Bar preview");
  assert(indexHtml.includes('data-app-view="agents"'), "index.html missing Agents sidebar tab in Mac preview");
  assert(indexHtml.includes('id="watch-complications-strip"'), "index.html missing #watch-complications-strip stacked Watch complications");
  assert(indexHtml.includes('id="watch-wrist-down-toggle"'), "index.html missing #watch-wrist-down-toggle privacySensitive demo");
  assert(indexHtml.includes("Includes Apple Watch app &amp; complications"), "index.html #install iOS card missing Apple Watch companion callout");
  assert(indexHtml.includes("watchOS (Companion)"), "index.html #how-it-works-diagram missing watchOS companion node");
  assert(iosSetupHtml.includes('id="watchos-setup"'), "ios-setup.html missing #watchos-setup optional Apple Watch section");
  assert(faqHtml.includes("Apple Watch companion app"), "faq.html missing Apple Watch companion FAQ entry");
  assert(updatesHtml.includes("platform-watchos"), "updates.html missing watchOS platform pill");
  assert(appJs.includes("function syncAllDevices("), "app.js missing shared cross-device syncAllDevices() controller");
  assert(iosSetupHtml.includes('id="ios-walkthrough-video"'), "ios-setup.html missing #ios-walkthrough-video element");
  assert(iosSetupHtml.includes('src="/ios-setup-walkthrough.mp4"'), "ios-setup.html missing /ios-setup-walkthrough.mp4 source");
  assert(iosSetupHtml.includes('poster="/ios-setup-poster.jpg"'), "ios-setup.html missing /ios-setup-poster.jpg poster");

  // Architecture diagram in "How it works" (#287)
  assert(
    indexHtml.includes('id="how-it-works-diagram"'),
    "index.html missing #how-it-works-diagram architecture diagram in How it works (see issue #287)"
  );
  for (const snippet of [
    "arch-privacy-boundary",
    "CaptureNotificationIntent",
    "notifdex-mcp",
    "iPhone Mirroring",
    "SQLite",
    "100% Open Source &amp; Free",
  ]) {
    assert(
      indexHtml.includes(snippet),
      `index.html architecture diagram missing expected marker/content: ${snippet} (see issue #287)`
    );
  }
  assert(
    /\.arch-diagram\b/.test(stylesCss) && /\.arch-privacy-boundary\b/.test(stylesCss),
    "styles.css missing .arch-diagram and .arch-privacy-boundary rules (see issue #287)"
  );
  assert(
    /@media\s*\(max-width:\s*900px\)[\s\S]*\.arch-pipeline\s*\{/.test(stylesCss),
    "styles.css must stack .arch-pipeline vertically under @media (max-width: 900px) (see issue #287)"
  );
  assert(
    /@media\s*\(prefers-reduced-motion:\s*reduce\)[\s\S]*\.arch-flow-line/.test(stylesCss),
    "styles.css must respect prefers-reduced-motion for .arch-flow-line (see issue #287)"
  );

  // Mobile-first reading order & seek ergonomics on /ios-setup (#259):
  // CTA -> Video -> Timestamped steps -> Manual fallback in DOM order (matching mobile stack & keyboard/SR order)
  const ctaPos = iosSetupHtml.indexOf('class="shortcut-cta-box"');
  const videoSlotPos = iosSetupHtml.indexOf('id="ios-setup-video-slot"');
  const stepsPos = iosSetupHtml.indexOf('class="walkthrough-steps"');
  const fallbackPos = iosSetupHtml.indexOf('class="setup-fallback"');
  assert(
    ctaPos !== -1 && videoSlotPos !== -1 && stepsPos !== -1 && fallbackPos !== -1 &&
      ctaPos < videoSlotPos && videoSlotPos < stepsPos && stepsPos < fallbackPos,
    "ios-setup.html must order .shortcut-cta-box -> #ios-setup-video-slot -> .walkthrough-steps -> .setup-fallback in DOM order (see issue #259)"
  );
  assert(
    /\.ios-setup-grid\s*\{[^}]*grid-template-areas\s*:/s.test(stylesCss),
    "styles.css .ios-setup-grid must define grid-template-areas to keep desktop 2-column sticky layout while stacking CTA -> Video -> Steps on mobile"
  );
  assert(
    /@media\s*\(max-width:\s*900px\)[\s\S]*\.walkthrough-video\s*\{[^}]*max-height\s*:/s.test(stylesCss),
    "styles.css must constrain .walkthrough-video max-height under @media (max-width: 900px) so the portrait video fits comfortably on mobile"
  );
  assert(
    appJs.includes("scrollIntoView(") && appJs.includes("ios-setup-video-slot"),
    "app.js must scroll #ios-setup-video-slot back into view when seeking from an off-screen step trigger"
  );

  // Content-hash cache-busting so returning visitors never hit stale 4h-cached JS/CSS after deploys
  const stylesHash = createHash("sha256").update(stylesCss).digest("hex").slice(0, 10);
  const appHash = createHash("sha256").update(appJs).digest("hex").slice(0, 10);
  for (const [name, html] of allHtmlPages) {
    assert(
      html.includes(`href="/styles.css?v=${stylesHash}"`),
      `${name} must reference versioned /styles.css?v=${stylesHash} to bust browser/CDN caches`
    );
    assert(
      html.includes(`src="/app.js?v=${appHash}"`),
      `${name} must reference versioned /app.js?v=${appHash} to bust browser/CDN caches`
    );
  }

  // Security headers and preview/pages.dev noindex
  assert(headers.includes("X-Content-Type-Options: nosniff"), "_headers missing X-Content-Type-Options");
  assert(headers.includes("Content-Security-Policy:"), "_headers missing Content-Security-Policy");
  assert(headers.includes("https://notifdex.pages.dev/*"), "_headers missing production pages.dev noindex rule");
  assert(headers.includes("https://*.notifdex.pages.dev/*"), "_headers missing preview pages.dev noindex rule");
  assert(headers.includes("X-Robots-Tag: noindex, nofollow"), "_headers missing X-Robots-Tag noindex rule");

  // robots.txt and sitemap.xml
  assert(robots.includes("Sitemap: https://notifdex.com/sitemap.xml"), "robots.txt missing sitemap URL");
  assert(sitemap.includes("<loc>https://notifdex.com/</loc>"), "sitemap.xml missing apex URL");
  assert(sitemap.includes("<loc>https://notifdex.com/ios-setup</loc>"), "sitemap.xml missing ios-setup URL");
  assert(sitemap.includes("<loc>https://notifdex.com/updates.html</loc>"), "sitemap.xml missing updates URL");
  assert(sitemap.includes("<loc>https://notifdex.com/faq.html</loc>"), "sitemap.xml missing faq URL");
  assert(sitemap.includes("<loc>https://notifdex.com/privacy.html</loc>"), "sitemap.xml missing privacy URL");

  // iOS minimum version & current UI path consistency (#288)
  const landingAndSetupPages = [
    ["index.html", indexHtml],
    ["macos-setup.html", macosSetupHtml],
    ["ios-setup.html", iosSetupHtml],
  ];
  for (const [name, html] of landingAndSetupPages) {
    assert(
      !/\b(?:iOS|iPadOS)\s*(?:18|26)\b/i.test(html),
      `${name} must not contain stale iOS 18 / iOS 26 version strings (see issue #288)`
    );
  }
  const currentDocsPages = [
    ["index.html", indexHtml],
    ["macos-setup.html", macosSetupHtml],
    ["ios-setup.html", iosSetupHtml],
    ["agents.html", agentsHtml],
    ["faq.html", faqHtml],
    ["privacy.html", privacyHtml],
  ];
  for (const [name, html] of currentDocsPages) {
    assert(
      !/Recovery\s*(?:&rarr;|→)\s*iOS\s*(?:&amp;|&)\s*iCloud Sync/i.test(html),
      `${name} uses stale macOS path 'Recovery → iOS & iCloud Sync' instead of 'Settings → Sync'`
    );
    assert(
      !/Setup\s*(?:&rarr;|→)\s*iCloud Sync/i.test(html),
      `${name} uses stale iOS path 'Setup → iCloud Sync' instead of 'Setup → Sync & Status'`
    );
  }

  // Open Graph & Twitter card metadata on all public content pages
  for (const [name, html] of [
    ["index.html", indexHtml],
    ["macos-setup.html", macosSetupHtml],
    ["ios-setup.html", iosSetupHtml],
    ["agents.html", agentsHtml],
    ["updates.html", updatesHtml],
    ["faq.html", faqHtml],
    ["privacy.html", privacyHtml],
  ]) {
    assert(html.includes('property="og:title"'), `${name} missing og:title meta tag`);
    assert(html.includes('property="og:description"'), `${name} missing og:description meta tag`);
    assert(html.includes('property="og:image"'), `${name} missing og:image meta tag`);
    assert(html.includes('name="twitter:card"'), `${name} missing twitter:card meta tag`);
  }
}

if (failures.length > 0) {
  console.error("Website verification failed:");
  for (const failure of failures) {
    console.error(`  - ${failure}`);
  }
  process.exit(1);
}

console.log("Website verification passed (all files, links, CSP hygiene, headers, scroll offsets, and branding checks OK).");
