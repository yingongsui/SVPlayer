# SVPlayer

[English](#english) | [日本語](#日本語) | [中文](#中文)

---

## English

**SVPlayer** (`com.yin.svplayer`, v1.0.0) is an extensible Android video player built with **Flutter**, **media_kit (`libmpv` + FFmpeg full codec build)**, and a **transparent Hybrid-Composition WebView JavaScript extension layer**. Native decoding handles format coverage, hardware/software switching, audio/subtitle tracks, and local file management, while standalone browser-side JS scripts add UI overlays and interactive features (speed ball, status bar, touch gestures, danmaku, etc.).

### Features

- **Full-codec native playback (`libmpv` + FFmpeg)**: Uses a custom `media_kit_libs_android_video` override bundling `v1.1.11/full-arm64-v8a.jar` (supports `.rmvb`/`rv40`/`rv30`/`cook` and other legacy codecs). Displays live decoding status (`hwdec-current`) and switches decoding mode (`auto-safe`, `mediacodec`, `mediacodec-copy`, `no`) with persistence.
- **Inline & Fullscreen Player**: Opens videos inline between the library AppBar and file list (aspect-ratio-fitted with safe height bounds across all screen sizes and split-screen modes), and transitions to immersive landscape fullscreen with back-button hierarchy (exit fullscreen → close player → close search → up folder → exit app).
- **Audio & Subtitles**: Embedded audio track switcher, `sub-auto=fuzzy` same-folder subtitle auto-matching, subtitle track switcher, and external subtitle loading via Android SAF (`ASS`, `SSA`, `SRT`, `VTT`).
- **Media Library**:
  - Scans internal storage and removable SD cards (`StorageManager` + `getExternalFilesDirs` + `MediaStore` across external volumes, filtering out pending/trashed/zero-byte entries).
  - Supports **All Files / Folders**, **List / Grid**, and **Sort** (date, name, size) inside a unified Dodger Blue menu sheet.
  - Left-aligned clickable breadcrumb path bar, search, and long-press file menu (**Rename** including extension without interrupting active playback, **Details** via `MediaMetadataRetriever`, **Delete**).
  - Android 14+ partial media access (`READ_MEDIA_VISUAL_USER_SELECTED`) and optional `MANAGE_EXTERNAL_STORAGE` (All Files Access) for custom extensions, SD card direct listing, and saving sibling danmaku files.
- **Smart Thumbnails**: Disk cache (`cacheDir/sv_thumbnails/`, fingerprinted by path/size/mtime with atomic writes and `inSampleSize` downsampling) + bounded LRU memory cache (180 entries / 12 MB). Automatically falls back to a `libmpv` live-frame screenshot for formats unsupported by `MediaMetadataRetriever` (e.g. `.rmvb`).
- **Custom Video Extensions**: Add/remove non-standard extensions (e.g. `dat`, `vdat`, `bin`) in Settings.
- **Resume Playback**: Remembers per-video playback position (LRU 200) and shows a top floating pill with a `Restart` action.
- **Settings** (Dodger Blue `#1E90FF` theme): Ordered into `Android Storage Access`, `Default Decoding Mode`, `JS Scripts`, `Custom Video Extensions`, and inline `About`.
- **Decoupled, Editable JS Scripts** (`assets/scripts/`):
  - Default scripts are copied once into user-managed storage on first launch and can be toggled individually (in Settings or the player top-bar `JS` sheet), edited in-app, exported (`.js` via SAF), deleted, or restored via **`+ Add` → `Restore Default Scripts`**.
  - New scripts can be added by creating from template, importing a local `.js` file (SAF), or installing from an `http://`/`https://` URL.

### Included Standalone Scripts

| Script | Version | Description |
| :--- | :---: | :--- |
| `Speed Ball (0.25x-8x)` (`speed_ball.js`) | `1.0.0` | Edge-docked floating ball (70% hidden when idle) with `0.25x–8x` control, presets, and persistent speed/position memory. |
| `Top Status Bar` (`top_status_bar.js`) | `1.1.0` | **Fullscreen-only** top-left progress/duration and top-right clock/battery pills; auto-shifts when native controls show/hide. |
| `Touch Gestures` (`touch_gestures.js`) | `1.1.0` | Swipe to seek / adjust brightness (left) or volume (right), double-tap left/right `±10s`, center double-tap fullscreen (portrait) or play/pause, long-press fast-forward (`2x` or `2×` up to `8x`), single-tap toggle controls. |
| `Danmaku Overlay` (`danmaku.js`) | `1.3.0` | On-demand Canvas renderer with monotonic clock (no backward jitter), configurable display area (`25%–100%`), font size, timeline offset (`±s`), local SAF picker, auto sibling load/save, Bilibili URL/ID (`BV`, `av`, `ep`, `ss`, `md`, `cid`, `b23.tv`) and direct XML/JSON URL download (supports both zlib and raw deflate), and draggable 70%-edge-hiding `DM` ball. |

### Build & Verify (Android `arm64-v8a` only)

This project targets **`arm64-v8a` only** (`compileSdk = 37`, Java 17). The local `third_party/media_kit_libs_android_video` Gradle module downloads only `v1.1.11/full-arm64-v8a.jar`.

```bash
# Static analysis & unit/widget tests
flutter analyze
flutter test

# Recommended release APK (matches arm64-v8a-only libmpv build)
flutter build apk --release --target-platform android-arm64 --split-per-abi
```

Output: `build/app/outputs/flutter-apk/app-arm64-v8a-release.apk`

> **Updating default scripts on an existing install:** Default scripts are seeded once into `SharedPreferences`. After updating the app, delete any old default script in **Settings → JS Scripts** and tap **`+ Add` → `Restore Default Scripts`** to load the latest asset version.

### Project Structure

```text
lib/
  main.dart                   # App entry, Dodger Blue theme, MediaKit init
  models/                     # hwdec_mode, js_script, media_item
  pages/                      # media_library_page, settings_page, script_editor_page
  scripts/demo_overlay_script.dart  # Standalone script asset registry & loaders
  services/                   # app_settings, media_scanner, media_file_service,
                              # thumbnail_service, device_control_service, script_io_service
  widgets/                    # sv_player_view, sv_menu_sheet, floating_pill, video_thumbnail_view
assets/
  icon/                       # SVG source & PNG launcher icon
  scripts/                    # svplayer_host.html + standalone JS scripts
android/
  app/src/main/kotlin/com/yin/svplayer/MainActivity.kt  # Thumbnails, storage, device, SAF, HTTP bridge
third_party/
  media_kit_libs_android_video/  # Local arm64-v8a full-codec libmpv override (v1.1.11)
```

### How SVPlayer JS Scripts Compare to Tampermonkey

- **Similar**: Standard browser-side JavaScript (DOM, CSS, Canvas, `requestAnimationFrame`, `fetch`, WebSocket), typically wrapped in an IIFE `(function () { ... })()`. Optional metadata headers (`// @name`, `// @version`, `// @description`) are parsed on create, import, URL install, and save.
- **Different**:
  - You do **not** manipulate a `<video>` element; native `libmpv` renders underneath the transparent WebView.
  - Scripts communicate with the native player via **`window.SVPlayer`** (v0.5.0) instead of `GM_*` APIs.
  - Mount UI inside `window.SVPlayer.root` (`pointer-events: none`) and set `pointer-events: auto` only on interactive elements.

### `window.SVPlayer` API Reference (v0.5.0)

| Namespace | Members |
| :--- | :--- |
| `SVPlayer.root` | Overlay container (`pointer-events: none`) |
| `SVPlayer.tapCatcher` | Background touch layer for gestures / panel dismissal |
| `SVPlayer.player` | `play()`, `pause()`, `togglePlay()`, `seek(sec)`, `setSpeed(0.25..8.0)`, `getState()` |
| `SVPlayer.device` | `getVolume()`, `setVolume(0..1)`, `getBrightness()`, `setBrightness(0.01..1)`, `getBattery()`, `refresh()` |
| `SVPlayer.storage` | `get(key, defaultValue)`, `set(key, value)` (debounced persistent KV storage) |
| `SVPlayer.ui` | `toggleControls()`, `toggleFullscreen()`, `registerPanelDismiss(fn)`, `dismissPanels(exceptFn)` |
| `SVPlayer.files` | `pickTextFile()`, `readSibling(extensions)`, `saveSibling(extension, content)` (allowlist: `xml`, `json`, `ass`, `ssa`, `srt`, `vtt`, `lrc`, max 8 MB, never overwrites active video) |
| `SVPlayer.http` | `get(url, headers)` (native CORS-free `http`/`https` GET, supports gzip + zlib/raw deflate, max 5 MB) |
| `SVPlayer.events` | `on(event, cb)` (returns unsubscribe fn), `off(event, cb)` — events: `statechange`, `play`, `pause`, `ratechange`, `hwdecchange`, `volumechange`, `brightnesschange` |
| `SVPlayer.utils` | `formatTime(seconds)` |

State fields returned by `SVPlayer.player.getState()`:
`position`, `duration`, `rate`, `playing`, `hwdecCurrent`, `videoCodec`, `audioCodec`, `title`, `volume`, `brightness`, `batteryLevel`, `batteryCharging`, `controlsVisible`, `isFullscreen`, `isPortrait`.

### Minimal Example Script

```javascript
// @name Quick Speed Toggle
// @version 1.0.0
// @description Adds a compact 1.5x toggle button.
(function () {
  if (window.__myOverlayMounted) return;
  window.__myOverlayMounted = true;

  const sv = window.SVPlayer;
  if (!sv || !sv.root) return;

  const badge = document.createElement('button');
  badge.type = 'button';
  badge.textContent = '1.5x';
  badge.style.cssText = [
    'position: fixed',
    'bottom: 84px',
    'right: 16px',
    'padding: 8px 12px',
    'border: none',
    'border-radius: 999px',
    'background: #1E90FF',
    'color: #fff',
    'font-weight: 700',
    'pointer-events: auto'
  ].join(';');

  badge.addEventListener('click', function (ev) {
    ev.stopPropagation();
    const next = sv.player.getState().rate === 1.5 ? 1.0 : 1.5;
    sv.player.setSpeed(next);
    sv.storage.set('myScript.rate', next);
  });

  sv.root.appendChild(badge);
})();
```

> **Security & limits**: Sibling file access is restricted to text/subtitle/danmaku extensions (max 8 MB) and cannot overwrite the active video. Script imports are capped at 2 MB and HTTP responses at 5 MB, with `Authorization`/`Cookie` stripped on cross-origin redirects. Android backup is disabled (`allowBackup="false"`).

---

## 日本語

**SVPlayer**（`com.yin.svplayer`、v1.0.0）は、**Flutter**、**media_kit（`libmpv` + FFmpeg フルコーデック版）**、そして **透過 Hybrid Composition WebView の JavaScript 拡張レイヤー** を組み合わせた拡張可能な Android 動画プレイヤーです。再生・デコード・音声/字幕トラック・ファイル管理はネイティブ側で処理し、UI オーバーレイや拡張機能（速度球・ステータスバー・ジェスチャー・弾幕など）は独立したブラウザ向け JS スクリプトで提供します。

### 主な機能

- **フルコーデック再生（`libmpv` + FFmpeg）**：ローカル上書きの `media_kit_libs_android_video` で `v1.1.11/full-arm64-v8a.jar` のみを取得（`.rmvb`/`rv40`/`rv30`/`cook` などに対応）。`hwdec-current` をリアルタイム表示し、デコード方式（`auto-safe` / `mediacodec` / `mediacodec-copy` / `no`）の切替と設定保存が可能。
- **インライン & フルスクリーン再生**：ライブラリ画面上部にアスペクト比を維持したインラインプレイヤーを表示（画面サイズ・分割画面に安全な高さ制限付き）。横画面イマーシブ全画面に対応し、戻る操作も階層制御（全画面解除 → プレイヤー終了 → 検索終了 → 親フォルダへ戻る → アプリ終了）。
- **音声 & 字幕トラック**：内蔵音声トラック切替、`sub-auto=fuzzy` による同フォルダ字幕の自動関連付け、字幕トラック切替、Android SAF 経由の外部字幕読込（`ASS` / `SSA` / `SRT` / `VTT`）。
- **メディアライブラリ**：
  - 内蔵ストレージおよび SD カードをスキャン（`StorageManager` + `getExternalFilesDirs` + `MediaStore`、`IS_PENDING=0` / `IS_TRASHED=0` / サイズ 0 除外）。
  - 統一されたドジャーブルー半透明メニューで **All Files / Folders**、**List / Grid**、**Sort**（日時・名前・サイズ）を切替可能。
  - 左固定のクリック可能なパンくずバー、検索、長押しメニュー（再生を止めずに拡張子込みで **Rename**、`MediaMetadataRetriever` による **Details**、**Delete**）。
  - Android 14+ の部分アクセス（`READ_MEDIA_VISUAL_USER_SELECTED`）と、カスタム拡張子・SD カード直接走査・同名弾幕保存のための `MANAGE_EXTERNAL_STORAGE` に対応。
- **サムネイルキャッシュ**：ディスクキャッシュ（`cacheDir/sv_thumbnails/`、パス・サイズ・更新日時ベース、アトミック書込、`inSampleSize` 縮小）＋ LRU メモリキャッシュ（上限 180 件 / 12 MB）。`MediaMetadataRetriever` 非対応形式（`.rmvb` 等）は `libmpv` のフレームキャプチャに自動フォールバック。
- **カスタム拡張子 / 再生位置メモリー**：任意の動画拡張子の追加・削除、動画ごとの再生位置保存（LRU 200 件）と上部フローティングピルの `Restart` 通知。
- **設定画面（ドジャーブルー `#1E90FF`）**：`Android Storage Access` → `Default Decoding Mode` → `JS Scripts` → `Custom Video Extensions` → `About` の順で構成。
- **独立した編集可能 JS スクリプト**（`assets/scripts/`）：初回起動時にユーザー領域へコピーされ、個別 ON/OFF（設定画面および再生画面上部の `JS` シート）、アプリ内編集、SAF エクスポート、削除、デフォルト復元、新規作成、ローカル `.js` 読込、URL インストールに対応。

### 同梱スクリプト

| スクリプト | バージョン | 概要 |
| :--- | :---: | :--- |
| `Speed Ball (0.25x-8x)` | `1.0.0` | 画面端に 70% 自動収納されるフローティング速度球（`0.25x–8x`、位置・速度を記憶）。 |
| `Top Status Bar` | `1.1.0` | **全画面時のみ表示**。左上に再生時間/総時間、右上に現在時刻/バッテリー残量を表示（操作バー表示時は自動シフト）。 |
| `Touch Gestures` | `1.1.0` | スワイプでシーク/明るさ（左）/音量（右）、左右ダブルタップ `±10s`、中央ダブルタップで全画面（縦画面時）または再生/一時停止、長押し倍速（`2x` または `2×`、最大 `8x`）、シングルタップで操作バー切替。 |
| `Danmaku Overlay` | `1.3.0` | オンデマンド Canvas 描画（単調クロックでカクつき防止）、表示領域（`25%–100%`）・文字サイズ・時間軸オフセット（`±s`）・SAF ローカル読込・同名ファイル自動読込/保存・Bilibili URL/ID（`BV`/`av`/`ep`/`ss`/`md`/`cid`/`b23.tv`）および直接 XML/JSON 取得（zlib / raw deflate 両対応）・70% 端収納 `DM` 球。 |

### ビルド・検証（Android `arm64-v8a` 専用）

```bash
flutter analyze
flutter test

flutter build apk --release --target-platform android-arm64 --split-per-abi
```

生成物：`build/app/outputs/flutter-apk/app-arm64-v8a-release.apk`

> **既存端末でデフォルトスクリプトを更新するには**：**Settings → JS Scripts** で古いデフォルトスクリプトを削除してから **`+ Add` → `Restore Default Scripts`** を実行してください。

### `window.SVPlayer` API 概要（v0.5.0）

Tampermonkey と同様に通常のブラウザ JS（DOM / CSS / Canvas / `fetch` / WebSocket）を IIFE で記述します（`// @name` / `// @version` / `// @description` メタデータ対応）。動画本体は背後の `libmpv` が描画するため、`window.SVPlayer` 経由で連携します。

- `SVPlayer.root` / `SVPlayer.tapCatcher`
- `SVPlayer.player`：`play()` / `pause()` / `togglePlay()` / `seek(sec)` / `setSpeed(0.25..8.0)` / `getState()`
- `SVPlayer.device`：`getVolume()` / `setVolume(0..1)` / `getBrightness()` / `setBrightness(0.01..1)` / `getBattery()` / `refresh()`
- `SVPlayer.storage`：`get(key, defaultValue)` / `set(key, value)`（デバウンス永続 KV）
- `SVPlayer.ui`：`toggleControls()` / `toggleFullscreen()` / `registerPanelDismiss(fn)` / `dismissPanels(exceptFn)`
- `SVPlayer.files`：`pickTextFile()` / `readSibling(extensions)` / `saveSibling(extension, content)`（ホワイトリスト：`xml`/`json`/`ass`/`ssa`/`srt`/`vtt`/`lrc`、最大 8 MB、再生中動画の上書き不可）
- `SVPlayer.http`：`get(url, headers)`（ネイティブ `http`/`https` GET、gzip / zlib・raw deflate 対応、最大 5 MB）
- `SVPlayer.events`：`on(event, cb)` / `off(event, cb)`（`statechange`, `play`, `pause`, `ratechange`, `hwdecchange`, `volumechange`, `brightnesschange`）
- `SVPlayer.utils`：`formatTime(seconds)`

`getState()` の主なフィールド：`position`, `duration`, `rate`, `playing`, `hwdecCurrent`, `videoCodec`, `audioCodec`, `title`, `volume`, `brightness`, `batteryLevel`, `batteryCharging`, `controlsVisible`, `isFullscreen`, `isPortrait`。

---

## 中文

**SVPlayer**（`com.yin.svplayer`，v1.0.0）是一款基于 **Flutter**、**media_kit（`libmpv` + FFmpeg 完整解码版）** 与 **透明 Hybrid Composition WebView JS 扩展层** 构建的可扩展安卓视频播放器。底层原生负责全格式解码、硬/软解切换、音轨/字幕与本地文件管理；顶层透明 WebView 通过独立 JS 脚本实现倍速悬浮球、状态栏、手势、弹幕等扩展功能。

### 主要功能

- **完整解码器播放（`libmpv` + FFmpeg）**：通过本地覆盖的 `media_kit_libs_android_video` 仅拉取 `v1.1.11/full-arm64-v8a.jar`（支持 `.rmvb`/`rv40`/`rv30`/`cook` 等格式）。实时显示 `hwdec-current`，支持切换并记住解码模式（`auto-safe` / `mediacodec` / `mediacodec-copy` / `no`）。
- **内联 & 全屏播放**：点击视频后在顶部栏与文件列表之间内联播放（按视频比例自适应并做安全高度限制，兼容小屏横屏与分屏）；切换全屏进入横屏沉浸模式；返回键按层级响应（退出全屏 → 关闭播放器 → 关闭搜索 → 返回上级目录 → 退出应用）。
- **音轨与字幕**：支持音轨选择、`sub-auto=fuzzy` 同目录模糊匹配同名外挂字幕、字幕轨切换，以及通过 Android SAF 手动加载外挂字幕（`ASS`、`SSA`、`SRT`、`VTT`）。
- **本地媒体库**：
  - 扫描内置存储与外置 SD 卡（`StorageManager` + `getExternalFilesDirs` + `MediaStore` 全卷查询，自动过滤 `IS_PENDING`/`IS_TRASHED`/空文件）。
  - 统一圆角半透明道奇蓝菜单支持 **All Files / Folders**、**List / Grid** 与 **Sort**（日期/名称/大小）。
  - 固定左对齐可点击路径栏、搜索、长按菜单（**Rename** 支持改扩展名且重命名当前播放文件不会打断播放、**Details** 视频详细信息、**Delete** 删除）。
  - 支持 Android 14+ 部分媒体授权（`READ_MEDIA_VISUAL_USER_SELECTED`），以及用于自定义后缀扫描、SD 卡目录访问和同名弹幕保存的 `MANAGE_EXTERNAL_STORAGE`。
- **缩略图缓存**：磁盘缓存（`cacheDir/sv_thumbnails/`，按路径/大小/修改时间生成指纹，原子写入并 `inSampleSize` 下采样）+ 有上限的 LRU 内存缓存（180 张 / 12 MB）。`MediaMetadataRetriever` 不支持的格式（如 `.rmvb`）自动通过 `libmpv` 截帧补全。
- **自定义视频扩展名 & 进度记忆**：可在设置中增删非标准扩展名（如 `dat`、`vdat`、`bin`）；自动记忆视频播放进度（LRU 200），续播时顶部悬浮胶囊提供 `Restart`。
- **设置页（道奇蓝 `#1E90FF` 主题）**：依次为 `Android Storage Access`、`Default Decoding Mode`、`JS Scripts`、`Custom Video Extensions` 和底部内联 `About`。
- **解耦可编辑 JS 脚本**（`assets/scripts/`）：首次启动复制到用户存储中管理，支持在设置页或播放页顶栏 `JS` 菜单实时独立开关、内置编辑器修改、SAF 导出 `.js`、删除（含默认脚本）、恢复默认，以及新建 / 本地导入 / URL 下载安装。

### 内置独立脚本

| 脚本 | 版本 | 说明 |
| :--- | :---: | :--- |
| `Speed Ball (0.25x-8x)`（`speed_ball.js`） | `1.0.0` | 可拖动、空闲贴边隐藏 70% 的悬浮球，支持 `0.25x–8x` 倍速与位置/倍速记忆。 |
| `Top Status Bar`（`top_status_bar.js`） | `1.1.0` | **仅全屏时显示**：左上角进度/总时长，右上角当前时刻/电量，自动避让原生控制栏。 |
| `Touch Gestures`（`touch_gestures.js`） | `1.1.0` | 左右滑动 Seek、左半屏上下调亮度、右半屏上下调音量、左右双击 `±10s`、中间双击全屏（竖屏）或暂停/播放、长按快进（`2x` 或当前倍速翻倍，最高 `8x`）、单击显隐控制栏。 |
| `Danmaku Overlay`（`danmaku.js`） | `1.3.0` | 按需调度 Canvas 渲染（独立单调时钟防抖动/闪烁），支持显示区域（`25%–100%`）、字号、时间轴偏移（`±s`）、本地 SAF 选择、同名文件自动加载与保存、B 站 URL/ID（`BV`/`av`/`ep`/`ss`/`md`/`cid`/`b23.tv`）及直链 XML/JSON 下载（同时兼容 zlib 与 raw deflate）、贴边隐藏 70% 的 `DM` 悬浮球。 |

### 构建与验证（仅 Android `arm64-v8a`）

本项目仅目标 **`arm64-v8a`**（`compileSdk = 37`，Java 17），`third_party/media_kit_libs_android_video` 仅下载 `v1.1.11/full-arm64-v8a.jar`。

```bash
# 静态分析与测试
flutter analyze
flutter test

# 推荐打包命令（与 arm64-v8a 完整解码库匹配）
flutter build apk --release --target-platform android-arm64 --split-per-abi
```

产物位置：`build/app/outputs/flutter-apk/app-arm64-v8a-release.apk`

> **已安装手机如何更新默认脚本**：默认脚本仅在首次启动时写入 `SharedPreferences`。升级 APK 后，请在 **Settings → JS Scripts** 删除旧的默认脚本，再点击 **`+ Add` → `Restore Default Scripts`** 即可载入新版脚本。

### 项目结构

```text
lib/
  main.dart                   # 入口、道奇蓝主题、MediaKit 初始化
  models/                     # hwdec_mode、js_script、media_item
  pages/                      # media_library_page、settings_page、script_editor_page
  scripts/demo_overlay_script.dart  # 独立默认脚本资源注册与加载
  services/                   # app_settings、media_scanner、media_file_service、
                              # thumbnail_service、device_control_service、script_io_service
  widgets/                    # sv_player_view、sv_menu_sheet、floating_pill、video_thumbnail_view
assets/
  icon/                       # SVG 源图标与 PNG 启动图标
  scripts/                    # svplayer_host.html 与独立 JS 脚本
android/
  app/src/main/kotlin/com/yin/svplayer/MainActivity.kt  # 缩略图、存储、设备控制、SAF、HTTP 桥接
third_party/
  media_kit_libs_android_video/  # 本地 arm64-v8a 完整解码版 libmpv 覆盖（v1.1.11）
```

### JS 脚本写法（对比 Tampermonkey）

- **相同点**：标准浏览器端 JavaScript（DOM、CSS、Canvas、`requestAnimationFrame`、`fetch`、WebSocket），通常包在 IIFE `(function () { ... })()` 中；支持解析 `// @name`、`// @version`、`// @description` 注释头。
- **不同点**：不操作 `<video>` 标签（视频由透明 WebView 下方的原生 `libmpv` 渲染）；不提供 `GM_*` 接口，统一通过 **`window.SVPlayer`**（v0.5.0）与播放器通信；自定义 UI 挂载到 `window.SVPlayer.root`，仅给可点击元素加 `pointer-events: auto`。

### `window.SVPlayer` API 速查（v0.5.0）

| 命名空间 | 方法 / 属性 |
| :--- | :--- |
| `SVPlayer.root` | UI 挂载容器（默认 `pointer-events: none`） |
| `SVPlayer.tapCatcher` | 背景触摸捕获层（手势 / 关闭浮层面板） |
| `SVPlayer.player` | `play()`、`pause()`、`togglePlay()`、`seek(sec)`、`setSpeed(0.25..8.0)`、`getState()` |
| `SVPlayer.device` | `getVolume()`、`setVolume(0..1)`、`getBrightness()`、`setBrightness(0.01..1)`、`getBattery()`、`refresh()` |
| `SVPlayer.storage` | `get(key, defaultValue)`、`set(key, value)`（防抖持久化键值存储） |
| `SVPlayer.ui` | `toggleControls()`、`toggleFullscreen()`、`registerPanelDismiss(fn)`、`dismissPanels(exceptFn)` |
| `SVPlayer.files` | `pickTextFile()`、`readSibling(extensions)`、`saveSibling(extension, content)`（白名单：`xml`/`json`/`ass`/`ssa`/`srt`/`vtt`/`lrc`，上限 8 MB，禁止覆盖当前视频） |
| `SVPlayer.http` | `get(url, headers)`（原生免 CORS `http`/`https` GET，支持 gzip 与 zlib/raw deflate，上限 5 MB） |
| `SVPlayer.events` | `on(event, cb)`（返回取消订阅函数）、`off(event, cb)` — 支持 `statechange`、`play`、`pause`、`ratechange`、`hwdecchange`、`volumechange`、`brightnesschange` |
| `SVPlayer.utils` | `formatTime(seconds)` |

`SVPlayer.player.getState()` 返回字段：
`position`、`duration`、`rate`、`playing`、`hwdecCurrent`、`videoCodec`、`audioCodec`、`title`、`volume`、`brightness`、`batteryLevel`、`batteryCharging`、`controlsVisible`、`isFullscreen`、`isPortrait`。

### 最小脚本示例

```javascript
// @name Quick Speed Toggle
// @version 1.0.0
// @description Adds a compact 1.5x toggle button.
(function () {
  if (window.__myOverlayMounted) return;
  window.__myOverlayMounted = true;

  const sv = window.SVPlayer;
  if (!sv || !sv.root) return;

  const badge = document.createElement('button');
  badge.type = 'button';
  badge.textContent = '1.5x';
  badge.style.cssText = 'position:fixed;bottom:84px;right:16px;padding:8px 12px;border:none;border-radius:999px;background:#1E90FF;color:#fff;font-weight:700;pointer-events:auto;';
  badge.addEventListener('click', function (ev) {
    ev.stopPropagation();
    const next = sv.player.getState().rate === 1.5 ? 1.0 : 1.5;
    sv.player.setSpeed(next);
    sv.storage.set('myScript.rate', next);
  });
  sv.root.appendChild(badge);
})();
```

> **安全与限制说明**：同目录文件读写限制为文本/字幕/弹幕白名单后缀（上限 8 MB）且禁止覆盖当前视频；脚本导入上限 2 MB、HTTP 响应上限 5 MB，跨源重定向自动剔除 `Authorization`/`Cookie`；已禁用 Android 系统备份（`allowBackup="false"`）。
