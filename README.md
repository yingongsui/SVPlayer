# SVPlayer

[English](#english) | [日本語](#日本語) | [中文](#中文)

---

## English

**SVPlayer** is an extensible Android video player that pairs **native `libmpv` + FFmpeg decoding** with a **transparent WebView JavaScript extension layer**.

Native code handles multi-format playback, hardware/software decoding, audio/subtitle tracks, and local media management — while **browser-side JavaScript scripts** let you build new overlays, controls, and features (speed controls, status bars, touch gestures, danmaku, or your own ideas) without recompiling the app.

### Main Features

- **Multi-format playback** (`libmpv` + FFmpeg, Android `arm64-v8a`) with live hardware/software decoding status and mode switching (`auto-safe`, `mediacodec`, `mediacodec-copy`, `no`).
- **Inline & fullscreen player** with automatic resume, audio track selection, same-folder subtitle auto-matching, and external subtitle loading (`ASS`, `SSA`, `SRT`, `VTT`).
- **Local media library** scanning internal storage and SD cards, with **All Files / Folders**, **List / Grid**, **Sort**, search, breadcrumbs, custom video extensions, thumbnails, and rename/details/delete actions.
- **Script-first extensibility**: Install, toggle, edit, export, delete, and restore standalone JS scripts directly inside the app (**Settings → JS Scripts** or the player top-bar **JS** button).

### Included Scripts

| Script | What it does |
| :--- | :--- |
| `Speed Ball (0.25x-8x)` | Edge-docked auto-hiding floating ball for playback speed with persistent memory. |
| `Top Status Bar` | Shows progress/duration and clock/battery at the top in fullscreen. |
| `Touch Gestures` | Swipe to seek / adjust brightness & volume, double-tap `±10s`, center double-tap fullscreen or play/pause, long-press fast-forward, single-tap controls. |
| `Danmaku Overlay` | Canvas danmaku with local file picker, sibling auto-load/save, Bilibili/direct XML & JSON URL loading, display area, font size, and timeline offset. |

### Writing User Scripts

If you have written **Tampermonkey / browser userscripts**, the workflow will feel immediately familiar:

- Write standard browser-side JavaScript (DOM, CSS, Canvas, `requestAnimationFrame`, `fetch`, WebSocket), wrapped in an IIFE `(function () { ... })()`.
- Do **not** look for a `<video>` element — the video is rendered natively underneath the transparent WebView.
- Talk to the native player through **`window.SVPlayer`**.
- Mount your UI into `window.SVPlayer.root` (which has `pointer-events: none`), and set `pointer-events: auto` only on interactive buttons/panels so empty space still passes through to video gestures.

#### Optional Metadata Header

When creating, importing, editing, or installing a script from a URL, SVPlayer reads optional Tampermonkey-style comments at the top of the file:

```javascript
// @name My Script
// @version 1.0.0
// @description Short description shown in Settings.
```

#### Adding a Script to the App

Open **Settings → JS Scripts → `+ Add`**:
1. **New Script** — start from a blank template and edit in-app.
2. **Import Local `.js` File** — pick a `.js` file from device storage.
3. **Install from URL** — fetch directly from an `http://` or `https://` URL.

#### `window.SVPlayer` API Reference

| Namespace | Members |
| :--- | :--- |
| `SVPlayer.root` | Overlay root container (`pointer-events: none`) |
| `SVPlayer.tapCatcher` | Background touch layer |
| `SVPlayer.player` | `play()`, `pause()`, `togglePlay()`, `seek(seconds)`, `setSpeed(0.25..8.0)`, `getState()` |
| `SVPlayer.device` | `getVolume()`, `setVolume(0..1)`, `getBrightness()`, `setBrightness(0.01..1)`, `getBattery()`, `refresh()` |
| `SVPlayer.storage` | `get(key, defaultValue)`, `set(key, value)` (persistent key-value storage) |
| `SVPlayer.ui` | `toggleControls()`, `toggleFullscreen()`, `registerPanelDismiss(fn)`, `dismissPanels(exceptFn)` |
| `SVPlayer.files` | `pickTextFile()`, `readSibling(extensions)`, `saveSibling(extension, content)` (text/subtitle/danmaku extensions: `xml`, `json`, `ass`, `ssa`, `srt`, `vtt`, `lrc`) |
| `SVPlayer.http` | `get(url, headers)` (CORS-free native GET returning `{ status, finalUrl, body, error }`) |
| `SVPlayer.events` | `on(event, cb)` (returns unsubscribe fn), `off(event, cb)` |
| `SVPlayer.utils` | `formatTime(seconds)` |

**Events**: `statechange`, `play`, `pause`, `ratechange`, `hwdecchange`, `volumechange`, `brightnesschange`.

**State fields** (`SVPlayer.player.getState()`):
`position`, `duration`, `rate`, `playing`, `hwdecCurrent`, `videoCodec`, `audioCodec`, `title`, `volume`, `brightness`, `batteryLevel`, `batteryCharging`, `controlsVisible`, `isFullscreen`, `isPortrait`.

#### Example 1: Minimal Floating Toggle Button

```javascript
// @name Quick Speed Toggle
// @version 1.0.0
// @description Toggle between 1.0x and 1.5x with a floating button.
(function () {
  if (window.__quickSpeedMounted) return;
  window.__quickSpeedMounted = true;

  const sv = window.SVPlayer;
  if (!sv || !sv.root) return;

  const btn = document.createElement('button');
  btn.type = 'button';
  btn.style.cssText = [
    'position: fixed',
    'bottom: 84px',
    'right: 16px',
    'padding: 8px 14px',
    'border: none',
    'border-radius: 999px',
    'background: #1E90FF',
    'color: #fff',
    'font-weight: 700',
    'pointer-events: auto'
  ].join(';');

  let fast = Boolean(sv.storage.get('quickSpeed.fast', false));
  const render = () => { btn.textContent = fast ? '1.5x' : '1.0x'; };
  render();

  btn.addEventListener('click', (ev) => {
    ev.stopPropagation();
    fast = !fast;
    sv.player.setSpeed(fast ? 1.5 : 1.0);
    sv.storage.set('quickSpeed.fast', fast);
    render();
  });

  sv.root.appendChild(btn);
})();
```

#### Example 2: Fullscreen-Only Info Pill Reacting to Events

```javascript
// @name Codec Badge
// @version 1.0.0
// @description Show active decoder and codec in fullscreen only.
(function () {
  if (window.__codecBadgeMounted) return;
  window.__codecBadgeMounted = true;

  const sv = window.SVPlayer;
  if (!sv || !sv.root) return;

  const badge = document.createElement('div');
  badge.style.cssText = [
    'position: fixed',
    'bottom: 16px',
    'left: calc(env(safe-area-inset-left, 0px) + 16px)',
    'padding: 4px 10px',
    'border-radius: 999px',
    'background: rgba(15, 23, 42, 0.72)',
    'color: #f8fafc',
    'font-size: 11px',
    'pointer-events: none',
    'display: none'
  ].join(';');

  function update(s) {
    if (!s.isFullscreen) {
      badge.style.display = 'none';
      return;
    }
    badge.style.display = 'block';
    const mode = s.hwdecCurrent && s.hwdecCurrent !== 'no' ? 'HW' : 'SW';
    badge.textContent = `${mode} · ${s.videoCodec || 'video'}`;
  }

  sv.events.on('statechange', update);
  update(sv.player.getState());
  sv.root.appendChild(badge);
})();
```

#### Best Practices for Scripts

- Always add a mount guard (e.g. `if (window.__myScriptMounted) return;`).
- Call `ev.stopPropagation()` on interactive controls so taps don't trigger background gestures.
- If your script opens a floating panel, register it via `sv.ui.registerPanelDismiss(() => { ... })` so tapping the video closes the panel cleanly instead of toggling controls.
- Use `sv.http.get()` instead of `fetch()` when you need to bypass browser CORS restrictions.
- Use `sv.files.pickTextFile()` instead of `<input type="file">`, and `sv.files.readSibling()` / `saveSibling()` for sidecar files next to the video.
- Use `s.isFullscreen` / `s.isPortrait` and `env(safe-area-inset-*)` to adapt cleanly to inline vs. landscape fullscreen layouts.

### Build (Android `arm64-v8a`)

```bash
flutter build apk --release --target-platform android-arm64 --split-per-abi
```

Output: `build/app/outputs/flutter-apk/app-arm64-v8a-release.apk`

*(If you provide your own `android/key.properties`, release builds sign with it automatically; otherwise they fall back to the debug key.)*

---

## 日本語

**SVPlayer** は、**ネイティブ `libmpv` + FFmpeg デコード** と **透過 WebView の JavaScript 拡張レイヤー** を組み合わせた、拡張性重視の Android 動画プレイヤーです。

多形式再生・ハードウェア/ソフトウェアデコード・音声/字幕トラック・ローカル管理はネイティブ側で行い、UI や操作機能（速度コントロール・ステータスバー・ジェスチャー・弾幕など）は **ブラウザ側 JS スクリプト** で自由に拡張できます。

### 主な機能

- **多形式再生**（`libmpv` + FFmpeg、Android `arm64-v8a`）：HW/SW デコード状態表示と方式切替（`auto-safe` / `mediacodec` / `mediacodec-copy` / `no`）。
- **インライン & フルスクリーン再生**：自動レジューム、音声トラック切替、同フォルダ字幕の自動関連付け、外部字幕読込（`ASS` / `SSA` / `SRT` / `VTT`）。
- **ローカルライブラリ**：内蔵ストレージ・SD カード対応、**All Files / Folders**、**List / Grid**、ソート、検索、パンくずバー、カスタム拡張子、サムネイル表示、リネーム/詳細/削除。
- **高い拡張性**：**Settings → JS Scripts** または再生画面の **JS** ボタンから、独立スクリプトの ON/OFF・編集・インポート/エクスポート・削除・復元が可能。

### 同梱スクリプト

| スクリプト | 内容 |
| :--- | :--- |
| `Speed Ball (0.25x-8x)` | 画面端に自動収納される速度調整ボール（速度・位置を記憶）。 |
| `Top Status Bar` | フルスクリーン時に時間/総時間と時刻/バッテリーを表示。 |
| `Touch Gestures` | シーク/明るさ/音量スワイプ、ダブルタップ `±10s`、中央ダブルタップで全画面または再生切替、長押し倍速。 |
| `Danmaku Overlay` | ローカル/同名ファイル自動読込保存、Bilibili/XML/JSON URL 取得、表示領域・文字サイズ・時間オフセット調整付き弾幕。 |

### ユーザースクリプトの書き方

**Tampermonkey のユーザースクリプトと同じ感覚** で書けます：

- 通常のブラウザ JS（DOM / CSS / Canvas / `requestAnimationFrame` / `fetch` / WebSocket）を IIFE `(function () { ... })()` で包んで記述します。
- `<video>` 要素は操作しません（動画本体は背後のネイティブ `libmpv` が描画します）。
- プレイヤーとの連携は **`window.SVPlayer`** 経由で行います。
- UI は `window.SVPlayer.root` に配置し、ボタン等の操作要素のみ `pointer-events: auto` を指定します。

#### メタデータヘッダー（任意）

```javascript
// @name My Script
// @version 1.0.0
// @description Settings に表示される説明文。
```

#### 追加方法

**Settings → JS Scripts → `+ Add`** から、**新規作成 / ローカル `.js` インポート / URL インストール** の 3 通りに対応しています。

#### `window.SVPlayer` API 一覧

| 名前空間 | 主なメンバー |
| :--- | :--- |
| `SVPlayer.root` | UI 追加用ルート要素（`pointer-events: none`） |
| `SVPlayer.tapCatcher` | 背景タッチ層 |
| `SVPlayer.player` | `play()`, `pause()`, `togglePlay()`, `seek(sec)`, `setSpeed(0.25..8.0)`, `getState()` |
| `SVPlayer.device` | `getVolume()`, `setVolume(0..1)`, `getBrightness()`, `setBrightness(0.01..1)`, `getBattery()`, `refresh()` |
| `SVPlayer.storage` | `get(key, defaultValue)`, `set(key, value)`（永続 KV） |
| `SVPlayer.ui` | `toggleControls()`, `toggleFullscreen()`, `registerPanelDismiss(fn)`, `dismissPanels(exceptFn)` |
| `SVPlayer.files` | `pickTextFile()`, `readSibling(extensions)`, `saveSibling(extension, content)`（対応拡張子：`xml`, `json`, `ass`, `ssa`, `srt`, `vtt`, `lrc`） |
| `SVPlayer.http` | `get(url, headers)`（CORS 回避のネイティブ GET） |
| `SVPlayer.events` | `on(event, cb)`, `off(event, cb)`（`statechange`, `play`, `pause`, `ratechange`, `hwdecchange`, `volumechange`, `brightnesschange`） |
| `SVPlayer.utils` | `formatTime(seconds)` |

`getState()` で取得できる主な値：
`position`, `duration`, `rate`, `playing`, `hwdecCurrent`, `videoCodec`, `audioCodec`, `title`, `volume`, `brightness`, `batteryLevel`, `batteryCharging`, `controlsVisible`, `isFullscreen`, `isPortrait`。

#### サンプルスクリプト

```javascript
// @name Quick Speed Toggle
// @version 1.0.0
// @description 1.0x と 1.5x を切り替えるボタンを追加。
(function () {
  if (window.__quickSpeedMounted) return;
  window.__quickSpeedMounted = true;

  const sv = window.SVPlayer;
  if (!sv || !sv.root) return;

  const btn = document.createElement('button');
  btn.type = 'button';
  btn.style.cssText = 'position:fixed;bottom:84px;right:16px;padding:8px 14px;border:none;border-radius:999px;background:#1E90FF;color:#fff;font-weight:700;pointer-events:auto;';

  let fast = Boolean(sv.storage.get('quickSpeed.fast', false));
  const render = () => { btn.textContent = fast ? '1.5x' : '1.0x'; };
  render();

  btn.addEventListener('click', (ev) => {
    ev.stopPropagation();
    fast = !fast;
    sv.player.setSpeed(fast ? 1.5 : 1.0);
    sv.storage.set('quickSpeed.fast', fast);
    render();
  });

  sv.root.appendChild(btn);
})();
```

#### 実装のコツ

- 二重マウント防止フラグ（`window.__xxxMounted`）を入れる。
- 操作要素のクリックで `ev.stopPropagation()` を呼び、背景ジェスチャーの誤発火を防ぐ。
- パネルを開くスクリプトは `sv.ui.registerPanelDismiss(fn)` に登録しておくと、動画タップで自然に閉じられる。
- CORS 制限がある URL は `fetch()` の代わりに `sv.http.get()` を使う。
- ファイル選択は `<input type="file">` の代わりに `sv.files.pickTextFile()` を使う。

### ビルド（Android `arm64-v8a`）

```bash
flutter build apk --release --target-platform android-arm64 --split-per-abi
```

生成物：`build/app/outputs/flutter-apk/app-arm64-v8a-release.apk`（`android/key.properties` があれば自動署名）

---

## 中文

**SVPlayer** 是一款主打**可扩展性**的安卓视频播放器：底层使用原生 **`libmpv` + FFmpeg** 负责解码，顶层叠加**透明 WebView JavaScript 扩展层**。

格式兼容性、硬/软解切换、音轨字幕和本地文件管理由原生层保障；而倍速控件、状态栏、手势、弹幕等界面与交互功能，全部可以通过**浏览器端 JS 脚本**自由扩展，无需重新编译 APK。

### 主要功能

- **多格式原生播放**（`libmpv` + FFmpeg，Android `arm64-v8a`）：实时显示硬/软解状态，支持切换解码模式（`auto-safe` / `mediacodec` / `mediacodec-copy` / `no`）。
- **内联与全屏播放**：自动记忆并续播进度、音轨选择、同目录字幕自动匹配及外部字幕加载（`ASS`、`SSA`、`SRT`、`VTT`）。
- **本地媒体库**：扫描内置存储和 SD 卡，支持 **All Files / Folders**、**List / Grid**、排序、搜索、路径栏跳转、自定义视频扩展名、缩略图预览，以及长按重命名/查看详情/删除。
- **脚本优先的可扩展架构**：在 **Settings → JS Scripts** 或播放页顶栏 **JS** 按钮中即可随时开关、编辑、导入、导出、删除和恢复独立脚本。

### 内置独立脚本

| 脚本 | 功能 |
| :--- | :--- |
| `Speed Ball (0.25x-8x)` | 可拖动、空闲贴边隐藏的倍速悬浮球，记忆倍速与位置。 |
| `Top Status Bar` | 仅在全屏时显示顶部进度/总时长与当前时刻/电量。 |
| `Touch Gestures` | 滑动 Seek / 调亮度与音量、双击 `±10s`、中间双击全屏或暂停播放、长按快进、单击显隐控制栏。 |
| `Danmaku Overlay` | Canvas 弹幕，支持本地选择、同名文件自动加载/保存、B 站与直链 XML/JSON 下载、显示区域、字号与时间轴偏移。 |

### 用户脚本编写指南

如果你写过 **Tampermonkey（油猴）脚本**，可以直接上手：

- 使用标准浏览器端 JavaScript（DOM、CSS、Canvas、`requestAnimationFrame`、`fetch`、WebSocket），一般包在 IIFE `(function () { ... })()` 里。
- **不需要**查找或操作 `<video>` 标签——视频画面由透明 WebView 下方的原生 `libmpv` 渲染。
- 通过全局对象 **`window.SVPlayer`** 与原生播放器通信。
- 将 UI 挂载到 `window.SVPlayer.root`（默认 `pointer-events: none`），只给按钮/面板等可交互元素设置 `pointer-events: auto`，空白区域继续穿透给视频手势。

#### 可选元数据头

新建、导入、URL 安装或编辑保存脚本时，SVPlayer 会自动解析顶部的油猴风格注释：

```javascript
// @name My Script
// @version 1.0.0
// @description 显示在设置列表里的简介。
```

#### 添加脚本的方式

打开 **Settings → JS Scripts → `+ Add`**：
1. **New Script**：从空白模板创建并直接在 App 内编辑。
2. **Import Local `.js` File**：从手机存储选择 `.js` 文件导入。
3. **Install from URL**：输入 `http://` 或 `https://` 链接直接下载安装。

#### `window.SVPlayer` API 速查

| 命名空间 | 方法 / 属性 |
| :--- | :--- |
| `SVPlayer.root` | 界面挂载容器（`pointer-events: none`） |
| `SVPlayer.tapCatcher` | 空白背景触摸层 |
| `SVPlayer.player` | `play()`、`pause()`、`togglePlay()`、`seek(秒)`、`setSpeed(0.25..8.0)`、`getState()` |
| `SVPlayer.device` | `getVolume()`、`setVolume(0..1)`、`getBrightness()`、`setBrightness(0.01..1)`、`getBattery()`、`refresh()` |
| `SVPlayer.storage` | `get(key, defaultValue)`、`set(key, value)`（持久化键值存储） |
| `SVPlayer.ui` | `toggleControls()`、`toggleFullscreen()`、`registerPanelDismiss(fn)`、`dismissPanels(exceptFn)` |
| `SVPlayer.files` | `pickTextFile()`、`readSibling(extensions)`、`saveSibling(extension, content)`（支持 `xml`、`json`、`ass`、`ssa`、`srt`、`vtt`、`lrc`） |
| `SVPlayer.http` | `get(url, headers)`（原生免 CORS GET 请求，返回 `{ status, finalUrl, body, error }`） |
| `SVPlayer.events` | `on(event, cb)`（返回取消订阅函数）、`off(event, cb)` |
| `SVPlayer.utils` | `formatTime(秒)` |

**事件**：`statechange`、`play`、`pause`、`ratechange`、`hwdecchange`、`volumechange`、`brightnesschange`。

**状态字段**（`SVPlayer.player.getState()`）：
`position`、`duration`、`rate`、`playing`、`hwdecCurrent`、`videoCodec`、`audioCodec`、`title`、`volume`、`brightness`、`batteryLevel`、`batteryCharging`、`controlsVisible`、`isFullscreen`、`isPortrait`。

#### 示例 1：最小倍速切换按钮

```javascript
// @name Quick Speed Toggle
// @version 1.0.0
// @description 添加一个记住状态的 1.0x / 1.5x 切换按钮。
(function () {
  if (window.__quickSpeedMounted) return;
  window.__quickSpeedMounted = true;

  const sv = window.SVPlayer;
  if (!sv || !sv.root) return;

  const btn = document.createElement('button');
  btn.type = 'button';
  btn.style.cssText = [
    'position: fixed',
    'bottom: 84px',
    'right: 16px',
    'padding: 8px 14px',
    'border: none',
    'border-radius: 999px',
    'background: #1E90FF',
    'color: #fff',
    'font-weight: 700',
    'pointer-events: auto'
  ].join(';');

  let fast = Boolean(sv.storage.get('quickSpeed.fast', false));
  const render = () => { btn.textContent = fast ? '1.5x' : '1.0x'; };
  render();

  btn.addEventListener('click', (ev) => {
    ev.stopPropagation();
    fast = !fast;
    sv.player.setSpeed(fast ? 1.5 : 1.0);
    sv.storage.set('quickSpeed.fast', fast);
    render();
  });

  sv.root.appendChild(btn);
})();
```

#### 示例 2：仅全屏显示的事件响应角标

```javascript
// @name Codec Badge
// @version 1.0.0
// @description 仅在全屏模式下显示当前硬/软解与编码信息。
(function () {
  if (window.__codecBadgeMounted) return;
  window.__codecBadgeMounted = true;

  const sv = window.SVPlayer;
  if (!sv || !sv.root) return;

  const badge = document.createElement('div');
  badge.style.cssText = [
    'position: fixed',
    'bottom: 16px',
    'left: calc(env(safe-area-inset-left, 0px) + 16px)',
    'padding: 4px 10px',
    'border-radius: 999px',
    'background: rgba(15, 23, 42, 0.72)',
    'color: #f8fafc',
    'font-size: 11px',
    'pointer-events: none',
    'display: none'
  ].join(';');

  function update(s) {
    if (!s.isFullscreen) {
      badge.style.display = 'none';
      return;
    }
    badge.style.display = 'block';
    const mode = s.hwdecCurrent && s.hwdecCurrent !== 'no' ? 'HW' : 'SW';
    badge.textContent = `${mode} · ${s.videoCodec || 'video'}`;
  }

  sv.events.on('statechange', update);
  update(sv.player.getState());
  sv.root.appendChild(badge);
})();
```

#### 编写建议

- 开头加防重复挂载标记（如 `if (window.__myScriptMounted) return;`）。
- 可点击元素记得调用 `ev.stopPropagation()`，避免误触背景手势。
- 带浮层面板的脚本建议调用 `sv.ui.registerPanelDismiss(fn)`，点击视频空白处可自动关闭面板而不误切换控制栏。
- 需要跨域请求外部接口时使用 `sv.http.get()` 代替 `fetch()`。
- 需要选择本地文本文件时使用 `sv.files.pickTextFile()` 代替 `<input type="file">`，读取或保存视频同目录同名文件使用 `sv.files.readSibling()` / `saveSibling()`。
- 利用 `s.isFullscreen`、`s.isPortrait` 和 `env(safe-area-inset-*)` 适配内联竖屏与横屏全屏布局。

### 打包（Android `arm64-v8a`）

```bash
flutter build apk --release --target-platform android-arm64 --split-per-abi
```

产物位置：`build/app/outputs/flutter-apk/app-arm64-v8a-release.apk`

（若本地存在 `android/key.properties` 会自动使用对应正式签名，否则回退为 debug 签名。）
