// @name Touch Gestures
// @version 1.1.0
// @description Swipe to seek/brightness/volume, double-tap left/right +/-10s, center double-tap fullscreen (portrait) or play/pause, long-press 2x.
(function () {
  if (window.__svGesturesMounted) return;
  window.__svGesturesMounted = true;
  window.__svGesturesActive = true;

  const sv = window.SVPlayer;
  const catcher = sv && sv.tapCatcher;
  if (!sv || !sv.root || !catcher) return;

  const hud = document.createElement('div');
  hud.id = 'sv-gesture-hud';
  hud.style.cssText = [
    'position: fixed',
    'left: 50%',
    'top: 50%',
    'transform: translate(-50%, -50%)',
    'min-width: 148px',
    'padding: 12px 16px',
    'border-radius: 14px',
    'background: rgba(15, 23, 42, 0.84)',
    'border: 1px solid rgba(255, 255, 255, 0.18)',
    'color: #f8fafc',
    'font-size: 14px',
    'font-weight: 600',
    'text-align: center',
    'font-variant-numeric: tabular-nums',
    'pointer-events: none',
    'opacity: 0',
    'transition: opacity 120ms ease',
    'box-shadow: 0 8px 24px rgba(0, 0, 0, 0.4)',
    'z-index: 9998'
  ].join(';');

  const hudLabel = document.createElement('div');
  const hudBarWrap = document.createElement('div');
  hudBarWrap.style.cssText = [
    'margin-top: 8px',
    'height: 4px',
    'width: 100%',
    'border-radius: 999px',
    'background: rgba(255, 255, 255, 0.2)',
    'overflow: hidden',
    'display: none'
  ].join(';');
  const hudBarFill = document.createElement('div');
  hudBarFill.style.cssText = 'height: 100%; width: 50%; background: #1E90FF; border-radius: 999px;';
  hudBarWrap.appendChild(hudBarFill);
  hud.appendChild(hudLabel);
  hud.appendChild(hudBarWrap);
  sv.root.appendChild(hud);

  let hideTimer = null;
  function showHud(text, ratio, autoHideMs) {
    if (hideTimer) {
      clearTimeout(hideTimer);
      hideTimer = null;
    }
    hudLabel.textContent = text;
    if (typeof ratio === 'number') {
      hudBarWrap.style.display = 'block';
      hudBarFill.style.width = Math.round(Math.max(0, Math.min(1, ratio)) * 100) + '%';
    } else {
      hudBarWrap.style.display = 'none';
    }
    hud.style.opacity = '1';
    if (autoHideMs && autoHideMs > 0) {
      hideTimer = setTimeout(() => {
        hud.style.opacity = '0';
      }, autoHideMs);
    }
  }

  function hideHud() {
    if (hideTimer) {
      clearTimeout(hideTimer);
      hideTimer = null;
    }
    hud.style.opacity = '0';
  }

  const MOVE_THRESHOLD = 14;
  const LONG_PRESS_MS = 450;
  const DOUBLE_TAP_MS = 240;

  let tracking = false;
  let suppressGesture = false;
  let pointerId = null;
  let startX = 0;
  let startY = 0;
  let mode = 'none';
  let startPos = 0;
  let pendingSeek = 0;
  let startBrightness = 0.5;
  let startVolume = 0.5;
  let lastRatio = undefined;
  let prevRate = 1.0;
  let longPressTimer = null;
  let singleTapTimer = null;
  let lastTapTime = 0;
  let lastTapZone = '';

  function getZone(x, width) {
    if (x < width * 0.3) return 'left';
    if (x > width * 0.7) return 'right';
    return 'center';
  }

  function clearLongPress() {
    if (longPressTimer) {
      clearTimeout(longPressTimer);
      longPressTimer = null;
    }
  }

  function handleStart(x, y, id) {
    tracking = true;
    pointerId = id;
    startX = x;
    startY = y;
    mode = 'none';

    const s = sv.player.getState();
    startPos = s.position;
    pendingSeek = s.position;
    startBrightness = sv.device.getBrightness();
    startVolume = sv.device.getVolume();
    prevRate = s.rate || 1.0;
    sv.device.refresh();

    clearLongPress();
    longPressTimer = setTimeout(() => {
      if (!tracking || mode !== 'none') return;
      mode = 'speed';
      const fastRate = prevRate >= 2.0 ? Math.min(8.0, prevRate * 2) : 2.0;
      sv.player.setSpeed(fastRate);
      showHud(fastRate + 'x Fast Forward');
    }, LONG_PRESS_MS);
  }

  function handleMove(x, y) {
    if (!tracking) return;
    const dx = x - startX;
    const dy = y - startY;

    if (mode === 'none') {
      if (Math.abs(dx) < MOVE_THRESHOLD && Math.abs(dy) < MOVE_THRESHOLD) return;
      clearLongPress();
      if (Math.abs(dx) > Math.abs(dy)) {
        mode = 'seek';
      } else {
        mode = startX < window.innerWidth * 0.5 ? 'brightness' : 'volume';
        startBrightness = sv.device.getBrightness();
        startVolume = sv.device.getVolume();
      }
    }

    if (mode === 'speed') return;

    if (mode === 'seek') {
      const s = sv.player.getState();
      const width = Math.max(window.innerWidth, 1);
      const spanSec = Math.min(Math.max(s.duration * 0.35, 60), 180);
      const deltaSec = (dx / width) * spanSec;
      const target = Math.max(0, Math.min(s.duration > 0 ? s.duration : Infinity, startPos + deltaSec));
      pendingSeek = target;
      const sign = deltaSec >= 0 ? '+' : '-';
      showHud(
        sign + Math.abs(Math.round(deltaSec)) + 's  ' +
          sv.utils.formatTime(target) + ' / ' + sv.utils.formatTime(s.duration),
        s.duration > 0 ? target / s.duration : undefined
      );
    } else if (mode === 'brightness') {
      const height = Math.max(window.innerHeight, 1);
      const delta = (-dy / (height * 0.65));
      const next = Math.max(0.01, Math.min(1.0, startBrightness + delta));
      lastRatio = next;
      sv.device.setBrightness(next);
      showHud('Brightness ' + Math.round(next * 100) + '%', next);
    } else if (mode === 'volume') {
      const height = Math.max(window.innerHeight, 1);
      const delta = (-dy / (height * 0.65));
      const next = Math.max(0.0, Math.min(1.0, startVolume + delta));
      lastRatio = next;
      sv.device.setVolume(next);
      showHud('Volume ' + Math.round(next * 100) + '%', next);
    }
  }

  function handleEnd(x) {
    if (!tracking) return;
    tracking = false;
    pointerId = null;
    clearLongPress();

    if (mode === 'speed') {
      sv.player.setSpeed(prevRate);
      hideHud();
      mode = 'none';
      return;
    }

    if (mode === 'seek') {
      sv.player.seek(pendingSeek);
      hideHud();
      mode = 'none';
      return;
    }

    if (mode === 'brightness' || mode === 'volume') {
      showHud(hudLabel.textContent, lastRatio, 500);
      lastRatio = undefined;
      mode = 'none';
      return;
    }

    const now = Date.now();
    const width = Math.max(window.innerWidth || 360, 1);
    const height = Math.max(window.innerHeight || 640, 1);
    const zone = getZone(x, width);
    if (now - lastTapTime < DOUBLE_TAP_MS && zone === lastTapZone) {
      if (singleTapTimer) {
        clearTimeout(singleTapTimer);
        singleTapTimer = null;
      }
      lastTapTime = 0;
      lastTapZone = '';
      const s = sv.player.getState();
      if (zone === 'left') {
        const target = Math.max(0, s.position - 10);
        sv.player.seek(target);
        showHud('-10s  ' + sv.utils.formatTime(target), undefined, 700);
      } else if (zone === 'right') {
        const target = Math.min(s.duration > 0 ? s.duration : Infinity, s.position + 10);
        sv.player.seek(target);
        showHud('+10s  ' + sv.utils.formatTime(target), undefined, 700);
      } else {
        const isPortrait = typeof s.isPortrait === 'boolean'
          ? s.isPortrait
          : (height >= width);
        if (isPortrait && !s.isFullscreen && sv.ui && typeof sv.ui.toggleFullscreen === 'function') {
          sv.ui.toggleFullscreen();
          showHud('Fullscreen', undefined, 500);
        } else {
          sv.player.togglePlay();
          showHud(s.playing ? 'Paused' : 'Playing', undefined, 500);
        }
      }
    } else {
      lastTapTime = now;
      lastTapZone = zone;
      if (singleTapTimer) clearTimeout(singleTapTimer);
      singleTapTimer = setTimeout(() => {
        singleTapTimer = null;
        sv.ui.toggleControls();
      }, DOUBLE_TAP_MS);
    }
  }

  function handleCancel() {
    clearLongPress();
    if (singleTapTimer) {
      clearTimeout(singleTapTimer);
      singleTapTimer = null;
    }
    lastTapTime = 0;
    lastTapZone = '';
    if (!tracking) return;
    tracking = false;
    pointerId = null;
    if (mode === 'speed') {
      sv.player.setSpeed(prevRate);
    }
    mode = 'none';
    hideHud();
  }

  catcher.addEventListener('touchstart', function (ev) {
    if (ev.touches.length !== 1) {
      handleCancel();
      return;
    }
    if (sv.ui && typeof sv.ui.dismissPanels === 'function' && sv.ui.dismissPanels()) {
      suppressGesture = true;
      handleCancel();
      return;
    }
    suppressGesture = false;
    const t = ev.touches[0];
    handleStart(t.clientX, t.clientY, t.identifier);
  }, { passive: true });

  catcher.addEventListener('touchmove', function (ev) {
    if (suppressGesture || !tracking || ev.touches.length !== 1) return;
    const t = ev.touches[0];
    if (pointerId !== null && t.identifier !== pointerId) return;
    ev.preventDefault();
    handleMove(t.clientX, t.clientY);
  }, { passive: false });

  catcher.addEventListener('touchend', function (ev) {
    if (suppressGesture) {
      if (ev.touches.length === 0) suppressGesture = false;
      return;
    }
    let matched = null;
    for (let i = 0; i < ev.changedTouches.length; i++) {
      if (pointerId === null || ev.changedTouches[i].identifier === pointerId) {
        matched = ev.changedTouches[i];
        break;
      }
    }
    if (!matched) return;
    handleEnd(matched.clientX);
  }, { passive: true });

  catcher.addEventListener('touchcancel', function () {
    suppressGesture = false;
    handleCancel();
  }, { passive: true });
})();
