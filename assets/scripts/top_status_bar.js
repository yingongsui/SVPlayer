// @name Top Status Bar
// @version 1.1.0
// @description Shows video progress/duration on top-left and current clock/battery on top-right in fullscreen.
(function () {
  if (window.__svTopStatusBarMounted) return;
  window.__svTopStatusBarMounted = true;

  const sv = window.SVPlayer;
  if (!sv || !sv.root) return;

  const pillStyle = [
    'position: fixed',
    'top: 52px',
    'padding: 4px 10px',
    'border-radius: 999px',
    'background: rgba(15, 23, 42, 0.72)',
    'border: 1px solid rgba(255, 255, 255, 0.16)',
    'color: #f8fafc',
    'font-size: 11px',
    'font-weight: 600',
    'line-height: 1.2',
    'font-variant-numeric: tabular-nums',
    'pointer-events: none',
    'transition: top 160ms ease',
    'z-index: 9990'
  ].join(';');

  const leftPill = document.createElement('div');
  leftPill.id = 'sv-status-progress';
  leftPill.style.cssText = pillStyle + '; left: calc(env(safe-area-inset-left, 0px) + 12px); min-width: 88px; text-align: center;';
  leftPill.textContent = '00:00 / 00:00';

  const rightPill = document.createElement('div');
  rightPill.id = 'sv-status-clock-battery';
  rightPill.style.cssText = pillStyle + '; right: calc(env(safe-area-inset-right, 0px) + 12px); min-width: 82px; text-align: center;';
  rightPill.textContent = '--:--  --%';

  sv.root.appendChild(leftPill);
  sv.root.appendChild(rightPill);

  let lastVisible = null;
  let lastTopPx = '';
  let lastProgressText = '';
  let lastRightText = '';

  function formatClock() {
    const now = new Date();
    const hh = String(now.getHours()).padStart(2, '0');
    const mm = String(now.getMinutes()).padStart(2, '0');
    return hh + ':' + mm;
  }

  function render() {
    const s = sv.player.getState();
    const visible = Boolean(s.isFullscreen);
    if (visible !== lastVisible) {
      lastVisible = visible;
      const display = visible ? 'block' : 'none';
      leftPill.style.display = display;
      rightPill.style.display = display;
    }
    if (!visible) return;

    const topPx = s.controlsVisible ? '52px' : '10px';
    if (topPx !== lastTopPx) {
      lastTopPx = topPx;
      leftPill.style.top = topPx;
      rightPill.style.top = topPx;
    }

    const progressText = sv.utils.formatTime(s.position) + ' / ' + sv.utils.formatTime(s.duration);
    if (progressText !== lastProgressText) {
      lastProgressText = progressText;
      leftPill.textContent = progressText;
    }

    const bat = sv.device.getBattery();
    const batText = bat && bat.level >= 0
      ? (bat.level + '%' + (bat.isCharging ? '+' : ''))
      : '--%';
    const rightText = formatClock() + ' | ' + batText;
    if (rightText !== lastRightText) {
      lastRightText = rightText;
      rightPill.textContent = rightText;
    }
  }

  sv.events.on('statechange', render);
  render();

  setInterval(render, 1000);
})();
