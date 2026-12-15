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
      saved: true,
      person: "Hannah Park",
      workspace: "Friends",
      action: "Open in Messages",
      followup: "Thursday, 12:00 PM",
      followupId: "f1",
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
      saved: false,
      person: "Marco Rossi",
      workspace: "Home",
      action: "Open in WhatsApp",
      followup: "Today, 3:00 PM",
      followupId: "f2",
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
      saved: false,
      person: "Priya Nair",
      workspace: "Work",
      action: "Open in Gmail",
      followup: "Friday, 10:00 AM",
      followupId: "f3",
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
      saved: false,
      person: "Daniel Okafor",
      workspace: "Community",
      action: "Open in LinkedIn",
      followup: "None",
      followupId: null,
    },
  ];

  const baseHourlyBuckets = [0, 1, 0, 2, 3, 2, 1, 2, 4, 2, 1, 2];
  const completedFollowups = new Set();
  const macSelectedIds = new Set();
  const iosSelectedIds = new Set();
  const ipadSelectedIds = new Set();
  let lastUndoSnapshot = null;
  let undoTimerId = null;

  const syncStatusEl = document.getElementById("preview-sync-status");
  let syncPulseTimer = null;

  function pulseCloudSync(sourceLabel) {
    if (!syncStatusEl) return;
    syncStatusEl.textContent = `Synced from ${sourceLabel}`;
    syncStatusEl.classList.add("is-pulsing");
    if (syncPulseTimer) window.clearTimeout(syncPulseTimer);
    syncPulseTimer = window.setTimeout(() => {
      syncStatusEl.classList.remove("is-pulsing");
      syncStatusEl.textContent = "iCloud synced";
    }, 1800);
  }

  function snapshotAlertStates() {
    return sampleAlerts.map((a) => ({
      id: a.id,
      unread: a.unread,
      flagged: a.flagged,
      saved: a.saved,
    }));
  }

  function restoreAlertStates(snapshot) {
    if (!snapshot) return;
    for (const saved of snapshot) {
      const target = sampleAlerts.find((a) => a.id === saved.id);
      if (target) {
        target.unread = saved.unread;
        target.flagged = saved.flagged;
        target.saved = saved.saved;
      }
    }
    hideAllUndoToasts();
    syncAllDevices("Undo");
  }

  function hideAllUndoToasts() {
    for (const id of ["mac-undo-toast", "ios-undo-toast", "ipad-undo-toast"]) {
      const el = document.getElementById(id);
      if (el) el.hidden = true;
    }
  }

  function showUndoToast(surface, message, snapshot) {
    lastUndoSnapshot = snapshot;
    hideAllUndoToasts();
    const toastId = `${surface}-undo-toast`;
    const textId = `${surface}-undo-text`;
    const toast = document.getElementById(toastId);
    const text = document.getElementById(textId);
    if (text) text.textContent = message;
    if (toast) toast.hidden = false;
    if (undoTimerId) window.clearTimeout(undoTimerId);
    undoTimerId = window.setTimeout(() => {
      hideAllUndoToasts();
      lastUndoSnapshot = null;
    }, 5000);
  }

  for (const btnId of ["mac-undo-btn", "ios-undo-btn", "ipad-undo-btn"]) {
    const btn = document.getElementById(btnId);
    if (btn) {
      btn.addEventListener("click", () => restoreAlertStates(lastUndoSnapshot));
    }
  }

  function getOpenFollowupCount() {
    return ["f1", "f2", "f3"].filter((id) => !completedFollowups.has(id)).length;
  }

  function getUnreadCount() {
    return sampleAlerts.filter((a) => a.unread).length;
  }

  function getFlaggedCount() {
    return sampleAlerts.filter((a) => a.flagged).length;
  }

  function getSavedCount() {
    return sampleAlerts.filter((a) => a.saved).length;
  }

  function getUnreadByApp() {
    const map = new Map();
    for (const item of sampleAlerts) {
      if (!item.unread) continue;
      map.set(item.app, (map.get(item.app) || 0) + 1);
    }
    return Array.from(map.entries()).map(([app, count]) => ({ app, count }));
  }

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

  // Mac collapsible sidebar & inspector toggles
  const macToggleSidebar = document.getElementById("mac-toggle-sidebar");
  const macToggleInspector = document.getElementById("mac-toggle-inspector");
  if (macToggleSidebar && appWindow) {
    macToggleSidebar.addEventListener("click", () => {
      const collapsed = appWindow.classList.toggle("is-sidebar-collapsed");
      macToggleSidebar.setAttribute("aria-pressed", String(collapsed));
    });
  }
  if (macToggleInspector && appWindow) {
    macToggleInspector.addEventListener("click", () => {
      const collapsed = appWindow.classList.toggle("is-inspector-collapsed");
      macToggleInspector.setAttribute("aria-pressed", String(collapsed));
    });
  }

  // Mac Hybrid Menu Bar Popover
  const menuBarTrigger = document.getElementById("mac-menubar-trigger");
  const menuBarPopover = document.getElementById("mac-menubar-popover");
  const menuBarClose = document.getElementById("mac-menubar-close");
  const menuBarTabButtons = Array.from(document.querySelectorAll("[data-menubar-tab]"));
  const menuBarFilterButtons = Array.from(document.querySelectorAll("[data-menubar-filter]"));
  const menuBarFeedPane = document.getElementById("mac-menubar-feed-pane");
  const menuBarPulsePane = document.getElementById("mac-menubar-pulse-pane");
  const menuBarListEl = document.getElementById("mac-menubar-list");
  let menuBarFilter = "all";

  function setMenuBarOpen(open) {
    if (!menuBarPopover || !menuBarTrigger) return;
    menuBarPopover.hidden = !open;
    menuBarTrigger.setAttribute("aria-expanded", String(open));
  }

  if (menuBarTrigger) {
    menuBarTrigger.addEventListener("click", (ev) => {
      ev.stopPropagation();
      setMenuBarOpen(menuBarPopover ? menuBarPopover.hidden : false);
    });
  }
  if (menuBarClose) {
    menuBarClose.addEventListener("click", () => setMenuBarOpen(false));
  }
  for (const btn of menuBarTabButtons) {
    btn.addEventListener("click", () => {
      const isPulse = btn.dataset.menubarTab === "pulse";
      if (menuBarFeedPane) menuBarFeedPane.hidden = isPulse;
      if (menuBarPulsePane) menuBarPulsePane.hidden = !isPulse;
      for (const other of menuBarTabButtons) {
        other.setAttribute("aria-pressed", String(other === btn));
      }
    });
  }
  for (const btn of menuBarFilterButtons) {
    btn.addEventListener("click", () => {
      menuBarFilter = btn.dataset.menubarFilter || "all";
      for (const other of menuBarFilterButtons) {
        other.setAttribute("aria-pressed", String(other === btn));
      }
      renderMenuBarPopover();
    });
  }

  function renderMenuBarPopover() {
    const unread = getUnreadCount();
    const badge = document.getElementById("mac-menubar-badge");
    if (badge) {
      badge.textContent = String(unread);
      badge.hidden = unread === 0;
    }
    const unreadNum = document.getElementById("mac-menubar-unread-num");
    if (unreadNum) unreadNum.textContent = String(unread);

    if (menuBarListEl) {
      const items = sampleAlerts.filter((item) => {
        if (menuBarFilter === "unread") return item.unread;
        if (menuBarFilter === "people") return Boolean(item.person);
        return true;
      });
      menuBarListEl.textContent = "";
      if (!items.length) {
        const empty = document.createElement("div");
        empty.className = "menubar-pop-empty";
        empty.textContent = "All caught up.";
        menuBarListEl.appendChild(empty);
      } else {
        for (const item of items.slice(0, 3)) {
          const row = document.createElement("div");
          row.className = "menubar-pop-row";

          const info = document.createElement("div");
          info.className = "menubar-pop-info";

          const top = document.createElement("div");
          top.className = "alert-row-meta";
          const src = document.createElement("span");
          src.className = "alert-source";
          if (item.unread) {
            const dot = document.createElement("span");
            dot.className = "unread-dot";
            dot.setAttribute("aria-hidden", "true");
            src.appendChild(dot);
          }
          src.appendChild(document.createTextNode(item.app));
          const tm = document.createElement("span");
          tm.className = "alert-time";
          tm.textContent = item.time;
          top.appendChild(src);
          top.appendChild(tm);

          const sender = document.createElement("div");
          sender.className = "menubar-pop-sender";
          sender.textContent = item.sender;

          const excerpt = document.createElement("div");
          excerpt.className = "menubar-pop-excerpt";
          excerpt.textContent = item.body;

          info.appendChild(top);
          info.appendChild(sender);
          info.appendChild(excerpt);

          const act = document.createElement("button");
          act.type = "button";
          act.className = "menubar-row-btn";
          act.textContent = item.unread ? "Read" : "Unread";
          act.addEventListener("click", () => {
            item.unread = !item.unread;
            syncAllDevices("Mac Menu Bar");
          });

          row.appendChild(info);
          row.appendChild(act);
          menuBarListEl.appendChild(row);
        }
      }
    }

    const pulseBars = document.getElementById("mac-menubar-pulse-bars");
    if (pulseBars) {
      pulseBars.textContent = "";
      const byApp = getUnreadByApp();
      if (!byApp.length) {
        const empty = document.createElement("div");
        empty.className = "menubar-pop-empty";
        empty.textContent = "Zero unread across all apps.";
        pulseBars.appendChild(empty);
      } else {
        const maxC = Math.max(1, ...byApp.map((b) => b.count));
        for (const bucket of byApp) {
          const itemEl = document.createElement("div");
          itemEl.className = "menubar-pulse-row";
          const head = document.createElement("div");
          head.className = "menubar-pulse-row-head";
          const name = document.createElement("span");
          name.textContent = bucket.app;
          const cnt = document.createElement("span");
          cnt.className = "menubar-pulse-row-count";
          cnt.textContent = String(bucket.count);
          head.appendChild(name);
          head.appendChild(cnt);

          const track = document.createElement("div");
          track.className = "watch-bar-track";
          const fill = document.createElement("div");
          const pctStep = Math.max(1, Math.min(4, Math.round((bucket.count / maxC) * 4)));
          fill.className = `watch-bar-fill bar-w-${pctStep * 25}`;
          track.appendChild(fill);

          itemEl.appendChild(head);
          itemEl.appendChild(track);
          pulseBars.appendChild(itemEl);
        }
      }
    }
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

  // Agents workspace preview (matches AgentsWorkspaceView.swift HSplitView)
  const agentsTabButtons = Array.from(document.querySelectorAll("[data-agents-tab]"));
  const agentsPanes = {
    "can-see": document.getElementById("agents-pane-can-see"),
    blocked: document.getElementById("agents-pane-blocked"),
    queries: document.getElementById("agents-pane-queries"),
  };
  const agentsMasterToggle = document.getElementById("mac-agents-master-toggle");
  const agentsAppsListEl = document.getElementById("mac-agents-apps-list");
  const agentsBlockedListEl = document.getElementById("mac-agents-blocked-list");
  const agentsAllApps = ["Messages", "WhatsApp", "Gmail", "LinkedIn", "Chase"];
  const agentsAllowedApps = new Set(["Messages", "WhatsApp", "Gmail"]);
  let agentsMasterEnabled = true;
  let agentsBlockedReasonFilter = "all";

  const agentsKeywordBlockedSamples = [
    {
      app: "Messages",
      time: "10:02",
      reason: "keyword",
      reasonLabel: "Blocked by keyword",
      before: "Your ",
      match: "verification code",
      after: " is 482910. Never share this code.",
    },
    {
      app: "Gmail",
      time: "09:15",
      reason: "keyword",
      reasonLabel: "Blocked by keyword",
      before: "Your ",
      match: "one-time password",
      after: " for portal sign-in expires in 5 minutes.",
    },
  ];

  function renderAgentsWorkspace() {
    const allowedCount = agentsMasterEnabled ? agentsAllowedApps.size : 0;
    const subEl = document.getElementById("mac-agents-subtitle");
    if (subEl) {
      subEl.textContent = agentsMasterEnabled
        ? `${allowedCount} ${allowedCount === 1 ? "app" : "apps"} allowed · 30 days · Read-only`
        : "Paused · Local agent access is turned off";
    }
    const badgeEl = document.getElementById("mac-agents-allowed-badge");
    if (badgeEl) badgeEl.textContent = `${allowedCount} allowed`;
    if (agentsMasterToggle) {
      agentsMasterToggle.setAttribute("aria-pressed", String(agentsMasterEnabled));
    }

    if (agentsAppsListEl) {
      agentsAppsListEl.textContent = "";
      const allowedGroup = agentsAllApps.filter((a) => agentsAllowedApps.has(a));
      const offGroup = agentsAllApps.filter((a) => !agentsAllowedApps.has(a));

      function appendAppSection(title, apps) {
        const heading = document.createElement("div");
        heading.className = "agents-app-section-head";
        heading.textContent = `${title} (${apps.length})`;
        agentsAppsListEl.appendChild(heading);

        for (const appName of apps) {
          const isOn = agentsAllowedApps.has(appName);
          const row = document.createElement("button");
          row.type = "button";
          row.className = "agents-app-row";
          row.setAttribute("aria-pressed", String(isOn));

          const name = document.createElement("span");
          name.className = "agents-app-name";
          name.textContent = appName;

          const pill = document.createElement("span");
          pill.className = isOn ? "agents-switch-pill is-on" : "agents-switch-pill";
          pill.setAttribute("aria-hidden", "true");

          row.appendChild(name);
          row.appendChild(pill);
          row.addEventListener("click", () => {
            if (agentsAllowedApps.has(appName)) agentsAllowedApps.delete(appName);
            else agentsAllowedApps.add(appName);
            renderAgentsWorkspace();
          });
          agentsAppsListEl.appendChild(row);
        }
      }

      appendAppSection("Allowed", allowedGroup);
      appendAppSection("Off", offGroup);
    }

    const agentsAllowedList = document.getElementById("mac-agents-allowed-list");
    if (agentsAllowedList) {
      agentsAllowedList.textContent = "";
      const visible = agentsMasterEnabled
        ? sampleAlerts.filter((a) => agentsAllowedApps.has(a.app))
        : [];
      if (!visible.length) {
        const empty = document.createElement("li");
        empty.className = "preview-empty-state";
        empty.textContent = agentsMasterEnabled
          ? "No alerts visible — toggle an app on in the Apps pane."
          : "Local agent access is off — nothing is shared with MCP clients.";
        agentsAllowedList.appendChild(empty);
      } else {
        for (const item of visible) {
          const li = document.createElement("li");
          li.className = "agents-feed-card";
          const meta = document.createElement("div");
          meta.className = "alert-row-meta";
          const src = document.createElement("span");
          src.className = "alert-source";
          src.textContent = `${item.app} · ${item.workspace} · ${item.unread ? "Unread" : "Read"}`;
          const tm = document.createElement("span");
          tm.className = "alert-time";
          tm.textContent = item.time;
          meta.appendChild(src);
          meta.appendChild(tm);
          const s = document.createElement("div");
          s.className = "alert-sender";
          s.textContent = item.sender;
          const b = document.createElement("div");
          b.className = "alert-excerpt";
          b.textContent = item.body;
          li.appendChild(meta);
          li.appendChild(s);
          li.appendChild(b);
          agentsAllowedList.appendChild(li);
        }
      }
    }

    if (agentsBlockedListEl) {
      agentsBlockedListEl.textContent = "";
      const blockedEntries = [];
      for (const kw of agentsKeywordBlockedSamples) {
        blockedEntries.push(kw);
      }
      for (const item of sampleAlerts) {
        if (!agentsMasterEnabled || !agentsAllowedApps.has(item.app)) {
          blockedEntries.push({
            app: item.app,
            time: item.time,
            reason: "app-off",
            reasonLabel: agentsMasterEnabled ? "App not in allowlist" : "Access paused",
            before: `${item.sender}: ${item.body}`,
            match: "",
            after: "",
          });
        }
      }
      if (!agentsAllowedApps.has("Chase")) {
        blockedEntries.push({
          app: "Chase",
          time: "Yest",
          reason: "app-off",
          reasonLabel: "App not in allowlist",
          before: "Direct deposit received · Hidden from all local MCP clients.",
          match: "",
          after: "",
        });
      }

      const filtered = blockedEntries.filter(
        (e) => agentsBlockedReasonFilter === "all" || e.reason === agentsBlockedReasonFilter
      );
      if (!filtered.length) {
        const empty = document.createElement("li");
        empty.className = "preview-empty-state";
        empty.textContent = "No blocked items for this reason.";
        agentsBlockedListEl.appendChild(empty);
      } else {
        for (const entry of filtered) {
          const li = document.createElement("li");
          li.className = "agents-feed-card";
          const meta = document.createElement("div");
          meta.className = "alert-row-meta";
          const src = document.createElement("span");
          src.className = "alert-source";
          src.textContent = `${entry.app} · ${entry.reasonLabel}`;
          const tm = document.createElement("span");
          tm.className = "alert-time";
          tm.textContent = entry.time;
          meta.appendChild(src);
          meta.appendChild(tm);

          const ex = document.createElement("div");
          ex.className = "alert-excerpt";
          ex.appendChild(document.createTextNode(entry.before));
          if (entry.match) {
            const mark = document.createElement("mark");
            mark.className = "rule-highlight";
            mark.textContent = entry.match;
            ex.appendChild(mark);
          }
          if (entry.after) {
            ex.appendChild(document.createTextNode(entry.after));
          }
          li.appendChild(meta);
          li.appendChild(ex);
          agentsBlockedListEl.appendChild(li);
        }
      }
    }
  }

  if (agentsMasterToggle) {
    agentsMasterToggle.addEventListener("click", () => {
      agentsMasterEnabled = !agentsMasterEnabled;
      renderAgentsWorkspace();
    });
  }

  for (const btn of agentsTabButtons) {
    btn.addEventListener("click", () => {
      const target = btn.dataset.agentsTab || "can-see";
      for (const other of agentsTabButtons) {
        other.setAttribute("aria-pressed", String(other === btn));
      }
      for (const [key, pane] of Object.entries(agentsPanes)) {
        if (pane) pane.hidden = key !== target;
      }
    });
  }

  const agentsReasonButtons = Array.from(document.querySelectorAll("[data-agents-reason]"));
  for (const btn of agentsReasonButtons) {
    btn.addEventListener("click", () => {
      agentsBlockedReasonFilter = btn.dataset.agentsReason || "all";
      for (const other of agentsReasonButtons) {
        other.classList.toggle("is-selected", other === btn);
        other.setAttribute("aria-pressed", String(other === btn));
      }
      renderAgentsWorkspace();
    });
  }

  // Mac Inbox list + inspector + checklist multi-select
  const alertListEl = document.getElementById("demo-alert-list");
  const filterButtons = Array.from(document.querySelectorAll("[data-inbox-filter]"));
  const macSelectAllBtn = document.getElementById("mac-select-all");
  const macBulkBar = document.getElementById("mac-bulk-bar");
  const macBulkCount = document.getElementById("mac-bulk-count");
  const macDetailReadBtn = document.getElementById("mac-detail-read-btn");
  const macDetailFlagBtn = document.getElementById("mac-detail-flag-btn");
  const macDetailSaveBtn = document.getElementById("mac-detail-save-btn");
  let activeFilter = "all";
  let selectedId = sampleAlerts[0].id;

  function getSelectedMacAlert() {
    return sampleAlerts.find((a) => a.id === selectedId) || sampleAlerts[0];
  }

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
    if (macDetailReadBtn) macDetailReadBtn.textContent = alert.unread ? "Mark Read" : "Mark Unread";
    if (macDetailFlagBtn) macDetailFlagBtn.textContent = alert.flagged ? "Unflag" : "Flag";
    if (macDetailSaveBtn) macDetailSaveBtn.textContent = alert.saved ? "Saved ✓" : "Save";
  }

  if (macDetailReadBtn) {
    macDetailReadBtn.addEventListener("click", () => {
      const alert = getSelectedMacAlert();
      alert.unread = !alert.unread;
      syncAllDevices("Mac");
    });
  }
  if (macDetailFlagBtn) {
    macDetailFlagBtn.addEventListener("click", () => {
      const alert = getSelectedMacAlert();
      alert.flagged = !alert.flagged;
      syncAllDevices("Mac");
    });
  }
  if (macDetailSaveBtn) {
    macDetailSaveBtn.addEventListener("click", () => {
      const alert = getSelectedMacAlert();
      alert.saved = !alert.saved;
      syncAllDevices("Mac");
    });
  }

  function getFilteredMacItems() {
    return sampleAlerts.filter((item) => {
      if (activeFilter === "unread") return item.unread;
      if (activeFilter === "flagged") return item.flagged;
      return true;
    });
  }

  function updateMacBulkBar() {
    if (macBulkBar) macBulkBar.hidden = macSelectedIds.size === 0;
    if (macBulkCount) macBulkCount.textContent = `${macSelectedIds.size} selected`;
    if (macSelectAllBtn) {
      const visible = getFilteredMacItems();
      const allSelected = visible.length > 0 && visible.every((i) => macSelectedIds.has(i.id));
      macSelectAllBtn.setAttribute("aria-pressed", String(allSelected));
      macSelectAllBtn.classList.toggle("is-checked", allSelected);
    }
  }

  if (macSelectAllBtn) {
    macSelectAllBtn.addEventListener("click", () => {
      const visible = getFilteredMacItems();
      const allSelected = visible.length > 0 && visible.every((i) => macSelectedIds.has(i.id));
      if (allSelected) {
        macSelectedIds.clear();
      } else {
        for (const item of visible) macSelectedIds.add(item.id);
      }
      renderList();
    });
  }

  for (const btn of Array.from(document.querySelectorAll("[data-mac-bulk]"))) {
    btn.addEventListener("click", () => {
      const action = btn.dataset.macBulk;
      if (action === "clear") {
        macSelectedIds.clear();
        renderList();
        return;
      }
      if (!macSelectedIds.size) return;
      const snap = snapshotAlertStates();
      const count = macSelectedIds.size;
      for (const item of sampleAlerts) {
        if (!macSelectedIds.has(item.id)) continue;
        if (action === "read") item.unread = false;
        if (action === "flag") item.flagged = true;
      }
      macSelectedIds.clear();
      syncAllDevices("Mac");
      showUndoToast("mac", action === "read" ? `Marked ${count} read` : `Flagged ${count} alerts`, snap);
    });
  }

  function renderList() {
    if (!alertListEl) return;
    const items = getFilteredMacItems();
    updateMacBulkBar();

    alertListEl.textContent = "";
    if (!items.length) {
      const empty = document.createElement("div");
      empty.className = "preview-empty-state";
      empty.textContent = "No alerts match this filter.";
      alertListEl.appendChild(empty);
      return;
    }

    for (const item of items) {
      const rowWrap = document.createElement("div");
      rowWrap.className = "alert-row-wrap";
      if (item.id === selectedId) rowWrap.classList.add("is-current");
      if (macSelectedIds.has(item.id)) rowWrap.classList.add("is-selected");

      const check = document.createElement("button");
      check.type = "button";
      check.className = "mac-check-btn";
      const isChecked = macSelectedIds.has(item.id);
      check.classList.toggle("is-checked", isChecked);
      check.setAttribute("aria-pressed", String(isChecked));
      check.setAttribute("aria-label", `Select ${item.sender}`);
      check.addEventListener("click", (ev) => {
        ev.stopPropagation();
        if (macSelectedIds.has(item.id)) macSelectedIds.delete(item.id);
        else macSelectedIds.add(item.id);
        renderList();
      });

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
      if (item.flagged) {
        const flag = document.createElement("span");
        flag.className = "ios-flag-mark";
        flag.textContent = " ⚑";
        flag.setAttribute("aria-hidden", "true");
        src.appendChild(flag);
      }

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

      rowWrap.appendChild(check);
      rowWrap.appendChild(row);
      alertListEl.appendChild(rowWrap);
    }
  }

  function renderMacSecondaryViews() {
    const unreadBadge = document.getElementById("mac-sidebar-unread-count");
    if (unreadBadge) unreadBadge.textContent = String(getUnreadCount());
    const todayBadge = document.getElementById("mac-sidebar-today-count");
    if (todayBadge) todayBadge.textContent = String(getOpenFollowupCount());
    const flaggedBadge = document.getElementById("mac-sidebar-flagged-count");
    if (flaggedBadge) flaggedBadge.textContent = String(getFlaggedCount());
    const savedBadge = document.getElementById("mac-sidebar-saved-count");
    if (savedBadge) savedBadge.textContent = String(getSavedCount());

    const flaggedList = document.getElementById("mac-flagged-list");
    if (flaggedList) {
      flaggedList.textContent = "";
      const flagged = sampleAlerts.filter((a) => a.flagged);
      if (!flagged.length) {
        const li = document.createElement("li");
        li.className = "alert-excerpt";
        li.textContent = "No flagged alerts right now.";
        flaggedList.appendChild(li);
      } else {
        for (const item of flagged) {
          const li = document.createElement("li");
          const meta = document.createElement("div");
          meta.className = "alert-row-meta";
          const src = document.createElement("span");
          src.className = "alert-source";
          src.textContent = `${item.app} · ${item.device}`;
          const tm = document.createElement("span");
          tm.className = "alert-time";
          tm.textContent = item.time;
          meta.appendChild(src);
          meta.appendChild(tm);
          const s = document.createElement("div");
          s.className = "alert-sender";
          s.textContent = item.sender;
          const b = document.createElement("div");
          b.className = "alert-excerpt";
          b.textContent = item.body;
          li.appendChild(meta);
          li.appendChild(s);
          li.appendChild(b);
          flaggedList.appendChild(li);
        }
      }
    }

    const savedList = document.getElementById("mac-saved-list");
    if (savedList) {
      savedList.textContent = "";
      const saved = sampleAlerts.filter((a) => a.saved);
      if (!saved.length) {
        const li = document.createElement("li");
        li.className = "alert-excerpt";
        li.textContent = "No saved alerts yet.";
        savedList.appendChild(li);
      } else {
        for (const item of saved) {
          const li = document.createElement("li");
          const meta = document.createElement("div");
          meta.className = "alert-row-meta";
          const src = document.createElement("span");
          src.className = "alert-source";
          src.textContent = `${item.app} · ${item.device}`;
          const tm = document.createElement("span");
          tm.className = "alert-time";
          tm.textContent = item.time;
          meta.appendChild(src);
          meta.appendChild(tm);
          const s = document.createElement("div");
          s.className = "alert-sender";
          s.textContent = item.sender;
          const b = document.createElement("div");
          b.className = "alert-excerpt";
          b.textContent = item.body;
          li.appendChild(meta);
          li.appendChild(s);
          li.appendChild(b);
          savedList.appendChild(li);
        }
      }
    }

    renderAgentsWorkspace();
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

  // Today follow-up toggles (synced across Mac, iPhone, iPad, and Apple Watch)
  const toggleButtons = Array.from(document.querySelectorAll("[data-toggle-followup]"));

  function syncFollowupUI() {
    for (const id of ["f1", "f2", "f3"]) {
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
    const openCount = getOpenFollowupCount();
    const iosDue = document.getElementById("ios-today-due-label");
    if (iosDue) iosDue.textContent = `${openCount} due`;
    const ipadDue = document.getElementById("ipad-today-due-label");
    if (ipadDue) ipadDue.textContent = `${openCount} due`;
    const ipadTabBadge = document.getElementById("ipad-today-badge");
    if (ipadTabBadge) ipadTabBadge.textContent = String(openCount);
    const iosTabBadge = document.querySelector(".ios-tab-badge");
    if (iosTabBadge) iosTabBadge.textContent = String(openCount);
  }

  for (const btn of toggleButtons) {
    btn.addEventListener("click", () => {
      const id = btn.dataset.toggleFollowup;
      if (!id) return;
      if (completedFollowups.has(id)) completedFollowups.delete(id);
      else completedFollowups.add(id);
      syncAllDevices("Today");
    });
  }

  // 4-device interactive preview switcher (Mac | iPhone | iPad | Watch)
  const previewPlatformButtons = Array.from(document.querySelectorAll("[data-preview-platform]"));
  const macDesktopStage = document.getElementById("mac-desktop-stage");
  const iosStage = document.getElementById("demo-ios-stage");
  const ipadStage = document.getElementById("demo-ipad-stage");
  const watchStage = document.getElementById("demo-watch-stage");
  const macControls = document.getElementById("preview-mac-controls");
  const iosControls = document.getElementById("preview-ios-controls");
  const ipadControls = document.getElementById("preview-ipad-controls");
  const watchControls = document.getElementById("preview-watch-controls");

  function setPreviewPlatform(platform) {
    if (macDesktopStage) macDesktopStage.hidden = platform !== "macos";
    if (appWindow) appWindow.hidden = platform !== "macos";
    if (platform !== "macos") setMenuBarOpen(false);
    if (iosStage) iosStage.hidden = platform !== "ios";
    if (ipadStage) ipadStage.hidden = platform !== "ipad";
    if (watchStage) watchStage.hidden = platform !== "watchos";
    if (macControls) macControls.hidden = platform !== "macos";
    if (iosControls) iosControls.hidden = platform !== "ios";
    if (ipadControls) ipadControls.hidden = platform !== "ipad";
    if (watchControls) watchControls.hidden = platform !== "watchos";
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

  // iPhone interactive preview (v0.5.6): inline header + ellipsis menu, Group by App, tap-avatar checklist, live detail triage, Today workspace filter, People Map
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
  const iosMoreBtn = document.getElementById("ios-more-btn");
  const iosMoreMenu = document.getElementById("ios-more-menu");
  const iosGroupToggle = document.getElementById("ios-group-toggle");
  const iosSelectToggle = document.getElementById("ios-select-toggle");
  const iosBulkBar = document.getElementById("ios-bulk-bar");
  const iosBulkCount = document.getElementById("ios-bulk-count");
  const iosDetailReadBtn = document.getElementById("ios-detail-read-btn");
  const iosDetailFlagBtn = document.getElementById("ios-detail-flag-btn");
  let iosActiveFilter = "all";
  let iosActiveApp = "all";
  let iosGroupByApp = false;
  let iosSelectMode = false;
  let iosActiveDetailId = null;

  const iosAppGlyphs = {
    Messages: "💬",
    WhatsApp: "✆",
    Gmail: "✉",
    LinkedIn: "in",
  };

  if (iosMoreBtn && iosMoreMenu) {
    iosMoreBtn.addEventListener("click", (ev) => {
      ev.stopPropagation();
      const willOpen = iosMoreMenu.hidden;
      iosMoreMenu.hidden = !willOpen;
      iosMoreBtn.setAttribute("aria-expanded", String(willOpen));
    });
    document.addEventListener("click", (ev) => {
      if (!iosMoreMenu.hidden && !iosMoreMenu.contains(ev.target) && ev.target !== iosMoreBtn) {
        iosMoreMenu.hidden = true;
        iosMoreBtn.setAttribute("aria-expanded", "false");
      }
    });
  }

  if (iosGroupToggle) {
    iosGroupToggle.addEventListener("click", () => {
      iosGroupByApp = !iosGroupByApp;
      iosGroupToggle.setAttribute("aria-checked", String(iosGroupByApp));
      iosGroupToggle.textContent = iosGroupByApp ? "✓ Group by App" : "Group by App";
      if (iosMoreMenu) iosMoreMenu.hidden = true;
      if (iosMoreBtn) iosMoreBtn.setAttribute("aria-expanded", "false");
      renderIosList();
    });
  }

  if (iosSelectToggle) {
    iosSelectToggle.addEventListener("click", () => {
      iosSelectMode = !iosSelectMode;
      if (!iosSelectMode) iosSelectedIds.clear();
      if (iosMoreMenu) iosMoreMenu.hidden = true;
      if (iosMoreBtn) iosMoreBtn.setAttribute("aria-expanded", "false");
      renderIosList();
    });
  }

  for (const btn of Array.from(document.querySelectorAll("[data-ios-bulk]"))) {
    btn.addEventListener("click", () => {
      const action = btn.dataset.iosBulk;
      if (action === "clear") {
        iosSelectedIds.clear();
        iosSelectMode = false;
        renderIosList();
        return;
      }
      if (!iosSelectedIds.size) return;
      const snap = snapshotAlertStates();
      const count = iosSelectedIds.size;
      for (const item of sampleAlerts) {
        if (!iosSelectedIds.has(item.id)) continue;
        if (action === "read") item.unread = false;
        if (action === "flag") item.flagged = true;
      }
      iosSelectedIds.clear();
      iosSelectMode = false;
      syncAllDevices("iPhone");
      showUndoToast("ios", action === "read" ? `Marked ${count} read` : `Flagged ${count} alerts`, snap);
    });
  }

  function renderIosDetail() {
    if (!iosActiveDetailId) return;
    const alert = sampleAlerts.find((a) => a.id === iosActiveDetailId);
    if (!alert) return;
    const fields = {
      "ios-detail-meta": `${alert.app} · ${alert.time} · iPhone`,
      "ios-detail-title": alert.title,
      "ios-detail-body": alert.body,
      "ios-detail-open-btn": alert.action,
      "ios-detail-person": alert.person,
      "ios-detail-workspace": alert.workspace,
      "ios-detail-followup": alert.followup,
    };
    for (const [id, text] of Object.entries(fields)) {
      const el = document.getElementById(id);
      if (el) el.textContent = text;
    }
    if (iosDetailReadBtn) iosDetailReadBtn.textContent = alert.unread ? "Mark Read" : "Mark Unread";
    if (iosDetailFlagBtn) iosDetailFlagBtn.textContent = alert.flagged ? "Unflag" : "Flag";
  }

  function openIosDetail(alert) {
    iosActiveDetailId = alert.id;
    renderIosDetail();
    if (iosInboxListView) iosInboxListView.hidden = true;
    if (iosInboxDetailView) iosInboxDetailView.hidden = false;
  }

  function closeIosDetail() {
    iosActiveDetailId = null;
    if (iosInboxDetailView) iosInboxDetailView.hidden = true;
    if (iosInboxListView) iosInboxListView.hidden = false;
  }

  if (iosDetailReadBtn) {
    iosDetailReadBtn.addEventListener("click", () => {
      const alert = sampleAlerts.find((a) => a.id === iosActiveDetailId);
      if (!alert) return;
      alert.unread = !alert.unread;
      syncAllDevices("iPhone");
    });
  }
  if (iosDetailFlagBtn) {
    iosDetailFlagBtn.addEventListener("click", () => {
      const alert = sampleAlerts.find((a) => a.id === iosActiveDetailId);
      if (!alert) return;
      alert.flagged = !alert.flagged;
      syncAllDevices("iPhone");
    });
  }

  function createMobileAlertRow(item, opts) {
    const appSlug = item.app.toLowerCase();
    const isChecked = opts.selectedSet.has(item.id);

    const row = document.createElement("div");
    row.className = "ios-inbox-row";
    if (opts.currentId && item.id === opts.currentId) row.classList.add("is-current");
    if (isChecked) row.classList.add("is-checked");

    const avatarBtn = document.createElement("button");
    avatarBtn.type = "button";
    avatarBtn.className = `ios-app-badge ios-app-badge-${appSlug}`;
    if (isChecked) avatarBtn.classList.add("is-selected-avatar");
    avatarBtn.setAttribute("aria-label", `Select ${item.sender}`);
    avatarBtn.setAttribute("aria-pressed", String(isChecked));
    avatarBtn.textContent = isChecked ? "✓" : (iosAppGlyphs[item.app] || "●");
    if (item.unread && !isChecked) {
      const dot = document.createElement("span");
      dot.className = "ios-unread-dot";
      avatarBtn.appendChild(dot);
    }
    avatarBtn.addEventListener("click", (ev) => {
      ev.stopPropagation();
      opts.onToggleSelect(item.id);
    });

    const mainBtn = document.createElement("button");
    mainBtn.type = "button";
    mainBtn.className = "ios-row-main-btn";

    const top = document.createElement("div");
    top.className = "ios-row-top";

    const appName = document.createElement("span");
    appName.className = `ios-app-name ios-app-name-${appSlug}`;
    appName.textContent = item.app;

    const prov = document.createElement("span");
    prov.className = "ios-prov-pill";
    prov.textContent = item.device;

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

    mainBtn.appendChild(top);
    mainBtn.appendChild(sender);
    mainBtn.appendChild(body);
    mainBtn.addEventListener("click", () => opts.onOpen(item));

    row.appendChild(avatarBtn);
    row.appendChild(mainBtn);
    return row;
  }

  function renderGroupedOrFlatList(container, items, groupByApp, rowOpts) {
    container.textContent = "";
    if (!items.length) {
      const empty = document.createElement("div");
      empty.className = "preview-empty-state";
      empty.textContent = "No alerts match this filter.";
      container.appendChild(empty);
      return;
    }
    if (!groupByApp) {
      for (const item of items) {
        container.appendChild(createMobileAlertRow(item, rowOpts));
      }
      return;
    }
    const groups = new Map();
    for (const item of items) {
      if (!groups.has(item.app)) groups.set(item.app, []);
      groups.get(item.app).push(item);
    }
    for (const [app, groupItems] of groups.entries()) {
      const head = document.createElement("div");
      head.className = "ios-group-header";
      head.textContent = `${app} (${groupItems.length})`;
      container.appendChild(head);
      for (const item of groupItems) {
        container.appendChild(createMobileAlertRow(item, rowOpts));
      }
    }
  }

  function renderIosList() {
    if (!iosAlertListEl) return;
    const scopeItems = sampleAlerts.filter((item) => {
      if (iosActiveFilter === "unread" && !item.unread) return false;
      if (iosActiveFilter === "flagged" && !item.flagged) return false;
      return true;
    });
    for (const countEl of Array.from(document.querySelectorAll("[data-ios-chip-count]"))) {
      const appKey = countEl.dataset.iosChipCount;
      const n = appKey === "all" ? scopeItems.length : scopeItems.filter((i) => i.app === appKey).length;
      countEl.textContent = String(n);
    }

    const items = scopeItems.filter((item) => iosActiveApp === "all" || item.app === iosActiveApp);
    if (iosBulkBar) iosBulkBar.hidden = iosSelectedIds.size === 0;
    if (iosBulkCount) iosBulkCount.textContent = `${iosSelectedIds.size}`;

    renderGroupedOrFlatList(iosAlertListEl, items, iosGroupByApp, {
      selectedSet: iosSelectedIds,
      currentId: null,
      onToggleSelect(id) {
        if (iosSelectedIds.has(id)) iosSelectedIds.delete(id);
        else iosSelectedIds.add(id);
        iosSelectMode = iosSelectedIds.size > 0;
        renderIosList();
      },
      onOpen(item) {
        if (iosSelectMode) {
          if (iosSelectedIds.has(item.id)) iosSelectedIds.delete(item.id);
          else iosSelectedIds.add(item.id);
          renderIosList();
        } else {
          openIosDetail(item);
        }
      },
    });
    renderIosDetail();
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

  // iPhone Today workspace filter
  const iosTodayWsButtons = Array.from(document.querySelectorAll("[data-ios-today-ws]"));
  const iosTodayRows = Array.from(document.querySelectorAll("#ios-today-list .ios-followup-row"));
  for (const btn of iosTodayWsButtons) {
    btn.addEventListener("click", () => {
      const ws = btn.dataset.iosTodayWs || "all";
      for (const other of iosTodayWsButtons) {
        other.setAttribute("aria-pressed", String(other === btn));
      }
      for (const row of iosTodayRows) {
        row.hidden = ws !== "all" && row.dataset.followupWs !== ws;
      }
    });
  }

  // iPhone People List | Map toggle
  const iosPeopleModeButtons = Array.from(document.querySelectorAll("[data-ios-people-mode]"));
  const iosPeopleListPane = document.getElementById("ios-people-list-pane");
  const iosPeopleMapPane = document.getElementById("ios-people-map-pane");
  for (const btn of iosPeopleModeButtons) {
    btn.addEventListener("click", () => {
      const isMap = btn.dataset.iosPeopleMode === "map";
      if (iosPeopleListPane) iosPeopleListPane.hidden = isMap;
      if (iosPeopleMapPane) iosPeopleMapPane.hidden = !isMap;
      for (const other of iosPeopleModeButtons) {
        other.setAttribute("aria-pressed", String(other === btn));
      }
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

  // iPad interactive preview (split view, shared iCloud state)
  const ipadTabButtons = Array.from(document.querySelectorAll("[data-ipad-tab]"));
  const ipadPanels = Array.from(document.querySelectorAll("[data-ipad-panel]"));
  const ipadFilterButtons = Array.from(document.querySelectorAll("[data-ipad-filter]"));
  const ipadAlertListEl = document.getElementById("demo-ipad-alert-list");
  const ipadGroupToggle = document.getElementById("ipad-group-toggle");
  const ipadSelectToggle = document.getElementById("ipad-select-toggle");
  const ipadBulkBar = document.getElementById("ipad-bulk-bar");
  const ipadBulkCount = document.getElementById("ipad-bulk-count");
  const ipadDetailReadBtn = document.getElementById("ipad-detail-read-btn");
  const ipadDetailFlagBtn = document.getElementById("ipad-detail-flag-btn");
  const ipadDetailSaveBtn = document.getElementById("ipad-detail-save-btn");
  let ipadActiveFilter = "all";
  let ipadGroupByApp = false;
  let ipadSelectMode = false;
  let ipadSelectedAlertId = sampleAlerts[0].id;

  function renderIpadDetail() {
    const alert = sampleAlerts.find((a) => a.id === ipadSelectedAlertId) || sampleAlerts[0];
    const fields = {
      "ipad-detail-meta": `${alert.app} · ${alert.captured}`,
      "ipad-detail-title": alert.title,
      "ipad-detail-body": alert.body,
      "ipad-detail-open-btn": alert.action,
      "ipad-detail-person": alert.person,
      "ipad-detail-workspace": alert.workspace,
      "ipad-detail-followup": alert.followup,
    };
    for (const [id, text] of Object.entries(fields)) {
      const el = document.getElementById(id);
      if (el) el.textContent = text;
    }
    if (ipadDetailReadBtn) ipadDetailReadBtn.textContent = alert.unread ? "Mark Read" : "Mark Unread";
    if (ipadDetailFlagBtn) ipadDetailFlagBtn.textContent = alert.flagged ? "Unflag" : "Flag";
    if (ipadDetailSaveBtn) ipadDetailSaveBtn.textContent = alert.saved ? "Saved ✓" : "Save";
  }

  function renderIpadList() {
    if (!ipadAlertListEl) return;
    const items = sampleAlerts.filter((item) => {
      if (ipadActiveFilter === "unread" && !item.unread) return false;
      if (ipadActiveFilter === "flagged" && !item.flagged) return false;
      return true;
    });
    if (ipadBulkBar) ipadBulkBar.hidden = ipadSelectedIds.size === 0;
    if (ipadBulkCount) ipadBulkCount.textContent = `${ipadSelectedIds.size} selected`;
    if (ipadSelectToggle) ipadSelectToggle.setAttribute("aria-pressed", String(ipadSelectMode));

    renderGroupedOrFlatList(ipadAlertListEl, items, ipadGroupByApp, {
      selectedSet: ipadSelectedIds,
      currentId: ipadSelectedAlertId,
      onToggleSelect(id) {
        if (ipadSelectedIds.has(id)) ipadSelectedIds.delete(id);
        else ipadSelectedIds.add(id);
        ipadSelectMode = ipadSelectedIds.size > 0;
        renderIpadList();
      },
      onOpen(item) {
        if (ipadSelectMode) {
          if (ipadSelectedIds.has(item.id)) ipadSelectedIds.delete(item.id);
          else ipadSelectedIds.add(item.id);
          renderIpadList();
        } else {
          ipadSelectedAlertId = item.id;
          renderIpadList();
          renderIpadDetail();
        }
      },
    });
    renderIpadDetail();
  }

  for (const btn of ipadTabButtons) {
    btn.addEventListener("click", () => {
      const target = btn.dataset.ipadTab;
      for (const other of ipadTabButtons) {
        other.setAttribute("aria-selected", String(other === btn));
      }
      for (const panel of ipadPanels) {
        panel.hidden = panel.dataset.ipadPanel !== target;
      }
    });
  }
  for (const btn of ipadFilterButtons) {
    btn.addEventListener("click", () => {
      ipadActiveFilter = btn.dataset.ipadFilter || "all";
      for (const other of ipadFilterButtons) {
        other.setAttribute("aria-pressed", String(other === btn));
      }
      renderIpadList();
    });
  }
  if (ipadGroupToggle) {
    ipadGroupToggle.addEventListener("click", () => {
      ipadGroupByApp = !ipadGroupByApp;
      ipadGroupToggle.setAttribute("aria-pressed", String(ipadGroupByApp));
      renderIpadList();
    });
  }
  if (ipadSelectToggle) {
    ipadSelectToggle.addEventListener("click", () => {
      ipadSelectMode = !ipadSelectMode;
      if (!ipadSelectMode) ipadSelectedIds.clear();
      renderIpadList();
    });
  }
  for (const btn of Array.from(document.querySelectorAll("[data-ipad-bulk]"))) {
    btn.addEventListener("click", () => {
      const action = btn.dataset.ipadBulk;
      if (action === "clear") {
        ipadSelectedIds.clear();
        ipadSelectMode = false;
        renderIpadList();
        return;
      }
      if (!ipadSelectedIds.size) return;
      const snap = snapshotAlertStates();
      const count = ipadSelectedIds.size;
      for (const item of sampleAlerts) {
        if (!ipadSelectedIds.has(item.id)) continue;
        if (action === "read") item.unread = false;
        if (action === "flag") item.flagged = true;
      }
      ipadSelectedIds.clear();
      ipadSelectMode = false;
      syncAllDevices("iPad");
      showUndoToast("ipad", action === "read" ? `Marked ${count} read` : `Flagged ${count} alerts`, snap);
    });
  }
  if (ipadDetailReadBtn) {
    ipadDetailReadBtn.addEventListener("click", () => {
      const alert = sampleAlerts.find((a) => a.id === ipadSelectedAlertId) || sampleAlerts[0];
      alert.unread = !alert.unread;
      syncAllDevices("iPad");
    });
  }
  if (ipadDetailFlagBtn) {
    ipadDetailFlagBtn.addEventListener("click", () => {
      const alert = sampleAlerts.find((a) => a.id === ipadSelectedAlertId) || sampleAlerts[0];
      alert.flagged = !alert.flagged;
      syncAllDevices("iPad");
    });
  }
  if (ipadDetailSaveBtn) {
    ipadDetailSaveBtn.addEventListener("click", () => {
      const alert = sampleAlerts.find((a) => a.id === ipadSelectedAlertId) || sampleAlerts[0];
      alert.saved = !alert.saved;
      syncAllDevices("iPad");
    });
  }

  // Apple Watch interactive preview (Pulse Home, Queues, Alert Detail triage, Wrist Down redaction, Complications)
  const watchDeviceFrame = document.getElementById("watch-device-frame");
  const watchComplicationsStrip = document.getElementById("watch-complications-strip");
  const watchNavCaption = document.getElementById("watch-nav-caption");
  const watchViewHome = document.getElementById("watch-view-home");
  const watchViewList = document.getElementById("watch-view-list");
  const watchViewDetail = document.getElementById("watch-view-detail");
  const watchHeroBtn = document.getElementById("watch-hero-btn");
  const watchListBack = document.getElementById("watch-list-back");
  const watchDetailBack = document.getElementById("watch-detail-back");
  const watchListItemsEl = document.getElementById("watch-list-items");
  const watchActRead = document.getElementById("watch-act-read");
  const watchActFlag = document.getElementById("watch-act-flag");
  const watchActFollowup = document.getElementById("watch-act-followup");
  const watchWristToggle = document.getElementById("watch-wrist-down-toggle");
  let watchScreenMode = "home";
  let watchListScope = { kind: "unread", label: "Unread", app: null };
  let watchDetailAlertId = null;

  function setWatchScreen(mode, caption) {
    watchScreenMode = mode;
    if (watchViewHome) watchViewHome.hidden = mode !== "home";
    if (watchViewList) watchViewList.hidden = mode !== "list";
    if (watchViewDetail) watchViewDetail.hidden = mode !== "detail";
    if (watchNavCaption) watchNavCaption.textContent = caption || "Pulse";
  }

  function renderSparklineBars(container, buckets) {
    if (!container) return;
    container.textContent = "";
    const maxB = Math.max(1, ...buckets);
    buckets.forEach((val, idx) => {
      const bar = document.createElement("span");
      const hStep = val === 0 ? 1 : Math.max(2, Math.min(8, Math.round((val / maxB) * 8)));
      bar.className = `watch-spark-bar spark-h-${hStep}${idx === buckets.length - 1 ? " is-now" : ""}`;
      container.appendChild(bar);
    });
  }

  function renderWatchList() {
    if (!watchListItemsEl) return;
    watchListItemsEl.textContent = "";

    if (watchListScope.kind === "people") {
      for (const person of Object.values(mapPeople)) {
        const card = document.createElement("div");
        card.className = "watch-list-card";
        const title = document.createElement("div");
        title.className = "watch-list-sender watch-sensitive";
        title.textContent = person.name;
        const sub = document.createElement("div");
        sub.className = "watch-list-excerpt watch-sensitive";
        sub.textContent = person.activity;
        card.appendChild(title);
        card.appendChild(sub);
        watchListItemsEl.appendChild(card);
      }
      return;
    }

    const items = sampleAlerts.filter((item) => {
      if (watchListScope.kind === "unread") return item.unread;
      if (watchListScope.kind === "app") return item.unread && item.app === watchListScope.app;
      if (watchListScope.kind === "today") return item.followupId && !completedFollowups.has(item.followupId);
      if (watchListScope.kind === "flagged") return item.flagged;
      if (watchListScope.kind === "saved") return item.saved;
      return true;
    });

    if (!items.length) {
      const empty = document.createElement("div");
      empty.className = "watch-empty";
      empty.textContent = "All caught up.";
      watchListItemsEl.appendChild(empty);
      return;
    }

    for (const item of items) {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "watch-list-card";
      const meta = document.createElement("div");
      meta.className = "watch-list-meta";
      const appSpan = document.createElement("span");
      appSpan.textContent = item.app;
      const tmSpan = document.createElement("span");
      tmSpan.textContent = item.flagged ? `⚑ ${item.time}` : item.time;
      meta.appendChild(appSpan);
      meta.appendChild(tmSpan);

      const sender = document.createElement("div");
      sender.className = "watch-list-sender watch-sensitive";
      sender.textContent = item.sender;

      const excerpt = document.createElement("div");
      excerpt.className = "watch-list-excerpt watch-sensitive";
      excerpt.textContent = item.body;

      btn.appendChild(meta);
      btn.appendChild(sender);
      btn.appendChild(excerpt);
      btn.addEventListener("click", () => {
        watchDetailAlertId = item.id;
        renderWatchDetail();
        setWatchScreen("detail", item.app);
      });
      watchListItemsEl.appendChild(btn);
    }
  }

  function renderWatchDetail() {
    if (!watchDetailAlertId) return;
    const item = sampleAlerts.find((a) => a.id === watchDetailAlertId);
    if (!item) return;
    const metaEl = document.getElementById("watch-detail-meta");
    if (metaEl) metaEl.textContent = `${item.app} · ${item.time}`;
    const senderEl = document.getElementById("watch-detail-sender");
    if (senderEl) senderEl.textContent = item.sender;
    const bodyEl = document.getElementById("watch-detail-body");
    if (bodyEl) bodyEl.textContent = item.body;
    if (watchActRead) watchActRead.textContent = item.unread ? "Mark Read" : "Mark Unread";
    if (watchActFlag) watchActFlag.textContent = item.flagged ? "Unflag" : "Flag";
    if (watchActFollowup) {
      const hasOpen = item.followupId && !completedFollowups.has(item.followupId);
      watchActFollowup.textContent = hasOpen ? "Complete Follow-Up" : "Follow Up";
    }
  }

  function renderWatchAndComplications() {
    const unread = getUnreadCount();
    const byApp = getUnreadByApp();

    const unreadEl = document.getElementById("watch-unread-num");
    if (unreadEl) unreadEl.textContent = String(unread);
    const qToday = document.getElementById("watch-q-today");
    if (qToday) qToday.textContent = String(getOpenFollowupCount());
    const qFlagged = document.getElementById("watch-q-flagged");
    if (qFlagged) qFlagged.textContent = String(getFlaggedCount());
    const qSaved = document.getElementById("watch-q-saved");
    if (qSaved) qSaved.textContent = String(getSavedCount());

    const liveBuckets = baseHourlyBuckets.slice();
    liveBuckets[liveBuckets.length - 1] = unread;
    renderSparklineBars(document.getElementById("watch-sparkline"), liveBuckets);
    renderSparklineBars(document.getElementById("watch-comp-sparkline"), liveBuckets);

    const appBarsEl = document.getElementById("watch-app-bars");
    if (appBarsEl) {
      appBarsEl.textContent = "";
      if (!byApp.length) {
        const empty = document.createElement("div");
        empty.className = "watch-empty";
        empty.textContent = "Zero unread across all apps.";
        appBarsEl.appendChild(empty);
      } else {
        const maxC = Math.max(1, ...byApp.map((b) => b.count));
        for (const bucket of byApp) {
          const btn = document.createElement("button");
          btn.type = "button";
          btn.className = "watch-app-row";
          const head = document.createElement("div");
          head.className = "watch-app-row-head";
          const name = document.createElement("span");
          name.textContent = bucket.app;
          const cnt = document.createElement("span");
          cnt.className = "watch-app-row-count";
          cnt.textContent = String(bucket.count);
          head.appendChild(name);
          head.appendChild(cnt);

          const track = document.createElement("div");
          track.className = "watch-bar-track";
          const fill = document.createElement("div");
          const pctStep = Math.max(1, Math.min(4, Math.round((bucket.count / maxC) * 4)));
          fill.className = `watch-bar-fill bar-w-${pctStep * 25}`;
          track.appendChild(fill);

          btn.appendChild(head);
          btn.appendChild(track);
          btn.addEventListener("click", () => {
            watchListScope = { kind: "app", label: bucket.app, app: bucket.app };
            renderWatchList();
            setWatchScreen("list", bucket.app);
          });
          appBarsEl.appendChild(btn);
        }
      }
    }

    // Complications: Circular unread ring + Rectangular summary
    const compUnread = document.getElementById("watch-comp-unread");
    if (compUnread) compUnread.textContent = String(unread);
    const compRectCount = document.getElementById("watch-comp-rect-count");
    if (compRectCount) compRectCount.textContent = unread === 0 ? "Caught up" : `${unread} unread`;
    const compSummary = document.getElementById("watch-comp-summary");
    if (compSummary) {
      compSummary.textContent = byApp.length
        ? byApp.map((b) => `${b.app} ${b.count}`).join(" · ")
        : "All caught up across devices";
    }
    const gaugeArc = document.getElementById("watch-gauge-arc");
    if (gaugeArc) {
      const circumference = 2 * Math.PI * 22;
      const ratio = Math.min(1, unread / 4);
      gaugeArc.setAttribute("stroke-dasharray", circumference.toFixed(1));
      gaugeArc.setAttribute("stroke-dashoffset", (circumference * (1 - ratio)).toFixed(1));
    }

    if (watchScreenMode === "list") renderWatchList();
    if (watchScreenMode === "detail") renderWatchDetail();
  }

  if (watchHeroBtn) {
    watchHeroBtn.addEventListener("click", () => {
      watchListScope = { kind: "unread", label: "Unread", app: null };
      renderWatchList();
      setWatchScreen("list", "Unread");
    });
  }
  for (const btn of Array.from(document.querySelectorAll("[data-watch-queue]"))) {
    btn.addEventListener("click", () => {
      const kind = btn.dataset.watchQueue || "today";
      const labels = { today: "Today", flagged: "Flagged", saved: "Saved", people: "People" };
      watchListScope = { kind, label: labels[kind] || "Queue", app: null };
      renderWatchList();
      setWatchScreen("list", labels[kind] || "Queue");
    });
  }
  if (watchListBack) {
    watchListBack.addEventListener("click", () => setWatchScreen("home", "Pulse"));
  }
  if (watchDetailBack) {
    watchDetailBack.addEventListener("click", () => {
      renderWatchList();
      setWatchScreen("list", watchListScope.label);
    });
  }
  if (watchActRead) {
    watchActRead.addEventListener("click", () => {
      const item = sampleAlerts.find((a) => a.id === watchDetailAlertId);
      if (!item) return;
      item.unread = !item.unread;
      syncAllDevices("Apple Watch");
    });
  }
  if (watchActFlag) {
    watchActFlag.addEventListener("click", () => {
      const item = sampleAlerts.find((a) => a.id === watchDetailAlertId);
      if (!item) return;
      item.flagged = !item.flagged;
      syncAllDevices("Apple Watch");
    });
  }
  if (watchActFollowup) {
    watchActFollowup.addEventListener("click", () => {
      const item = sampleAlerts.find((a) => a.id === watchDetailAlertId);
      if (!item) return;
      if (item.followupId) {
        if (completedFollowups.has(item.followupId)) completedFollowups.delete(item.followupId);
        else completedFollowups.add(item.followupId);
      } else {
        item.followup = item.followup === "None" ? "Tomorrow, 9:00 AM" : "None";
      }
      syncAllDevices("Apple Watch");
    });
  }
  if (watchWristToggle) {
    watchWristToggle.addEventListener("click", () => {
      const next = watchWristToggle.getAttribute("aria-pressed") !== "true";
      watchWristToggle.setAttribute("aria-pressed", String(next));
      watchWristToggle.textContent = next ? "On (Redacted)" : "Off";
      if (watchDeviceFrame) watchDeviceFrame.dataset.wristDown = String(next);
      if (watchComplicationsStrip) watchComplicationsStrip.dataset.wristDown = String(next);
    });
  }

  function syncAllDevices(sourceLabel) {
    renderList();
    renderInspector(getSelectedMacAlert());
    renderMacSecondaryViews();
    renderMenuBarPopover();
    renderIosList();
    renderIpadList();
    syncFollowupUI();
    renderWatchAndComplications();
    if (sourceLabel) pulseCloudSync(sourceLabel);
  }

  // Initial synchronized render across Mac, iPhone, iPad, and Watch
  syncAllDevices(null);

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

// Updates page platform filter (All / macOS / iOS / watchOS)
(() => {
  const buttons = Array.from(document.querySelectorAll("[data-updates-platform]"));
  const entries = Array.from(document.querySelectorAll(".release-entry[data-platforms]"));
  const countEl = document.getElementById("updates-filter-count");
  if (!buttons.length || !entries.length) return;

  const platformNames = { macos: "macOS", ios: "iOS", watchos: "watchOS" };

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
          const groupPlatforms = (group.dataset.platform || "shared").split(/\s+/).filter(Boolean);
          group.hidden = platform !== "all" && !groupPlatforms.includes("shared") && !groupPlatforms.includes(platform);
        }
      }
    }
    if (countEl) {
      const label = visible === 1 ? "release" : "releases";
      countEl.textContent = platform === "all"
        ? `Showing all ${visible} ${label}`
        : `Showing ${visible} ${platformNames[platform] || platform} ${label}`;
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
