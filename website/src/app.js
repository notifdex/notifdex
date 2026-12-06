(() => {
  /* =========================================================================
     0. Light / Dark mode toggle (persisted in localStorage, OS default fallback)
     ========================================================================= */
  const THEME_KEY = "notifdex-theme";
  const themeToggleBtn = document.getElementById("theme-toggle");
  const themeLabelEl = themeToggleBtn?.querySelector(".theme-toggle-label");

  function getSavedTheme() {
    try {
      const saved = window.localStorage.getItem(THEME_KEY);
      if (saved === "dark" || saved === "light") return saved;
    } catch {
      // Ignore storage access errors in restricted contexts.
    }
    return null;
  }

  function applyTheme(theme, persist = false) {
    const isDark = theme === "dark";
    document.documentElement.dataset.theme = isDark ? "dark" : "light";
    if (themeToggleBtn) {
      themeToggleBtn.setAttribute("aria-pressed", String(isDark));
      themeToggleBtn.setAttribute("aria-label", isDark ? "Switch to light mode" : "Switch to dark mode");
    }
    if (themeLabelEl) {
      themeLabelEl.textContent = isDark ? "Light mode" : "Dark mode";
    }
    if (persist) {
      try {
        window.localStorage.setItem(THEME_KEY, isDark ? "dark" : "light");
      } catch {
        // Ignore storage write failures.
      }
    }
  }

  // Default to Light mode (Gallery Alabaster); respect explicit saved toggle choice
  applyTheme(getSavedTheme() || "light", false);

  if (themeToggleBtn) {
    themeToggleBtn.addEventListener("click", () => {
      const current = document.documentElement.dataset.theme === "dark" ? "dark" : "light";
      applyTheme(current === "dark" ? "light" : "dark", true);
    });
  }

  /* =========================================================================
     1. Cursor-reactive kinetic glass-leaf sculpture
        Inspired by Resources/Icons/AppIcon.png and "Flipping Memories":
        translucent beveled glass leaves symmetrically fanning around a warm
        spine, parting and twisting softly along a torsional wave as the
        cursor glides over the hero.
     ========================================================================= */
  const canvas = document.getElementById("glass-leaves");
  const stage = document.getElementById("hero-stage");

  if (canvas instanceof HTMLCanvasElement && stage) {
    const ctx = canvas.getContext("2d");
    const reducedMotion = window.matchMedia("(prefers-reduced-motion: reduce)").matches;

    // Symmetrical chromatic palette extracted from Resources/Icons/AppIcon.png
    const palette = [
      { rgb: [22, 62, 178],  edge: [12, 36, 128],  alpha: 0.86 }, // Deep ultramarine
      { rgb: [38, 86, 206],  edge: [24, 58, 162],  alpha: 0.78 }, // Cobalt
      { rgb: [110, 162, 224], edge: [72, 124, 194], alpha: 0.68 }, // Glacial blue
      { rgb: [168, 205, 240], edge: [118, 165, 214], alpha: 0.60 }, // Ice sky
      { rgb: [224, 110, 84], edge: [204, 72, 48],  alpha: 0.74 }, // Persimmon
      { rgb: [236, 146, 122], edge: [216, 102, 76], alpha: 0.66 }, // Coral blush
      { rgb: [230, 194, 122], edge: [204, 158, 76], alpha: 0.62 }, // Warm champagne
      { rgb: [248, 236, 204], edge: [228, 206, 156], alpha: 0.68 }, // Sunlit vellum (upper spine)
      { rgb: [248, 238, 210], edge: [226, 206, 160], alpha: 0.68 }, // Sunlit vellum (lower spine)
      { rgb: [230, 194, 122], edge: [204, 158, 76], alpha: 0.62 }, // Warm champagne
      { rgb: [236, 146, 122], edge: [216, 102, 76], alpha: 0.66 }, // Coral blush
      { rgb: [224, 110, 84], edge: [204, 72, 48],  alpha: 0.74 }, // Persimmon
      { rgb: [168, 205, 240], edge: [118, 165, 214], alpha: 0.60 }, // Ice sky
      { rgb: [110, 162, 224], edge: [72, 124, 194], alpha: 0.68 }, // Glacial blue
      { rgb: [38, 86, 206],  edge: [24, 58, 162],  alpha: 0.78 }, // Cobalt
      { rgb: [22, 62, 178],  edge: [12, 36, 128],  alpha: 0.86 }, // Deep ultramarine
    ];

    const state = {
      width: 480,
      height: 460,
      dpr: Math.min(window.devicePixelRatio || 1, 2),
      targetX: 0,
      targetY: 0,
      x: 0,
      y: 0,
      hover: 0,
      targetHover: 0,
      t: 0,
    };

    function resize() {
      const rect = stage.getBoundingClientRect();
      state.width = Math.max(280, Math.round(rect.width));
      state.height = Math.max(280, Math.round(rect.height));
      state.dpr = Math.min(window.devicePixelRatio || 1, 2);
      canvas.width = Math.round(state.width * state.dpr);
      canvas.height = Math.round(state.height * state.dpr);
    }

    function drawLeaf(c, geom, pigment, lightX, proximity) {
      const { x, y, w, h, taper, tilt, thickness } = geom;
      const halfW = w / 2;
      const topHalfW = halfW - taper;
      const skew = tilt * 24;

      const x0 = x - topHalfW + skew;
      const y0 = y - h / 2;
      const x1 = x + topHalfW + skew;
      const y1 = y - h / 2;
      const x2 = x + halfW;
      const y2 = y + h / 2;
      const x3 = x - halfW;
      const y3 = y + h / 2;

      const [r, g, b] = pigment.rgb;
      const [er, eg, eb] = pigment.edge;
      const bodyAlpha = Math.min(0.92, pigment.alpha + proximity * 0.08);

      // Soft ambient cast beneath each leaf
      c.save();
      c.beginPath();
      c.moveTo(x0, y0 + 8);
      c.lineTo(x1, y1 + 8);
      c.lineTo(x2, y2 + 12);
      c.lineTo(x3, y3 + 12);
      c.closePath();
      c.fillStyle = `rgba(${er}, ${eg}, ${eb}, ${0.055 + proximity * 0.04})`;
      c.fill();
      c.restore();

      // Main translucent glass body
      c.save();
      c.beginPath();
      c.moveTo(x0, y0);
      c.lineTo(x1, y1);
      c.lineTo(x2, y2);
      c.lineTo(x3, y3);
      c.closePath();

      const grad = c.createLinearGradient(x, y0, x, y2);
      grad.addColorStop(0, `rgba(${r}, ${g}, ${b}, ${bodyAlpha * 0.94})`);
      grad.addColorStop(0.55, `rgba(${Math.min(255, r + 24)}, ${Math.min(255, g + 24)}, ${Math.min(255, b + 24)}, ${bodyAlpha * 0.56})`);
      grad.addColorStop(1, `rgba(255, 252, 246, ${0.42 + proximity * 0.22})`);
      c.fillStyle = grad;
      c.fill();

      // Gliding optical sheen reacting to horizontal pointer angle
      const sheenCenter = x + lightX * halfW * 0.95;
      const sheen = c.createLinearGradient(sheenCenter - halfW * 0.85, y0, sheenCenter + halfW * 0.85, y2);
      sheen.addColorStop(0, "rgba(255, 255, 255, 0)");
      sheen.addColorStop(0.46, `rgba(255, 255, 255, ${0.18 + proximity * 0.22})`);
      sheen.addColorStop(0.54, `rgba(255, 255, 255, ${0.26 + proximity * 0.24})`);
      sheen.addColorStop(1, "rgba(255, 255, 255, 0)");
      c.fillStyle = sheen;
      c.fill();

      // Subtle architectural outline
      c.strokeStyle = `rgba(${er}, ${eg}, ${eb}, 0.26)`;
      c.lineWidth = 0.75;
      c.stroke();

      // Cut-glass front bevel lip (top or bottom edge depending on leaf orientation)
      const lipY = taper >= 0 ? y0 : y2;
      const lipLeft = taper >= 0 ? x0 : x3;
      const lipRight = taper >= 0 ? x1 : x2;

      c.beginPath();
      c.moveTo(lipLeft, lipY);
      c.lineTo(lipRight, lipY);
      c.lineTo(lipRight, lipY + thickness);
      c.lineTo(lipLeft, lipY + thickness);
      c.closePath();
      c.fillStyle = `rgba(${er}, ${eg}, ${eb}, ${0.72 + proximity * 0.16})`;
      c.fill();

      // Specular white highlight along the cut glass rim
      c.beginPath();
      c.moveTo(lipLeft + 2, lipY + 0.6);
      c.lineTo(lipRight - 2, lipY + 0.6);
      c.strokeStyle = `rgba(255, 255, 255, ${0.65 + proximity * 0.3})`;
      c.lineWidth = 1.05;
      c.stroke();

      c.restore();
    }

    function render() {
      if (!ctx) return;
      const { width, height, dpr } = state;

      // Critically damped follow
      state.x += (state.targetX - state.x) * 0.085;
      state.y += (state.targetY - state.y) * 0.085;
      state.hover += (state.targetHover - state.hover) * 0.075;
      if (!reducedMotion) {
        state.t += 0.011;
      }

      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
      ctx.clearRect(0, 0, width, height);

      const cx = width * 0.5;
      const cy = height * 0.5;
      const stackHeight = height * 0.72;
      const baseWidth = Math.min(width * 0.64, 300);
      const n = palette.length;

      // Active focal point along [-1, 1] vertical axis
      const idleWave = reducedMotion ? 0 : Math.sin(state.t * 0.7) * 0.14;
      const focusY = state.y * 0.85 * state.hover + idleWave * (1 - state.hover * 0.7);
      const twistX = state.x * state.hover + (reducedMotion ? 0 : Math.cos(state.t * 0.55) * 0.12 * (1 - state.hover));

      const isDark = document.documentElement.dataset.theme === "dark";

      // Chromatic bounce light onto gallery ground (alabaster in day, obsidian in night)
      const focusIdx = Math.max(0, Math.min(n - 1, Math.round(((focusY + 1) / 2) * (n - 1))));
      const activeRgb = palette[focusIdx].rgb;
      const ambientGlow = ctx.createRadialGradient(
        cx + twistX * 36,
        cy + focusY * (stackHeight * 0.34),
        12,
        cx,
        cy,
        Math.max(width, height) * 0.48
      );
      ambientGlow.addColorStop(
        0,
        `rgba(${activeRgb[0]}, ${activeRgb[1]}, ${activeRgb[2]}, ${(isDark ? 0.24 : 0.14) + state.hover * 0.10})`
      );
      ambientGlow.addColorStop(0.45, isDark ? "rgba(255, 224, 170, 0.14)" : "rgba(255, 245, 224, 0.24)");
      ambientGlow.addColorStop(1, isDark ? "rgba(17, 18, 22, 0)" : "rgba(245, 244, 240, 0)");
      ctx.fillStyle = ambientGlow;
      ctx.fillRect(0, 0, width, height);

      // Compute leaf positions with torsional wave + parting gap around focusY
      const leaves = [];
      for (let i = 0; i < n; i++) {
        const u = (i / (n - 1)) * 2 - 1; // -1 (top) .. +1 (bottom)
        const dist = u - focusY;
        const absDist = Math.abs(dist);
        const proximity = Math.exp(-absDist * absDist * 4.8);

        // Parting push: leaves gently separate around the focal plane
        const partOffset = Math.sign(dist || 1) * (1 - Math.exp(-absDist * 2.4)) * (16 + state.hover * 16);
        const y = cy + u * (stackHeight * 0.46) + partOffset * 0.55;

        // Torsional S-wave horizontal displacement (echoing Flipping Memories)
        const sWave = Math.sin(u * 2.2 - state.t * 0.65) * 7 * (1 - state.hover * 0.35);
        const pointerWave = Math.sin((u - focusY) * 2.6) * twistX * 34;
        const x = cx + sWave + pointerWave;

        // Perspective width & foreshortening toward the glowing center hinge
        const depthFactor = Math.abs(u);
        const w = baseWidth * (0.88 + 0.14 * (1 - depthFactor * 0.65) + proximity * 0.05);
        const h = 21 + proximity * 13 * (0.45 + state.hover * 0.55);

        // Upper leaves angle downward toward the hinge; lower leaves angle upward
        const sign = dist < 0 ? 1 : -1;
        const taper = sign * (10 + (1 - proximity) * 5);
        const tilt = twistX * (0.35 + proximity * 0.85) * (dist < 0 ? 1 : -1);

        leaves.push({
          index: i,
          pigment: palette[i],
          proximity,
          distFromCenter: absDist,
          geom: { x, y, w, h, taper, tilt, thickness: 2.3 },
        });
      }

      // Warm backlit horizontal spine glow at the parting plane
      const spineY = cy + focusY * (stackHeight * 0.44);
      const spineGlow = ctx.createRadialGradient(
        cx + twistX * 18,
        spineY,
        4,
        cx,
        spineY,
        baseWidth * 0.62
      );
      spineGlow.addColorStop(0, isDark ? "rgba(255, 248, 228, 0.72)" : "rgba(255, 253, 245, 0.96)");
      spineGlow.addColorStop(0.55, isDark ? "rgba(240, 198, 128, 0.24)" : "rgba(246, 224, 178, 0.34)");
      spineGlow.addColorStop(1, "rgba(246, 224, 178, 0)");
      ctx.fillStyle = spineGlow;
      ctx.fillRect(0, spineY - 64, width, 128);

      // Draw from outer leaves inward toward the sunlit parting plane for crisp overlapping depth
      const ordered = [...leaves].sort((a, b) => b.distFromCenter - a.distFromCenter);
      for (const leaf of ordered) {
        drawLeaf(ctx, leaf.geom, leaf.pigment, twistX, leaf.proximity);
      }

      if (!reducedMotion) {
        window.requestAnimationFrame(render);
      }
    }

    const heroEl = document.querySelector(".hero");
    const pointerTarget = heroEl || stage;

    pointerTarget.addEventListener("pointermove", (ev) => {
      const rect = stage.getBoundingClientRect();
      const nx = ((ev.clientX - rect.left) / rect.width) * 2 - 1;
      const ny = ((ev.clientY - rect.top) / rect.height) * 2 - 1;
      state.targetX = Math.max(-1, Math.min(1, nx));
      state.targetY = Math.max(-1, Math.min(1, ny));
      state.targetHover = 1;
    });

    pointerTarget.addEventListener("pointerleave", () => {
      state.targetX = 0;
      state.targetY = 0;
      state.targetHover = 0;
    });

    window.addEventListener("resize", () => {
      resize();
      if (reducedMotion) render();
    });

    if (themeToggleBtn && reducedMotion) {
      themeToggleBtn.addEventListener("click", () => render());
    }

    // Replace fallback image once canvas is ready
    const fallback = stage.querySelector(".hero-fallback");
    if (fallback) fallback.hidden = true;
    canvas.hidden = false;

    resize();
    render();
  }

  /* =========================================================================
     2. Interactive App Center Preview (synthetic sample data only)
     ========================================================================= */
  const sampleAlerts = [
    {
      id: "alert-1",
      app: "Messages",
      device: "iPhone",
      sender: "Hannah Park",
      title: "Hannah Park",
      body: "Still good for Thursday? Also found that physical therapist my sister recommended—let me know if you want her number.",
      time: "10:14",
      captured: "Today, 10:14 AM · Forwarded from iPhone",
      unread: true,
      flagged: true,
      person: "Hannah Park",
      workspace: "Friends",
      action: "Open in Messages",
      followup: "Thursday, 12:00 PM",
    },
    {
      id: "alert-2",
      app: "WhatsApp",
      device: "iPhone",
      sender: "Marco Rossi",
      title: "Marco Rossi",
      body: "The kitchen tile samples arrived early. Can swing by around 4 if you’re home.",
      time: "09:48",
      captured: "Today, 9:48 AM · Forwarded from iPhone",
      unread: true,
      flagged: false,
      person: "Marco Rossi",
      workspace: "Home",
      action: "Open in WhatsApp",
      followup: "Today, 3:00 PM",
    },
    {
      id: "alert-3",
      app: "Gmail",
      device: "iPhone",
      sender: "Priya Nair",
      title: "Re: Intro to Sam",
      body: "Thanks for connecting us—we’re grabbing coffee next Tuesday. Would love to catch up properly soon.",
      time: "Yest",
      captured: "Yesterday, 6:22 PM · Forwarded from iPhone",
      unread: false,
      flagged: true,
      person: "Priya Nair",
      workspace: "Work",
      action: "Open in Gmail",
      followup: "Friday, 10:00 AM",
    },
    {
      id: "alert-4",
      app: "LinkedIn",
      device: "iPhone",
      sender: "Daniel Okafor",
      title: "Daniel Okafor sent you a message",
      body: "Loved your talk last week. If you’re ever in Seattle, first round of coffee is on me.",
      time: "Yest",
      captured: "Yesterday, 3:05 PM · Forwarded from iPhone",
      unread: false,
      flagged: false,
      person: "Daniel Okafor",
      workspace: "Community",
      action: "Open in LinkedIn",
      followup: "None",
    },
  ];

  // Atelier pigment switcher
  const appWindow = document.getElementById("demo-app-window");
  const pigmentButtons = Array.from(document.querySelectorAll("[data-pigment-choice]"));
  for (const btn of pigmentButtons) {
    btn.addEventListener("click", () => {
      const pigment = btn.dataset.pigmentChoice || "mineral";
      if (appWindow) appWindow.dataset.pigment = pigment;
      for (const other of pigmentButtons) {
        other.setAttribute("aria-pressed", String(other === btn));
      }
    });
  }

  // Sidebar view switcher
  const navButtons = Array.from(document.querySelectorAll("[data-app-view]"));
  const viewPanels = Array.from(document.querySelectorAll("[data-view-panel]"));

  for (const btn of navButtons) {
    btn.addEventListener("click", () => {
      const target = btn.dataset.appView;
      for (const other of navButtons) {
        other.setAttribute("aria-selected", String(other === btn));
      }
      for (const panel of viewPanels) {
        panel.hidden = panel.dataset.viewPanel !== target;
      }
    });
  }

  // Inbox list + inspector
  const alertListEl = document.getElementById("demo-alert-list");
  const filterButtons = Array.from(document.querySelectorAll("[data-inbox-filter]"));
  let activeFilter = "all";
  let selectedId = sampleAlerts[0].id;

  function renderInspector(alert) {
    const fields = {
      "detail-meta": `${alert.app} · ${alert.captured}`,
      "detail-title": alert.title,
      "detail-body": alert.body,
      "detail-action": alert.action,
      "detail-person": alert.person,
      "detail-workspace": alert.workspace,
      "detail-followup": alert.followup,
      "detail-device": `${alert.device} → Mac`,
    };
    for (const [id, text] of Object.entries(fields)) {
      const el = document.getElementById(id);
      if (el) el.textContent = text;
    }
  }

  function renderList() {
    if (!alertListEl) return;
    const items = sampleAlerts.filter((item) => {
      if (activeFilter === "unread") return item.unread;
      if (activeFilter === "flagged") return item.flagged;
      return true;
    });

    alertListEl.textContent = "";
    for (const item of items) {
      const row = document.createElement("button");
      row.type = "button";
      row.className = "alert-row";
      row.setAttribute("aria-current", String(item.id === selectedId));

      const meta = document.createElement("div");
      meta.className = "alert-row-meta";

      const src = document.createElement("span");
      src.className = "alert-source";
      if (item.unread) {
        const dot = document.createElement("span");
        dot.className = "unread-dot";
        dot.setAttribute("aria-hidden", "true");
        src.appendChild(dot);
      }
      src.appendChild(document.createTextNode(`${item.app} · ${item.device}`));

      const time = document.createElement("span");
      time.className = "alert-time";
      time.textContent = item.time;

      meta.appendChild(src);
      meta.appendChild(time);

      const sender = document.createElement("div");
      sender.className = "alert-sender";
      sender.textContent = item.sender;

      const excerpt = document.createElement("div");
      excerpt.className = "alert-excerpt";
      excerpt.textContent = item.body;

      row.appendChild(meta);
      row.appendChild(sender);
      row.appendChild(excerpt);

      row.addEventListener("click", () => {
        selectedId = item.id;
        renderInspector(item);
        renderList();
      });

      alertListEl.appendChild(row);
    }
  }

  for (const btn of filterButtons) {
    btn.addEventListener("click", () => {
      activeFilter = btn.dataset.inboxFilter || "all";
      for (const other of filterButtons) {
        other.setAttribute("aria-pressed", String(other === btn));
      }
      renderList();
    });
  }

  renderList();
  renderInspector(sampleAlerts[0]);

  // Today follow-up toggles (synced across Mac and iPhone previews)
  const completedFollowups = new Set();
  const toggleButtons = Array.from(document.querySelectorAll("[data-toggle-followup]"));

  function syncFollowupState(id) {
    const isDone = completedFollowups.has(id);
    const matchingRows = Array.from(document.querySelectorAll(`.followup-row[data-followup-id="${id}"]`));
    for (const row of matchingRows) {
      row.classList.toggle("is-done", isDone);
      const btn = row.querySelector("[data-toggle-followup]");
      if (btn) {
        btn.textContent = isDone ? "Reopen" : "Done";
        btn.setAttribute("aria-pressed", String(isDone));
      }
    }
  }

  for (const btn of toggleButtons) {
    btn.addEventListener("click", () => {
      const id = btn.dataset.toggleFollowup;
      if (id) {
        if (completedFollowups.has(id)) {
          completedFollowups.delete(id);
        } else {
          completedFollowups.add(id);
        }
        syncFollowupState(id);
        return;
      }
      const row = btn.closest(".followup-row");
      if (!row) return;
      const done = row.classList.toggle("is-done");
      btn.textContent = done ? "Reopen" : "Done";
      btn.setAttribute("aria-pressed", String(done));
    });
  }

  // Mac / iPhone interactive preview switcher
  const previewPlatformButtons = Array.from(document.querySelectorAll("[data-preview-platform]"));
  const iosStage = document.getElementById("demo-ios-stage");
  const macControls = document.getElementById("preview-mac-controls");
  const iosControls = document.getElementById("preview-ios-controls");

  function setPreviewPlatform(platform) {
    const isIos = platform === "ios";
    if (appWindow) appWindow.hidden = isIos;
    if (iosStage) iosStage.hidden = !isIos;
    if (macControls) macControls.hidden = isIos;
    if (iosControls) iosControls.hidden = !isIos;
    for (const btn of previewPlatformButtons) {
      btn.setAttribute("aria-pressed", String(btn.dataset.previewPlatform === platform));
    }
  }

  for (const btn of previewPlatformButtons) {
    btn.addEventListener("click", () => {
      setPreviewPlatform(btn.dataset.previewPlatform || "macos");
    });
  }

  // On iPhone/iPad visitors, promote the iOS App Store CTA to primary and default preview to iPhone
  const isIOSVisitor =
    /iPhone|iPad|iPod/i.test(navigator.userAgent || "") ||
    (navigator.platform === "MacIntel" && navigator.maxTouchPoints > 1);
  if (isIOSVisitor) {
    const heroActions = document.getElementById("hero-actions");
    const macCta = document.getElementById("hero-cta-mac");
    const iosCta = document.getElementById("hero-cta-ios");
    if (heroActions && macCta && iosCta) {
      iosCta.classList.remove("action-secondary");
      iosCta.classList.add("action-primary");
      macCta.classList.remove("action-primary");
      macCta.classList.add("action-secondary");
      heroActions.insertBefore(iosCta, macCta);
    }
    setPreviewPlatform("ios");
  }

  // macOS People List | Map toggle & interactive Map node selection
  const peopleModeButtons = Array.from(document.querySelectorAll("[data-people-mode]"));
  const peopleListView = document.getElementById("people-list-view");
  const peopleMapView = document.getElementById("people-map-view");
  for (const btn of peopleModeButtons) {
    btn.addEventListener("click", () => {
      const isMap = btn.dataset.peopleMode === "map";
      if (peopleListView) peopleListView.hidden = isMap;
      if (peopleMapView) peopleMapView.hidden = !isMap;
      for (const other of peopleModeButtons) {
        other.setAttribute("aria-pressed", String(other === btn));
      }
    });
  }

  const mapPeople = {
    hannah: {
      name: "Hannah Park",
      ring: "Inner ring · Pinned",
      activity: "12 alerts in 30d · Friends, Running club",
      channels: "Messages, WhatsApp, Gmail",
      note: "Training for the half marathon in May. Her sister’s physical therapist is in Ballard—ask for the name on Thursday.",
    },
    marco: {
      name: "Marco Rossi",
      ring: "Inner ring · Active",
      activity: "7 alerts in 30d · Home",
      channels: "WhatsApp, Messages",
      note: "Bringing warm limestone kitchen tile samples around 4 PM today.",
    },
    priya: {
      name: "Priya Nair",
      ring: "Middle ring · Follow-up due",
      activity: "4 alerts in 30d · Work",
      channels: "Gmail, Slack",
      note: "Connected her with Sam; follow up Friday at 10 AM to set up coffee next week.",
    },
    daniel: {
      name: "Daniel Okafor",
      ring: "Outer ring · Quiet",
      activity: "1 alert in 30d · Community",
      channels: "LinkedIn",
      note: "Met after last week’s talk—offered coffee next time in Seattle.",
    },
  };

  const mapPersonButtons = Array.from(document.querySelectorAll("[data-map-person]"));
  for (const btn of mapPersonButtons) {
    btn.addEventListener("click", () => {
      const person = mapPeople[btn.dataset.mapPerson || "hannah"];
      if (!person) return;
      for (const other of mapPersonButtons) {
        other.classList.toggle("is-selected", other === btn);
      }
      const fields = {
        "map-detail-ring": person.ring,
        "map-detail-name": person.name,
        "map-detail-activity": person.activity,
        "map-detail-channels": person.channels,
        "map-detail-note": person.note,
      };
      for (const [id, text] of Object.entries(fields)) {
        const el = document.getElementById(id);
        if (el) el.textContent = text;
      }
    });
  }

  // macOS compact glassmorphic UtilityModalOverlay (Apps & Recovery pop-up modals)
  const utilityModalButtons = Array.from(document.querySelectorAll("[data-utility-modal]"));
  const utilityModal = document.getElementById("mac-utility-modal");
  const utilityModalClose = document.getElementById("utility-modal-close");
  const utilityModalIcon = document.getElementById("utility-modal-icon");
  const utilityModalTitle = document.getElementById("utility-modal-title");
  const utilityModalBadge = document.getElementById("utility-modal-badge");
  const utilityModalSubtitle = document.getElementById("utility-modal-subtitle");
  const utilityModalApps = document.getElementById("utility-modal-apps");
  const utilityModalRecovery = document.getElementById("utility-modal-recovery");
  let activeUtilityModal = null;

  function setUtilityModal(kind) {
    activeUtilityModal = activeUtilityModal === kind ? null : kind;
    if (utilityModal) utilityModal.hidden = !activeUtilityModal;
    for (const btn of utilityModalButtons) {
      btn.setAttribute("aria-pressed", String(btn.dataset.utilityModal === activeUtilityModal));
    }
    if (!activeUtilityModal) return;

    const isApps = activeUtilityModal === "apps";
    if (utilityModalIcon) utilityModalIcon.textContent = isApps ? "⊞" : "↻";
    if (utilityModalTitle) utilityModalTitle.textContent = isApps ? "Apps" : "Recovery";
    if (utilityModalBadge) {
      utilityModalBadge.textContent = isApps ? "4 enabled" : "Paired";
    }
    if (utilityModalSubtitle) {
      utilityModalSubtitle.textContent = isApps
        ? "Choose which Mac and forwarded iPhone apps Notifdex captures."
        : "Notification Center wake scans, sleep coverage gaps, and iCloud Sync.";
    }
    if (utilityModalApps) utilityModalApps.hidden = !isApps;
    if (utilityModalRecovery) utilityModalRecovery.hidden = isApps;
  }

  for (const btn of utilityModalButtons) {
    btn.addEventListener("click", () => {
      setUtilityModal(btn.dataset.utilityModal || "apps");
    });
  }

  for (const btn of navButtons) {
    btn.addEventListener("click", () => {
      if (activeUtilityModal) setUtilityModal(null);
    });
  }

  if (utilityModalClose) {
    utilityModalClose.addEventListener("click", () => setUtilityModal(null));
  }

  if (utilityModal) {
    utilityModal.addEventListener("click", (ev) => {
      if (ev.target === utilityModal) setUtilityModal(null);
    });
  }

  // iPhone interactive preview: tabs, inbox list, scope + app filters, detail drill-in, setup subtabs
  const iosTabButtons = Array.from(document.querySelectorAll("[data-ios-tab]"));
  const iosPanels = Array.from(document.querySelectorAll("[data-ios-panel]"));
  const iosAlertListEl = document.getElementById("demo-ios-alert-list");
  const iosInboxListView = document.getElementById("ios-inbox-list-view");
  const iosInboxDetailView = document.getElementById("ios-inbox-detail-view");
  const iosDetailBackBtn = document.getElementById("ios-detail-back");
  const iosFilterButtons = Array.from(document.querySelectorAll("[data-ios-filter]"));
  const iosAppFilterButtons = Array.from(document.querySelectorAll("[data-ios-app-filter]"));
  const iosSetupSubButtons = Array.from(document.querySelectorAll("[data-ios-setup-sub]"));
  const iosSetupNavTitle = document.getElementById("ios-setup-nav-title");
  const iosSetupCapturePane = document.getElementById("ios-setup-capture-pane");
  const iosSetupSyncPane = document.getElementById("ios-setup-sync-pane");
  let iosActiveFilter = "all";
  let iosActiveApp = "all";

  const iosAppGlyphs = {
    Messages: "💬",
    WhatsApp: "✆",
    Gmail: "✉",
    LinkedIn: "in",
  };

  function openIosDetail(alert) {
    const fields = {
      "ios-detail-meta": `${alert.app} · ${alert.time} · iPhone`,
      "ios-detail-title": alert.title,
      "ios-detail-body": alert.body,
      "ios-detail-person": alert.person,
      "ios-detail-workspace": alert.workspace,
      "ios-detail-followup": alert.followup,
    };
    for (const [id, text] of Object.entries(fields)) {
      const el = document.getElementById(id);
      if (el) el.textContent = text;
    }
    if (iosInboxListView) iosInboxListView.hidden = true;
    if (iosInboxDetailView) iosInboxDetailView.hidden = false;
  }

  function closeIosDetail() {
    if (iosInboxDetailView) iosInboxDetailView.hidden = true;
    if (iosInboxListView) iosInboxListView.hidden = false;
  }

  function renderIosList() {
    if (!iosAlertListEl) return;
    const items = sampleAlerts.filter((item) => {
      if (iosActiveFilter === "unread" && !item.unread) return false;
      if (iosActiveFilter === "flagged" && !item.flagged) return false;
      if (iosActiveApp !== "all" && item.app !== iosActiveApp) return false;
      return true;
    });

    iosAlertListEl.textContent = "";
    for (const item of items) {
      const appSlug = item.app.toLowerCase();
      const row = document.createElement("button");
      row.type = "button";
      row.className = "ios-inbox-row";

      const badge = document.createElement("span");
      badge.className = `ios-app-badge ios-app-badge-${appSlug}`;
      badge.setAttribute("aria-hidden", "true");
      badge.textContent = iosAppGlyphs[item.app] || "●";
      if (item.unread) {
        const dot = document.createElement("span");
        dot.className = "ios-unread-dot";
        badge.appendChild(dot);
      }

      const main = document.createElement("div");
      main.className = "ios-row-main";

      const top = document.createElement("div");
      top.className = "ios-row-top";

      const appName = document.createElement("span");
      appName.className = `ios-app-name ios-app-name-${appSlug}`;
      appName.textContent = item.app;

      const prov = document.createElement("span");
      prov.className = "ios-prov-pill";
      prov.textContent = "iPhone";

      const right = document.createElement("span");
      right.className = "ios-row-right";
      if (item.flagged) {
        const flag = document.createElement("span");
        flag.className = "ios-flag-mark";
        flag.textContent = "⚑";
        flag.setAttribute("aria-hidden", "true");
        right.appendChild(flag);
      }
      right.appendChild(document.createTextNode(item.time));

      top.appendChild(appName);
      top.appendChild(prov);
      top.appendChild(right);

      const sender = document.createElement("div");
      sender.className = "ios-row-sender";
      sender.textContent = item.sender;

      const body = document.createElement("div");
      body.className = "ios-row-body";
      body.textContent = item.body;

      main.appendChild(top);
      main.appendChild(sender);
      main.appendChild(body);

      row.appendChild(badge);
      row.appendChild(main);

      row.addEventListener("click", () => openIosDetail(item));
      iosAlertListEl.appendChild(row);
    }
  }

  for (const btn of iosTabButtons) {
    btn.addEventListener("click", () => {
      const target = btn.dataset.iosTab;
      for (const other of iosTabButtons) {
        other.setAttribute("aria-selected", String(other === btn));
      }
      for (const panel of iosPanels) {
        panel.hidden = panel.dataset.iosPanel !== target;
      }
      if (target === "inbox") {
        closeIosDetail();
      }
    });
  }

  for (const btn of iosFilterButtons) {
    btn.addEventListener("click", () => {
      iosActiveFilter = btn.dataset.iosFilter || "all";
      for (const other of iosFilterButtons) {
        other.setAttribute("aria-pressed", String(other === btn));
      }
      renderIosList();
    });
  }

  for (const btn of iosAppFilterButtons) {
    btn.addEventListener("click", () => {
      iosActiveApp = btn.dataset.iosAppFilter || "all";
      for (const other of iosAppFilterButtons) {
        other.setAttribute("aria-pressed", String(other === btn));
      }
      renderIosList();
    });
  }

  for (const btn of iosSetupSubButtons) {
    btn.addEventListener("click", () => {
      const isSync = btn.dataset.iosSetupSub === "sync";
      if (iosSetupCapturePane) iosSetupCapturePane.hidden = isSync;
      if (iosSetupSyncPane) iosSetupSyncPane.hidden = !isSync;
      if (iosSetupNavTitle) iosSetupNavTitle.textContent = isSync ? "Sync & Status" : "Capture";
      for (const other of iosSetupSubButtons) {
        other.setAttribute("aria-pressed", String(other === btn));
      }
    });
  }

  if (iosDetailBackBtn) {
    iosDetailBackBtn.addEventListener("click", closeIosDetail);
  }

  renderIosList();

  // Copy install command
  const copyBtn = document.getElementById("copy-install-btn");
  const installCode = document.getElementById("install-command");
  if (copyBtn && installCode && navigator.clipboard) {
    copyBtn.addEventListener("click", async () => {
      try {
        await navigator.clipboard.writeText(installCode.textContent?.trim() || "");
        copyBtn.textContent = "Copied";
        window.setTimeout(() => {
          copyBtn.textContent = "Copy";
        }, 1800);
      } catch {
        copyBtn.textContent = "Copy";
      }
    });
  }
})();

// Updates page platform filter (All / macOS / iOS)
(() => {
  const buttons = Array.from(document.querySelectorAll("[data-updates-platform]"));
  const entries = Array.from(document.querySelectorAll(".release-entry[data-platforms]"));
  const countEl = document.getElementById("updates-filter-count");
  if (!buttons.length || !entries.length) return;

  function applyFilter(platform) {
    let visible = 0;
    for (const entry of entries) {
      const supported = (entry.dataset.platforms || "").split(/\s+/).filter(Boolean);
      const showEntry = platform === "all" || supported.includes(platform);
      entry.hidden = !showEntry;
      if (showEntry) {
        visible += 1;
        const groups = Array.from(entry.querySelectorAll(".release-platform-group[data-platform]"));
        for (const group of groups) {
          const groupPlatform = group.dataset.platform || "shared";
          group.hidden = platform !== "all" && groupPlatform !== "shared" && groupPlatform !== platform;
        }
      }
    }
    if (countEl) {
      const label = visible === 1 ? "release" : "releases";
      countEl.textContent = platform === "all"
        ? `Showing all ${visible} ${label}`
        : `Showing ${visible} ${platform === "macos" ? "macOS" : "iOS"} ${label}`;
    }
  }

  for (const btn of buttons) {
    btn.addEventListener("click", () => {
      const next = btn.dataset.updatesPlatform || "all";
      for (const other of buttons) {
        other.setAttribute("aria-pressed", String(other === btn));
      }
      applyFilter(next);
    });
  }

  applyFilter("all");
})();

// iOS 27 walkthrough video synced setup steps
(() => {
  const video = document.getElementById("ios-walkthrough-video");
  const steps = Array.from(document.querySelectorAll(".walkthrough-step[data-step-start]"));
  const timeEl = document.getElementById("ios-walkthrough-time");
  if (!(video instanceof HTMLVideoElement) || !steps.length) return;

  function formatTime(seconds) {
    const clamped = Math.max(0, Math.floor(Number.isFinite(seconds) ? seconds : 0));
    const mins = Math.floor(clamped / 60);
    const secs = clamped % 60;
    return `${mins}:${String(secs).padStart(2, "0")}`;
  }

  function updateTimeDisplay() {
    if (!timeEl) return;
    const total = Number.isFinite(video.duration) && video.duration > 0 ? video.duration : 42;
    if (video.currentTime > 0 && !video.ended) {
      timeEl.textContent = `${formatTime(video.currentTime)} / ${formatTime(total)}`;
    } else {
      timeEl.textContent = formatTime(total);
    }
  }

  function syncActiveStep(currentTime) {
    let matched = steps[0];
    for (const step of steps) {
      const start = Number(step.dataset.stepStart);
      const end = Number(step.dataset.stepEnd);
      if (currentTime >= start && currentTime < end) {
        matched = step;
        break;
      }
    }
    for (const step of steps) {
      const active = step === matched;
      step.classList.toggle("is-active", active);
      const trigger = step.querySelector(".walkthrough-step-trigger");
      if (trigger) {
        if (active) {
          trigger.setAttribute("aria-current", "step");
        } else {
          trigger.removeAttribute("aria-current");
        }
      }
    }
  }

  function jumpToStep(step) {
    const seek = Number(step.dataset.stepSeek ?? step.dataset.stepStart);
    if (!Number.isFinite(seek)) return;
    const target = Number.isFinite(video.duration) && video.duration > 0
      ? Math.min(seek, Math.max(0, video.duration - 0.1))
      : seek;

    const applySeek = () => {
      video.currentTime = target;
      syncActiveStep(target);
      updateTimeDisplay();
      const playPromise = video.play();
      if (playPromise && typeof playPromise.catch === "function") {
        playPromise.catch(() => {});
      }
    };

    if (video.readyState >= 1) {
      applySeek();
    } else {
      video.addEventListener("loadedmetadata", applySeek, { once: true });
      video.load();
    }
  }

  for (const step of steps) {
    const trigger = step.querySelector(".walkthrough-step-trigger");
    if (trigger) {
      trigger.addEventListener("click", (ev) => {
        ev.stopPropagation();
        jumpToStep(step);
      });
    }
    step.addEventListener("click", (ev) => {
      if (ev.target instanceof Element && ev.target.closest("a, button")) return;
      jumpToStep(step);
    });
  }

  video.addEventListener("timeupdate", () => {
    syncActiveStep(video.currentTime);
    updateTimeDisplay();
  });

  video.addEventListener("seeked", () => {
    syncActiveStep(video.currentTime);
    updateTimeDisplay();
  });

  video.addEventListener("loadedmetadata", updateTimeDisplay);
  video.addEventListener("ended", () => {
    syncActiveStep(video.duration || 42);
    updateTimeDisplay();
  });

  syncActiveStep(0);
  updateTimeDisplay();
})();
