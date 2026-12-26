// @name Danmaku Overlay
// @version 1.3.0
// @description Smooth Canvas danmaku with configurable display area, local SAF picker, auto sibling save/load, Bilibili/XML URL fetch, font size, and timeline offset.
(function () {
  if (window.__svDanmakuMounted) return;
  window.__svDanmakuMounted = true;

  const sv = window.SVPlayer;
  if (!sv || !sv.root) return;

  const KEY_FONT_SIZE = 'danmaku.fontSize';
  const KEY_OFFSET = 'danmaku.offsetSec';
  const KEY_AREA = 'danmaku.areaRatio';
  const KEY_SIDE = 'danmaku.side';
  const KEY_Y_RATIO = 'danmaku.yRatio';

  const BALL_SIZE = 44;
  const IDLE_HIDE_MS = 2400;
  const TOP_SAFE_PX = 16;
  const BOTTOM_SAFE_PX = 24;

  let fontSize = clamp(Number(sv.storage.get(KEY_FONT_SIZE, 20)), 14, 34, 20);
  let offsetSec = clamp(Number(sv.storage.get(KEY_OFFSET, 0)), -300, 300, 0);
  let areaRatio = clamp(Number(sv.storage.get(KEY_AREA, 1.0)), 0.25, 1.0, 1.0);
  let side = sv.storage.get(KEY_SIDE, 'left') === 'right' ? 'right' : 'left';
  let yRatio = clamp(Number(sv.storage.get(KEY_Y_RATIO, 0.72)), 0.14, 0.84, 0.72);

  function clamp(val, min, max, fallback) {
    if (!Number.isFinite(val)) return fallback;
    return Math.max(min, Math.min(max, val));
  }

  function formatOffset(sec) {
    const rounded = Math.round(sec * 10) / 10;
    if (rounded === 0) return '0.0s';
    return (rounded > 0 ? '+' : '') + rounded.toFixed(1) + 's';
  }

  const canvas = document.createElement('canvas');
  canvas.id = 'sv-danmaku-canvas';
  canvas.style.cssText = [
    'position: fixed',
    'left: 0',
    'top: 0',
    'pointer-events: none',
    'z-index: 9000'
  ].join(';');
  sv.root.appendChild(canvas);

  const ctx = canvas.getContext('2d');
  let viewW = 0;
  let viewH = 0;
  let areaValue = null;
  const areaButtons = new Map();
  let loadToken = 0;
  let orientTimer1 = null;
  let orientTimer2 = null;
  let rafId = null;
  let uiReady = false;

  const FONT_FAMILY = '"Noto Sans CJK SC", "Noto Sans SC", "PingFang SC", "Hiragino Sans GB", "Microsoft YaHei", Roboto, sans-serif';

  function getFontString() {
    return '600 ' + fontSize + 'px ' + FONT_FAMILY;
  }

  function resizeCanvas() {
    const dpr = Math.min(window.devicePixelRatio || 1, 2);
    const nextW = Math.max(window.innerWidth || 0, 320);
    const nextH = Math.max(window.innerHeight || 0, 180);
    viewW = Math.round(nextW);
    viewH = Math.round(nextH);
    canvas.style.width = viewW + 'px';
    canvas.style.height = viewH + 'px';
    canvas.width = Math.max(1, Math.round(viewW * dpr));
    canvas.height = Math.max(1, Math.round(viewH * dpr));
    if (ctx) {
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    }
    if (uiReady) {
      clampActiveLanes();
      updateAreaLabel();
      layoutBall();
      ensureLoop();
    }
  }
  resizeCanvas();
  window.addEventListener('resize', resizeCanvas);
  window.addEventListener('orientationchange', () => {
    if (orientTimer1) clearTimeout(orientTimer1);
    if (orientTimer2) clearTimeout(orientTimer2);
    orientTimer1 = setTimeout(resizeCanvas, 100);
    orientTimer2 = setTimeout(resizeCanvas, 350);
  });

  // Independent monotonic animation clock prevents backward snap jitter and sudden clearing.
  let comments = [];
  let nextIndex = 0;
  let lastRawPosition = 0;
  let lastFrameNow = performance.now();
  let lastLaneCursor = 0;
  const activeScroll = [];
  const activeTop = [];
  const activeBottom = [];

  function getEffectiveTime() {
    return (sv.player.getState().position || 0) + offsetSec;
  }

  function clearActive() {
    activeScroll.length = 0;
    activeTop.length = 0;
    activeBottom.length = 0;
  }

  function resetCursorTo(effectiveTime) {
    clearActive();
    let lo = 0;
    let hi = comments.length;
    while (lo < hi) {
      const mid = (lo + hi) >> 1;
      if (comments[mid].time < effectiveTime - 0.1) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    nextIndex = lo;
    lastRawPosition = sv.player.getState().position || 0;
  }

  function intColorToHex(raw) {
    const n = Number(raw);
    if (!Number.isFinite(n) || n < 0) return '#FFFFFF';
    return '#' + Math.floor(n & 0xFFFFFF).toString(16).padStart(6, '0');
  }

  function isValidHexColor(str) {
    return typeof str === 'string' && /^#(?:[0-9a-fA-F]{3,4}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$/.test(str);
  }

  function parseBilibiliXml(xmlText) {
    const out = [];
    const cleaned = String(xmlText || '').replace(/[\x00-\x08\x0B\x0C\x0E-\x1F]/g, '');
    const doc = new DOMParser().parseFromString(cleaned, 'text/xml');
    if (doc.getElementsByTagName('parsererror').length > 0) {
      return out;
    }
    const nodes = doc.getElementsByTagName('d');
    for (let i = 0; i < nodes.length; i++) {
      const node = nodes[i];
      const text = (node.textContent || '').trim();
      if (!text) continue;
      const p = (node.getAttribute('p') || '').split(',');
      const rawTime = Number(p[0]);
      if (!Number.isFinite(rawTime)) continue;
      const time = Math.max(0, rawTime);
      const type = Number(p[1]) || 1;
      if (type === 7 || type === 8 || type === 9) continue;
      const color = intColorToHex(p[3] || 16777215);
      const mode = type === 5 ? 'top' : (type === 4 ? 'bottom' : 'scroll');
      out.push({ time, mode, color, text });
    }
    return out;
  }

  function parseJsonDanmaku(jsonText) {
    const parsed = JSON.parse(jsonText);
    const list = Array.isArray(parsed)
      ? parsed
      : (parsed && Array.isArray(parsed.comments) ? parsed.comments : []);
    const out = [];
    for (const item of list) {
      if (!item || typeof item !== 'object') continue;
      const text = String(item.text || item.msg || '').trim();
      if (!text) continue;
      const rawTime = item.time !== undefined ? item.time : (item.t !== undefined ? item.t : 0);
      const time = Number(rawTime);
      if (!Number.isFinite(time)) continue;
      const rawMode = String(item.mode || 'scroll').toLowerCase();
      const mode = rawMode === 'top' || rawMode === '5'
        ? 'top'
        : (rawMode === 'bottom' || rawMode === '4' ? 'bottom' : 'scroll');
      const color = typeof item.color === 'number'
        ? intColorToHex(item.color)
        : (isValidHexColor(item.color) ? item.color : '#FFFFFF');
      out.push({ time: Math.max(0, time), mode, color, text });
    }
    return out;
  }

  function isJsonText(text) {
    const t = (text || '').trim();
    return t.startsWith('{') || t.startsWith('[');
  }

  function loadCommentsFromText(text, label) {
    const trimmed = (text || '').trim();
    if (!trimmed) return 0;
    const parsed = isJsonText(trimmed)
      ? parseJsonDanmaku(trimmed)
      : parseBilibiliXml(trimmed);
    if (parsed.length === 0) return 0;
    parsed.sort((a, b) => a.time - b.time);
    comments = parsed;
    resetCursorTo(getEffectiveTime());
    setStatus(label ? label + ' (' + comments.length + ')' : 'Loaded (' + comments.length + ')', '#60A5FA');
    ensureLoop();
    return comments.length;
  }

  async function saveDownloadedDanmakuSibling(rawText, fallbackLabel, count) {
    if (!sv.files || typeof sv.files.saveSibling !== 'function') return;
    const ext = isJsonText(rawText) ? 'json' : 'xml';
    try {
      const res = await sv.files.saveSibling(ext, rawText);
      if (res && res.saved && res.fileName) {
        setStatus('Saved ' + res.fileName + ' (' + count + ')', '#34D399');
      } else {
        setStatus(fallbackLabel + ' (' + count + ')', '#60A5FA');
      }
    } catch (_) {
      setStatus(fallbackLabel + ' (' + count + ')', '#60A5FA');
    }
  }

  // --- Bilibili URL / ID parser & native HTTP fetcher ---
  const BILI_HEADERS = {
    Referer: 'https://www.bilibili.com/',
    Origin: 'https://www.bilibili.com',
    Accept: '*/*'
  };

  function isBiliHostname(host) {
    const h = String(host || '').toLowerCase();
    return h === 'bilibili.com' ||
      h.endsWith('.bilibili.com') ||
      h === 'b23.tv' ||
      h.endsWith('.b23.tv') ||
      h === 'biliplus.com' ||
      h.endsWith('.biliplus.com');
  }

  function parseBiliTarget(raw) {
    const s = String(raw || '').trim();
    if (!s) return null;
    if (/^https?:\/\//i.test(s)) {
      let host = '';
      try {
        host = new URL(s).hostname;
      } catch (_) {
        return null;
      }
      if (!isBiliHostname(host)) return null;
      if (host.toLowerCase() === 'b23.tv' || host.toLowerCase().endsWith('.b23.tv')) {
        return { type: 'shortUrl', url: s };
      }
    }
    const cidExplicit = s.match(/^cid[:=\s]+(\d{4,})$/i);
    if (cidExplicit) {
      return { type: 'cid', cid: cidExplicit[1] };
    }
    const epMatch = s.match(/(?:^|\/bangumi\/play\/|[^a-zA-Z0-9])ep(\d+)(?:[^a-zA-Z0-9]|$)/i);
    if (epMatch) {
      return { type: 'pgc', epid: epMatch[1] };
    }
    const ssMatch = s.match(/(?:^|\/bangumi\/play\/|[^a-zA-Z0-9])ss(\d+)(?:[^a-zA-Z0-9]|$)/i);
    if (ssMatch) {
      return { type: 'pgc', ssid: ssMatch[1] };
    }
    const mdMatch = s.match(/(?:^|\/bangumi\/media\/|[^a-zA-Z0-9])md(\d+)(?:[^a-zA-Z0-9]|$)/i);
    if (mdMatch) {
      return { type: 'md', mdid: mdMatch[1] };
    }
    const bvMatch = s.match(/(?:^|\/video\/|[^a-zA-Z0-9])(BV[0-9A-Za-z]{10})(?:[^a-zA-Z0-9]|$)/i);
    if (bvMatch) {
      const pMatch = s.match(/[?&]p=(\d+)/);
      return { type: 'ugc', bvid: 'BV' + bvMatch[1].slice(2), page: pMatch ? Number(pMatch[1]) : 1 };
    }
    const avMatch = s.match(/(?:^|\/video\/|[^a-zA-Z0-9])av(\d+)(?:[^a-zA-Z0-9]|$)/i);
    if (avMatch) {
      const pMatch = s.match(/[?&]p=(\d+)/);
      return { type: 'ugc', aid: avMatch[1], page: pMatch ? Number(pMatch[1]) : 1 };
    }
    return null;
  }

  async function nativeGet(url, headers) {
    if (sv.http && typeof sv.http.get === 'function') {
      return sv.http.get(url, headers || BILI_HEADERS);
    }
    const res = await fetch(url);
    return { status: res.status, finalUrl: res.url || url, body: await res.text() };
  }

  async function fetchJson(url) {
    const res = await nativeGet(url, BILI_HEADERS);
    if (res.status < 200 || res.status >= 300) {
      throw new Error(res.error || ('HTTP ' + res.status));
    }
    return JSON.parse(res.body);
  }

  async function downloadBiliXmlByCid(cid, epLabel, token) {
    setStatus('Downloading...', '#93C5FD');
    const urls = [
      'https://api.bilibili.com/x/v1/dm/list.so?oid=' + encodeURIComponent(cid),
      'https://comment.bilibili.com/' + encodeURIComponent(cid) + '.xml'
    ];
    let lastErr = null;
    for (const url of urls) {
      try {
        const res = await nativeGet(url, BILI_HEADERS);
        if (token !== loadToken) return 0;
        if (res.status === 200 && res.body && /<d(?:\s+p=|>)/i.test(res.body)) {
          const label = epLabel || ('CID ' + cid);
          const count = loadCommentsFromText(res.body, label);
          if (count > 0) {
            await saveDownloadedDanmakuSibling(res.body, label, count);
            return count;
          }
        }
      } catch (e) {
        lastErr = e;
      }
    }
    throw lastErr || new Error('No danmaku found');
  }

  async function resolveEpisodesForTarget(target) {
    let t = target;
    if (t.type === 'shortUrl') {
      const res = await nativeGet(t.url, BILI_HEADERS);
      const next = parseBiliTarget(res.finalUrl || '');
      if (!next || next.type === 'shortUrl') {
        throw new Error('Cannot resolve short link');
      }
      t = next;
    }

    if (t.type === 'md') {
      const mdJson = await fetchJson(
        'https://api.bilibili.com/pgc/review/user?media_id=' + encodeURIComponent(t.mdid)
      );
      const ssid = mdJson && mdJson.result && mdJson.result.media && mdJson.result.media.season_id;
      if (!ssid) throw new Error('Season ID not found');
      t = { type: 'pgc', ssid: String(ssid) };
    }

    if (t.type === 'cid') {
      return { episodes: [{ cid: String(t.cid), label: 'CID ' + t.cid }], preferredCid: String(t.cid) };
    }

    if (t.type === 'pgc') {
      const query = t.ssid
        ? ('season_id=' + encodeURIComponent(t.ssid))
        : ('ep_id=' + encodeURIComponent(t.epid));
      let result = null;
      try {
        const json = await fetchJson('https://api.bilibili.com/pgc/view/web/season?' + query);
        if (json && json.code === 0 && json.result) result = json.result;
      } catch (_) {}

      if (!result && t.ssid) {
        const bpJson = await fetchJson('https://www.biliplus.com/api/bangumi?season=' + encodeURIComponent(t.ssid));
        if (bpJson && bpJson.code === 0 && bpJson.result) result = bpJson.result;
      }

      if (!result) throw new Error('Failed to fetch episode info');
      const episodes = [];
      const seen = new Set();
      const pushEp = (ep, idx) => {
        const cid = String(ep.cid || ep.danmaku || '');
        if (!cid || seen.has(cid)) return;
        seen.add(cid);
        const num = String(ep.title || ep.index || (idx + 1)).trim();
        const longTitle = String(ep.long_title || ep.index_title || '').trim();
        episodes.push({
          cid,
          epid: String(ep.id || ep.ep_id || ''),
          label: longTitle ? ('EP ' + num + ' - ' + longTitle) : ('EP ' + num)
        });
      };
      if (Array.isArray(result.episodes)) result.episodes.forEach(pushEp);
      if (Array.isArray(result.section)) {
        for (const sec of result.section) {
          if (Array.isArray(sec.episodes)) sec.episodes.forEach(pushEp);
        }
      }
      if (!episodes.length) throw new Error('No episodes found');
      let preferredCid = null;
      if (t.epid) {
        const hit = episodes.find((e) => e.epid === String(t.epid));
        if (hit) preferredCid = hit.cid;
      }
      return { episodes, preferredCid };
    }

    if (t.type === 'ugc') {
      const q = t.bvid
        ? ('bvid=' + encodeURIComponent(t.bvid))
        : ('aid=' + encodeURIComponent(t.aid));
      const json = await fetchJson('https://api.bilibili.com/x/web-interface/view?' + q);
      if (!json || json.code !== 0 || !json.data) {
        throw new Error((json && json.message) || 'Failed to fetch video info');
      }
      const pages = Array.isArray(json.data.pages) ? json.data.pages : [];
      const episodes = pages
        .filter((p) => p && p.cid !== undefined && p.cid !== null && String(p.cid).trim() !== '')
        .map((p, idx) => {
          const part = String(p.part || '').trim();
          const label = pages.length > 1
            ? (part ? ('P' + (p.page || idx + 1) + ' - ' + part) : ('P' + (p.page || idx + 1)))
            : (json.data.title || 'Main');
          return { cid: String(p.cid), label };
        });
      if (!episodes.length) throw new Error('No video pages found');
      const idx = Math.max(0, Math.min(episodes.length - 1, (t.page || 1) - 1));
      return { episodes, preferredCid: episodes[idx].cid };
    }

    throw new Error('Unsupported URL');
  }

  async function handleUrlLoad(rawUrl) {
    const trimmed = String(rawUrl || '').trim();
    if (!trimmed) {
      setStatus('Enter a URL or BV/ep/ss ID', '#FBBF24');
      return;
    }

    const token = ++loadToken;
    const biliTarget = parseBiliTarget(trimmed);
    if (!biliTarget) {
      setStatus('Fetching URL...', '#93C5FD');
      try {
        const res = await nativeGet(trimmed, {});
        if (token !== loadToken) return;
        if (res.status < 200 || res.status >= 300) {
          throw new Error(res.error || ('HTTP ' + res.status));
        }
        const count = loadCommentsFromText(res.body, 'URL');
        if (!count) throw new Error('No comments found');
        renderEpisodes([]);
        await saveDownloadedDanmakuSibling(res.body, 'URL', count);
      } catch (e) {
        if (token !== loadToken) return;
        setStatus('Load failed: ' + (e.message || 'error'), '#FCA5A5');
      }
      return;
    }

    setStatus('Resolving Bilibili...', '#93C5FD');
    try {
      const { episodes, preferredCid } = await resolveEpisodesForTarget(biliTarget);
      if (token !== loadToken) return;
      renderEpisodes(episodes.length > 1 ? episodes : []);
      if (episodes.length === 1 || preferredCid) {
        const targetEp = episodes.find((e) => e.cid === preferredCid) || episodes[0];
        await downloadBiliXmlByCid(targetEp.cid, targetEp.label, token);
      } else {
        setStatus('Select episode (' + episodes.length + ')', '#93C5FD');
      }
    } catch (e) {
      if (token !== loadToken) return;
      setStatus('Failed: ' + (e.message || 'error'), '#FCA5A5');
    }
  }

  // --- Canvas renderer using smooth local dt clock ---
  function getLineHeight() {
    return Math.round(fontSize * 1.48);
  }

  function getMaxLanes() {
    const fullUsable = Math.max(60, viewH - TOP_SAFE_PX - BOTTOM_SAFE_PX);
    const areaHeight = Math.max(getLineHeight(), Math.floor(fullUsable * areaRatio));
    return Math.max(1, Math.floor(areaHeight / getLineHeight()));
  }

  function measureTextWidth(text) {
    if (!ctx) return text.length * fontSize;
    ctx.font = getFontString();
    return ctx.measureText(text).width;
  }

  function clampActiveLanes() {
    const maxLanes = getMaxLanes();
    const maxPinnedLanes = Math.max(1, Math.floor(maxLanes * 0.45));
    for (let i = activeScroll.length - 1; i >= 0; i--) {
      if (activeScroll[i].lane >= maxLanes) activeScroll.splice(i, 1);
    }
    for (let i = activeTop.length - 1; i >= 0; i--) {
      if (activeTop[i].lane >= maxPinnedLanes) activeTop.splice(i, 1);
    }
    for (let i = activeBottom.length - 1; i >= 0; i--) {
      if (activeBottom[i].lane >= maxPinnedLanes) activeBottom.splice(i, 1);
    }
  }

  function remeasureActiveComments() {
    if (!ctx) return;
    ctx.font = getFontString();
    for (const c of activeScroll) c.width = ctx.measureText(c.text).width;
    for (const c of activeTop) c.width = ctx.measureText(c.text).width;
    for (const c of activeBottom) c.width = ctx.measureText(c.text).width;
    clampActiveLanes();
  }

  function ensureLoop() {
    if (rafId !== null || !ctx || comments.length === 0) return;
    lastFrameNow = performance.now();
    rafId = requestAnimationFrame(renderFrame);
  }

  function spawnComment(comment) {
    const textW = measureTextWidth(comment.text);
    const maxLanes = getMaxLanes();

    if (comment.mode === 'top' || comment.mode === 'bottom') {
      const list = comment.mode === 'top' ? activeTop : activeBottom;
      const maxPinnedLanes = Math.max(1, Math.floor(maxLanes * 0.45));
      const used = new Set(list.map((c) => c.lane));
      let lane = 0;
      while (lane < maxPinnedLanes && used.has(lane)) lane++;
      if (lane >= maxPinnedLanes) return;
      list.push({
        text: comment.text,
        color: comment.color,
        width: textW,
        lane,
        remaining: 4.0
      });
      return;
    }

    const minGap = Math.max(36, Math.round(fontSize * 1.8));
    const duration = Math.max(6.5, Math.min(10.5, viewW / 95));
    const speed = (viewW + textW) / duration;
    let chosenLane = -1;

    for (let offset = 0; offset < maxLanes; offset++) {
      const lane = (lastLaneCursor + offset) % maxLanes;
      let ok = true;
      for (const existing of activeScroll) {
        if (existing.lane !== lane) continue;
        const existingRight = existing.x + existing.width;
        if (existingRight + minGap > viewW) {
          ok = false;
          break;
        }
        const remaining = (existing.x + existing.width) / existing.speed;
        if (speed > existing.speed) {
          const catchupTime = (viewW - (existingRight + minGap)) / (speed - existing.speed);
          if (catchupTime < remaining) {
            ok = false;
            break;
          }
        }
      }
      if (ok) {
        chosenLane = lane;
        lastLaneCursor = (lane + 1) % maxLanes;
        break;
      }
    }

    if (chosenLane < 0) return;

    activeScroll.push({
      text: comment.text,
      color: comment.color,
      width: textW,
      speed,
      lane: chosenLane,
      x: viewW
    });
  }

  function renderFrame(now) {
    rafId = null;
    if (!ctx) return;

    const dt = clamp((now - lastFrameNow) / 1000, 0, 0.05, 0.016);
    lastFrameNow = now;

    const s = sv.player.getState();
    const rawPos = s.position || 0;
    const rate = s.playing ? clamp(Number(s.rate) || 1.0, 0.25, 8.0, 1.0) : 0;

    // Only reset/clear active comments on genuine user seeks (large jumps).
    const posDiff = rawPos - lastRawPosition;
    if (Math.abs(posDiff) > 2.2 || posDiff < -1.5) {
      resetCursorTo(rawPos + offsetSec);
    } else {
      lastRawPosition = rawPos;
    }

    const effectiveTime = rawPos + offsetSec;
    let spawnedThisFrame = 0;
    while (nextIndex < comments.length && comments[nextIndex].time <= effectiveTime) {
      const c = comments[nextIndex];
      if (effectiveTime - c.time <= 0.4) {
        if (spawnedThisFrame >= 8) break;
        spawnComment(c);
        spawnedThisFrame++;
      }
      nextIndex++;
    }

    ctx.clearRect(0, 0, viewW, viewH);

    const hasActive = activeScroll.length > 0 || activeTop.length > 0 || activeBottom.length > 0;
    if (!hasActive) {
      if (s.playing && nextIndex < comments.length) {
        rafId = requestAnimationFrame(renderFrame);
      }
      return;
    }

    const lineH = getLineHeight();
    const fullUsable = Math.max(60, viewH - TOP_SAFE_PX - BOTTOM_SAFE_PX);
    const areaHeight = Math.max(lineH, Math.floor(fullUsable * areaRatio));
    const areaBottomY = TOP_SAFE_PX + areaHeight;
    ctx.save();
    ctx.globalAlpha = 0.9;
    ctx.font = getFontString();
    ctx.textBaseline = 'top';
    ctx.lineJoin = 'round';
    ctx.miterLimit = 2;
    ctx.strokeStyle = 'rgba(0, 0, 0, 0.78)';
    ctx.lineWidth = Math.max(1.8, fontSize * 0.12);

    // Advance scroll positions monotonically by dt (never snaps backward on sync!).
    const stepTime = dt * rate;
    for (let i = activeScroll.length - 1; i >= 0; i--) {
      const c = activeScroll[i];
      c.x -= c.speed * stepTime;
      if (c.x + c.width < -20) {
        activeScroll.splice(i, 1);
        continue;
      }
      const y = TOP_SAFE_PX + c.lane * lineH;
      ctx.fillStyle = c.color;
      ctx.strokeText(c.text, c.x, y);
      ctx.fillText(c.text, c.x, y);
    }

    for (let i = activeTop.length - 1; i >= 0; i--) {
      const c = activeTop[i];
      c.remaining -= stepTime;
      if (c.remaining <= 0) {
        activeTop.splice(i, 1);
        continue;
      }
      const x = (viewW - c.width) / 2;
      const y = TOP_SAFE_PX + c.lane * lineH;
      ctx.fillStyle = c.color;
      ctx.strokeText(c.text, x, y);
      ctx.fillText(c.text, x, y);
    }

    for (let i = activeBottom.length - 1; i >= 0; i--) {
      const c = activeBottom[i];
      c.remaining -= stepTime;
      if (c.remaining <= 0) {
        activeBottom.splice(i, 1);
        continue;
      }
      const x = (viewW - c.width) / 2;
      const y = Math.min(viewH - BOTTOM_SAFE_PX, areaBottomY) - (c.lane + 1) * lineH;
      ctx.fillStyle = c.color;
      ctx.strokeText(c.text, x, y);
      ctx.fillText(c.text, x, y);
    }

    ctx.restore();

    if (s.playing && (nextIndex < comments.length || activeScroll.length > 0 || activeTop.length > 0 || activeBottom.length > 0)) {
      rafId = requestAnimationFrame(renderFrame);
    }
  }

  // --- Draggable 70%-edge-hiding DM ball + frosted glass panel ---
  const toggleBtn = document.createElement('button');
  toggleBtn.type = 'button';
  toggleBtn.id = 'sv-danmaku-toggle';
  toggleBtn.textContent = 'DM';
  toggleBtn.style.cssText = [
    'position: fixed',
    'width: ' + BALL_SIZE + 'px',
    'height: ' + BALL_SIZE + 'px',
    'border-radius: 50%',
    'border: 1.5px solid rgba(30, 144, 255, 0.85)',
    'background: linear-gradient(145deg, rgba(15, 23, 42, 0.92), rgba(30, 41, 59, 0.88))',
    'backdrop-filter: blur(10px)',
    '-webkit-backdrop-filter: blur(10px)',
    'color: #f8fafc',
    'font-size: 11px',
    'font-weight: 800',
    'letter-spacing: 0.04em',
    'box-shadow: 0 6px 18px rgba(0, 0, 0, 0.45), 0 0 0 1px rgba(255,255,255,0.06) inset',
    'pointer-events: auto',
    'touch-action: none',
    'z-index: 9996',
    'transition: left 180ms ease, top 180ms ease, opacity 220ms ease, transform 220ms ease'
  ].join(';');

  const panel = document.createElement('div');
  panel.id = 'sv-danmaku-panel';
  panel.style.cssText = [
    'position: fixed',
    'width: 296px',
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
    'font-size: 12px',
    'box-shadow: 0 14px 34px rgba(0, 0, 0, 0.52), 0 1px 0 rgba(255,255,255,0.08) inset',
    'pointer-events: auto',
    'touch-action: manipulation',
    'display: none',
    'z-index: 10001'
  ].join(';');

  function stopBubble(ev) {
    ev.stopPropagation();
  }
  ['click', 'pointerdown', 'pointerup', 'touchstart', 'touchend'].forEach((name) => {
    panel.addEventListener(name, stopBubble, { passive: true });
  });

  // Header
  const header = document.createElement('div');
  header.style.cssText = 'display:flex;align-items:center;justify-content:space-between;margin-bottom:10px;gap:8px;';
  const statusEl = document.createElement('span');
  statusEl.style.cssText = 'font-size:12px;font-weight:700;color:#60A5FA;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;flex:1;';
  statusEl.textContent = 'Danmaku (0)';

  function setStatus(text, color) {
    statusEl.textContent = text;
    statusEl.style.color = color || '#60A5FA';
  }

  const loadBtn = document.createElement('button');
  loadBtn.type = 'button';
  loadBtn.textContent = 'Local File';
  loadBtn.style.cssText = 'border:none;border-radius:999px;padding:6px 12px;background:#1E90FF;color:#fff;font-size:11px;font-weight:700;box-shadow:0 2px 8px rgba(30,144,255,0.35);pointer-events:auto;flex-shrink:0;';
  loadBtn.addEventListener('click', async (ev) => {
    ev.preventDefault();
    ev.stopPropagation();
    if (!sv.files || typeof sv.files.pickTextFile !== 'function') {
      setStatus('File picker unavailable', '#FCA5A5');
      return;
    }
    try {
      const picked = await sv.files.pickTextFile();
      if (!picked || !picked.content) return;
      loadToken++;
      const count = loadCommentsFromText(picked.content, picked.fileName || 'Local');
      if (!count) setStatus('No comments in file', '#FBBF24');
    } catch (e) {
      setStatus('Open failed: ' + (e.message || 'error'), '#FCA5A5');
    }
  });
  const closePanelBtn = document.createElement('button');
  closePanelBtn.type = 'button';
  closePanelBtn.textContent = 'x';
  closePanelBtn.style.cssText = 'border:none;width:24px;height:24px;border-radius:50%;background:rgba(255,255,255,0.14);color:#f8fafc;font-size:12px;font-weight:700;pointer-events:auto;flex-shrink:0;';
  closePanelBtn.addEventListener('click', (ev) => {
    ev.preventDefault();
    ev.stopPropagation();
    setPanelOpen(false);
  });
  header.appendChild(statusEl);
  header.appendChild(loadBtn);
  header.appendChild(closePanelBtn);

  // URL Loader row
  const urlRow = document.createElement('div');
  urlRow.style.cssText = 'display:flex;gap:6px;margin-bottom:10px;';
  const urlInput = document.createElement('input');
  urlInput.type = 'text';
  urlInput.placeholder = 'Bilibili URL / BV / ep / ss / XML URL';
  urlInput.style.cssText = [
    'flex: 1',
    'min-width: 0',
    'border: 1px solid rgba(255, 255, 255, 0.16)',
    'border-radius: 10px',
    'padding: 7px 10px',
    'background: rgba(30, 41, 59, 0.85)',
    'color: #f8fafc',
    'font-size: 11px',
    'outline: none',
    'user-select: text',
    '-webkit-user-select: text',
    'pointer-events: auto'
  ].join(';');
  urlInput.addEventListener('keydown', (ev) => {
    ev.stopPropagation();
    if (ev.key === 'Enter') {
      ev.preventDefault();
      handleUrlLoad(urlInput.value);
    }
  });

  const fetchBtn = document.createElement('button');
  fetchBtn.type = 'button';
  fetchBtn.textContent = 'Load';
  fetchBtn.style.cssText = 'border:1px solid rgba(30,144,255,0.6);border-radius:10px;padding:7px 12px;background:rgba(30,144,255,0.2);color:#93C5FD;font-size:11px;font-weight:700;pointer-events:auto;flex-shrink:0;';
  fetchBtn.addEventListener('click', (ev) => {
    ev.preventDefault();
    ev.stopPropagation();
    handleUrlLoad(urlInput.value);
  });
  urlRow.appendChild(urlInput);
  urlRow.appendChild(fetchBtn);

  // Scrollable episode selector
  const epBox = document.createElement('div');
  epBox.style.cssText = 'display:none;max-height:110px;overflow-y:auto;margin-bottom:10px;padding:4px;border-radius:10px;background:rgba(30,41,59,0.55);border:1px solid rgba(255,255,255,0.08);';

  function renderEpisodes(episodes) {
    epBox.innerHTML = '';
    if (!episodes || !episodes.length) {
      epBox.style.display = 'none';
      return;
    }
    epBox.style.display = 'block';
    for (const ep of episodes) {
      const b = document.createElement('button');
      b.type = 'button';
      b.textContent = ep.label;
      b.style.cssText = 'display:block;width:100%;text-align:left;border:none;border-radius:8px;padding:6px 8px;margin-bottom:2px;background:transparent;color:#e2e8f0;font-size:11px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;pointer-events:auto;';
      b.addEventListener('click', async (ev) => {
        ev.preventDefault();
        ev.stopPropagation();
        const token = ++loadToken;
        try {
          await downloadBiliXmlByCid(ep.cid, ep.label, token);
        } catch (e) {
          if (token !== loadToken) return;
          setStatus('EP failed: ' + (e.message || 'error'), '#FCA5A5');
        }
      });
      epBox.appendChild(b);
    }
    layoutBall();
  }

  const divider = document.createElement('div');
  divider.style.cssText = 'height:1px;background:rgba(255,255,255,0.1);margin:8px 0 10px 0;';

  // Display Area selector (25% / 50% / 75% / 100%)
  const areaRow = document.createElement('div');
  areaRow.style.cssText = 'margin-bottom:10px;';
  const areaTop = document.createElement('div');
  areaTop.style.cssText = 'display:flex;justify-content:space-between;font-size:11px;color:#cbd5e1;margin-bottom:6px;';
  const areaTitle = document.createElement('span');
  areaTitle.textContent = 'Display Area';
  const areaValueEl = document.createElement('span');
  areaValueEl.style.cssText = 'font-variant-numeric:tabular-nums;font-weight:700;color:#60A5FA;';
  areaValue = areaValueEl;
  areaTop.appendChild(areaTitle);
  areaTop.appendChild(areaValueEl);

  const areaGrid = document.createElement('div');
  areaGrid.style.cssText = 'display:flex;gap:6px;';

  function updateAreaLabel() {
    if (!areaValue) return;
    areaValue.textContent = Math.round(areaRatio * 100) + '% (' + getMaxLanes() + ' rows)';
    for (const [ratio, btn] of areaButtons.entries()) {
      const active = Math.abs(areaRatio - ratio) < 0.01;
      btn.style.background = active ? '#1E90FF' : 'rgba(255,255,255,0.1)';
      btn.style.color = active ? '#ffffff' : '#e2e8f0';
    }
  }

  for (const ratio of [0.25, 0.5, 0.75, 1.0]) {
    const b = document.createElement('button');
    b.type = 'button';
    b.textContent = Math.round(ratio * 100) + '%';
    b.style.cssText = 'flex:1;border:1px solid rgba(255,255,255,0.08);border-radius:999px;padding:5px 4px;font-size:11px;font-weight:600;pointer-events:auto;';
    b.addEventListener('click', (ev) => {
      ev.preventDefault();
      ev.stopPropagation();
      areaRatio = ratio;
      sv.storage.set(KEY_AREA, ratio);
      clampActiveLanes();
      updateAreaLabel();
      ensureLoop();
    });
    areaButtons.set(ratio, b);
    areaGrid.appendChild(b);
  }
  areaRow.appendChild(areaTop);
  areaRow.appendChild(areaGrid);

  // Font size slider
  const fontRow = document.createElement('div');
  fontRow.style.cssText = 'margin-bottom:10px;';
  const fontTop = document.createElement('div');
  fontTop.style.cssText = 'display:flex;justify-content:space-between;font-size:11px;color:#cbd5e1;margin-bottom:4px;';
  const fontLabel = document.createElement('span');
  fontLabel.textContent = 'Font Size';
  const fontValue = document.createElement('span');
  fontValue.style.cssText = 'font-variant-numeric:tabular-nums;font-weight:700;color:#60A5FA;';
  fontValue.textContent = fontSize + 'px';
  fontTop.appendChild(fontLabel);
  fontTop.appendChild(fontValue);

  const fontSlider = document.createElement('input');
  fontSlider.type = 'range';
  fontSlider.min = '14';
  fontSlider.max = '34';
  fontSlider.step = '1';
  fontSlider.value = String(fontSize);
  fontSlider.style.cssText = 'width:100%;accent-color:#1E90FF;pointer-events:auto;';
  fontSlider.addEventListener('input', (ev) => {
    ev.stopPropagation();
    fontSize = Number(fontSlider.value);
    fontValue.textContent = fontSize + 'px';
    sv.storage.set(KEY_FONT_SIZE, fontSize);
    remeasureActiveComments();
    updateAreaLabel();
    ensureLoop();
  });
  fontRow.appendChild(fontTop);
  fontRow.appendChild(fontSlider);

  // Timeline offset (+/- seconds)
  const offsetRow = document.createElement('div');
  const offsetTop = document.createElement('div');
  offsetTop.style.cssText = 'display:flex;justify-content:space-between;font-size:11px;color:#cbd5e1;margin-bottom:6px;';
  const offsetLabel = document.createElement('span');
  offsetLabel.textContent = 'Timeline Offset';
  const offsetValue = document.createElement('span');
  offsetValue.style.cssText = 'font-variant-numeric:tabular-nums;font-weight:700;color:#60A5FA;';
  offsetValue.textContent = formatOffset(offsetSec);
  offsetTop.appendChild(offsetLabel);
  offsetTop.appendChild(offsetValue);

  const stepGrid = document.createElement('div');
  stepGrid.style.cssText = 'display:flex;flex-wrap:wrap;gap:6px;';

  function shiftOffset(delta, isReset) {
    offsetSec = isReset ? 0 : clamp(Math.round((offsetSec + delta) * 10) / 10, -300, 300, 0);
    sv.storage.set(KEY_OFFSET, offsetSec);
    offsetValue.textContent = formatOffset(offsetSec);
    resetCursorTo(getEffectiveTime());
    ensureLoop();
  }

  const steps = [
    { label: '-5s', delta: -5 },
    { label: '-1s', delta: -1 },
    { label: '-0.5s', delta: -0.5 },
    { label: '0s', delta: 0, reset: true },
    { label: '+0.5s', delta: 0.5 },
    { label: '+1s', delta: 1 },
    { label: '+5s', delta: 5 }
  ];

  for (const item of steps) {
    const b = document.createElement('button');
    b.type = 'button';
    b.textContent = item.label;
    b.style.cssText = 'flex:1;min-width:44px;border:1px solid rgba(255,255,255,0.08);border-radius:999px;padding:6px 4px;background:rgba(255,255,255,0.1);color:#f8fafc;font-size:11px;font-weight:600;font-variant-numeric:tabular-nums;pointer-events:auto;';
    b.addEventListener('click', (ev) => {
      ev.preventDefault();
      ev.stopPropagation();
      shiftOffset(item.delta, Boolean(item.reset));
    });
    stepGrid.appendChild(b);
  }
  offsetRow.appendChild(offsetTop);
  offsetRow.appendChild(stepGrid);

  panel.appendChild(header);
  panel.appendChild(urlRow);
  panel.appendChild(epBox);
  panel.appendChild(divider);
  panel.appendChild(areaRow);
  panel.appendChild(fontRow);
  panel.appendChild(offsetRow);

  let panelOpen = false;
  let tucked = false;
  let hideTimer = null;
  let dragging = false;
  let moved = false;
  let activeTouchId = null;
  let dragStartX = 0;
  let dragStartY = 0;
  let ballStartLeft = 0;
  let ballStartTop = 0;

  function layoutBall() {
    const w = viewW || window.innerWidth || 360;
    const h = viewH || window.innerHeight || 640;
    const top = Math.max(52, Math.min(h - BALL_SIZE - 24, Math.round(h * yRatio - BALL_SIZE / 2)));
    const isTucked = tucked && !panelOpen && !dragging;
    const edgeMargin = isTucked ? 0 : 8;
    const left = side === 'left' ? edgeMargin : w - BALL_SIZE - edgeMargin;
    toggleBtn.style.top = top + 'px';
    toggleBtn.style.left = left + 'px';
    if (isTucked) {
      const shift = side === 'left' ? -(BALL_SIZE * 0.7) : (BALL_SIZE * 0.7);
      toggleBtn.style.transform = 'translateX(' + shift + 'px)';
      toggleBtn.style.opacity = '0.52';
    } else {
      toggleBtn.style.transform = 'translateX(0px)';
      toggleBtn.style.opacity = '1';
    }

    if (panelOpen) {
      const panelW = Math.min(296, w - 24);
      const panelH = Math.min(panel.offsetHeight || 280, h - 70);
      const panelLeft = side === 'left'
        ? Math.min(w - panelW - 12, left + BALL_SIZE + 8)
        : Math.max(12, left - panelW - 8);
      const panelTop = Math.max(52, Math.min(h - panelH - 12, top - 60));
      panel.style.left = panelLeft + 'px';
      panel.style.top = panelTop + 'px';
    }
  }

  function scheduleHide() {
    if (hideTimer) clearTimeout(hideTimer);
    if (panelOpen || dragging) return;
    hideTimer = setTimeout(() => {
      tucked = true;
      layoutBall();
    }, IDLE_HIDE_MS);
  }

  function dismissSelf() {
    if (!panelOpen) return false;
    setPanelOpen(false);
    return true;
  }

  function setPanelOpen(next) {
    if (next && sv.ui && typeof sv.ui.dismissPanels === 'function') {
      sv.ui.dismissPanels(dismissSelf);
    }
    panelOpen = next;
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

  toggleBtn.addEventListener('touchstart', function (ev) {
    ev.stopPropagation();
    if (ev.touches.length !== 1) return;
    const t = ev.touches[0];
    dragging = true;
    moved = false;
    activeTouchId = t.identifier;
    tucked = false;
    if (hideTimer) clearTimeout(hideTimer);
    toggleBtn.style.transition = 'none';
    dragStartX = t.clientX;
    dragStartY = t.clientY;
    ballStartLeft = parseFloat(toggleBtn.style.left) || 0;
    ballStartTop = parseFloat(toggleBtn.style.top) || 0;
    layoutBall();
  }, { passive: true });

  toggleBtn.addEventListener('touchmove', function (ev) {
    ev.stopPropagation();
    if (!dragging) return;
    const t = findTouch(ev.touches, activeTouchId);
    if (!t) return;
    ev.preventDefault();
    const dx = t.clientX - dragStartX;
    const dy = t.clientY - dragStartY;
    if (Math.abs(dx) > 6 || Math.abs(dy) > 6) {
      moved = true;
      if (panelOpen) setPanelOpen(false);
    }
    const w = viewW || window.innerWidth || 360;
    const h = viewH || window.innerHeight || 640;
    const nextLeft = Math.max(0, Math.min(w - BALL_SIZE, ballStartLeft + dx));
    const nextTop = Math.max(52, Math.min(h - BALL_SIZE - 16, ballStartTop + dy));
    toggleBtn.style.left = nextLeft + 'px';
    toggleBtn.style.top = nextTop + 'px';
    toggleBtn.style.transform = 'translateX(0px)';
    toggleBtn.style.opacity = '1';
  }, { passive: false });

  function cancelDrag() {
    if (!dragging) return;
    dragging = false;
    activeTouchId = null;
    toggleBtn.style.transition = 'left 180ms ease, top 180ms ease, opacity 220ms ease, transform 220ms ease';
    layoutBall();
    scheduleHide();
  }

  toggleBtn.addEventListener('touchend', function (ev) {
    ev.stopPropagation();
    if (!dragging) return;
    if (!findTouch(ev.changedTouches, activeTouchId)) return;
    dragging = false;
    activeTouchId = null;
    toggleBtn.style.transition = 'left 180ms ease, top 180ms ease, opacity 220ms ease, transform 220ms ease';

    if (!moved) {
      setPanelOpen(!panelOpen);
      return;
    }

    const w = viewW || window.innerWidth || 360;
    const h = viewH || window.innerHeight || 640;
    const curLeft = parseFloat(toggleBtn.style.left) || 0;
    const curTop = parseFloat(toggleBtn.style.top) || 0;
    side = (curLeft + BALL_SIZE / 2) < w / 2 ? 'left' : 'right';
    yRatio = Math.max(0.14, Math.min(0.84, (curTop + BALL_SIZE / 2) / Math.max(h, 1)));
    sv.storage.set(KEY_SIDE, side);
    sv.storage.set(KEY_Y_RATIO, yRatio);
    layoutBall();
    scheduleHide();
  }, { passive: true });

  toggleBtn.addEventListener('touchcancel', cancelDrag, { passive: true });

  if (sv.ui && typeof sv.ui.registerPanelDismiss === 'function') {
    sv.ui.registerPanelDismiss(dismissSelf);
  } else if (sv.tapCatcher) {
    sv.tapCatcher.addEventListener('touchstart', () => {
      if (panelOpen) setPanelOpen(false);
    }, { passive: true });
  }

  async function tryAutoLoadSibling() {
    if (!sv.files || typeof sv.files.readSibling !== 'function') return;
    const token = ++loadToken;
    try {
      const sibling = await sv.files.readSibling(['xml', 'json']);
      if (token !== loadToken) return;
      if (sibling && sibling.content) {
        loadCommentsFromText(sibling.content, sibling.fileName || 'Auto');
      }
    } catch (_) {}
  }

  sv.events.on('play', ensureLoop);
  sv.events.on('statechange', ensureLoop);

  sv.root.appendChild(toggleBtn);
  sv.root.appendChild(panel);
  uiReady = true;
  updateAreaLabel();
  layoutBall();
  scheduleHide();
  tryAutoLoadSibling();
})();
