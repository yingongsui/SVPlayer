// @name Speed Ball (0.25x-8x)
// @version 1.0.0
// @description Edge-docked auto-hiding floating ball for 0.25x-8x speed control with persistent memory.
(function () {
  if (window.__svSpeedBallMounted) return;
  window.__svSpeedBallMounted = true;

  const sv = window.SVPlayer;
  if (!sv || !sv.root) return;

  const KEY_RATE = 'speedBall.rate';
  const KEY_SIDE = 'speedBall.side';
  const KEY_Y_RATIO = 'speedBall.yRatio';

  const BALL_SIZE = 44;
  const IDLE_HIDE_MS = 2400;
  const SPEEDS = [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0, 4.0, 6.0, 8.0];

  function normalizeRate(r) {
    const num = Number(r);
    const safe = Number.isFinite(num) ? num : 1.0;
    return Math.max(0.25, Math.min(8.0, Math.round(safe * 100) / 100));
  }

  function formatRate(r) {
    return String(normalizeRate(r)) + 'x';
  }

  let side = sv.storage.get(KEY_SIDE, 'right') === 'left' ? 'left' : 'right';
  let yRatio = Number(sv.storage.get(KEY_Y_RATIO, 0.55));
  if (!Number.isFinite(yRatio)) yRatio = 0.55;
  yRatio = Math.max(0.14, Math.min(0.84, yRatio));

  let savedRate = Number(sv.storage.get(KEY_RATE, 1.0));
  if (!Number.isFinite(savedRate) || savedRate < 0.25 || savedRate > 8.0) {
    savedRate = 1.0;
  }

  let expanded = false;
  let tucked = false;
  let hideTimer = null;
  let dragging = false;
  let moved = false;
  let activeTouchId = null;
  let dragStartX = 0;
  let dragStartY = 0;
  let ballStartLeft = 0;
  let ballStartTop = 0;

  const ball = document.createElement('div');
  ball.id = 'sv-speed-ball';
  ball.style.cssText = [
    'position: fixed',
    'width: ' + BALL_SIZE + 'px',
    'height: ' + BALL_SIZE + 'px',
    'border-radius: 50%',
    'display: flex',
    'align-items: center',
    'justify-content: center',
    'background: linear-gradient(145deg, rgba(15, 23, 42, 0.92), rgba(30, 41, 59, 0.88))',
    'backdrop-filter: blur(10px)',
    '-webkit-backdrop-filter: blur(10px)',
    'border: 1.5px solid rgba(30, 144, 255, 0.85)',
    'color: #f8fafc',
    'font-size: 11px',
    'font-weight: 800',
    'font-variant-numeric: tabular-nums',
    'box-shadow: 0 6px 18px rgba(0, 0, 0, 0.45), 0 0 0 1px rgba(255,255,255,0.06) inset',
    'pointer-events: auto',
    'touch-action: none',
    'z-index: 9999',
    'transition: left 180ms ease, top 180ms ease, opacity 220ms ease, transform 220ms ease'
  ].join(';');
  ball.textContent = formatRate(savedRate);

  const panel = document.createElement('div');
  panel.id = 'sv-speed-panel';
  panel.style.cssText = [
    'position: fixed',
    'width: 256px',
    'max-width: calc(100vw - 24px)',
    'max-height: calc(100vh - 70px)',
    'overflow-y: auto',
    'padding: 14px',
    'border-radius: 18px',
    'background: rgba(15, 23, 42, 0.88)',
    'backdrop-filter: blur(14px)',
    '-webkit-backdrop-filter: blur(14px)',
    'border: 1px solid rgba(30, 144, 255, 0.35)',
    'color: #f8fafc',
    'box-shadow: 0 14px 34px rgba(0, 0, 0, 0.52), 0 1px 0 rgba(255,255,255,0.08) inset',
    'pointer-events: auto',
    'touch-action: manipulation',
    'display: none',
    'z-index: 10000'
  ].join(';');

  function stopBubble(ev) {
    ev.stopPropagation();
  }
  panel.addEventListener('click', stopBubble);
  panel.addEventListener('pointerdown', stopBubble);
  panel.addEventListener('pointerup', stopBubble);
  panel.addEventListener('touchstart', stopBubble, { passive: true });
  panel.addEventListener('touchend', stopBubble, { passive: true });

  const header = document.createElement('div');
  header.style.cssText = 'display: flex; align-items: center; justify-content: space-between; margin-bottom: 10px;';

  const title = document.createElement('span');
  title.textContent = 'Speed';
  title.style.cssText = 'font-size: 12px; font-weight: 700; color: #94a3b8; letter-spacing: 0.02em;';

  const currentVal = document.createElement('span');
  currentVal.style.cssText = 'font-size: 14px; font-weight: 700; color: #1E90FF; font-variant-numeric: tabular-nums;';
  currentVal.textContent = formatRate(savedRate);

  const closeBtn = document.createElement('button');
  closeBtn.type = 'button';
  closeBtn.textContent = 'x';
  closeBtn.style.cssText = [
    'appearance: none',
    'border: none',
    'width: 24px',
    'height: 24px',
    'border-radius: 50%',
    'background: rgba(255, 255, 255, 0.14)',
    'color: #f8fafc',
    'font-size: 12px',
    'font-weight: 700',
    'pointer-events: auto'
  ].join(';');
  closeBtn.addEventListener('click', function (ev) {
    ev.preventDefault();
    ev.stopPropagation();
    setExpanded(false);
  });

  header.appendChild(title);
  header.appendChild(currentVal);
  header.appendChild(closeBtn);

  const slider = document.createElement('input');
  slider.type = 'range';
  slider.min = '0.25';
  slider.max = '8';
  slider.step = '0.25';
  slider.value = String(savedRate);
  slider.style.cssText = 'width: 100%; margin: 0 0 10px 0; accent-color: #1E90FF; pointer-events: auto;';
  slider.addEventListener('input', function (ev) {
    ev.stopPropagation();
    applyRate(Number(slider.value));
  });

  const grid = document.createElement('div');
  grid.style.cssText = 'display: flex; flex-wrap: wrap; gap: 6px; margin-bottom: 10px;';
  const speedButtons = new Map();

  function applyRate(rate) {
    const clamped = normalizeRate(rate);
    savedRate = clamped;
    sv.storage.set(KEY_RATE, clamped);
    sv.player.setSpeed(clamped);
    renderRate(clamped);
    scheduleHide();
  }

  for (const r of SPEEDS) {
    const btn = document.createElement('button');
    btn.type = 'button';
    btn.textContent = formatRate(r);
    btn.style.cssText = [
      'appearance: none',
      'border: none',
      'border-radius: 999px',
      'padding: 6px 9px',
      'font-size: 11px',
      'font-weight: 600',
      'color: #e2e8f0',
      'background: rgba(255, 255, 255, 0.14)',
      'pointer-events: auto',
      'touch-action: manipulation'
    ].join(';');
    btn.addEventListener('click', function (ev) {
      ev.preventDefault();
      ev.stopPropagation();
      applyRate(r);
    });
    speedButtons.set(r, btn);
    grid.appendChild(btn);
  }

  const stepRow = document.createElement('div');
  stepRow.style.cssText = 'display: flex; gap: 8px;';

  function makeStepButton(label, onTap) {
    const b = document.createElement('button');
    b.type = 'button';
    b.textContent = label;
    b.style.cssText = [
      'flex: 1',
      'appearance: none',
      'border: none',
      'border-radius: 10px',
      'padding: 7px 0',
      'font-size: 12px',
      'font-weight: 700',
      'color: #f8fafc',
      'background: rgba(255, 255, 255, 0.14)',
      'pointer-events: auto'
    ].join(';');
    b.addEventListener('click', function (ev) {
      ev.preventDefault();
      ev.stopPropagation();
      onTap();
    });
    return b;
  }

  stepRow.appendChild(makeStepButton('-0.25x', () => applyRate(sv.player.getState().rate - 0.25)));
  stepRow.appendChild(makeStepButton('1x', () => applyRate(1.0)));
  stepRow.appendChild(makeStepButton('+0.25x', () => applyRate(sv.player.getState().rate + 0.25)));

  panel.appendChild(header);
  panel.appendChild(slider);
  panel.appendChild(grid);
  panel.appendChild(stepRow);
  sv.root.appendChild(ball);
  sv.root.appendChild(panel);

  function renderRate(rate) {
    const r = normalizeRate(rate);
    ball.textContent = formatRate(r);
    currentVal.textContent = formatRate(r);
    slider.value = String(r);
    for (const [value, btn] of speedButtons.entries()) {
      const active = Math.abs(r - value) < 0.01;
      btn.style.background = active ? '#1E90FF' : 'rgba(255, 255, 255, 0.14)';
      btn.style.color = active ? '#ffffff' : '#e2e8f0';
    }
  }

  function layoutBall() {
    const w = window.innerWidth || 360;
    const h = window.innerHeight || 640;
    const top = Math.max(52, Math.min(h - BALL_SIZE - 24, Math.round(h * yRatio - BALL_SIZE / 2)));
    const isTucked = tucked && !expanded && !dragging;
    const edgeMargin = isTucked ? 0 : 8;
    const left = side === 'left' ? edgeMargin : w - BALL_SIZE - edgeMargin;
    ball.style.top = top + 'px';
    ball.style.left = left + 'px';
    if (isTucked) {
      // Hide 70% of the floating ball past the screen edge.
      const shift = side === 'left' ? -(BALL_SIZE * 0.7) : (BALL_SIZE * 0.7);
      ball.style.transform = 'translateX(' + shift + 'px)';
      ball.style.opacity = '0.52';
    } else {
      ball.style.transform = 'translateX(0px)';
      ball.style.opacity = '1';
    }

    if (expanded) {
      const panelW = Math.min(panel.offsetWidth || 256, w - 24);
      const panelH = Math.min(panel.offsetHeight || 190, h - 70);
      const panelLeft = side === 'left'
        ? Math.min(w - panelW - 12, left + BALL_SIZE + 8)
        : Math.max(12, left - panelW - 8);
      const panelTop = Math.max(52, Math.min(h - panelH - 16, top - 40));
      panel.style.left = panelLeft + 'px';
      panel.style.top = panelTop + 'px';
    }
  }

  function scheduleHide() {
    if (hideTimer) clearTimeout(hideTimer);
    if (expanded || dragging) return;
    hideTimer = setTimeout(() => {
      tucked = true;
      layoutBall();
    }, IDLE_HIDE_MS);
  }

  function dismissSelf() {
    if (!expanded) return false;
    setExpanded(false);
    return true;
  }

  function setExpanded(next) {
    if (next && sv.ui && typeof sv.ui.dismissPanels === 'function') {
      sv.ui.dismissPanels(dismissSelf);
    }
    expanded = next;
    tucked = false;
    panel.style.display = next ? 'block' : 'none';
    layoutBall();
    if (!next) scheduleHide();
  }

  function findTouch(list, id) {
    for (let i = 0; i < list.length; i++) {
      if (list[i].identifier === id) return list[i];
    }
    return null;
  }

  ball.addEventListener('touchstart', function (ev) {
    ev.stopPropagation();
    if (ev.touches.length !== 1) return;
    const t = ev.touches[0];
    dragging = true;
    moved = false;
    activeTouchId = t.identifier;
    tucked = false;
    if (hideTimer) clearTimeout(hideTimer);
    ball.style.transition = 'none';
    dragStartX = t.clientX;
    dragStartY = t.clientY;
    ballStartLeft = parseFloat(ball.style.left) || 0;
    ballStartTop = parseFloat(ball.style.top) || 0;
    layoutBall();
  }, { passive: true });

  ball.addEventListener('touchmove', function (ev) {
    ev.stopPropagation();
    if (!dragging) return;
    const t = findTouch(ev.touches, activeTouchId);
    if (!t) return;
    ev.preventDefault();
    const dx = t.clientX - dragStartX;
    const dy = t.clientY - dragStartY;
    if (Math.abs(dx) > 6 || Math.abs(dy) > 6) {
      moved = true;
      if (expanded) setExpanded(false);
    }
    const w = window.innerWidth || 360;
    const h = window.innerHeight || 640;
    const nextLeft = Math.max(0, Math.min(w - BALL_SIZE, ballStartLeft + dx));
    const nextTop = Math.max(52, Math.min(h - BALL_SIZE - 16, ballStartTop + dy));
    ball.style.left = nextLeft + 'px';
    ball.style.top = nextTop + 'px';
    ball.style.transform = 'translateX(0px)';
    ball.style.opacity = '1';
  }, { passive: false });

  function cancelDrag() {
    if (!dragging) return;
    dragging = false;
    activeTouchId = null;
    ball.style.transition = 'left 180ms ease, top 180ms ease, opacity 220ms ease, transform 220ms ease';
    layoutBall();
    scheduleHide();
  }

  ball.addEventListener('touchend', function (ev) {
    ev.stopPropagation();
    if (!dragging) return;
    if (!findTouch(ev.changedTouches, activeTouchId)) return;
    dragging = false;
    activeTouchId = null;
    ball.style.transition = 'left 180ms ease, top 180ms ease, opacity 220ms ease, transform 220ms ease';

    if (!moved) {
      setExpanded(!expanded);
      return;
    }

    const w = window.innerWidth || 360;
    const h = window.innerHeight || 640;
    const curLeft = parseFloat(ball.style.left) || 0;
    const curTop = parseFloat(ball.style.top) || 0;
    side = (curLeft + BALL_SIZE / 2) < w / 2 ? 'left' : 'right';
    yRatio = Math.max(0.14, Math.min(0.84, (curTop + BALL_SIZE / 2) / Math.max(h, 1)));
    sv.storage.set(KEY_SIDE, side);
    sv.storage.set(KEY_Y_RATIO, yRatio);
    layoutBall();
    scheduleHide();
  }, { passive: true });

  ball.addEventListener('touchcancel', cancelDrag, { passive: true });

  if (sv.ui && typeof sv.ui.registerPanelDismiss === 'function') {
    sv.ui.registerPanelDismiss(dismissSelf);
  } else if (sv.tapCatcher) {
    sv.tapCatcher.addEventListener('touchstart', function () {
      if (expanded) setExpanded(false);
    }, { passive: true });
  }

  window.addEventListener('resize', layoutBall);
  window.addEventListener('orientationchange', function () {
    setTimeout(layoutBall, 120);
    setTimeout(layoutBall, 360);
  });
  sv.events.on('ratechange', renderRate);

  if (Math.abs(savedRate - 1.0) > 0.01) {
    sv.player.setSpeed(savedRate);
  }
  renderRate(savedRate);
  layoutBall();
  scheduleHide();
})();
