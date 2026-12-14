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
    themeToggleBtn.addEventListener("click", (ev) => {
      const current = document.documentElement.dataset.theme === "dark" ? "dark" : "light";
      applyTheme(current === "dark" ? "light" : "dark", true);
      // Release focus after pointer/touch clicks so scrolling down can still auto-hide the header;
      // preserve focus for keyboard activation (ev.detail === 0).
      if (ev.detail > 0) {
        themeToggleBtn.blur();
      }
    });
  }

  /* =========================================================================
     0b. Auto-hide top navigation bar on scroll down, reveal on scroll up
         Maximizes reading space (especially on mobile) while keeping quick
         nav access on upward scroll, top-of-page, or keyboard focus.
     ========================================================================= */
  const siteHeader = document.querySelector(".site-header");
  if (siteHeader instanceof HTMLElement) {
    const DOWN_THRESHOLD = 10;
    const UP_THRESHOLD = 8;
    const TOP_REVEAL_Y = 24;

    let lastScrollY = Math.max(0, window.scrollY || 0);
    let isHeaderHidden = false;
    let rafPending = false;
    let lastInputWasKeyboard = false;

    window.addEventListener(
      "keydown",
      (ev) => {
        if (ev.key === "Tab" || ev.key.startsWith("Arrow") || ev.key === "Enter" || ev.key === " ") {
          lastInputWasKeyboard = true;
        }
      },
      { passive: true }
    );

    window.addEventListener(
      "pointerdown",
      () => {
        lastInputWasKeyboard = false;
      },
      { passive: true }
    );

    function hasKeyboardFocusInHeader() {
      if (!lastInputWasKeyboard) return false;
      const active = document.activeElement;
      if (!active || !siteHeader.contains(active)) return false;
      try {
        return active.matches(":focus-visible");
      } catch {
        return true;
      }
    }

    function isNearPageBottom(scrollY) {
      const maxScroll = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
      return maxScroll > 0 && scrollY >= maxScroll - 4;
    }

    function setHeaderHidden(nextHidden) {
      if (nextHidden === isHeaderHidden) return;
      isHeaderHidden = nextHidden;
      siteHeader.classList.toggle("is-hidden", isHeaderHidden);
    }

    function hasOpenDropdownInHeader() {
      return Boolean(siteHeader.querySelector(".nav-dropdown.is-open"));
    }

    function updateHeaderOnScroll() {
      const rawY = window.scrollY || 0;
      const currentY = Math.max(0, rawY);
      const headerHeight = siteHeader.offsetHeight || 64;

      // Always reveal near the top (guards iOS Safari top rubber-band overscroll),
      // when keyboard focus is inside the header, or while a header dropdown is open.
      if (rawY <= TOP_REVEAL_Y || hasKeyboardFocusInHeader() || hasOpenDropdownInHeader()) {
        setHeaderHidden(false);
        lastScrollY = currentY;
        return;
      }

      const delta = currentY - lastScrollY;
      if (delta > 0) {
        if (isHeaderHidden || currentY <= headerHeight) {
          lastScrollY = currentY;
        } else if (delta >= DOWN_THRESHOLD) {
          setHeaderHidden(true);
          lastScrollY = currentY;
        }
      } else if (delta < 0) {
        if (!isHeaderHidden) {
          lastScrollY = currentY;
        } else if (isNearPageBottom(currentY)) {
          // Guard against iOS Safari bottom rubber-band overscroll bounce
          lastScrollY = currentY;
        } else if (-delta >= UP_THRESHOLD) {
          setHeaderHidden(false);
          lastScrollY = currentY;
        }
      }
    }

    window.addEventListener(
      "scroll",
      () => {
        if (rafPending) return;
        rafPending = true;
        window.requestAnimationFrame(() => {
          rafPending = false;
          updateHeaderOnScroll();
        });
      },
      { passive: true }
    );

    siteHeader.addEventListener("focusin", () => {
      if (hasKeyboardFocusInHeader()) {
        setHeaderHidden(false);
      }
    });

    window.addEventListener(
      "resize",
      () => {
        const currentY = Math.max(0, window.scrollY || 0);
        if (currentY <= TOP_REVEAL_Y) {
          setHeaderHidden(false);
        }
        lastScrollY = currentY;
      },
      { passive: true }
    );
  }

  /* =========================================================================
     0c. Setup navigation dropdown — clean click/keyboard menu with silent
         device-aware ordering (iOS first on iPhone/iPad, macOS first on desktop)
     ========================================================================= */
  const isIOSNavVisitor =
    /iPhone|iPad|iPod/i.test(navigator.userAgent || "") ||
    (navigator.platform === "MacIntel" && navigator.maxTouchPoints > 1);

  const setupDropdowns = Array.from(document.querySelectorAll("[data-setup-dropdown]"));
  for (const dropdown of setupDropdowns) {
    const trigger = dropdown.querySelector(".nav-dropdown-trigger");
    const menu = dropdown.querySelector(".nav-dropdown-menu");
    if (!(trigger instanceof HTMLButtonElement) || !(menu instanceof HTMLElement)) continue;

    if (isIOSNavVisitor) {
      const iosItem = menu.querySelector('[data-setup-platform="ios"]');
      const macItem = menu.querySelector('[data-setup-platform="macos"]');
      if (iosItem && macItem && iosItem !== menu.firstElementChild) {
        menu.insertBefore(iosItem, macItem);
      }
    }

    function setOpen(nextOpen) {
      dropdown.classList.toggle("is-open", nextOpen);
      trigger.setAttribute("aria-expanded", String(nextOpen));
    }

    trigger.addEventListener("click", (ev) => {
      ev.stopPropagation();
      const willOpen = !dropdown.classList.contains("is-open");
      setOpen(willOpen);
    });

    dropdown.addEventListener("keydown", (ev) => {
      const items = Array.from(menu.querySelectorAll('[role="menuitem"]'));
      if (ev.key === "Escape") {
        if (dropdown.classList.contains("is-open")) {
          setOpen(false);
          trigger.focus();
        }
        return;
      }
      if (!items.length) return;
      if (ev.key === "ArrowDown") {
        ev.preventDefault();
        if (!dropdown.classList.contains("is-open")) {
          setOpen(true);
          items[0].focus();
        } else {
          const idx = items.indexOf(document.activeElement);
          items[(idx + 1) % items.length].focus();
        }
      } else if (ev.key === "ArrowUp") {
        ev.preventDefault();
        if (!dropdown.classList.contains("is-open")) {
          setOpen(true);
          items[items.length - 1].focus();
        } else {
          const idx = items.indexOf(document.activeElement);
          items[(idx - 1 + items.length) % items.length].focus();
        }
      }
    });

    document.addEventListener("click", (ev) => {
      if (dropdown.classList.contains("is-open") && !dropdown.contains(ev.target)) {
        setOpen(false);
      }
    });

    document.addEventListener("focusin", (ev) => {
      if (dropdown.classList.contains("is-open") && !dropdown.contains(ev.target)) {
        setOpen(false);
      }
    });
  }

  /* =========================================================================
     1. Optical Glass Flipbook — True 3D hinged acrylic plates
        Inspired by Resources/Icons/AppIcon.png and "Flipping Memories":
        12 chamfered glass slabs hinged along a warm spine with per-leaf
        spring-damper physics, natural daylight caustics, subtle micro-grain
        frost, and click/tap-to-hold interaction across desktop & mobile.
     ========================================================================= */
  const canvas = document.getElementById("glass-leaves");
  const stage = document.getElementById("hero-stage");

  if (canvas instanceof HTMLCanvasElement && stage) {
    const ctx = canvas.getContext("2d");
    const reducedMotionQuery = window.matchMedia("(prefers-reduced-motion: reduce)");
    let reducedMotion = reducedMotionQuery.matches;

    // Symmetrical 12-plate chromatic palette extracted from Resources/Icons/AppIcon.png
    const palette = [
      { rgb: [20, 62, 184],   deep: [10, 34, 126],  rim: [130, 178, 255], alpha: 0.86 }, // Deep ultramarine
      { rgb: [44, 98, 214],   deep: [22, 56, 160],  rim: [165, 206, 255], alpha: 0.78 }, // Cobalt
      { rgb: [118, 170, 226], deep: [70, 124, 192], rim: [216, 236, 255], alpha: 0.68 }, // Glacial blue
      { rgb: [224, 106, 80],  deep: [188, 58, 36],  rim: [255, 198, 180], alpha: 0.78 }, // Persimmon
      { rgb: [234, 144, 118], deep: [198, 88, 62],  rim: [255, 216, 202], alpha: 0.70 }, // Coral blush
      { rgb: [232, 192, 114], deep: [190, 140, 54], rim: [252, 238, 202], alpha: 0.70 }, // Warm champagne (upper spine)
      { rgb: [242, 224, 182], deep: [202, 170, 108],rim: [255, 248, 228], alpha: 0.68 }, // Sunlit vellum (lower spine)
      { rgb: [234, 144, 118], deep: [198, 88, 62],  rim: [255, 216, 202], alpha: 0.70 }, // Coral blush
      { rgb: [224, 106, 80],  deep: [188, 58, 36],  rim: [255, 198, 180], alpha: 0.78 }, // Persimmon
      { rgb: [118, 170, 226], deep: [70, 124, 192], rim: [216, 236, 255], alpha: 0.68 }, // Glacial blue
      { rgb: [44, 98, 214],   deep: [22, 56, 160],  rim: [165, 206, 255], alpha: 0.78 }, // Cobalt
      { rgb: [20, 62, 184],   deep: [10, 34, 126],  rim: [130, 178, 255], alpha: 0.86 }, // Deep ultramarine
    ];

    const springs = palette.map(() => ({
      angle: 0, vAngle: 0,
      lift: 0,  vLift: 0,
      twist: 0, vTwist: 0,
    }));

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
      pinnedIndex: -1,
      t: 0,
      visible: true,
      rafId: 0,
      lastTime: performance.now(),
    };

    // Subtle procedural frosted-glass micro-grain (cached once offscreen)
    let grainPattern = null;
    if (ctx) {
      const grainCanvas = document.createElement("canvas");
      grainCanvas.width = 96;
      grainCanvas.height = 96;
      const gctx = grainCanvas.getContext("2d");
      if (gctx) {
        const img = gctx.createImageData(96, 96);
        for (let i = 0; i < img.data.length; i += 4) {
          const v = 128 + (Math.random() - 0.5) * 84;
          img.data[i] = v;
          img.data[i + 1] = v;
          img.data[i + 2] = v;
          img.data[i + 3] = 14;
        }
        gctx.putImageData(img, 0, 0);
        grainPattern = ctx.createPattern(grainCanvas, "repeat");
      }
    }

    function resize() {
      const rect = stage.getBoundingClientRect();
      state.width = Math.max(240, Math.round(rect.width));
      state.height = Math.max(240, Math.round(rect.height));
      state.dpr = Math.min(window.devicePixelRatio || 1, 2);
      canvas.width = Math.round(state.width * state.dpr);
      canvas.height = Math.round(state.height * state.dpr);
    }

    function project3D(px, py, pz, cx, cy, fov) {
      const s = fov / (fov + pz);
      return { x: cx + px * s, y: cy + py * s, s };
    }

    function traceRoundedQuad(c, pts, radius) {
      c.beginPath();
      for (let i = 0; i < 4; i++) {
        const pPrev = pts[(i + 3) % 4];
        const pCurr = pts[i];
        const pNext = pts[(i + 1) % 4];
        const dx1 = pPrev.x - pCurr.x;
        const dy1 = pPrev.y - pCurr.y;
        const dx2 = pNext.x - pCurr.x;
        const dy2 = pNext.y - pCurr.y;
        const l1 = Math.hypot(dx1, dy1) || 1;
        const l2 = Math.hypot(dx2, dy2) || 1;
        const r = Math.min(radius, l1 * 0.28, l2 * 0.28);
        const ax = pCurr.x + (dx1 / l1) * r;
        const ay = pCurr.y + (dy1 / l1) * r;
        const bx = pCurr.x + (dx2 / l2) * r;
        const by = pCurr.y + (dy2 / l2) * r;
        if (i === 0) c.moveTo(ax, ay);
        else c.lineTo(ax, ay);
        c.quadraticCurveTo(pCurr.x, pCurr.y, bx, by);
      }
      c.closePath();
    }

    function stepSpring(val, vel, target, stiffness, damping, dt) {
      const force = (target - val) * stiffness;
      const nv = (vel + force * dt) * Math.exp(-damping * dt);
      return [val + nv * dt, nv];
    }

    function mixChannel(a, b, t) {
      return Math.round(a + (b - a) * t);
    }

    function drawFrame(dt) {
      if (!ctx) return;
      const { width, height, dpr } = state;
      const unit = Math.min(width, height);
      const isDark = document.documentElement.dataset.theme === "dark";
      const n = palette.length;

      // Smooth pointer tracking (frame-rate independent)
      if (!reducedMotion) {
        const ptrDecay = 1 - Math.exp(-8.5 * dt);
        const hovDecay = 1 - Math.exp(-6.5 * dt);
        state.x += (state.targetX - state.x) * ptrDecay;
        state.y += (state.targetY - state.y) * ptrDecay;
        state.hover += (state.targetHover - state.hover) * hovDecay;
        state.t += dt;
      } else {
        state.x = state.targetX;
        state.y = state.targetY;
        state.hover = state.targetHover;
      }

      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
      ctx.clearRect(0, 0, width, height);

      const cx = width * 0.5;
      const cy = height * 0.5;
      const fov = unit * 1.68;

      const idleWave = reducedMotion ? 0 : Math.sin(state.t * 0.52) * 0.18;
      const pinnedU = state.pinnedIndex >= 0 ? (state.pinnedIndex / (n - 1)) * 2 - 1 : null;
      const focusU = pinnedU !== null
        ? pinnedU
        : state.y * 0.88 * state.hover + idleWave * (1 - state.hover * 0.85);
      const lightX = state.x * state.hover + (reducedMotion ? 0 : Math.cos(state.t * 0.42) * 0.14 * (1 - state.hover));

      // Grounding studio shadow + gentle caustic pool (natural daylight on Alabaster, luminous on Obsidian)
      if (!isDark) {
        const contactShadow = ctx.createRadialGradient(
          cx - lightX * unit * 0.025,
          cy + unit * 0.04,
          unit * 0.06,
          cx,
          cy + unit * 0.03,
          unit * 0.46
        );
        contactShadow.addColorStop(0, "rgba(28, 36, 58, 0.055)");
        contactShadow.addColorStop(0.58, "rgba(28, 36, 58, 0.024)");
        contactShadow.addColorStop(1, "rgba(28, 36, 58, 0)");
        ctx.fillStyle = contactShadow;
        ctx.fillRect(0, 0, width, height);

        const causticPool = ctx.createRadialGradient(
          cx + lightX * unit * 0.045,
          cy + focusU * unit * 0.18,
          unit * 0.02,
          cx,
          cy,
          unit * 0.44
        );
        causticPool.addColorStop(0, "rgba(232, 198, 138, 0.14)");
        causticPool.addColorStop(0.45, "rgba(222, 134, 106, 0.055)");
        causticPool.addColorStop(0.78, "rgba(38, 86, 206, 0.045)");
        causticPool.addColorStop(1, "rgba(245, 244, 240, 0)");
        ctx.fillStyle = causticPool;
        ctx.fillRect(0, 0, width, height);
      } else {
        const darkPool = ctx.createRadialGradient(
          cx + lightX * unit * 0.05,
          cy + focusU * unit * 0.18,
          unit * 0.03,
          cx,
          cy,
          unit * 0.48
        );
        darkPool.addColorStop(0, "rgba(255, 224, 164, 0.15)");
        darkPool.addColorStop(0.44, "rgba(224, 118, 90, 0.075)");
        darkPool.addColorStop(0.76, "rgba(38, 86, 206, 0.09)");
        darkPool.addColorStop(1, "rgba(14, 15, 20, 0)");
        ctx.fillStyle = darkPool;
        ctx.fillRect(0, 0, width, height);
      }

      const plateW = Math.min(width * 0.62, unit * 0.64);
      const plateDepth = unit * 0.205;
      const stackSpan = height * 0.56;
      const slabThick = Math.max(3.1, unit * 0.0092);
      const cornerR = Math.max(4.5, unit * 0.0135);
      const halfW = plateW * 0.5;

      const items = [];
      for (let i = 0; i < n; i++) {
        const u = (i / (n - 1)) * 2 - 1; // -1 (top) .. +1 (bottom)
        const d = u - focusU;
        const absD = Math.abs(d);
        const prox = Math.exp(-absD * absD * 5.0);

        // Smooth continuous parting via tanh (zero discontinuity at d = 0)
        const openStrength = state.pinnedIndex >= 0 ? 1.12 : (0.38 + state.hover * 0.68);
        const targetAngle = Math.tanh(d * 2.15) * 0.68 * openStrength + u * 0.32;
        const targetLift = Math.tanh(d * 2.5) * (unit * 0.036 * openStrength);
        const targetTwist = Math.sin(d * 2.1) * lightX * 0.21;

        const sp = springs[i];
        if (reducedMotion) {
          sp.angle = targetAngle;
          sp.lift = targetLift;
          sp.twist = targetTwist;
        } else {
          const k = 122 - absD * 18;
          [sp.angle, sp.vAngle] = stepSpring(sp.angle, sp.vAngle, targetAngle, k, 11.5, dt);
          [sp.lift, sp.vLift] = stepSpring(sp.lift, sp.vLift, targetLift, 110, 11.0, dt);
          [sp.twist, sp.vTwist] = stepSpring(sp.twist, sp.vTwist, targetTwist, 95, 10.2, dt);
        }

        const spineY = u * (stackSpan * 0.5) + sp.lift;
        const spineZ = unit * 0.11 + Math.abs(u) * (unit * 0.055);

        const cosA = Math.cos(sp.angle);
        const sinA = Math.sin(sp.angle);
        const cosT = Math.cos(sp.twist);
        const sinT = Math.sin(sp.twist);

        function makeCorner(lx, depth, thickOff) {
          const ry = depth * sinA + thickOff * cosA;
          const rz = -depth * cosA + thickOff * sinA;
          const tx = lx * cosT + rz * sinT;
          const tz = -lx * sinT + rz * cosT;
          return { x: tx, y: spineY + ry, z: spineZ + tz };
        }

        const topPts3 = [
          makeCorner(-halfW, 0, 0),
          makeCorner( halfW, 0, 0),
          makeCorner( halfW, plateDepth, 0),
          makeCorner(-halfW, plateDepth, 0),
        ];
        const edgeSign = sp.angle >= 0 ? -1 : 1;
        const botPts3 = [
          makeCorner(-halfW, 0, edgeSign * slabThick),
          makeCorner( halfW, 0, edgeSign * slabThick),
          makeCorner( halfW, plateDepth, edgeSign * slabThick),
          makeCorner(-halfW, plateDepth, edgeSign * slabThick),
        ];

        const top2 = topPts3.map((pt) => project3D(pt.x, pt.y, pt.z, cx, cy, fov));
        const bot2 = botPts3.map((pt) => project3D(pt.x, pt.y, pt.z, cx, cy, fov));

        items.push({
          i,
          absD,
          prox,
          pigment: palette[i],
          top2,
          bot2,
          twist: sp.twist,
          isPinned: state.pinnedIndex === i,
        });
      }

      // Warm backlit spine radiance (restrained sunlit honey on Alabaster, warm amber on Obsidian)
      const glowY = cy + focusU * (stackSpan * 0.44);
      const spineGlow = ctx.createRadialGradient(
        cx + lightX * unit * 0.03,
        glowY,
        unit * 0.015,
        cx,
        glowY,
        plateW * 0.68
      );
      if (isDark) {
        spineGlow.addColorStop(0, "rgba(255, 242, 212, 0.50)");
        spineGlow.addColorStop(0.45, "rgba(240, 194, 118, 0.18)");
        spineGlow.addColorStop(1, "rgba(240, 194, 118, 0)");
      } else {
        spineGlow.addColorStop(0, "rgba(250, 236, 202, 0.46)");
        spineGlow.addColorStop(0.48, "rgba(236, 202, 144, 0.16)");
        spineGlow.addColorStop(1, "rgba(236, 202, 144, 0)");
      }
      ctx.fillStyle = spineGlow;
      ctx.fillRect(0, glowY - unit * 0.20, width, unit * 0.40);

      // Draw outer plates first, parting focal plates last for crisp layered depth
      items.sort((a, b) => b.absD - a.absD);

      for (const item of items) {
        const { top2, bot2, pigment, prox, twist, isPinned } = item;
        const [r, g, b] = pigment.rgb;
        const [dr, dg, db] = pigment.deep;
        const [rr, rg, rb] = pigment.rim;

        // 1. Soft colored caustic cast shadow beneath each glass slab
        ctx.save();
        const shadowOffY = unit * 0.019;
        const shadowPts = top2.map((pt) => ({ x: pt.x - lightX * 5.5, y: pt.y + shadowOffY }));
        traceRoundedQuad(ctx, shadowPts, cornerR);
        ctx.fillStyle = `rgba(${dr}, ${dg}, ${db}, ${isDark ? 0.18 : 0.06 + prox * 0.03})`;
        ctx.fill();
        ctx.restore();

        // 2. Main translucent glass body with Beer-Lambert-inspired gradient
        ctx.save();
        traceRoundedQuad(ctx, top2, cornerR);
        const bodyGrad = ctx.createLinearGradient(top2[0].x, top2[0].y, top2[3].x, top2[3].y);
        const aBoost = isPinned ? 0.09 : prox * 0.05;

        if (isDark) {
          bodyGrad.addColorStop(0, `rgba(255, 248, 232, ${0.18 + prox * 0.14})`);
          bodyGrad.addColorStop(0.38, `rgba(${r}, ${g}, ${b}, ${pigment.alpha * 0.60 + aBoost})`);
          bodyGrad.addColorStop(1, `rgba(${r}, ${g}, ${b}, ${Math.min(0.94, pigment.alpha * 0.92 + aBoost)})`);
        } else {
          // Natural daylight transmission: warm-tinted vellum hinge -> rich translucent pigment
          const hr = mixChannel(r, 250, 0.68);
          const hg = mixChannel(g, 244, 0.68);
          const hb = mixChannel(b, 228, 0.68);
          bodyGrad.addColorStop(0, `rgba(${hr}, ${hg}, ${hb}, ${0.36 + prox * 0.12})`);
          bodyGrad.addColorStop(0.40, `rgba(${r}, ${g}, ${b}, ${pigment.alpha * 0.64 + aBoost})`);
          bodyGrad.addColorStop(1, `rgba(${r}, ${g}, ${b}, ${Math.min(0.92, pigment.alpha * 0.90 + aBoost)})`);
        }
        ctx.fillStyle = bodyGrad;
        ctx.fill();

        // Subtle frosted-glass micro-grain inside the slab
        if (grainPattern) {
          ctx.clip();
          ctx.fillStyle = grainPattern;
          ctx.fillRect(0, 0, width, height);
        }

        // Gliding optical window sheen (gentler in daylight Alabaster so it never blinds)
        const sheenX = cx + lightX * plateW * 0.62;
        const sheenSpan = plateW * 0.42;
        const sheen = ctx.createLinearGradient(sheenX - sheenSpan, top2[0].y, sheenX + sheenSpan, top2[3].y);
        const sheenLow = isDark ? 0.11 + prox * 0.14 : 0.06 + prox * 0.08;
        const sheenPeak = isDark ? 0.24 + prox * 0.18 : 0.14 + prox * 0.11;
        sheen.addColorStop(0, "rgba(255, 255, 255, 0)");
        sheen.addColorStop(0.45, `rgba(255, 255, 255, ${sheenLow})`);
        sheen.addColorStop(0.52, `rgba(255, 255, 255, ${sheenPeak})`);
        sheen.addColorStop(0.60, "rgba(255, 255, 255, 0)");
        ctx.fillStyle = sheen;
        ctx.fill();

        // Crisp architectural glass edge
        ctx.strokeStyle = `rgba(${dr}, ${dg}, ${db}, ${isDark ? 0.44 : 0.24})`;
        ctx.lineWidth = 0.85;
        ctx.stroke();
        ctx.restore();

        // 3. Subtle side thickness bevels when twisted horizontally
        if (Math.abs(twist) > 0.02) {
          ctx.save();
          const sideQuad = twist > 0
            ? [top2[0], top2[3], bot2[3], bot2[0]]
            : [top2[1], top2[2], bot2[2], bot2[1]];
          traceRoundedQuad(ctx, sideQuad, 1.5);
          ctx.fillStyle = `rgba(${dr}, ${dg}, ${db}, ${Math.min(0.65, Math.abs(twist) * 2.4)})`;
          ctx.fill();
          ctx.restore();
        }

        // 4. Extruded cut-glass front bevel (saturated internal reflection + Fresnel wire)
        ctx.save();
        const frontQuad = [top2[3], top2[2], bot2[2], bot2[3]];
        traceRoundedQuad(ctx, frontQuad, 2);
        const edgeGrad = ctx.createLinearGradient(top2[3].x, top2[3].y, top2[2].x, top2[2].y);
        edgeGrad.addColorStop(0, `rgba(${dr}, ${dg}, ${db}, 0.88)`);
        edgeGrad.addColorStop(0.5, `rgba(${r}, ${g}, ${b}, 0.92)`);
        edgeGrad.addColorStop(1, `rgba(${dr}, ${dg}, ${db}, 0.88)`);
        ctx.fillStyle = edgeGrad;
        ctx.fill();

        // Fresnel specular rim along the cut glass edge
        ctx.beginPath();
        ctx.moveTo(top2[3].x + 3, top2[3].y);
        ctx.lineTo(top2[2].x - 3, top2[2].y);
        const rimGrad = ctx.createLinearGradient(top2[3].x, 0, top2[2].x, 0);
        const specPos = Math.max(0.15, Math.min(0.85, 0.5 + lightX * 0.34));
        const specAlpha = isDark ? 0.78 + prox * 0.18 : 0.56 + prox * 0.20;
        rimGrad.addColorStop(0, `rgba(${rr}, ${rg}, ${rb}, ${isDark ? 0.34 : 0.28})`);
        rimGrad.addColorStop(specPos, `rgba(255, 255, 255, ${specAlpha})`);
        rimGrad.addColorStop(1, `rgba(${rr}, ${rg}, ${rb}, ${isDark ? 0.34 : 0.28})`);
        ctx.strokeStyle = rimGrad;
        ctx.lineWidth = isPinned ? 1.7 : 1.15;
        ctx.stroke();
        ctx.restore();
      }
    }

    function loop(now) {
      state.rafId = 0;
      if (!state.visible || document.visibilityState === "hidden") return;
      const dt = Math.min(0.04, Math.max(0.001, (now - state.lastTime) / 1000));
      state.lastTime = now;
      drawFrame(dt);
      if (!reducedMotion) {
        state.rafId = window.requestAnimationFrame(loop);
      }
    }

    function startLoop() {
      if (reducedMotion) {
        drawFrame(0.016);
        return;
      }
      if (!state.rafId && state.visible && document.visibilityState !== "hidden") {
        state.lastTime = performance.now();
        state.rafId = window.requestAnimationFrame(loop);
      }
    }

    const heroEl = document.querySelector(".hero");
    const pointerTarget = heroEl || stage;
    let downPos = null;

    function updatePointerFromEvent(ev) {
      const rect = stage.getBoundingClientRect();
      if (!rect.width || !rect.height) return;
      const nx = ((ev.clientX - rect.left) / rect.width) * 2 - 1;
      const ny = ((ev.clientY - rect.top) / rect.height) * 2 - 1;
      state.targetX = Math.max(-1, Math.min(1, nx));
      state.targetY = Math.max(-1, Math.min(1, ny));
      state.targetHover = 1;
    }

    pointerTarget.addEventListener("pointermove", (ev) => {
      if (ev.pointerType === "touch") return;
      updatePointerFromEvent(ev);
      if (reducedMotion) drawFrame(0.016);
    });

    pointerTarget.addEventListener("pointerleave", (ev) => {
      if (ev.pointerType === "touch") return;
      state.targetX = 0;
      state.targetY = 0;
      state.targetHover = 0;
      if (reducedMotion) drawFrame(0.016);
    });

    stage.addEventListener("pointerdown", (ev) => {
      downPos = { x: ev.clientX, y: ev.clientY };
      if (ev.pointerType === "touch") {
        updatePointerFromEvent(ev);
      }
    });

    stage.addEventListener("pointermove", (ev) => {
      if (ev.pointerType !== "touch" || !downPos) return;
      // Allow horizontal light sweep on touch without fighting native vertical scroll
      const dx = Math.abs(ev.clientX - downPos.x);
      const dy = Math.abs(ev.clientY - downPos.y);
      if (dx > dy) {
        updatePointerFromEvent(ev);
      }
    });

    stage.addEventListener("pointerup", (ev) => {
      if (!downPos) return;
      const moved = Math.hypot(ev.clientX - downPos.x, ev.clientY - downPos.y);
      downPos = null;
      if (moved < 12) {
        const rect = stage.getBoundingClientRect();
        const ny = Math.max(-1, Math.min(1, ((ev.clientY - rect.top) / rect.height) * 2 - 1));
        const idx = Math.max(0, Math.min(palette.length - 1, Math.round(((ny + 0.82) / 1.64) * (palette.length - 1))));
        state.pinnedIndex = state.pinnedIndex === idx ? -1 : idx;
        if (ev.pointerType === "touch" && state.pinnedIndex === -1) {
          state.targetX = 0;
          state.targetY = 0;
          state.targetHover = 0;
        }
        if (reducedMotion) drawFrame(0.016);
      }
    });

    stage.addEventListener("pointercancel", () => {
      downPos = null;
    });

    if (typeof ResizeObserver === "function") {
      const ro = new ResizeObserver(() => {
        resize();
        if (reducedMotion) drawFrame(0.016);
      });
      ro.observe(stage);
    } else {
      window.addEventListener("resize", () => {
        resize();
        if (reducedMotion) drawFrame(0.016);
      });
    }

    if (typeof IntersectionObserver === "function") {
      const io = new IntersectionObserver(
        (entries) => {
          const entry = entries[0];
          state.visible = !entry || entry.isIntersecting;
          if (state.visible) startLoop();
        },
        { threshold: 0.01 }
      );
      io.observe(stage);
    }

    document.addEventListener("visibilitychange", () => {
      if (document.visibilityState === "visible") startLoop();
    });

    if (typeof reducedMotionQuery.addEventListener === "function") {
      reducedMotionQuery.addEventListener("change", (ev) => {
        reducedMotion = ev.matches;
        startLoop();
      });
    }

    if (themeToggleBtn) {
      themeToggleBtn.addEventListener("click", () => {
        if (reducedMotion) drawFrame(0.016);
      });
    }

    // Replace fallback image once canvas is ready
    const fallback = stage.querySelector(".hero-fallback");
    if (fallback) fallback.hidden = true;
    canvas.hidden = false;

    resize();
    startLoop();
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
    if (utilityModalTitle) utilityModalTitle.textContent = isApps ? "Apps" : "Settings";
    if (utilityModalBadge) {
      utilityModalBadge.textContent = isApps ? "4 enabled" : "Paired";
    }
    if (utilityModalSubtitle) {
      utilityModalSubtitle.textContent = isApps
        ? "Choose which Mac and forwarded iPhone apps Notifdex captures."
        : "Recovery scans, sleep coverage gaps, and iCloud Sync.";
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

  // Copy command buttons (install, update)
  const copyButtons = Array.from(document.querySelectorAll("[data-copy-target]"));
  for (const copyBtn of copyButtons) {
    const targetId = copyBtn.dataset.copyTarget;
    const codeEl = targetId ? document.getElementById(targetId) : null;
    if (!codeEl || !navigator.clipboard) continue;
    copyBtn.addEventListener("click", async () => {
      try {
        await navigator.clipboard.writeText(codeEl.textContent?.trim() || "");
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
  const videoSlot = document.getElementById("ios-setup-video-slot");
  const steps = Array.from(document.querySelectorAll(".walkthrough-step[data-step-start]"));
  const timeEl = document.getElementById("ios-walkthrough-time");
  const deck = document.querySelector('[data-walkthrough-deck="ios"]');
  const pills = deck ? Array.from(deck.querySelectorAll(".walkthrough-pill[data-deck-goto]")) : [];
  const prevBtn = document.getElementById("ios-deck-prev");
  const nextBtn = document.getElementById("ios-deck-next");
  const progressEl = document.getElementById("ios-deck-progress");
  let activeIndex = 0;
  if (!(video instanceof HTMLVideoElement) || !steps.length) return;

  const reducedMotionQuery = typeof window.matchMedia === "function"
    ? window.matchMedia("(prefers-reduced-motion: reduce)")
    : null;

  function scrollVideoIntoViewIfNeeded() {
    const targetEl = videoSlot || video;
    const videoRect = video.getBoundingClientRect();
    const viewportH = window.innerHeight || document.documentElement.clientHeight || 0;
    const visibleHeight = Math.max(
      0,
      Math.min(viewportH, videoRect.bottom) - Math.max(0, videoRect.top)
    );
    const mostlyVisible =
      videoRect.height > 0 && visibleHeight >= Math.min(videoRect.height * 0.6, viewportH * 0.5);
    if (videoRect.top >= 0 && mostlyVisible) return;

    targetEl.scrollIntoView({
      behavior: reducedMotionQuery?.matches ? "auto" : "smooth",
      block: "start",
    });
  }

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
    activeIndex = Math.max(0, steps.indexOf(matched));
    for (const [idx, step] of steps.entries()) {
      const active = step === matched;
      step.classList.toggle("is-active", active);
      const trigger = step.querySelector(".walkthrough-step-trigger");
      if (trigger) {
        trigger.setAttribute("aria-expanded", active ? "true" : "false");
        if (active) {
          trigger.setAttribute("aria-current", "step");
        } else {
          trigger.removeAttribute("aria-current");
        }
      }
      const pill = pills[idx];
      if (pill) {
        pill.classList.toggle("is-active", active);
        pill.classList.toggle("is-done", idx < activeIndex);
        if (active) {
          pill.setAttribute("aria-current", "step");
        } else {
          pill.removeAttribute("aria-current");
        }
      }
    }
    if (progressEl) progressEl.textContent = `Step ${activeIndex + 1} of ${steps.length}`;
    if (prevBtn) prevBtn.disabled = activeIndex === 0;
    if (nextBtn) nextBtn.disabled = activeIndex === steps.length - 1;
  }

  function jumpToStep(step) {
    const seek = Number(step.dataset.stepSeek ?? step.dataset.stepStart);
    if (!Number.isFinite(seek)) return;
    scrollVideoIntoViewIfNeeded();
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

  for (const pill of pills) {
    pill.addEventListener("click", () => {
      const idx = Number(pill.getAttribute("data-deck-goto"));
      if (Number.isInteger(idx) && steps[idx]) {
        jumpToStep(steps[idx]);
      }
    });
  }

  if (prevBtn) {
    prevBtn.addEventListener("click", () => {
      if (activeIndex > 0) jumpToStep(steps[activeIndex - 1]);
    });
  }
  if (nextBtn) {
    nextBtn.addEventListener("click", () => {
      if (activeIndex < steps.length - 1) jumpToStep(steps[activeIndex + 1]);
    });
  }
  if (deck) {
    deck.addEventListener("keydown", (ev) => {
      if (ev.key === "ArrowRight" && activeIndex < steps.length - 1) {
        ev.preventDefault();
        jumpToStep(steps[activeIndex + 1]);
      } else if (ev.key === "ArrowLeft" && activeIndex > 0) {
        ev.preventDefault();
        jumpToStep(steps[activeIndex - 1]);
      }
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

// macOS setup screenshot walkthrough controller
(() => {
  const image = document.getElementById("macos-gallery-image");
  const steps = Array.from(document.querySelectorAll(".walkthrough-step[data-macos-step]"));
  if (!image || steps.length === 0) return;

  const labelEl = document.getElementById("macos-gallery-label");
  const counterEl = document.getElementById("macos-gallery-counter");
  const captionEl = document.getElementById("macos-gallery-caption");
  const prevBtn = document.getElementById("macos-gallery-prev");
  const nextBtn = document.getElementById("macos-gallery-next");
  const gallerySlot = document.getElementById("macos-setup-gallery-slot");
  const deck = document.querySelector('[data-walkthrough-deck="macos"]');
  const pills = deck ? Array.from(deck.querySelectorAll(".walkthrough-pill[data-deck-goto]")) : [];
  const progressEl = document.getElementById("macos-deck-progress");
  let activeIndex = 0;

  function showStep(index, shouldScrollIntoView = false) {
    const clamped = Math.max(0, Math.min(steps.length - 1, index));
    activeIndex = clamped;
    const step = steps[clamped];

    const src = step.getAttribute("data-step-image");
    const alt = step.getAttribute("data-step-alt") || "";
    const label = step.getAttribute("data-step-label") || `Step ${clamped + 1}`;
    const caption = step.getAttribute("data-step-caption") || "";

    if (src && image.getAttribute("src") !== src) {
      image.setAttribute("src", src);
    }
    image.setAttribute("alt", alt);
    if (labelEl) labelEl.textContent = label;
    if (counterEl) counterEl.textContent = `${clamped + 1} / ${steps.length}`;
    if (progressEl) progressEl.textContent = `Step ${clamped + 1} of ${steps.length}`;
    if (captionEl) captionEl.textContent = caption;

    if (prevBtn) prevBtn.disabled = clamped === 0;
    if (nextBtn) nextBtn.disabled = clamped === steps.length - 1;

    steps.forEach((item, idx) => {
      const isCurrent = idx === clamped;
      item.classList.toggle("is-active", isCurrent);
      const trigger = item.querySelector(".walkthrough-step-trigger");
      if (trigger) {
        trigger.setAttribute("aria-expanded", isCurrent ? "true" : "false");
        if (isCurrent) {
          trigger.setAttribute("aria-current", "step");
        } else {
          trigger.removeAttribute("aria-current");
        }
      }
      const pill = pills[idx];
      if (pill) {
        pill.classList.toggle("is-active", isCurrent);
        pill.classList.toggle("is-done", idx < clamped);
        if (isCurrent) {
          pill.setAttribute("aria-current", "step");
        } else {
          pill.removeAttribute("aria-current");
        }
      }
    });

    if (shouldScrollIntoView && gallerySlot && window.matchMedia("(max-width: 900px)").matches) {
      gallerySlot.scrollIntoView({ behavior: "smooth", block: "nearest" });
    }
  }

  for (const pill of pills) {
    pill.addEventListener("click", () => {
      const idx = Number(pill.getAttribute("data-deck-goto"));
      if (Number.isInteger(idx)) showStep(idx, true);
    });
  }

  if (deck) {
    deck.addEventListener("keydown", (ev) => {
      if (ev.key === "ArrowRight") {
        ev.preventDefault();
        showStep(activeIndex + 1);
      } else if (ev.key === "ArrowLeft") {
        ev.preventDefault();
        showStep(activeIndex - 1);
      }
    });
  }

  steps.forEach((step, idx) => {
    const trigger = step.querySelector(".walkthrough-step-trigger");
    if (trigger) {
      trigger.addEventListener("click", (ev) => {
        ev.stopPropagation();
        showStep(idx, true);
      });
    }
    step.addEventListener("click", (ev) => {
      if (ev.target instanceof Element && ev.target.closest("a, button")) return;
      showStep(idx, true);
    });
  });

  if (prevBtn) {
    prevBtn.addEventListener("click", () => showStep(activeIndex - 1));
  }
  if (nextBtn) {
    nextBtn.addEventListener("click", () => showStep(activeIndex + 1));
  }

  showStep(0);
})();
