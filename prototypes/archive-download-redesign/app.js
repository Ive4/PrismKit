/* PrismKit Archive Workbench & Download Center Redesign Prototype (zero-dependency IIFE) */
(function () {
  "use strict";

  // ==================== SVG Monochrome Icons ====================
  const ICONS = {
    archive: '<svg viewBox="0 0 16 16" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linecap="round" stroke-linejoin="round"><path d="M2.2 5.2h11.6v8a1 1 0 0 1-1 1H3.2a1 1 0 0 1-1-1v-8z"/><path d="M1.6 2.8h12.8v2.4H1.6z"/><path d="M6.4 8.2h3.2"/></svg>',
    dmg: '<svg viewBox="0 0 16 16" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linecap="round" stroke-linejoin="round"><circle cx="8" cy="8" r="6"/><circle cx="8" cy="8" r="1.8"/></svg>',
    folder: '<svg viewBox="0 0 16 16" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linecap="round" stroke-linejoin="round"><path d="M1.8 4a1 1 0 0 1 1-1h3.1l1.4 1.6h5.9a1 1 0 0 1 1 1v6.9a1 1 0 0 1-1 1H2.8a1 1 0 0 1-1-1V4z"/></svg>',
    folderOpen: '<svg viewBox="0 0 16 16" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linecap="round" stroke-linejoin="round"><path d="M1.8 4.2a1 1 0 0 1 1-1h3l1.3 1.4h6.1a1 1 0 0 1 1 1v1H3.2L1.8 11.8z"/><path d="M2.2 12.6L3.6 7h10.8l-1.3 5.2a1 1 0 0 1-1 .8H3a.8.8 0 0 1-.8-.4z"/></svg>',
    file: '<svg viewBox="0 0 16 16" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"><path d="M4 2h5.2L12.5 5.3V13a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1V3a1 1 0 0 1 1-1z"/><path d="M9 2v3.5h3.5"/></svg>',
    code: '<svg viewBox="0 0 16 16" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linecap="round" stroke-linejoin="round"><path d="M5.5 4.8L2.5 8l3 3.2"/><path d="M10.5 4.8l3 3.2-3 3.2"/><path d="M8.8 3.5L7.2 12.5"/></svg>',
    image: '<svg viewBox="0 0 16 16" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linecap="round" stroke-linejoin="round"><rect x="2" y="2.8" width="12" height="10.4" rx="1.6"/><circle cx="5.6" cy="6.2" r="1"/><path d="M2.6 11.8l3.2-3.1 2.5 2.4 2.1-2 3 2.8"/></svg>',
    app: '<svg viewBox="0 0 16 16" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linecap="round" stroke-linejoin="round"><rect x="2" y="2" width="12" height="12" rx="3.2"/><path d="M5.6 10.5L8 5l2.4 5.5M6.3 9h3.4"/></svg>',
    pkg: '<svg viewBox="0 0 16 16" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linecap="round" stroke-linejoin="round"><path d="M8 2l5.5 3v6L8 14l-5.5-3V5L8 2z"/><path d="M8 8l5.5-3M8 8v6M8 8L2.5 5"/></svg>',
    symlink: '<svg viewBox="0 0 16 16" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linecap="round" stroke-linejoin="round"><path d="M2 11V4.5A1.5 1.5 0 0 1 3.5 3H6l1.3 1.5h5.2A1.5 1.5 0 0 1 14 6v5"/><path d="M6.5 10.5l2.5-2.5-2.5-2.5"/><path d="M9 8H4.5"/></svg>',
    search: '<svg viewBox="0 0 16 16" width="13" height="13" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round"><circle cx="7" cy="7" r="4.5"/><path d="M10.4 10.4L13.5 13.5"/></svg>',
    plus: '<svg viewBox="0 0 16 16" width="13" height="13" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round"><path d="M8 3v10M3 8h10"/></svg>',
    close: '<svg viewBox="0 0 16 16" width="12" height="12" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round"><path d="M4 4l8 8M12 4l-8 8"/></svg>',
    check: '<svg viewBox="0 0 16 16" width="11" height="11" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M3 8.2l3.2 3.2L13 4.6"/></svg>',
    chevronRight: '<svg viewBox="0 0 16 16" width="10" height="10" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M6 3.5L10.5 8 6 12.5"/></svg>',
    chevronDown: '<svg viewBox="0 0 16 16" width="11" height="11" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M3.5 6L8 10.5 12.5 6"/></svg>',
    chevronUp: '<svg viewBox="0 0 16 16" width="11" height="11" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M3.5 10L8 5.5 12.5 10"/></svg>',
    more: '<svg viewBox="0 0 16 16" width="14" height="14" fill="currentColor"><circle cx="3.5" cy="8" r="1.25"/><circle cx="8" cy="8" r="1.25"/><circle cx="12.5" cy="8" r="1.25"/></svg>',
    sidebarRight: '<svg viewBox="0 0 16 16" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linecap="round" stroke-linejoin="round"><rect x="2" y="2.8" width="12" height="10.4" rx="1.8"/><path d="M10 3v10"/></svg>',
    extract: '<svg viewBox="0 0 16 16" width="13" height="13" fill="none" stroke="currentColor" stroke-width="1.55" stroke-linecap="round" stroke-linejoin="round"><path d="M8 9.5V2.5"/><path d="M5 5.2L8 2.2l3 3"/><path d="M2.5 10.5v2a1 1 0 0 0 1 1h9a1 1 0 0 0 1-1v-2"/></svg>',
    lock: '<svg viewBox="0 0 16 16" width="11" height="11" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><rect x="3.5" y="7" width="9" height="6.5" rx="1.5"/><path d="M5.5 7V5a2.5 2.5 0 0 1 5 0v2"/></svg>',
    eye: '<svg viewBox="0 0 16 16" width="13" height="13" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linecap="round" stroke-linejoin="round"><path d="M1.8 8s2.4-4.2 6.2-4.2S14.2 8 14.2 8s-2.4 4.2-6.2 4.2S1.8 8 1.8 8z"/><circle cx="8" cy="8" r="1.8"/></svg>',
    trash: '<svg viewBox="0 0 16 16" width="13" height="13" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linecap="round" stroke-linejoin="round"><path d="M2.5 4.2h11"/><path d="M5.8 4.2V2.8a.8.8 0 0 1 .8-.8h2.8a.8.8 0 0 1 .8.8v1.4"/><path d="M4 4.2l.7 9a1 1 0 0 0 1 .9h4.6a1 1 0 0 0 1-.9l.7-9"/></svg>',
    edit: '<svg viewBox="0 0 16 16" width="12" height="12" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linecap="round" stroke-linejoin="round"><path d="M11 2.5l2.5 2.5L5.2 13.3H2.7v-2.5L11 2.5z"/></svg>',
    download: '<svg viewBox="0 0 16 16" width="13" height="13" fill="none" stroke="currentColor" stroke-width="1.55" stroke-linecap="round" stroke-linejoin="round"><path d="M8 2.5v7.5"/><path d="M4.8 7.2L8 10.4l3.2-3.2"/><path d="M2.5 12.8h11"/></svg>',
    pause: '<svg viewBox="0 0 16 16" width="12" height="12" fill="currentColor"><rect x="4" y="3" width="2.8" height="10" rx="0.9"/><rect x="9.2" y="3" width="2.8" height="10" rx="0.9"/></svg>',
    play: '<svg viewBox="0 0 16 16" width="12" height="12" fill="currentColor"><path d="M4.6 2.9l8.2 5.1-8.2 5.1V2.9z"/></svg>',
    retry: '<svg viewBox="0 0 16 16" width="12" height="12" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><path d="M13 8a5 5 0 1 1-1.5-3.5"/><path d="M13 2.5v3h-3"/></svg>',
    tray: '<svg viewBox="0 0 16 16" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linecap="round" stroke-linejoin="round"><path d="M2.5 9.2l1.6-5.5a1 1 0 0 1 1-.7h5.8a1 1 0 0 1 1 .7l1.6 5.5v3.3a1 1 0 0 1-1 1h-9a1 1 0 0 1-1-1V9.2z"/><path d="M2.5 9.2h3.1l1 1.6h2.8l1-1.6h3.1"/></svg>',
    checkCircle: '<svg viewBox="0 0 16 16" width="13" height="13" fill="none" stroke="currentColor" stroke-width="1.55" stroke-linecap="round" stroke-linejoin="round"><circle cx="8" cy="8" r="6"/><path d="M5.4 8.1l1.8 1.8 3.5-3.6"/></svg>',
    alertCircle: '<svg viewBox="0 0 16 16" width="13" height="13" fill="none" stroke="currentColor" stroke-width="1.55" stroke-linecap="round" stroke-linejoin="round"><circle cx="8" cy="8" r="6"/><path d="M8 5v3.5"/><circle cx="8" cy="11" r="0.6" fill="currentColor" stroke="none"/></svg>',
    terminal: '<svg viewBox="0 0 16 16" width="13" height="13" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M3 4.5l3.5 3.5L3 11.5"/><path d="M8.5 11.5H13"/></svg>',
    settings: '<svg viewBox="0 0 16 16" width="13" height="13" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linecap="round" stroke-linejoin="round"><circle cx="8" cy="8" r="2.2"/><path d="M8 2v1.6M8 12.4V14M2 8h1.6M12.4 8H14M3.8 3.8l1.1 1.1M11.1 11.1l1.1 1.1M12.2 3.8l-1.1 1.1M4.9 11.1l-1.1 1.1"/></svg>',
    link: '<svg viewBox="0 0 16 16" width="13" height="13" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M6.8 9.2a2.6 2.6 0 0 0 3.7 0l2-2a2.6 2.6 0 0 0-3.7-3.7l-.9.9"/><path d="M9.2 6.8a2.6 2.6 0 0 0-3.7 0l-2 2a2.6 2.6 0 0 0 3.7 3.7l.9-.9"/></svg>',
    magnet: '<svg viewBox="0 0 16 16" width="13" height="13" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M4 3v5a4 4 0 0 0 8 0V3"/><path d="M4 5.8h2.6M9.4 5.8H12"/><path d="M4 3h2.6v5a1.4 1.4 0 0 0 2.8 0V3H12"/></svg>',
    cpu: '<svg viewBox="0 0 16 16" width="13" height="13" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linecap="round" stroke-linejoin="round"><rect x="4" y="4" width="8" height="8" rx="1.4"/><path d="M6.5 2v2M9.5 2v2M6.5 12v2M9.5 12v2M2 6.5h2M2 9.5h2M12 6.5h2M12 9.5h2"/></svg>',
    bolt: '<svg viewBox="0 0 16 16" width="13" height="13" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M9 1.8L3.5 9H8l-1 5.2L12.5 7H8l1-5.2z"/></svg>',
    shield: '<svg viewBox="0 0 16 16" width="13" height="13" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linecap="round" stroke-linejoin="round"><path d="M8 2l5 2v4c0 3.2-2.2 5.3-5 6.2C5.2 13.3 3 11.2 3 8V4l5-2z"/><path d="M5.8 8.2l1.5 1.5 3-3"/></svg>',
    speed: '<svg viewBox="0 0 16 16" width="12" height="12" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M2.8 11.2a6 6 0 1 1 10.4 0"/><path d="M8 8.6l2.6-2.6"/></svg>',
    sliders: '<svg viewBox="0 0 16 16" width="12" height="12" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round"><path d="M2.5 4.5h11M2.5 8h11M2.5 11.5h11"/><circle cx="5.5" cy="4.5" r="1.4" fill="var(--surface-card)"/><circle cx="10.5" cy="8" r="1.4" fill="var(--surface-card)"/><circle cx="6.5" cy="11.5" r="1.4" fill="var(--surface-card)"/></svg>',
    eject: '<svg viewBox="0 0 16 16" width="12" height="12" fill="none" stroke="currentColor" stroke-width="1.55" stroke-linecap="round" stroke-linejoin="round"><path d="M8 3.2l4.8 5.4H3.2L8 3.2z"/><path d="M3.2 11.8h9.6"/></svg>',
    copy: '<svg viewBox="0 0 16 16" width="12" height="12" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linecap="round" stroke-linejoin="round"><rect x="5.5" y="5.5" width="7.5" height="7.5" rx="1.4"/><path d="M10.5 5.5V4a1.4 1.4 0 0 0-1.4-1.4H4A1.4 1.4 0 0 0 2.6 4v5.1A1.4 1.4 0 0 0 4 10.5h1.5"/></svg>',
    external: '<svg viewBox="0 0 16 16" width="12" height="12" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M9.5 2.5h4v4"/><path d="M13.3 2.7L7.5 8.5"/><path d="M12.5 9.2v3.3a1 1 0 0 1-1 1H3.5a1 1 0 0 1-1-1V4.5a1 1 0 0 1 1-1h3.3"/></svg>',
    arrowRight: '<svg viewBox="0 0 16 16" width="13" height="13" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><path d="M3 8h10M9 4l4 4-4 4"/></svg>',
    clip: '<svg viewBox="0 0 16 16" width="12" height="12" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linecap="round" stroke-linejoin="round"><rect x="4" y="3" width="8" height="11" rx="1.4"/><path d="M6 2h4v2H6z"/></svg>',
    disk: '<svg viewBox="0 0 16 16" width="13" height="13" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linecap="round" stroke-linejoin="round"><rect x="2" y="4.5" width="12" height="7" rx="1.5"/><path d="M5 8h.01M8 8h3"/></svg>',
    spark: '<svg viewBox="0 0 16 16" width="13" height="13" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linecap="round" stroke-linejoin="round"><path d="M8 2v12M2 8h12M3.8 3.8l8.4 8.4M12.2 3.8l-8.4 8.4"/></svg>'
  };

  // ==================== Helpers ====================
  function esc(str) {
    return String(str == null ? "" : str)
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;");
  }

  function formatBytes(bytes) {
    if (!bytes || bytes <= 0) return "0 B";
    const units = ["B", "KB", "MB", "GB", "TB"];
    let i = 0;
    let val = bytes;
    while (val >= 1024 && i < units.length - 1) {
      val /= 1024;
      i++;
    }
    return (i === 0 ? Math.round(val) : val.toFixed(val >= 100 ? 0 : 1)) + " " + units[i];
  }

  function formatSpeed(bps) {
    if (!bps || bps <= 0) return "0 B/s";
    return formatBytes(bps) + "/s";
  }

  function formatETA(sec) {
    if (sec == null || !isFinite(sec) || sec <= 0) return "";
    const s = Math.max(1, Math.round(sec));
    if (s < 60) return "剩 " + s + "s";
    const m = Math.floor(s / 60);
    const rs = s % 60;
    if (m < 60) return rs > 0 ? "剩 " + m + "m " + rs + "s" : "剩 " + m + "m";
    const h = Math.floor(m / 60);
    const rm = m % 60;
    return "剩 " + h + "h " + rm + "m";
  }

  function makeBitfield(doneRatio, count, activeCount) {
    const arr = [];
    const done = Math.round(Math.max(0, Math.min(1, doneRatio)) * count);
    for (let i = 0; i < count; i++) {
      if (i < done) arr.push("done");
      else if (activeCount > 0 && i < done + activeCount && i % 3 !== 2) arr.push("active");
      else arr.push("empty");
    }
    return arr;
  }

  // ==================== Archive Initial Data ====================
  function createArchiveTabs() {
    return [
      {
        id: "tab-7z",
        title: "PrismKit-v2.1-src.7z",
        isDiskImage: false,
        isReadOnly: false,
        isEmptyNew: false,
        format: "7z",
        compressionLevel: "normal",
        splitSize: "",
        excludeHidden: true,
        password: "",
        encryptHeaders: false,
        initialFormat: "7z",
        initialLevel: "normal",
        uncompressedTotal: 148200000,
        compressedTotal: 52400000,
        currentFolder: "",
        searchQuery: "",
        sortKey: "name",
        sortAsc: true,
        selectedPaths: [],
        appStageCollapsed: false,
        appInstallState: "idle",
        appInstallProgress: 0,
        entries: [
          { path: "Sources", name: "Sources", isDir: true, kind: "folder", size: 84200000, comp: 26800000, mod: "2026-12-26 21:14" },
          { path: "Sources/Archive", name: "Archive", isDir: true, kind: "folder", size: 12600000, comp: 4100000, mod: "2026-12-27 10:22" },
          { path: "Sources/Archive/ArchiveWorkbenchView.swift", name: "ArchiveWorkbenchView.swift", isDir: false, kind: "code", size: 94200, comp: 21400, mod: "2026-12-27 10:22", preview: "swift" },
          { path: "Sources/Archive/ArchiveController.swift", name: "ArchiveController.swift", isDir: false, kind: "code", size: 108600, comp: 24900, mod: "2026-12-27 09:48", preview: "swift" },
          { path: "Sources/Archive/ArchiveModels.swift", name: "ArchiveModels.swift", isDir: false, kind: "code", size: 22400, comp: 6100, mod: "2026-12-25 18:10", preview: "swift" },
          { path: "Sources/Download", name: "Download", isDir: true, kind: "folder", size: 9800000, comp: 3200000, mod: "2026-12-26 23:05" },
          { path: "Sources/Download/DownloadWorkbenchView.swift", name: "DownloadWorkbenchView.swift", isDir: false, kind: "code", size: 46800, comp: 11200, mod: "2026-12-26 23:05", preview: "swift" },
          { path: "Sources/Download/Aria2SidecarManager.swift", name: "Aria2SidecarManager.swift", isDir: false, kind: "code", size: 31400, comp: 8300, mod: "2026-12-26 16:40", preview: "swift" },
          { path: "Resources", name: "Resources", isDir: true, kind: "folder", size: 48600000, comp: 19800000, mod: "2026-12-22 14:30" },
          { path: "Resources/AppIcon-256.svg", name: "AppIcon-256.svg", isDir: false, kind: "image", size: 18400, comp: 4900, mod: "2026-12-20 11:02", preview: "svg" },
          { path: "Resources/en.lproj", name: "en.lproj", isDir: true, kind: "folder", size: 268000, comp: 62000, mod: "2026-12-26 19:20" },
          { path: "Resources/en.lproj/Localizable.strings", name: "Localizable.strings", isDir: false, kind: "code", size: 184000, comp: 44100, mod: "2026-12-26 19:20", preview: "strings" },
          { path: "DESIGN.md", name: "DESIGN.md", isDir: false, kind: "file", size: 11200, comp: 3400, mod: "2026-12-24 15:18", preview: "md" },
          { path: "Package.swift", name: "Package.swift", isDir: false, kind: "code", size: 2460, comp: 980, mod: "2026-12-18 09:12", preview: "swift" },
          { path: "LICENSE", name: "LICENSE", isDir: false, kind: "file", size: 1082, comp: 610, mod: "2026-11-01 12:00", preview: "md" },
          { path: "secrets-backup.key.enc", name: "secrets-backup.key.enc", isDir: false, kind: "file", size: 4096, comp: 4096, mod: "2026-12-12 22:04", encrypted: true, preview: "md" }
        ],
        drafts: [
          { id: "d1", type: "ren", path: "docs/notes-old.md", target: "DESIGN.md", label: "重命名" }
        ]
      },
      {
        id: "tab-dmg",
        title: "Raycast-1.88.dmg",
        isDiskImage: true,
        isReadOnly: true,
        isEmptyNew: false,
        format: "dmg",
        compressionLevel: "normal",
        splitSize: "",
        excludeHidden: true,
        password: "",
        encryptHeaders: false,
        initialFormat: "dmg",
        initialLevel: "normal",
        uncompressedTotal: 192400000,
        compressedTotal: 118600000,
        currentFolder: "",
        searchQuery: "",
        sortKey: "name",
        sortAsc: true,
        selectedPaths: ["Raycast.app"],
        appStageCollapsed: false,
        appInstallState: "idle", // idle | dragover | installing | installed
        appInstallProgress: 0,
        appInfo: {
          name: "Raycast",
          bundleName: "Raycast.app",
          version: "1.88.0",
          installedVersion: "1.82.4",
          arch: "Universal",
          signature: "已公证签名 · Developer ID",
          team: "Raycast Technologies Ltd (SY64MV22J9)",
          minOS: "macOS 13.0+",
          size: 186200000
        },
        entries: [
          { path: "Raycast.app", name: "Raycast.app", isDir: true, kind: "app", size: 186200000, comp: 186200000, mod: "2026-12-20 08:15", typeLabel: "应用包", preview: "app" },
          { path: "Applications", name: "Applications", isDir: true, kind: "symlink", size: 0, comp: 0, mod: "2026-12-20 08:15", typeLabel: "系统替身" },
          { path: "Install Helper.pkg", name: "Install Helper.pkg", isDir: false, kind: "pkg", size: 5900000, comp: 5900000, mod: "2026-12-20 08:14", typeLabel: "安装器" },
          { path: "Release Notes.md", name: "Release Notes.md", isDir: false, kind: "file", size: 28400, comp: 28400, mod: "2026-12-20 08:10", typeLabel: "Markdown", preview: "md" }
        ],
        drafts: []
      },
      {
        id: "tab-new",
        title: "新建归档",
        isDiskImage: false,
        isReadOnly: false,
        isEmptyNew: true,
        format: "7z",
        compressionLevel: "normal",
        splitSize: "",
        excludeHidden: true,
        password: "",
        encryptHeaders: false,
        initialFormat: "7z",
        initialLevel: "normal",
        uncompressedTotal: 0,
        compressedTotal: 0,
        currentFolder: "",
        searchQuery: "",
        sortKey: "name",
        sortAsc: true,
        selectedPaths: [],
        appStageCollapsed: false,
        appInstallState: "idle",
        appInstallProgress: 0,
        entries: [],
        drafts: []
      }
    ];
  }

  // ==================== Download Initial Data ====================
  function createDownloadTasks() {
    const now = Date.now();
    return [
      {
        id: "dl-qwen",
        title: "Qwen3-32B-Instruct-Q4_K_M.gguf",
        source: "本地模型",
        origin: "local_model",
        url: "https://huggingface.co/Qwen/Qwen3-32B-GGUF/resolve/main/qwen3-32b-q4_k_m.gguf",
        dest: "~/Library/Application Support/PrismKit/Models/qwen3-32b-q4_k_m.gguf",
        engine: "aria2",
        status: "active",
        totalBytes: 19820000000,
        completedBytes: 11495000000,
        baseSpeed: 36400000,
        speed: 36400000,
        connections: 16,
        pieces: makeBitfield(0.58, 64, 8),
        expectedSHA: "7f4a2e9c01b8d34e5a6f7c8d9e0a1b2c3d4e5f60718293a4b5c6d7e8f901a2b3",
        verifiedSHA: null,
        createdAt: now - 180000,
        updatedAt: now - 2000,
        errorCode: null,
        errorMessage: null,
        childFiles: 1,
        completedFiles: 0
      },
      {
        id: "dl-ubuntu",
        title: "Ubuntu-24.04.2-desktop-arm64.iso",
        source: "磁力 / BT",
        origin: "magnet",
        url: "magnet:?xt=urn:btih:88f1c9a0d2e3b4c5f6a708192a3b4c5d6e7f8091&dn=ubuntu-24.04.2",
        dest: "~/Downloads/Ubuntu-24.04.2-desktop-arm64.iso",
        engine: "aria2",
        status: "active",
        totalBytes: 3420000000,
        completedBytes: 1470000000,
        baseSpeed: 12200000,
        speed: 12200000,
        connections: 12,
        pieces: makeBitfield(0.43, 64, 6),
        expectedSHA: null,
        verifiedSHA: null,
        createdAt: now - 320000,
        updatedAt: now - 1000,
        errorCode: null,
        errorMessage: null,
        childFiles: 3,
        completedFiles: 1
      },
      {
        id: "dl-prism-upd",
        title: "PrismKit-v2.2.0-universal.dmg",
        source: "系统更新",
        origin: "system",
        url: "https://github.com/LingCore/PrismKit/releases/download/v2.2.0/PrismKit-v2.2.0.dmg",
        dest: "~/Downloads/PrismKit-v2.2.0-universal.dmg",
        engine: "aria2",
        status: "verifying",
        verifyTicks: 5,
        totalBytes: 42600000,
        completedBytes: 42600000,
        baseSpeed: 0,
        speed: 0,
        connections: 0,
        pieces: makeBitfield(1, 64, 0),
        expectedSHA: "a91c8e2d3f4b5a6c7d8e9f0a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5d6e7f8a9b0c",
        verifiedSHA: null,
        createdAt: now - 95000,
        updatedAt: now - 500,
        errorCode: null,
        errorMessage: null,
        childFiles: 1,
        completedFiles: 1
      },
      {
        id: "dl-blender",
        title: "Blender-4.3-macOS-arm64.dmg",
        source: "手动下载",
        origin: "manual",
        url: "https://download.blender.org/release/Blender4.3/blender-4.3.0-macos-arm64.dmg",
        dest: "~/Downloads/Blender-4.3-macOS-arm64.dmg",
        engine: "aria2",
        status: "paused",
        totalBytes: 348000000,
        completedBytes: 132240000,
        baseSpeed: 18500000,
        speed: 0,
        connections: 0,
        pieces: makeBitfield(0.38, 64, 0),
        expectedSHA: null,
        verifiedSHA: null,
        createdAt: now - 640000,
        updatedAt: now - 120000,
        errorCode: null,
        errorMessage: null,
        childFiles: 1,
        completedFiles: 0
      },
      {
        id: "dl-raycast",
        title: "Raycast-1.88.dmg",
        source: "手动下载",
        origin: "manual",
        url: "https://xclient.releases/Raycast-1.88.dmg",
        dest: "~/Downloads/Raycast-1.88.dmg",
        engine: "aria2",
        status: "completed",
        archiveTabId: "tab-dmg",
        totalBytes: 118600000,
        completedBytes: 118600000,
        baseSpeed: 0,
        speed: 0,
        connections: 0,
        pieces: makeBitfield(1, 64, 0),
        expectedSHA: "3c1e7b2a9d4f6e8a0b2c4d6e8f0a2b4c6d8e0f2a4b6c8d0e2f4a6b8c0d2e4f6a",
        verifiedSHA: "3c1e7b2a9d4f6e8a0b2c4d6e8f0a2b4c6d8e0f2a4b6c8d0e2f4a6b8c0d2e4f6a",
        createdAt: now - 1200000,
        updatedAt: now - 900000,
        errorCode: null,
        errorMessage: null,
        childFiles: 1,
        completedFiles: 1
      },
      {
        id: "dl-src7z",
        title: "PrismKit-v2.1-src.7z",
        source: "手动下载",
        origin: "manual",
        url: "https://github.com/LingCore/PrismKit/releases/download/v2.1/PrismKit-v2.1-src.7z",
        dest: "~/Downloads/PrismKit-v2.1-src.7z",
        engine: "aria2",
        status: "completed",
        archiveTabId: "tab-7z",
        totalBytes: 52400000,
        completedBytes: 52400000,
        baseSpeed: 0,
        speed: 0,
        connections: 0,
        pieces: makeBitfield(1, 64, 0),
        expectedSHA: null,
        verifiedSHA: null,
        createdAt: now - 3600000,
        updatedAt: now - 3400000,
        errorCode: null,
        errorMessage: null,
        childFiles: 1,
        completedFiles: 1
      },
      {
        id: "dl-xcode",
        title: "Xcode-16.2-CLI.xip",
        source: "手动下载",
        origin: "manual",
        url: "https://download.developer.apple.com/Developer_Tools/Xcode_16.2.xip?token=[REDACTED]",
        dest: "~/Downloads/Xcode-16.2-CLI.xip",
        engine: "native",
        status: "failed",
        totalBytes: 3180000000,
        completedBytes: 890400000,
        baseSpeed: 14000000,
        speed: 0,
        connections: 0,
        pieces: makeBitfield(0.28, 64, 0),
        expectedSHA: null,
        verifiedSHA: null,
        createdAt: now - 7200000,
        updatedAt: now - 420000,
        errorCode: "signed_url_expired",
        errorMessage: "签名链接已过期（HTTP 403），请更新链接后继续断点续传。",
        childFiles: 1,
        completedFiles: 0
      }
    ];
  }

  // ==================== Global Prototype State ====================
  const state = {
    workbench: "archive", // archive | download
    theme: window.matchMedia && window.matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light",
    notesOpen: false,
    popover: null, // { type, anchorRect }
    toast: null,
    toastTimer: null,

    archive: {
      scenario: "normal", // normal | dmg | empty
      tabs: createArchiveTabs(),
      activeTabId: "tab-7z",
      presetsCollapsed: false,
      inspectorOpen: true,
      inspectorTab: "details", // details | packaging | drafts
      engineTask: null, // { title, kind, progress, done, output }
      engineTimer: null
    },

    download: {
      scenario: "active", // active | warning | empty
      filterGroup: "all", // all | active | completed | failed
      filterOrigin: null, // null | manual | local_model | system | magnet
      searchQuery: "",
      tasks: createDownloadTasks(),
      savedTasks: null,
      selectedIds: ["dl-qwen"],
      activeInspectorId: "dl-qwen",
      inspectorOpen: true,
      inspectorTab: "overview", // overview | pipeline | logs
      quickInput: "",
      optionsOpen: false,
      clipboardSuggestion: "https://huggingface.co/Qwen/Qwen3-14B-GGUF/resolve/main/Qwen3-14B-Q4_K_M.gguf",
      optDir: "~/Downloads",
      optFilename: "",
      optConns: 8,
      optSHA: "",
      optHeaders: "",
      optTorrent: false,
      speedLimitMBps: 0, // 0 = unlimited
      sparkHistory: [24, 29, 34, 31, 40, 44, 42, 47, 51, 48, 46, 49, 45, 50, 48, 49],
      logs: [
        "[23:39:02] aria2c v1.37.0 RPC started on 127.0.0.1:6800 (pid 48120)",
        "[23:39:03] proxy: system HTTP(S) auto-detected (direct fallback off)",
        "[23:39:04] gid=a81f2c90 start Qwen3-32B-Instruct-Q4_K_M.gguf (split=16)",
        "[23:39:09] gid=77d3e011 magnet metadata resolved (3 files, 3.18 GB)",
        "[23:39:14] gid=5c02b912 download complete -> verifying SHA-256…",
        "[23:39:18] gid=f904ab11 HTTP 403 signed_url_expired [token=REDACTED]"
      ]
    }
  };

  // ==================== DOM References ====================
  const scenarioSwitcher = document.getElementById("scenarioSwitcher");
  const titlebarEl = document.getElementById("macTitlebar");
  const titlebarContent = document.getElementById("titlebarContent");
  const rootEl = document.getElementById("workbenchRoot");
  const toastLayer = document.getElementById("toastLayer");
  const popoverPortal = document.getElementById("popoverPortal");
  const notesDrawer = document.getElementById("notesDrawer");
  const notesBody = document.getElementById("notesBody");
  const toggleNotesBtn = document.getElementById("toggleNotesBtn");
  const closeNotesBtn = document.getElementById("closeNotesBtn");
  const macWindow = document.getElementById("macWindow");

  // ==================== Toast & Popover Helpers ====================
  function showToast(message, tone, actionLabel, onAction) {
    if (state.toastTimer) clearTimeout(state.toastTimer);
    state.toast = { message, tone: tone || "info", actionLabel, onAction };
    renderToast();
    state.toastTimer = setTimeout(() => {
      state.toast = null;
      renderToast();
    }, 3600);
  }

  function renderToast() {
    if (!state.toast) {
      toastLayer.innerHTML = "";
      return;
    }
    const { message, tone, actionLabel } = state.toast;
    const iconColor = tone === "safe" ? "var(--status-safe-text)"
      : tone === "danger" ? "var(--status-danger-text)"
      : tone === "check" ? "var(--status-check-text)"
      : "var(--status-info-text)";
    const iconSvg = tone === "safe" ? ICONS.checkCircle
      : tone === "danger" || tone === "check" ? ICONS.alertCircle
      : ICONS.bolt;
    toastLayer.innerHTML =
      '<div class="prism-toast">' +
      '<span style="color:' + iconColor + ';display:grid;place-items:center">' + iconSvg + '</span>' +
      '<span>' + esc(message) + '</span>' +
      (actionLabel ? '<button type="button" class="prism-btn secondary xs" id="toastActionBtn">' + esc(actionLabel) + '</button>' : '') +
      '<button type="button" class="prism-btn quiet xs icon-only" id="toastCloseBtn" aria-label="关闭">' + ICONS.close + '</button>' +
      '</div>';
    const actBtn = document.getElementById("toastActionBtn");
    if (actBtn && state.toast.onAction) {
      actBtn.addEventListener("click", () => {
        const fn = state.toast.onAction;
        state.toast = null;
        renderToast();
        fn();
      });
    }
    const clsBtn = document.getElementById("toastCloseBtn");
    if (clsBtn) {
      clsBtn.addEventListener("click", () => {
        state.toast = null;
        renderToast();
      });
    }
  }

  function closePopover() {
    state.popover = null;
    popoverPortal.innerHTML = "";
  }

  function openPopoverMenu(anchorEl, items) {
    closePopover();
    const winRect = macWindow.getBoundingClientRect();
    const rect = anchorEl.getBoundingClientRect();
    const menu = document.createElement("div");
    menu.className = "popover-menu";
    items.forEach((item) => {
      if (item.sep) {
        const sep = document.createElement("div");
        sep.className = "popover-sep";
        menu.appendChild(sep);
        return;
      }
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "popover-item" + (item.danger ? " danger" : "");
      btn.innerHTML = '<span>' + esc(item.label) + '</span>' + (item.hint ? '<span class="muted" style="font-size:11px">' + esc(item.hint) + '</span>' : (item.active ? ICONS.check : ""));
      btn.addEventListener("click", (e) => {
        e.stopPropagation();
        closePopover();
        item.onClick();
      });
      menu.appendChild(btn);
    });
    popoverPortal.appendChild(menu);
    const mw = menu.offsetWidth;
    const mh = menu.offsetHeight;
    let left = rect.right - winRect.left - mw;
    let top = rect.bottom - winRect.top + 5;
    if (left < 10) left = Math.max(10, rect.left - winRect.left);
    if (top + mh > winRect.height - 10) top = rect.top - winRect.top - mh - 5;
    menu.style.left = left + "px";
    menu.style.top = top + "px";
  }

  document.addEventListener("click", (e) => {
    if (state.popover && !e.target.closest(".popover-menu") && !e.target.closest("[data-popover-trigger]")) {
      closePopover();
    }
  });

  // ==================== Studio Header & Theme & Notes ====================
  function applyTheme() {
    document.documentElement.setAttribute("data-theme", state.theme);
    document.querySelectorAll("[data-theme-set]").forEach((btn) => {
      btn.setAttribute("aria-pressed", btn.dataset.themeSet === state.theme ? "true" : "false");
    });
  }

  function renderStudioHeader() {
    document.querySelectorAll("[data-workbench]").forEach((btn) => {
      const active = btn.dataset.workbench === state.workbench;
      btn.classList.toggle("active", active);
      btn.setAttribute("aria-selected", active ? "true" : "false");
    });

    if (state.workbench === "archive") {
      const scenarios = [
        { id: "normal", label: "常规归档 (7z)" },
        { id: "dmg", label: "DMG 软件安装" },
        { id: "empty", label: "新建空白归档" }
      ];
      scenarioSwitcher.innerHTML = '<span class="scenario-label">场景:</span>' + scenarios.map((s) =>
        '<button type="button" class="scenario-pill' + (state.archive.scenario === s.id ? " active" : "") + '" data-arc-scenario="' + s.id + '">' + esc(s.label) + '</button>'
      ).join("");
      scenarioSwitcher.querySelectorAll("[data-arc-scenario]").forEach((btn) => {
        btn.addEventListener("click", () => {
          const id = btn.dataset.arcScenario;
          state.archive.scenario = id;
          if (id === "normal") state.archive.activeTabId = "tab-7z";
          if (id === "dmg") state.archive.activeTabId = "tab-dmg";
          if (id === "empty") state.archive.activeTabId = "tab-new";
          render();
        });
      });
    } else {
      const scenarios = [
        { id: "active", label: "活跃多任务" },
        { id: "warning", label: "引擎回退/异常横幅" },
        { id: "empty", label: "空状态引导" }
      ];
      scenarioSwitcher.innerHTML = '<span class="scenario-label">场景:</span>' + scenarios.map((s) =>
        '<button type="button" class="scenario-pill' + (state.download.scenario === s.id ? " active" : "") + '" data-dl-scenario="' + s.id + '">' + esc(s.label) + '</button>'
      ).join("");
      scenarioSwitcher.querySelectorAll("[data-dl-scenario]").forEach((btn) => {
        btn.addEventListener("click", () => {
          const id = btn.dataset.dlScenario;
          if (state.download.scenario === "empty" && id !== "empty" && state.download.savedTasks) {
            state.download.tasks = state.download.savedTasks;
            state.download.savedTasks = null;
          }
          if (id === "empty" && state.download.scenario !== "empty") {
            state.download.savedTasks = state.download.tasks;
            state.download.tasks = [];
            state.download.selectedIds = [];
            state.download.activeInspectorId = null;
          }
          state.download.scenario = id;
          if (id !== "empty" && !state.download.activeInspectorId && state.download.tasks.length) {
            state.download.activeInspectorId = state.download.tasks[0].id;
            state.download.selectedIds = [state.download.tasks[0].id];
          }
          render();
        });
      });
    }
  }

  function renderNotes() {
    notesBody.innerHTML =
      '<div class="note-card">' +
        '<h3>' + ICONS.archive + '<span>解压与归档工作台（Archive）</span></h3>' +
        '<ul class="note-list">' +
          '<li><strong>顶部文档标签栏</strong>：多归档像浏览器标签一样整合进标题栏，释放左侧边栏专注展示目录树，一眼切换不拥挤。</li>' +
          '<li><strong>左侧包内目录树 + 可折叠预设</strong>：点击目录树任意节点秒跳深层路径，与面包屑双向同步；快捷解压/打包预设收进底部折叠区，不抢主视线。</li>' +
          '<li><strong>统一文件主画布 + 右侧检查器</strong>：取消“包内文件 / 草稿改动 / 打包参数”整页跳转割裂感；右侧 300px 抽屉实时预览文件、调整格式/AES-256 加密、以 Git diff 风格审阅草稿改动。</li>' +
          '<li><strong>紧凑 DMG 拖拽安装条</strong>：自动对比已装版本（v1.82 → v1.88），支持直接把 <code>.app</code> 拖入 <code>/Applications</code> 目标区或一键安装，可折叠为单行横条。</li>' +
          '<li><strong>悬浮多选操作坞</strong>：移除每行常驻 124px 空白动作列，选中 ≥1 项后底部浮现紧凑工具栏（预览 / 解压 / 重命名 / 删除）。</li>' +
        '</ul>' +
      '</div>' +
      '<div class="note-card">' +
        '<h3>' + ICONS.download + '<span>下载中心（Download）</span></h3>' +
        '<ul class="note-list">' +
          '<li><strong>内联快捷新建栏（零弹窗）</strong>：90% 的粘链接场景在主界面顶部直接回车即可开始下载；剪贴板检测到链接自动给出“一键填入”胶囊；点击「选项 ▾」平滑展开目录、并发、SHA-256 与请求头。</li>' +
          '<li><strong>修复悬停按钮被网速遮挡的问题</strong>：旧版活跃任务在悬停时网速文字与操作按钮互斥；重构后网速/ETA 独立定宽占位，<code>暂停 / 详情 / 删除</code> 始终清晰可点。</li>' +
          '<li><strong>来源分组 + 实时带宽曲线</strong>：侧栏新增「手动下载 / 本地模型 / 系统与组件 / 磁力 BT」透镜；底部引擎胶囊升级为动态 SVG 带宽曲线，支持交互式限速菜单。</li>' +
          '<li><strong>结构化右侧检查器</strong>：单击任务即时刷新，分「概览（64 格 aria2 分片热图）」「校验与路径（三阶段管线）」「诊断（脱敏日志）」三个页签。</li>' +
          '<li><strong>跨工具一键衔接</strong>：已完成的 <code>.dmg</code> / <code>.7z</code> 任务直接显示「归档打开」按钮，点击无缝跳转到解压工作台对应标签页。</li>' +
        '</ul>' +
      '</div>' +
      '<div class="note-card">' +
        '<h3>' + ICONS.shield + '<span>设计系统约束</span></h3>' +
        '<ul class="note-list">' +
          '<li><strong>Warm Graphite 令牌</strong>：完整对齐 <code>DESIGN.md</code> 浅色/深色色彩、0.5pt 发丝边框、胶囊按钮与无阴影平面卡片层级。</li>' +
          '<li><strong>等宽数字与单色图标</strong>：所有字节数、网速、压缩率、ETA 强制使用 <code>tabular-nums</code>；侧栏统一单色线性 SVG 图标降低噪点。</li>' +
          '<li><strong>可试交互提示</strong>：尝试在 DMG 场景拖拽应用图标到右侧目标区、在 7z 场景勾选多行或切换打包参数查看草稿计数、在下载中心限速或点击已完成压缩包的「归档打开」。</li>' +
        '</ul>' +
      '</div>';
  }

  // ==================== Archive Workbench Helpers ====================
  function getActiveArchiveTab() {
    return state.archive.tabs.find((t) => t.id === state.archive.activeTabId) || state.archive.tabs[0];
  }

  function isTabDirty(tab) {
    return tab.drafts.length > 0 || tab.format !== tab.initialFormat || tab.compressionLevel !== tab.initialLevel || Boolean(tab.password) || Boolean(tab.splitSize);
  }

  function getArchiveDraftCount(tab) {
    let n = tab.drafts.length;
    if (tab.format !== tab.initialFormat || tab.compressionLevel !== tab.initialLevel || tab.password || tab.splitSize) n++;
    return n;
  }

  function getChildEntries(tab) {
    const q = tab.searchQuery.trim().toLowerCase();
    let list;
    if (q) {
      list = tab.entries.filter((e) => e.name.toLowerCase().includes(q) || e.path.toLowerCase().includes(q));
    } else {
      const prefix = tab.currentFolder ? tab.currentFolder + "/" : "";
      list = tab.entries.filter((e) => {
        if (!e.path.startsWith(prefix)) return false;
        const rest = e.path.slice(prefix.length);
        return rest && !rest.includes("/");
      });
    }
    const dir = tab.sortAsc ? 1 : -1;
    return list.slice().sort((a, b) => {
      if (a.isDir !== b.isDir) return a.isDir ? -1 : 1;
      if (tab.sortKey === "size") return (a.size - b.size) * dir;
      if (tab.sortKey === "mod") return a.mod.localeCompare(b.mod) * dir;
      return a.name.localeCompare(b.name) * dir;
    });
  }

  function getFolderTree(tab) {
    return tab.entries.filter((e) => e.kind === "folder").map((e) => {
      const parts = e.path.split("/");
      return { path: e.path, name: e.name, depth: parts.length - 1 };
    });
  }

  function startArchiveTask(title, kind, outputLabel) {
    if (state.archive.engineTimer) clearInterval(state.archive.engineTimer);
    state.archive.engineTask = { title, kind, progress: 0.08, done: false, output: outputLabel };
    render();
    state.archive.engineTimer = setInterval(() => {
      const task = state.archive.engineTask;
      if (!task) {
        clearInterval(state.archive.engineTimer);
        return;
      }
      task.progress = Math.min(1, task.progress + 0.19 + Math.random() * 0.12);
      if (task.progress >= 1) {
        task.done = true;
        clearInterval(state.archive.engineTimer);
        state.archive.engineTimer = null;
        showToast(kind + "完成：" + outputLabel, "safe");
      }
      renderArchiveSidebarPod();
    }, 260);
  }

  function renderArchiveSidebarPod() {
    const pod = document.getElementById("archiveTaskPod");
    if (!pod) return;
    const t = state.archive.engineTask;
    if (!t) {
      pod.innerHTML =
        '<div class="pod-row"><span class="status-dot safe"></span><span class="pod-title">7-Zip 24.09 就绪</span></div>' +
        '<div class="pod-meta">拖入压缩包或文件即可开始处理</div>';
      return;
    }
    if (!t.done) {
      const pct = Math.round(t.progress * 100);
      pod.innerHTML =
        '<div class="pod-row" style="justify-content:space-between"><span class="pod-title truncate">' + esc(t.kind + " · " + t.title) + '</span><span class="tabular" style="font-size:11px;font-weight:650">' + pct + '%</span></div>' +
        '<div class="progress-mini"><span style="width:' + pct + '%"></span></div>' +
        '<div class="pod-row" style="justify-content:space-between"><span class="pod-meta truncate">' + esc(t.output) + '</span><button type="button" class="prism-btn quiet xs" id="cancelArcTaskBtn">取消</button></div>';
      const cb = document.getElementById("cancelArcTaskBtn");
      if (cb) {
        cb.addEventListener("click", () => {
          if (state.archive.engineTimer) clearInterval(state.archive.engineTimer);
          state.archive.engineTask = null;
          renderArchiveSidebarPod();
          showToast("已取消任务", "check");
        });
      }
      return;
    }
    pod.innerHTML =
      '<div class="pod-row"><span class="status-dot safe"></span><span class="pod-title truncate" style="color:var(--text-primary)">已完成 · ' + esc(t.title) + '</span></div>' +
      '<div class="pod-meta truncate">' + esc(t.output) + '</div>' +
      '<div class="pod-row"><button type="button" class="prism-btn secondary xs" id="revealArcOutBtn">在访达显示</button><button type="button" class="prism-btn quiet xs" id="clearArcTaskBtn">关闭</button></div>';
    document.getElementById("revealArcOutBtn").addEventListener("click", () => showToast("已在访达中定位 " + t.output, "info"));
    document.getElementById("clearArcTaskBtn").addEventListener("click", () => {
      state.archive.engineTask = null;
      renderArchiveSidebarPod();
    });
  }

  function renderArchiveWorkbench() {
    titlebarEl.className = "mac-titlebar";
    const tab = getActiveArchiveTab();
    if (!tab) return;

    // Document Tab Strip in Titlebar
    titlebarContent.innerHTML =
      '<div class="doc-tab-strip" role="tablist" aria-label="打开的归档标签">' +
      state.archive.tabs.map((t) => {
        const active = t.id === tab.id;
        const dirty = isTabDirty(t);
        const icon = t.isDiskImage ? ICONS.dmg : (t.isEmptyNew ? ICONS.plus : ICONS.archive);
        return '<div class="doc-tab' + (active ? " active" : "") + '" data-tab-id="' + t.id + '" role="tab" aria-selected="' + active + '">' +
          '<span style="display:grid;place-items:center;opacity:0.8">' + icon + '</span>' +
          '<span class="doc-tab-title">' + esc(t.title) + '</span>' +
          (dirty ? '<span class="doc-tab-dirty" title="有未保存草稿改动"></span>' : '') +
          (state.archive.tabs.length > 1 ? '<button type="button" class="doc-tab-close" data-tab-close="' + t.id + '" aria-label="关闭标签">' + ICONS.close + '</button>' : '') +
        '</div>';
      }).join("") +
      '<button type="button" class="doc-tab-add" id="addArcTabBtn" title="新建空白归档 (⌘N)" aria-label="新建空白归档">' + ICONS.plus + '</button>' +
      '</div>';

    const tree = getFolderTree(tab);
    const entries = getChildEntries(tab);
    const draftCount = getArchiveDraftCount(tab);
    const parts = tab.currentFolder ? tab.currentFolder.split("/") : [];
    const selectedEntries = tab.entries.filter((e) => tab.selectedPaths.includes(e.path));
    const selectedBytes = selectedEntries.reduce((s, e) => s + (e.size || 0), 0);

    // Sidebar HTML
    const sidebarHTML =
      '<aside class="workbench-sidebar archive-sidebar">' +
        '<div class="sidebar-brand">' +
          '<span class="sidebar-brand-icon">' + ICONS.archive + '</span>' +
          '<div><div class="sidebar-brand-title">归档工作台</div><div class="sidebar-brand-sub tabular">' + (tab.isDiskImage ? "DMG · 只读挂载" : tab.isEmptyNew ? "待添加文件" : "7-Zip 24.09") + '</div></div>' +
        '</div>' +
        '<div class="sidebar-scroll">' +
          '<div class="sidebar-section">' +
            '<div class="sidebar-section-header"><span>包内目录树</span></div>' +
            '<button type="button" class="prism-sidebar-row' + (tab.currentFolder === "" && !tab.searchQuery ? " selected" : "") + '" data-folder="">' +
              '<span class="row-icon">' + ICONS.disk + '</span><span class="row-label">根目录</span>' +
              '<span class="row-count-pill">' + tab.entries.length + '</span>' +
            '</button>' +
            tree.map((f) => {
              const sel = tab.currentFolder === f.path;
              return '<button type="button" class="prism-sidebar-row tree-row' + (sel ? " selected" : "") + '" style="--depth:' + (f.depth + 1) + '" data-folder="' + esc(f.path) + '">' +
                '<span class="row-icon">' + (sel ? ICONS.folderOpen : ICONS.folder) + '</span>' +
                '<span class="row-label">' + esc(f.name) + '</span>' +
              '</button>';
            }).join("") +
          '</div>' +
          '<div class="sidebar-section">' +
            '<div class="sidebar-section-header"><span>快捷投递预设</span><button type="button" id="togglePresetsBtn">' + (state.archive.presetsCollapsed ? "展开 " + ICONS.chevronDown : "收起 " + ICONS.chevronUp) + '</button></div>' +
            (state.archive.presetsCollapsed ? '' :
              '<div style="display:flex;flex-direction:column;gap:2px">' +
                '<button type="button" class="prism-sidebar-row" data-preset-extract="smart"><span class="row-icon">' + ICONS.extract + '</span><span class="row-label">智能解压到同目录</span></button>' +
                '<button type="button" class="prism-sidebar-row" data-preset-extract="desktop"><span class="row-icon">' + ICONS.external + '</span><span class="row-label">解压到桌面</span></button>' +
                '<button type="button" class="prism-sidebar-row" data-preset-extract="choose"><span class="row-icon">' + ICONS.folder + '</span><span class="row-label">自选目录解压…</span></button>' +
                '<div style="height:4px"></div>' +
                '<button type="button" class="prism-sidebar-row" data-preset-pack="7z"><span class="row-icon">' + ICONS.archive + '</span><span class="row-label">标准 7z（推荐）</span></button>' +
                '<button type="button" class="prism-sidebar-row" data-preset-pack="zip"><span class="row-icon">' + ICONS.pkg + '</span><span class="row-label">兼容 ZIP 打包</span></button>' +
                '<button type="button" class="prism-sidebar-row" data-preset-pack="enc"><span class="row-icon">' + ICONS.lock + '</span><span class="row-label">AES-256 加密 7z</span></button>' +
              '</div>') +
          '</div>' +
        '</div>' +
        '<div class="sidebar-pod-wrap"><div class="sidebar-pod" id="archiveTaskPod"></div></div>' +
      '</aside>';

    // Primary Toolbar HTML
    const capText = tab.isDiskImage ? "DMG · 只读挂载" : (tab.isEmptyNew ? "草稿 · 未保存" : tab.format.toUpperCase() + " · 可读写");
    const capClass = tab.isDiskImage ? "info" : (tab.isEmptyNew ? "check" : "neutral");

    let primaryCTA = "";
    if (tab.isEmptyNew) {
      primaryCTA = '<button type="button" class="prism-btn primary" id="arcPrimarySaveBtn">' + ICONS.archive + '<span>打包保存</span></button>';
    } else if (tab.isDiskImage) {
      primaryCTA = tab.appInstallState === "installed"
        ? '<button type="button" class="prism-btn primary" id="arcExtractAllBtn">' + ICONS.extract + '<span>提取全部</span></button>'
        : '<button type="button" class="prism-btn primary" id="arcQuickInstallBtn">' + ICONS.app + '<span>一键安装</span></button>';
    } else {
      primaryCTA = '<div class="split-btn">' +
        '<button type="button" class="split-main" id="arcSmartExtractBtn">' + ICONS.extract + '<span>' + (tab.selectedPaths.length ? "解压选中" : "智能解压") + '</span></button>' +
        '<button type="button" class="split-caret" id="arcExtractMenuBtn" data-popover-trigger="1" aria-label="选择解压目标">' + ICONS.chevronDown + '</button>' +
      '</div>';
    }

    const toolbarHTML =
      '<div class="main-toolbar">' +
        '<nav class="breadcrumbs" aria-label="当前路径">' +
          '<button type="button" class="crumb-btn' + (parts.length === 0 ? " current" : "") + '" data-folder="">' + ICONS.disk + '<span>' + esc(tab.isDiskImage ? "Raycast" : "根目录") + '</span></button>' +
          parts.map((p, idx) => {
            const full = parts.slice(0, idx + 1).join("/");
            const last = idx === parts.length - 1;
            return '<span class="crumb-sep">' + ICONS.chevronRight + '</span>' +
              '<button type="button" class="crumb-btn' + (last ? " current" : "") + '" data-folder="' + esc(full) + '">' + esc(p) + '</button>';
          }).join("") +
          '<span class="prism-badge ' + capClass + '" style="margin-left:6px">' + esc(capText) + '</span>' +
        '</nav>' +
        (!tab.isEmptyNew ? '<label class="prism-search" style="width:176px">' + ICONS.search + '<input type="text" id="arcSearchInput" placeholder="搜索包内文件…" value="' + esc(tab.searchQuery) + '"><span class="keycap">⌘F</span></label>' : '') +
        (draftCount > 0 ? '<button type="button" class="draft-pill-btn" id="openDraftsBtn"><span class="status-dot check"></span><span>草稿 ' + draftCount + '</span></button>' : '') +
        '<button type="button" class="prism-btn quiet icon-only' + (state.archive.inspectorOpen ? " active" : "") + '" id="arcToggleInspectorBtn" title="切换右侧检查器" aria-label="切换右侧检查器">' + ICONS.sidebarRight + '</button>' +
        '<button type="button" class="prism-btn quiet icon-only" id="arcMoreBtn" data-popover-trigger="1" title="更多操作" aria-label="更多操作">' + ICONS.more + '</button>' +
        primaryCTA +
      '</div>';

    // Compact DMG Strip
    let dmgStripHTML = "";
    if (tab.isDiskImage && tab.appInfo) {
      const a = tab.appInfo;
      let dropInner = "";
      if (tab.appInstallState === "installing") {
        dropInner =
          '<div class="apps-folder-icon" style="color:var(--status-info-text)">' + ICONS.bolt + '</div>' +
          '<div class="dmg-app-info">' +
            '<div class="dmg-app-name" style="font-size:12px;color:var(--status-info-text)">正在校验并拷贝到 /Applications…</div>' +
            '<div class="progress-mini"><span style="width:' + Math.round(tab.appInstallProgress) + '%"></span></div>' +
          '</div>';
      } else if (tab.appInstallState === "installed") {
        dropInner =
          '<div class="apps-folder-icon" style="color:var(--status-safe-text);background:var(--surface-card)">' + ICONS.checkCircle + '</div>' +
          '<div class="dmg-app-info">' +
            '<div class="dmg-app-name" style="font-size:12px;color:var(--status-safe-text)">已安装 Raycast v' + esc(a.version) + '</div>' +
            '<div class="dmg-app-meta" style="gap:6px"><button type="button" class="prism-btn secondary xs" id="dmgLaunchBtn">立即启动</button><button type="button" class="prism-btn quiet xs" id="dmgEjectBtn">' + ICONS.eject + '<span>卸载 DMG</span></button></div>' +
          '</div>';
      } else {
        dropInner =
          '<div class="apps-folder-icon">' + ICONS.folder + '</div>' +
          '<div class="dmg-app-info">' +
            '<div class="dmg-app-name" style="font-size:12px">应用程序 (/Applications)</div>' +
            '<div class="dmg-app-meta"><span>' + (tab.appInstallState === "dragover" ? "松手立即替换旧版" : "拖到此处直接升级覆盖") + '</span></div>' +
          '</div>';
      }

      dmgStripHTML =
        '<div class="dmg-strip">' +
          '<div class="dmg-strip-head' + (tab.appStageCollapsed ? " collapsed" : "") + '">' +
            '<span style="color:var(--text-secondary);display:grid;place-items:center">' + ICONS.dmg + '</span>' +
            '<span style="font-size:12px;font-weight:650">检测到 macOS 应用 · ' + esc(a.name) + '</span>' +
            '<span class="prism-badge check tabular">已装 v' + esc(a.installedVersion) + ' → v' + esc(a.version) + '</span>' +
            '<span class="toolbar-spacer"></span>' +
            '<button type="button" class="prism-btn quiet xs" id="dmgTryRunBtn">试运行</button>' +
            '<button type="button" class="prism-btn quiet xs" id="dmgCollapseBtn">' + (tab.appStageCollapsed ? "展开安装 " + ICONS.chevronDown : "收起 " + ICONS.chevronUp) + '</button>' +
          '</div>' +
          (tab.appStageCollapsed ? '' :
            '<div class="dmg-strip-body">' +
              '<div class="dmg-app-tile" id="dmgDragTile" draggable="true" title="按住拖到右侧 /Applications 安装">' +
                '<div class="app-squircle">' + ICONS.app + '</div>' +
                '<div class="dmg-app-info">' +
                  '<div class="dmg-app-name-row"><span class="dmg-app-name">' + esc(a.bundleName) + '</span><span class="prism-badge neutral">' + esc(a.arch) + '</span></div>' +
                  '<div class="dmg-app-meta"><span class="prism-badge safe">' + ICONS.shield + '<span>' + esc(a.signature) + '</span></span><span class="tabular">' + formatBytes(a.size) + '</span></div>' +
                '</div>' +
              '</div>' +
              '<div class="dmg-drag-arrow">' + ICONS.arrowRight + '<span>' + (tab.appInstallState === "dragover" ? "松手安装" : "拖入安装") + '</span></div>' +
              '<div class="dmg-drop-zone' + (tab.appInstallState === "dragover" ? " drag-over" : (tab.appInstallState === "installing" ? " installing" : (tab.appInstallState === "installed" ? " installed" : ""))) + '" id="dmgDropZone">' +
                dropInner +
              '</div>' +
            '</div>') +
        '</div>';
    }

    // Center Table or Empty Hero
    let primaryContentHTML = "";
    if (tab.isEmptyNew && tab.entries.length === 0) {
      primaryContentHTML =
        '<div class="prism-card table-card">' +
          '<div class="hero-stage">' +
            '<div class="hero-icon-box">' + ICONS.archive + '</div>' +
            '<h2>拖入文件开始打包，或打开已有压缩包</h2>' +
            '<p>支持 7z、ZIP、RAR、TAR.ZST、TXZ、ISO、DMG 等主流格式。改动默认暂存草稿，按 ⌘S 一次写入，安全不损原包。</p>' +
            '<div class="hero-highlights">' +
              '<span class="hero-chip">' + ICONS.eye + '<span>空格快速预览</span></span>' +
              '<span class="hero-chip">' + ICONS.lock + '<span>AES-256 加密</span></span>' +
              '<span class="hero-chip">' + ICONS.shield + '<span>Zip Slip 防护</span></span>' +
            '</div>' +
            '<div class="hero-actions">' +
              '<button type="button" class="prism-btn primary" id="heroLoadSamplesBtn">' + ICONS.plus + '<span>载入示例文件</span></button>' +
              '<button type="button" class="prism-btn secondary" id="heroOpen7zBtn">' + ICONS.folder + '<span>打开示例 7z</span></button>' +
            '</div>' +
          '</div>' +
        '</div>';
    } else {
      const sortArrow = (key) => tab.sortKey === key ? (tab.sortAsc ? ICONS.chevronUp : ICONS.chevronDown) : "";
      primaryContentHTML =
        '<div class="prism-card table-card' + (tab.selectedPaths.length ? " has-selection" : "") + '">' +
          '<div class="table-head">' +
            '<button type="button" class="row-check' + (entries.length && entries.every((e) => tab.selectedPaths.includes(e.path)) ? " checked" : "") + '" id="arcSelectAllBtn" aria-label="全选" style="opacity:1">' + (entries.length && entries.every((e) => tab.selectedPaths.includes(e.path)) ? ICONS.check : "") + '</button>' +
            '<button type="button" class="table-sort-btn' + (tab.sortKey === "name" ? " active" : "") + '" data-sort="name"><span>名称</span>' + sortArrow("name") + '</button>' +
            '<button type="button" class="table-sort-btn right' + (tab.sortKey === "size" ? " active" : "") + '" data-sort="size"><span>原始大小</span>' + sortArrow("size") + '</button>' +
            '<span class="col-ratio" style="text-align:right">' + (tab.isDiskImage ? "类型" : "压缩率") + '</span>' +
            '<button type="button" class="table-sort-btn right' + (tab.sortKey === "mod" ? " active" : "") + '" data-sort="mod"><span>修改日期</span>' + sortArrow("mod") + '</button>' +
          '</div>' +
          '<div class="table-scroll">' +
            (entries.length === 0
              ? '<div class="file-empty">' + ICONS.search + '<span style="font-size:12.5px">没有匹配的条目</span><button type="button" class="prism-btn secondary sm" id="arcClearSearchBtn">清除筛选</button></div>'
              : entries.map((e) => {
                  const sel = tab.selectedPaths.includes(e.path);
                  const ratio = e.size > 0 && e.comp != null ? Math.max(0, Math.round((1 - e.comp / e.size) * 100)) + "%" : "—";
                  const icon = e.kind === "folder" ? ICONS.folder
                    : e.kind === "code" ? ICONS.code
                    : e.kind === "image" ? ICONS.image
                    : e.kind === "app" ? ICONS.app
                    : e.kind === "pkg" ? ICONS.pkg
                    : e.kind === "symlink" ? ICONS.symlink
                    : ICONS.file;
                  const tags = [];
                  if (e.kind === "app") tags.push('<span class="prism-badge info">应用</span>');
                  if (e.kind === "pkg") tags.push('<span class="prism-badge check">安装器</span>');
                  if (e.kind === "symlink") tags.push('<span class="prism-badge neutral">系统替身</span>');
                  if (e.encrypted) tags.push('<span class="prism-badge check" title="已加密">' + ICONS.lock + '</span>');
                  if (e.staged === "add") tags.push('<span class="prism-badge safe">新增</span>');
                  if (e.staged === "ren") tags.push('<span class="prism-badge check">已改名</span>');
                  return '<div class="file-row' + (sel ? " selected" : "") + '" data-entry-path="' + esc(e.path) + '" data-is-dir="' + (e.isDir ? "1" : "0") + '">' +
                    '<button type="button" class="row-check' + (sel ? " checked" : "") + '" data-entry-check="' + esc(e.path) + '" aria-label="选择 ' + esc(e.name) + '">' + (sel ? ICONS.check : "") + '</button>' +
                    '<div class="file-name-cell">' +
                      '<span class="file-icon' + (e.kind === "folder" ? " folder" : "") + '">' + icon + '</span>' +
                      '<span class="file-name-text">' + esc(e.name) + '</span>' +
                      tags.join("") +
                    '</div>' +
                    '<span class="file-cell-num tabular">' + (e.kind === "symlink" ? "—" : formatBytes(e.size)) + '</span>' +
                    '<span class="file-cell-num tabular col-ratio">' + esc(tab.isDiskImage ? (e.typeLabel || "—") : (e.size > 0 ? "省 " + ratio : "—")) + '</span>' +
                    '<span class="file-cell-num tabular">' + esc(e.mod.slice(5)) + '</span>' +
                  '</div>';
                }).join("")) +
          '</div>' +
          (tab.selectedPaths.length > 0
            ? '<div class="floating-selection-bar">' +
                '<span class="dock-count tabular">已选 ' + tab.selectedPaths.length + ' 项 · ' + formatBytes(selectedBytes) + '</span>' +
                '<span class="dock-divider"></span>' +
                '<button type="button" class="prism-btn quiet sm" id="dockPreviewBtn">' + ICONS.eye + '<span>预览</span></button>' +
                (!tab.isEmptyNew ? '<button type="button" class="prism-btn primary sm" id="dockExtractBtn">' + ICONS.extract + '<span>解压选中</span></button>' : '') +
                (tab.selectedPaths.length === 1 && !tab.isReadOnly ? '<button type="button" class="prism-btn quiet sm" id="dockRenameBtn">' + ICONS.edit + '<span>重命名</span></button>' : '') +
                (!tab.isReadOnly ? '<button type="button" class="prism-btn danger-soft sm" id="dockDeleteBtn">' + ICONS.trash + '<span>删除</span></button>' : '') +
                '<button type="button" class="prism-btn quiet sm icon-only" id="dockClearBtn" title="取消选择" aria-label="取消选择">' + ICONS.close + '</button>' +
              '</div>'
            : '') +
        '</div>';
    }

    // Inspector Drawer HTML
    const inspectorHTML = state.archive.inspectorOpen ? renderArchiveInspector(tab, selectedEntries, draftCount) : "";

    rootEl.innerHTML =
      sidebarHTML +
      '<section class="workbench-main">' +
        toolbarHTML +
        '<div class="workspace-split">' +
          '<div class="workspace-primary">' +
            dmgStripHTML +
            primaryContentHTML +
          '</div>' +
          inspectorHTML +
        '</div>' +
      '</section>';

    renderArchiveSidebarPod();
    bindArchiveEvents(tab, entries);
  }

  function renderArchiveInspector(tab, selectedEntries, draftCount) {
    const itab = state.archive.inspectorTab;
    let body = "";
    if (itab === "details") {
      if (selectedEntries.length === 1) {
        const e = selectedEntries[0];
        let previewBlock = "";
        if (e.preview === "swift") {
          previewBlock = '<pre class="preview-code"><span class="tok-com">// SPDX-License-Identifier: MIT</span>\n<span class="tok-kw">import</span> SwiftUI\n\n<span class="tok-kw">struct</span> ArchiveWorkbenchView: View {\n  <span class="tok-kw">let</span> sidebarWidth: CGFloat = <span class="tok-num">216</span>\n  <span class="tok-kw">var</span> title = <span class="tok-str">"PrismKit"</span>\n}</pre>';
        } else if (e.preview === "strings") {
          previewBlock = '<pre class="preview-code"><span class="tok-str">"归档工作台"</span> = <span class="tok-str">"Archive Workbench"</span>;\n<span class="tok-str">"智能解压"</span> = <span class="tok-str">"Smart Extract"</span>;\n<span class="tok-str">"下载中心"</span> = <span class="tok-str">"Downloads"</span>;</pre>';
        } else if (e.preview === "svg") {
          previewBlock = '<div class="preview-visual"><svg viewBox="0 0 64 64" width="64" height="64" fill="none"><rect x="4" y="4" width="56" height="56" rx="14" fill="var(--action-primary)"/><path d="M32 16l14 8v16l-14 8-14-8V24l14-8z" stroke="var(--on-action-primary)" stroke-width="3" stroke-linejoin="round"/><path d="M32 32l14-8M32 32v16M32 32L18 24" stroke="var(--on-action-primary)" stroke-width="2.5" opacity="0.7"/></svg></div>';
        } else if (e.preview === "app" && tab.appInfo) {
          previewBlock =
            '<div class="ratio-card">' +
              '<div class="pod-row"><div class="app-squircle sm">' + ICONS.app + '</div><strong style="font-size:12.5px">' + esc(tab.appInfo.bundleName) + '</strong></div>' +
              '<div class="insp-kv"><span class="insp-k">版本</span><span class="insp-v tabular">' + esc(tab.appInfo.version) + '</span>' +
              '<span class="insp-k">已安装</span><span class="insp-v tabular">v' + esc(tab.appInfo.installedVersion) + '</span>' +
              '<span class="insp-k">签名团队</span><span class="insp-v">' + esc(tab.appInfo.team) + '</span>' +
              '<span class="insp-k">系统要求</span><span class="insp-v tabular">' + esc(tab.appInfo.minOS) + '</span></div>' +
            '</div>';
        } else {
          previewBlock = '<pre class="preview-code"><span class="tok-com"># ' + esc(e.name) + '</span>\nWarm Graphite design tokens\nFlat hairline cards · Zero drop shadow\nFull Light &amp; Dark parity</pre>';
        }
        body =
          '<div class="insp-section">' +
            '<div class="insp-section-title"><span>快速预览</span><span class="prism-badge neutral">' + esc(e.kind === "app" ? "应用" : e.isDir ? "文件夹" : "文件") + '</span></div>' +
            '<div style="font-size:13px;font-weight:650" class="truncate">' + esc(e.name) + '</div>' +
            previewBlock +
          '</div>' +
          '<div class="insp-divider"></div>' +
          '<div class="insp-section">' +
            '<div class="insp-section-title"><span>条目元数据</span></div>' +
            '<div class="insp-kv">' +
              '<span class="insp-k">路径</span><span class="insp-v mono">' + esc(e.path) + '</span>' +
              '<span class="insp-k">原始大小</span><span class="insp-v tabular">' + formatBytes(e.size) + '</span>' +
              (!tab.isDiskImage && e.comp != null ? '<span class="insp-k">压缩后</span><span class="insp-v tabular">' + formatBytes(e.comp) + '</span>' : '') +
              '<span class="insp-k">修改日期</span><span class="insp-v tabular">' + esc(e.mod) + '</span>' +
            '</div>' +
            '<div style="display:flex;gap:6px;margin-top:4px">' +
              '<button type="button" class="prism-btn secondary sm flex-1" id="inspQuickLookBtn">' + ICONS.eye + '<span>QuickLook</span></button>' +
              (!tab.isEmptyNew ? '<button type="button" class="prism-btn primary sm flex-1" id="inspExtractOneBtn">' + ICONS.extract + '<span>单独提取</span></button>' : '') +
            '</div>' +
          '</div>';
      } else {
        const savedPct = tab.uncompressedTotal > 0 ? Math.max(0, ((1 - tab.compressedTotal / tab.uncompressedTotal) * 100)).toFixed(1) : "0.0";
        const ratioWidth = tab.uncompressedTotal > 0 ? Math.round((tab.compressedTotal / tab.uncompressedTotal) * 100) : 0;
        body =
          '<div class="insp-section">' +
            '<div class="insp-section-title"><span>归档摘要</span><span class="prism-badge neutral">' + esc(tab.format.toUpperCase()) + '</span></div>' +
            '<div style="font-size:13px;font-weight:650" class="truncate">' + esc(tab.title) + '</div>' +
            '<div class="ratio-card">' +
              '<div style="display:flex;justify-content:space-between;font-size:11.5px">' +
                '<span class="tabular secondary">' + formatBytes(tab.uncompressedTotal) + ' → <strong style="color:var(--text-primary)">' + formatBytes(tab.compressedTotal) + '</strong></span>' +
                '<span class="tabular" style="font-weight:650;color:var(--status-safe-text)">省 ' + savedPct + '%</span>' +
              '</div>' +
              '<div class="ratio-bar"><div class="ratio-bar-fill" style="width:' + Math.min(100, ratioWidth) + '%"></div></div>' +
              '<div class="pod-meta tabular">共 ' + tab.entries.length + ' 项 · ' + (tab.isReadOnly ? "只读挂载" : "可编辑暂存") + '</div>' +
            '</div>' +
          '</div>' +
          '<div class="insp-divider"></div>' +
          '<div class="insp-section">' +
            '<div class="insp-section-title"><span>安全校验</span></div>' +
            '<div class="insp-kv">' +
              '<span class="insp-k">路径防护</span><span class="insp-v" style="color:var(--status-safe-text)">Zip Slip 校验开启</span>' +
              '<span class="insp-k">加密状态</span><span class="insp-v">' + (tab.password ? "AES-256 已设置" : (tab.entries.some((e) => e.encrypted) ? "含加密条目" : "未加密")) + '</span>' +
            '</div>' +
            '<button type="button" class="prism-btn secondary sm" id="inspVerifyArcBtn" style="margin-top:4px">' + ICONS.shield + '<span>校验归档完整性</span></button>' +
          '</div>' +
          '<div class="insp-divider"></div>' +
          '<div class="insp-section"><div class="pod-meta">单击或勾选文件可在上方直接预览代码、图标、Markdown 或 .app 签名信息。</div></div>';
      }
    } else if (itab === "packaging") {
      const fmts = ["7z", "zip", "tar.zst", "tar.gz"];
      const levels = [
        { id: "store", label: "存储" },
        { id: "fast", label: "快速" },
        { id: "normal", label: "标准" },
        { id: "ultra", label: "极限" }
      ];
      body =
        '<div class="insp-section">' +
          '<div class="insp-section-title"><span>输出格式</span></div>' +
          (tab.isReadOnly ? '<div class="pod-meta" style="color:var(--status-check-text)">当前为只读格式，修改参数后将另存为新归档。</div>' : '') +
          '<div class="pill-group">' + fmts.map((f) => '<button type="button" class="choice-pill' + (tab.format === f ? " active" : "") + '" data-pkg-fmt="' + f + '">' + f.toUpperCase() + '</button>').join("") + '</div>' +
        '</div>' +
        '<div class="insp-section">' +
          '<div class="insp-section-title"><span>压缩等级</span></div>' +
          '<div class="pill-group">' + levels.map((l) => '<button type="button" class="choice-pill' + (tab.compressionLevel === l.id ? " active" : "") + '" data-pkg-lvl="' + l.id + '">' + l.label + '</button>').join("") + '</div>' +
        '</div>' +
        '<div class="insp-section">' +
          '<label class="field-label" for="arcSplitInput">分卷大小（如 100m / 1g）</label>' +
          '<input class="prism-input mono" id="arcSplitInput" placeholder="留空表示单文件" value="' + esc(tab.splitSize) + '">' +
        '</div>' +
        '<div class="toggle-row">' +
          '<div><div class="t-title">排除 .DS_Store 与系统文件</div><div class="t-sub">跳过 __MACOSX 与 AppleDouble</div></div>' +
          '<button type="button" class="switch' + (tab.excludeHidden ? " on" : "") + '" id="arcHideToggle" role="switch" aria-checked="' + tab.excludeHidden + '"></button>' +
        '</div>' +
        '<div class="insp-divider"></div>' +
        '<div class="insp-section">' +
          '<div class="insp-section-title"><span>加密保护（AES-256）</span></div>' +
          '<input type="password" class="prism-input" id="arcPwdInput" placeholder="留空表示不加密" value="' + esc(tab.password) + '">' +
          '<div class="toggle-row" style="margin-top:4px">' +
            '<div><div class="t-title">加密文件列表头 (-mhe)</div><div class="t-sub">隐藏压缩包内文件名</div></div>' +
            '<button type="button" class="switch' + (tab.encryptHeaders && tab.password ? " on" : "") + '" id="arcMheToggle" ' + (tab.password ? "" : "disabled") + ' role="switch"></button>' +
          '</div>' +
        '</div>';
    } else {
      const paramChanged = tab.format !== tab.initialFormat || tab.compressionLevel !== tab.initialLevel || tab.password || tab.splitSize;
      body =
        '<div class="insp-section">' +
          '<div class="insp-section-title"><span>草稿改动清单</span><span class="tabular">' + draftCount + ' 项</span></div>' +
          '<div style="display:flex;gap:6px">' +
            '<button type="button" class="prism-btn secondary sm flex-1" id="draftAddSampleBtn"' + (tab.isReadOnly ? " disabled" : "") + '>' + ICONS.plus + '<span>添加示例</span></button>' +
            '<button type="button" class="prism-btn secondary sm flex-1" id="draftNewFolderBtn"' + (tab.isReadOnly ? " disabled" : "") + '>' + ICONS.folder + '<span>新建目录</span></button>' +
          '</div>' +
        '</div>' +
        (draftCount === 0
          ? '<div class="file-empty" style="padding:26px 8px">' + ICONS.checkCircle + '<span style="font-size:12px">暂无待保存改动</span></div>'
          : '<div style="display:flex;flex-direction:column;gap:6px">' +
              tab.drafts.map((d) =>
                '<div class="draft-item">' +
                  '<span class="draft-sigil ' + d.type + '">' + (d.type === "add" ? "+" : d.type === "del" ? "−" : "~") + '</span>' +
                  '<div class="flex-1"><div style="font-size:11.5px;font-weight:600" class="truncate">' + esc(d.target || d.path) + '</div><div class="pod-meta truncate">' + esc(d.label + (d.type === "ren" ? " · 原: " + d.path : "")) + '</div></div>' +
                  '<button type="button" class="prism-btn quiet xs" data-draft-revert="' + d.id + '">还原</button>' +
                '</div>'
              ).join("") +
              (paramChanged
                ? '<div class="draft-item">' +
                    '<span class="draft-sigil cfg">' + ICONS.sliders + '</span>' +
                    '<div class="flex-1"><div style="font-size:11.5px;font-weight:600">打包参数已调整</div><div class="pod-meta">' + esc(tab.format.toUpperCase() + " · " + tab.compressionLevel + (tab.password ? " · AES-256" : "")) + '</div></div>' +
                    '<button type="button" class="prism-btn quiet xs" id="draftResetParamsBtn">重置</button>' +
                  '</div>'
                : '') +
            '</div>' +
            '<div style="display:flex;gap:6px;margin-top:auto;padding-top:8px">' +
              '<button type="button" class="prism-btn secondary sm flex-1" id="draftDiscardBtn">放弃全部</button>' +
              '<button type="button" class="prism-btn primary sm flex-1" id="draftSaveBtn">保存 ⌘S</button>' +
            '</div>');
    }

    return '<aside class="inspector-drawer" aria-label="右侧检查器">' +
      '<div class="inspector-header">' +
        '<div class="inspector-tabs" role="tablist">' +
          '<button type="button" class="insp-tab' + (itab === "details" ? " active" : "") + '" data-arc-insp="details">详情 / 预览</button>' +
          '<button type="button" class="insp-tab' + (itab === "packaging" ? " active" : "") + '" data-arc-insp="packaging">打包参数</button>' +
          '<button type="button" class="insp-tab' + (itab === "drafts" ? " active" : "") + '" data-arc-insp="drafts">草稿' + (draftCount ? " (" + draftCount + ")" : "") + '</button>' +
        '</div>' +
        '<button type="button" class="prism-btn quiet xs icon-only" id="arcCloseInspectorBtn" aria-label="收起检查器">' + ICONS.close + '</button>' +
      '</div>' +
      '<div class="inspector-body">' + body + '</div>' +
    '</aside>';
  }

  function bindArchiveEvents(tab, entries) {
    // Document tabs
    titlebarContent.querySelectorAll("[data-tab-id]").forEach((el) => {
      el.addEventListener("click", (e) => {
        if (e.target.closest("[data-tab-close]")) return;
        state.archive.activeTabId = el.dataset.tabId;
        state.archive.scenario = el.dataset.tabId === "tab-dmg" ? "dmg" : el.dataset.tabId === "tab-new" ? "empty" : "normal";
        render();
      });
    });
    titlebarContent.querySelectorAll("[data-tab-close]").forEach((el) => {
      el.addEventListener("click", (e) => {
        e.stopPropagation();
        const id = el.dataset.tabClose;
        state.archive.tabs = state.archive.tabs.filter((t) => t.id !== id);
        if (state.archive.activeTabId === id && state.archive.tabs.length) {
          state.archive.activeTabId = state.archive.tabs[0].id;
        }
        render();
        showToast("已关闭标签", "info");
      });
    });
    const addTabBtn = document.getElementById("addArcTabBtn");
    if (addTabBtn) {
      addTabBtn.addEventListener("click", () => {
        const id = "tab-" + Date.now();
        state.archive.tabs.push({
          id, title: "未命名归档", isDiskImage: false, isReadOnly: false, isEmptyNew: true,
          format: "7z", compressionLevel: "normal", splitSize: "", excludeHidden: true,
          password: "", encryptHeaders: false, initialFormat: "7z", initialLevel: "normal",
          uncompressedTotal: 0, compressedTotal: 0, currentFolder: "", searchQuery: "",
          sortKey: "name", sortAsc: true, selectedPaths: [], appStageCollapsed: false,
          appInstallState: "idle", appInstallProgress: 0, entries: [], drafts: []
        });
        state.archive.activeTabId = id;
        state.archive.scenario = "empty";
        render();
      });
    }

    // Folder tree & Breadcrumbs
    rootEl.querySelectorAll("[data-folder]").forEach((btn) => {
      btn.addEventListener("click", () => {
        tab.currentFolder = btn.dataset.folder;
        tab.searchQuery = "";
        tab.selectedPaths = [];
        render();
      });
    });

    // Presets collapse
    const tp = document.getElementById("togglePresetsBtn");
    if (tp) tp.addEventListener("click", () => { state.archive.presetsCollapsed = !state.archive.presetsCollapsed; render(); });
    rootEl.querySelectorAll("[data-preset-extract]").forEach((btn) => {
      btn.addEventListener("click", () => {
        const mode = btn.dataset.presetExtract;
        const dest = mode === "desktop" ? "~/Desktop" : mode === "choose" ? "自选目录" : "当前同目录";
        startArchiveTask(tab.title, "解压", dest);
      });
    });
    rootEl.querySelectorAll("[data-preset-pack]").forEach((btn) => {
      btn.addEventListener("click", () => {
        const p = btn.dataset.presetPack;
        tab.format = p === "zip" ? "zip" : "7z";
        if (p === "enc") tab.password = "demo-pass-2026";
        state.archive.inspectorOpen = true;
        state.archive.inspectorTab = "packaging";
        showToast("已应用打包预设：" + (p === "zip" ? "兼容 ZIP" : p === "enc" ? "AES-256 加密 7z" : "标准 7z"), "safe");
        render();
      });
    });

    // Search
    const search = document.getElementById("arcSearchInput");
    if (search) {
      search.addEventListener("input", () => {
        tab.searchQuery = search.value;
        render();
        const next = document.getElementById("arcSearchInput");
        if (next) { next.focus(); next.setSelectionRange(next.value.length, next.value.length); }
      });
    }
    const clrSearch = document.getElementById("arcClearSearchBtn");
    if (clrSearch) clrSearch.addEventListener("click", () => { tab.searchQuery = ""; render(); });

    // Toolbar buttons
    const openDrafts = document.getElementById("openDraftsBtn");
    if (openDrafts) openDrafts.addEventListener("click", () => { state.archive.inspectorOpen = true; state.archive.inspectorTab = "drafts"; render(); });
    const togInsp = document.getElementById("arcToggleInspectorBtn");
    if (togInsp) togInsp.addEventListener("click", () => { state.archive.inspectorOpen = !state.archive.inspectorOpen; render(); });
    const clsInsp = document.getElementById("arcCloseInspectorBtn");
    if (clsInsp) clsInsp.addEventListener("click", () => { state.archive.inspectorOpen = false; render(); });

    const moreBtn = document.getElementById("arcMoreBtn");
    if (moreBtn) {
      moreBtn.addEventListener("click", () => {
        openPopoverMenu(moreBtn, [
          { label: "校验归档完整性", onClick: () => showToast("7zz 校验通过：0 错误", "safe") },
          { label: "新建包内文件夹", onClick: () => addSampleFolder(tab) },
          { label: "添加示例文件", onClick: () => addSampleFile(tab) },
          { sep: true },
          { label: "另存为…", hint: "⇧⌘S", onClick: () => startArchiveTask(tab.title, "另存打包", tab.title.replace(/\.[^.]+$/, "") + "-copy." + tab.format) },
          { label: "放弃草稿改动", danger: true, onClick: () => { tab.drafts = []; tab.format = tab.initialFormat; tab.compressionLevel = tab.initialLevel; tab.password = ""; tab.splitSize = ""; render(); showToast("已还原草稿改动", "info"); } }
        ]);
      });
    }

    const smartBtn = document.getElementById("arcSmartExtractBtn");
    if (smartBtn) smartBtn.addEventListener("click", () => startArchiveTask(tab.title, "解压", tab.selectedPaths.length ? "已选 " + tab.selectedPaths.length + " 项 → 同目录" : "智能防覆盖 → 同目录"));
    const extMenu = document.getElementById("arcExtractMenuBtn");
    if (extMenu) {
      extMenu.addEventListener("click", () => {
        openPopoverMenu(extMenu, [
          { label: "智能解压到同目录", hint: "⌘E", onClick: () => startArchiveTask(tab.title, "解压", "当前同目录") },
          { label: "解压到下载目录", onClick: () => startArchiveTask(tab.title, "解压", "~/Downloads") },
          { label: "解压到桌面", onClick: () => startArchiveTask(tab.title, "解压", "~/Desktop") },
          { sep: true },
          { label: "选择目标文件夹…", hint: "⇧⌘E", onClick: () => startArchiveTask(tab.title, "解压", "自定义目录") }
        ]);
      });
    }
    const extAll = document.getElementById("arcExtractAllBtn");
    if (extAll) extAll.addEventListener("click", () => startArchiveTask(tab.title, "提取全部", "~/Downloads/Raycast"));
    const savePrimary = document.getElementById("arcPrimarySaveBtn");
    if (savePrimary) savePrimary.addEventListener("click", () => {
      if (!tab.entries.length) { showToast("请先载入或拖入文件再打包", "check"); return; }
      startArchiveTask(tab.title, "打包", tab.title + "." + tab.format);
    });

    // DMG drag-and-drop install strip
    const runDmgInstall = () => {
      if (tab.appInstallState === "installing" || tab.appInstallState === "installed") return;
      tab.appInstallState = "installing";
      tab.appInstallProgress = 12;
      render();
      const iv = setInterval(() => {
        tab.appInstallProgress += 24;
        if (tab.appInstallProgress >= 100) {
          clearInterval(iv);
          tab.appInstallProgress = 100;
          tab.appInstallState = "installed";
          showToast("已安全安装 Raycast v" + tab.appInfo.version + " 到 /Applications", "safe");
        }
        render();
      }, 240);
    };
    const qInst = document.getElementById("arcQuickInstallBtn");
    if (qInst) qInst.addEventListener("click", runDmgInstall);
    const dmgCol = document.getElementById("dmgCollapseBtn");
    if (dmgCol) dmgCol.addEventListener("click", () => { tab.appStageCollapsed = !tab.appStageCollapsed; render(); });
    const dmgTry = document.getElementById("dmgTryRunBtn");
    if (dmgTry) dmgTry.addEventListener("click", () => showToast("已在临时沙盒挂载并试运行 Raycast", "info"));
    const dmgLaunch = document.getElementById("dmgLaunchBtn");
    if (dmgLaunch) dmgLaunch.addEventListener("click", () => showToast("正在启动 /Applications/Raycast.app", "safe"));
    const dmgEject = document.getElementById("dmgEjectBtn");
    if (dmgEject) dmgEject.addEventListener("click", () => showToast("已安全卸载 Raycast-1.88.dmg 镜像", "info"));

    const dragTile = document.getElementById("dmgDragTile");
    const dropZone = document.getElementById("dmgDropZone");
    if (dragTile && dropZone) {
      dragTile.addEventListener("dragstart", (e) => {
        if (e.dataTransfer) e.dataTransfer.setData("text/plain", "Raycast.app");
      });
      dropZone.addEventListener("dragover", (e) => {
        e.preventDefault();
        if (tab.appInstallState === "idle") {
          tab.appInstallState = "dragover";
          dropZone.classList.add("drag-over");
        }
      });
      dropZone.addEventListener("dragleave", () => {
        if (tab.appInstallState === "dragover") {
          tab.appInstallState = "idle";
          dropZone.classList.remove("drag-over");
        }
      });
      dropZone.addEventListener("drop", (e) => {
        e.preventDefault();
        runDmgInstall();
      });
    }

    // Empty Hero actions
    const loadSamples = document.getElementById("heroLoadSamplesBtn");
    if (loadSamples) {
      loadSamples.addEventListener("click", () => {
        tab.isEmptyNew = false;
        tab.entries = [
          { path: "设计稿-v3.fig", name: "设计稿-v3.fig", isDir: false, kind: "image", size: 28400000, comp: 21200000, mod: "2026-12-27 20:10", staged: "add", preview: "svg" },
          { path: "PrismKit-Notes.md", name: "PrismKit-Notes.md", isDir: false, kind: "file", size: 6800, comp: 2100, mod: "2026-12-27 21:05", staged: "add", preview: "md" },
          { path: "Config.swift", name: "Config.swift", isDir: false, kind: "code", size: 18400, comp: 4900, mod: "2026-12-27 19:42", staged: "add", preview: "swift" }
        ];
        tab.uncompressedTotal = 28425200;
        tab.compressedTotal = 21207000;
        tab.drafts = tab.entries.map((e, i) => ({ id: "init-" + i, type: "add", path: e.path, target: e.name, label: "新增文件" }));
        render();
        showToast("已载入 3 个示例文件到打包草稿", "safe");
      });
    }
    const open7z = document.getElementById("heroOpen7zBtn");
    if (open7z) open7z.addEventListener("click", () => { state.archive.activeTabId = "tab-7z"; state.archive.scenario = "normal"; render(); });

    // Sort headers
    rootEl.querySelectorAll("[data-sort]").forEach((btn) => {
      btn.addEventListener("click", () => {
        const key = btn.dataset.sort;
        if (tab.sortKey === key) tab.sortAsc = !tab.sortAsc;
        else { tab.sortKey = key; tab.sortAsc = true; }
        render();
      });
    });

    // Select all
    const selAll = document.getElementById("arcSelectAllBtn");
    if (selAll) {
      selAll.addEventListener("click", () => {
        const allSel = entries.length && entries.every((e) => tab.selectedPaths.includes(e.path));
        tab.selectedPaths = allSel ? [] : entries.map((e) => e.path);
        render();
      });
    }

    // Table row click / check / dblclick
    rootEl.querySelectorAll("[data-entry-check]").forEach((btn) => {
      btn.addEventListener("click", (e) => {
        e.stopPropagation();
        const p = btn.dataset.entryCheck;
        if (tab.selectedPaths.includes(p)) tab.selectedPaths = tab.selectedPaths.filter((x) => x !== p);
        else tab.selectedPaths.push(p);
        render();
      });
    });
    rootEl.querySelectorAll("[data-entry-path]").forEach((row) => {
      row.addEventListener("click", (e) => {
        if (e.target.closest("[data-entry-check]")) return;
        const p = row.dataset.entryPath;
        if (e.metaKey || e.ctrlKey) {
          if (tab.selectedPaths.includes(p)) tab.selectedPaths = tab.selectedPaths.filter((x) => x !== p);
          else tab.selectedPaths.push(p);
        } else {
          tab.selectedPaths = [p];
          state.archive.inspectorTab = "details";
          state.archive.inspectorOpen = true;
        }
        render();
      });
      row.addEventListener("dblclick", () => {
        const p = row.dataset.entryPath;
        const entry = tab.entries.find((x) => x.path === p);
        if (!entry) return;
        if (entry.kind === "folder") {
          tab.currentFolder = p;
          tab.searchQuery = "";
          tab.selectedPaths = [];
          render();
        } else if (entry.kind === "app") {
          tab.appStageCollapsed = false;
          render();
          showToast("已展开应用安装条，可拖入右侧或点击「一键安装」", "info");
        } else {
          state.archive.inspectorOpen = true;
          state.archive.inspectorTab = "details";
          tab.selectedPaths = [p];
          render();
          showToast("正在快速预览 " + entry.name, "info");
        }
      });
    });

    // Multi-select dock
    const bindId = (id, fn) => { const el = document.getElementById(id); if (el) el.addEventListener("click", fn); };
    bindId("dockPreviewBtn", () => { state.archive.inspectorOpen = true; state.archive.inspectorTab = "details"; render(); showToast("QuickLook 预览已打开", "info"); });
    bindId("dockExtractBtn", () => startArchiveTask(tab.title, "局部解压", "已选 " + tab.selectedPaths.length + " 项"));
    bindId("dockRenameBtn", () => {
      const p = tab.selectedPaths[0];
      const e = tab.entries.find((x) => x.path === p);
      if (!e) return;
      const newName = e.name.includes(".") ? e.name.replace(/(\.[^.]+)$/, "-renamed$1") : e.name + "-renamed";
      tab.drafts.push({ id: "ren-" + Date.now(), type: "ren", path: e.path, target: newName, label: "重命名" });
      e.name = newName;
      e.staged = "ren";
      state.archive.inspectorOpen = true;
      state.archive.inspectorTab = "drafts";
      render();
      showToast("已暂存重命名（按 ⌘S 保存生效）", "check");
    });
    bindId("dockDeleteBtn", () => {
      const toDel = tab.selectedPaths.slice();
      toDel.forEach((p) => {
        tab.drafts.push({ id: "del-" + Date.now() + Math.random(), type: "del", path: p, target: p.split("/").pop(), label: "标记删除" });
      });
      tab.entries = tab.entries.filter((e) => !toDel.includes(e.path));
      tab.selectedPaths = [];
      state.archive.inspectorOpen = true;
      state.archive.inspectorTab = "drafts";
      render();
      showToast("已暂存删除 " + toDel.length + " 项（保存前可随时还原）", "check");
    });
    bindId("dockClearBtn", () => { tab.selectedPaths = []; render(); });

    // Inspector Tabs & controls
    rootEl.querySelectorAll("[data-arc-insp]").forEach((btn) => {
      btn.addEventListener("click", () => { state.archive.inspectorTab = btn.dataset.arcInsp; render(); });
    });
    bindId("inspQuickLookBtn", () => showToast("已打开系统 QuickLook 预览面板", "info"));
    bindId("inspExtractOneBtn", () => startArchiveTask(tab.selectedPaths[0] || tab.title, "提取", "当前同目录"));
    bindId("inspVerifyArcBtn", () => showToast("7zz 完整性校验通过（CRC32 一致）", "safe"));

    rootEl.querySelectorAll("[data-pkg-fmt]").forEach((btn) => {
      btn.addEventListener("click", () => { tab.format = btn.dataset.pkgFmt; render(); });
    });
    rootEl.querySelectorAll("[data-pkg-lvl]").forEach((btn) => {
      btn.addEventListener("click", () => { tab.compressionLevel = btn.dataset.pkgLvl; render(); });
    });
    const splitInput = document.getElementById("arcSplitInput");
    if (splitInput) splitInput.addEventListener("input", () => { tab.splitSize = splitInput.value; });
    const pwdInput = document.getElementById("arcPwdInput");
    if (pwdInput) pwdInput.addEventListener("input", () => {
      const had = Boolean(tab.password);
      tab.password = pwdInput.value;
      if (had !== Boolean(tab.password)) {
        render();
        const next = document.getElementById("arcPwdInput");
        if (next) { next.focus(); next.setSelectionRange(next.value.length, next.value.length); }
      }
    });
    bindId("arcHideToggle", () => { tab.excludeHidden = !tab.excludeHidden; render(); });
    bindId("arcMheToggle", () => { if (tab.password) { tab.encryptHeaders = !tab.encryptHeaders; render(); } });

    bindId("draftAddSampleBtn", () => addSampleFile(tab));
    bindId("draftNewFolderBtn", () => addSampleFolder(tab));
    rootEl.querySelectorAll("[data-draft-revert]").forEach((btn) => {
      btn.addEventListener("click", () => {
        tab.drafts = tab.drafts.filter((d) => d.id !== btn.dataset.draftRevert);
        render();
        showToast("已还原该项草稿改动", "info");
      });
    });
    bindId("draftResetParamsBtn", () => {
      tab.format = tab.initialFormat;
      tab.compressionLevel = tab.initialLevel;
      tab.password = "";
      tab.splitSize = "";
      render();
    });
    bindId("draftDiscardBtn", () => {
      tab.drafts = [];
      tab.format = tab.initialFormat;
      tab.compressionLevel = tab.initialLevel;
      tab.password = "";
      tab.splitSize = "";
      render();
      showToast("已放弃全部草稿改动", "info");
    });
    bindId("draftSaveBtn", () => {
      tab.drafts = [];
      tab.initialFormat = tab.format;
      tab.initialLevel = tab.compressionLevel;
      tab.entries.forEach((e) => { delete e.staged; });
      startArchiveTask(tab.title, "写入保存", tab.title);
      render();
    });
  }

  function addSampleFile(tab) {
    const name = "changelog-" + (Math.floor(Math.random() * 90) + 10) + ".md";
    const full = tab.currentFolder ? tab.currentFolder + "/" + name : name;
    tab.isEmptyNew = false;
    tab.entries.push({ path: full, name, isDir: false, kind: "file", size: 4200, comp: 1650, mod: "2026-12-27 23:40", staged: "add", preview: "md" });
    tab.drafts.push({ id: "add-" + Date.now(), type: "add", path: full, target: full, label: "新增文件" });
    tab.uncompressedTotal += 4200;
    tab.compressedTotal += 1650;
    render();
    showToast("已暂存新增 " + name, "safe");
  }

  function addSampleFolder(tab) {
    const name = "assets-" + (Math.floor(Math.random() * 90) + 10);
    const full = tab.currentFolder ? tab.currentFolder + "/" + name : name;
    tab.isEmptyNew = false;
    tab.entries.push({ path: full, name, isDir: true, kind: "folder", size: 0, comp: 0, mod: "2026-12-27 23:40", staged: "add" });
    tab.drafts.push({ id: "fld-" + Date.now(), type: "add", path: full, target: full, label: "新建目录" });
    render();
    showToast("已暂存新建文件夹 " + name, "safe");
  }

  // ==================== Download Workbench Helpers ====================
  function getFilteredDownloads() {
    const d = state.download;
    const q = d.searchQuery.trim().toLowerCase();
    return d.tasks.filter((t) => {
      if (d.filterGroup === "active" && !["active", "verifying", "paused"].includes(t.status)) return false;
      if (d.filterGroup === "completed" && t.status !== "completed") return false;
      if (d.filterGroup === "failed" && t.status !== "failed") return false;
      if (d.filterOrigin && t.origin !== d.filterOrigin) return false;
      if (q && !(t.title.toLowerCase().includes(q) || t.source.toLowerCase().includes(q) || t.url.toLowerCase().includes(q))) return false;
      return true;
    });
  }

  function buildSparklineSVG(values) {
    const w = 188, h = 28;
    const maxV = Math.max(20, ...values, state.download.speedLimitMBps > 0 ? state.download.speedLimitMBps * 1.15 : 0);
    const pts = values.map((v, i) => {
      const x = (i / Math.max(1, values.length - 1)) * w;
      const y = h - 3 - Math.min(1, v / maxV) * (h - 6);
      return [x.toFixed(1), y.toFixed(1)];
    });
    const line = pts.map((p, i) => (i === 0 ? "M" : "L") + p[0] + "," + p[1]).join(" ");
    const area = line + " L" + w + "," + h + " L0," + h + " Z";
    return '<svg viewBox="0 0 ' + w + ' ' + h + '" width="100%" height="100%" preserveAspectRatio="none">' +
      '<path d="' + area + '" fill="var(--chart-sky-soft)"/>' +
      '<path d="' + line + '" fill="none" stroke="var(--chart-sky)" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"/>' +
    '</svg>';
  }

  function getTotalDownloadSpeed() {
    return state.download.tasks.reduce((sum, t) => sum + (t.status === "active" ? t.speed : 0), 0);
  }

  function getTotalActiveConns() {
    return state.download.tasks.reduce((sum, t) => sum + (t.status === "active" ? t.connections : 0), 0);
  }

  function taskIconSVG(t) {
    if (t.origin === "magnet") return ICONS.magnet;
    if (t.origin === "local_model") return ICONS.cpu;
    if (t.origin === "system") return ICONS.spark;
    if (/\.(7z|zip|rar|tar|gz)$/i.test(t.title)) return ICONS.archive;
    if (/\.(dmg|iso|pkg)$/i.test(t.title)) return ICONS.dmg;
    return ICONS.file;
  }

  function sourceBadgeTone(origin) {
    if (origin === "magnet") return "check";
    if (origin === "system") return "safe";
    if (origin === "local_model") return "info";
    return "neutral";
  }

  function isArchiveFile(name) {
    return /\.(dmg|7z|zip|rar|tar|tgz|txz|zst)$/i.test(name);
  }

  function renderDownloadRowInner(t) {
    const pct = t.totalBytes > 0 ? Math.min(100, (t.completedBytes / t.totalBytes) * 100) : 0;
    const isAria = t.engine === "aria2";
    const statusClass = t.status === "completed" ? "safe" : t.status === "failed" ? "danger" : t.status === "paused" ? "paused" : t.status === "verifying" ? "verifying" : "";
    const eta = t.status === "active" && t.speed > 0 && t.totalBytes > t.completedBytes
      ? formatETA((t.totalBytes - t.completedBytes) / t.speed) : "";
    let metaText = "";
    if (t.status === "active") {
      metaText = formatBytes(t.completedBytes) + " / " + formatBytes(t.totalBytes) + " · " + pct.toFixed(1) + "%" +
        (t.childFiles > 1 ? " · " + t.completedFiles + "/" + t.childFiles + " 文件" : "") +
        (eta ? " · " + eta : "") + " · " + t.connections + " 连接";
    } else if (t.status === "verifying") {
      metaText = formatBytes(t.totalBytes) + " · 正在校验 SHA-256…";
    } else if (t.status === "paused") {
      metaText = formatBytes(t.completedBytes) + " / " + formatBytes(t.totalBytes) + " · " + pct.toFixed(1) + "% · 已暂停（断点已保留）";
    } else if (t.status === "completed") {
      metaText = formatBytes(t.totalBytes) + (t.verifiedSHA ? " · SHA-256 已校验" : "") + " · 已完成";
    } else {
      metaText = "下载失败 · " + (t.errorMessage || "请查看诊断详情");
    }

    const progHTML = isAria && t.status !== "verifying"
      ? '<div class="dl-progress-track">' + t.pieces.slice(0, 32).map((p, idx) => {
          const idx2 = idx * 2;
          const st = t.pieces[idx2] === "done" && t.pieces[idx2 + 1] === "done" ? "done"
            : (t.pieces[idx2] === "active" || t.pieces[idx2 + 1] === "active") && t.status === "active" ? "active" : "empty";
          return '<span class="dl-seg ' + st + (st === "done" && statusClass ? " " + statusClass : "") + '"></span>';
        }).join("") + '</div>'
      : '<div class="dl-bar-linear"><div class="dl-bar-fill ' + statusClass + '" style="width:' + pct.toFixed(1) + '%"></div></div>';

    // Hover action buttons ALWAYS sit beside (never replace!) the speed readout
    let actionBtns = "";
    if (t.status === "active") {
      actionBtns += '<button type="button" class="prism-btn secondary xs icon-only" data-dl-act="pause" data-dl-id="' + t.id + '" title="暂停">' + ICONS.pause + '</button>';
    } else if (t.status === "paused") {
      actionBtns += '<button type="button" class="prism-btn primary xs icon-only" data-dl-act="resume" data-dl-id="' + t.id + '" title="继续">' + ICONS.play + '</button>';
    } else if (t.status === "failed") {
      actionBtns += '<button type="button" class="prism-btn primary xs" data-dl-act="resume" data-dl-id="' + t.id + '">' + ICONS.retry + '<span>重试</span></button>';
      if (t.errorCode === "signed_url_expired") {
        actionBtns += '<button type="button" class="prism-btn secondary xs" data-dl-act="refresh-url" data-dl-id="' + t.id + '">更新链接</button>';
      }
    } else if (t.status === "completed" && isArchiveFile(t.title)) {
      actionBtns += '<button type="button" class="prism-btn secondary xs" data-dl-act="open-archive" data-dl-id="' + t.id + '">' + ICONS.archive + '<span>归档打开</span></button>';
    }
    actionBtns += '<button type="button" class="prism-btn quiet xs icon-only" data-dl-act="inspect" data-dl-id="' + t.id + '" title="详情">' + ICONS.sidebarRight + '</button>';
    actionBtns += '<button type="button" class="prism-btn quiet xs icon-only" data-dl-act="delete" data-dl-id="' + t.id + '" title="删除">' + ICONS.trash + '</button>';

    return { progHTML, metaText, actionBtns, speedText: t.status === "active" ? formatSpeed(t.speed) : (t.status === "verifying" ? "校验中" : "") };
  }

  function renderDownloadWorkbench() {
    const d = state.download;
    titlebarEl.className = "mac-titlebar download-mode";
    titlebarContent.innerHTML =
      '<div class="toolbar-spacer"></div>' +
      '<div class="titlebar-dl-meta tabular">' +
        '<span class="status-dot ' + (d.scenario === "warning" ? "check" : "safe") + '"></span>' +
        '<span>' + (d.scenario === "warning" ? "原生单连接回退中" : "aria2c 1.37.0 · 127.0.0.1:6800") + '</span>' +
      '</div>';

    const totalTasks = d.tasks.length;
    const activeTasks = d.tasks.filter((t) => ["active", "verifying", "paused"].includes(t.status)).length;
    const doneTasks = d.tasks.filter((t) => t.status === "completed").length;
    const failedTasks = d.tasks.filter((t) => t.status === "failed").length;
    const filtered = getFilteredDownloads();
    const totalSpeed = getTotalDownloadSpeed();
    const totalConns = getTotalActiveConns();
    const activeCount = d.tasks.filter((t) => t.status === "active").length;
    const inspTask = d.tasks.find((t) => t.id === d.activeInspectorId) || null;

    const sidebarHTML =
      '<aside class="workbench-sidebar download-sidebar">' +
        '<div class="sidebar-brand">' +
          '<span class="sidebar-brand-icon">' + ICONS.download + '</span>' +
          '<div><div class="sidebar-brand-title">下载中心</div><div class="sidebar-brand-sub tabular">' + (d.speedLimitMBps > 0 ? "限速 " + d.speedLimitMBps + " MB/s" : "不限速 · 自动释放") + '</div></div>' +
        '</div>' +
        '<div class="sidebar-scroll">' +
          '<div class="sidebar-section">' +
            '<div class="sidebar-section-header"><span>任务状态</span></div>' +
            sidebarDlBtn("all", null, ICONS.tray, "全部", totalTasks, false, false) +
            sidebarDlBtn("active", null, ICONS.download, "进行中", activeTasks, activeCount > 0, false) +
            sidebarDlBtn("completed", null, ICONS.checkCircle, "已完成", doneTasks, false, false) +
            sidebarDlBtn("failed", null, ICONS.alertCircle, "异常", failedTasks, false, failedTasks > 0) +
          '</div>' +
          '<div class="sidebar-section">' +
            '<div class="sidebar-section-header"><span>来源分组</span></div>' +
            sidebarDlBtn("all", "manual", ICONS.link, "手动下载", d.tasks.filter((t) => t.origin === "manual").length, false, false) +
            sidebarDlBtn("all", "local_model", ICONS.cpu, "本地模型", d.tasks.filter((t) => t.origin === "local_model").length, false, false) +
            sidebarDlBtn("all", "system", ICONS.spark, "系统与组件", d.tasks.filter((t) => t.origin === "system").length, false, false) +
            sidebarDlBtn("all", "magnet", ICONS.magnet, "磁力 / BT", d.tasks.filter((t) => t.origin === "magnet").length, false, false) +
          '</div>' +
        '</div>' +
        '<div class="sidebar-pod-wrap">' +
          '<div class="sidebar-pod">' +
            '<div class="pod-row" style="justify-content:space-between">' +
              '<div class="pod-row"><span class="status-dot ' + (d.scenario === "warning" ? "check" : activeCount ? "safe" : "neutral") + '"></span><span class="pod-title">' + (d.scenario === "warning" ? "原生回退" : activeCount ? "aria2 运行中" : "空闲待命") + '</span></div>' +
              '<span class="pod-meta tabular" id="dlPodConns">' + activeCount + ' 活跃 · ' + totalConns + ' 连接</span>' +
            '</div>' +
            '<div class="pod-speed tabular" id="dlPodSpeed">' + (activeCount ? "↓ " + formatSpeed(totalSpeed) : "无活跃下载") + '</div>' +
            '<div class="sparkline-wrap" id="dlSparkline">' + buildSparklineSVG(d.sparkHistory) + '</div>' +
            '<div class="pod-row" style="justify-content:space-between;margin-top:2px">' +
              '<button type="button" class="prism-btn ' + (d.speedLimitMBps > 0 ? "primary" : "secondary") + ' xs" id="dlSpeedLimitBtn" data-popover-trigger="1">' + ICONS.speed + '<span>' + (d.speedLimitMBps > 0 ? d.speedLimitMBps + " MB/s" : "限速") + '</span></button>' +
              (activeCount > 0
                ? '<button type="button" class="prism-btn secondary xs" id="dlPauseAllBtn">暂停全部</button>'
                : '<button type="button" class="prism-btn secondary xs" id="dlResumeAllBtn"' + (d.tasks.some((t) => t.status === "paused") ? "" : " disabled") + '>继续全部</button>') +
            '</div>' +
          '</div>' +
        '</div>' +
        '<div class="sidebar-footer">' +
          '<button type="button" class="prism-btn quiet sm icon-only" id="dlFootLogBtn" title="查看引擎日志">' + ICONS.terminal + '</button>' +
          '<button type="button" class="prism-btn quiet sm icon-only" id="dlFootDirBtn" title="打开下载目录">' + ICONS.folder + '</button>' +
          '<button type="button" class="prism-btn quiet sm icon-only" id="dlFootSettingsBtn" title="下载设置">' + ICONS.settings + '</button>' +
        '</div>' +
      '</aside>';

    const headerTitle = d.filterOrigin
      ? ({ manual: "手动下载", local_model: "本地模型", system: "系统与组件", magnet: "磁力 / BT" }[d.filterOrigin])
      : ({ all: "全部任务", active: "进行中", completed: "已完成", failed: "异常任务" }[d.filterGroup]);

    const toolbarHTML =
      '<div class="main-toolbar">' +
        '<div class="main-toolbar-title"><h1>' + esc(headerTitle) + '</h1><span class="count tabular">' + filtered.length + ' 项</span></div>' +
        '<div class="toolbar-spacer"></div>' +
        '<label class="prism-search" style="width:205px">' + ICONS.search + '<input type="text" id="dlSearchInput" placeholder="筛选文件名、来源或链接…" value="' + esc(d.searchQuery) + '"><span class="keycap">⌘F</span></label>' +
        '<button type="button" class="prism-btn quiet icon-only' + (d.inspectorOpen ? " active" : "") + '" id="dlToggleInspBtn" title="切换详情面板">' + ICONS.sidebarRight + '</button>' +
        '<button type="button" class="prism-btn quiet icon-only" id="dlMoreBtn" data-popover-trigger="1" title="更多操作">' + ICONS.more + '</button>' +
      '</div>';

    // Zero-Modal Inline Quick-Add Command Bar
    const clipHTML = d.clipboardSuggestion && !d.quickInput.includes(d.clipboardSuggestion)
      ? '<div class="dl-clip-chip">' +
          ICONS.clip +
          '<span class="truncate" style="max-width:360px">剪贴板：Qwen3-14B-Q4_K_M.gguf</span>' +
          '<button type="button" class="prism-btn secondary xs" id="dlFillClipBtn">一键填入</button>' +
          '<button type="button" class="prism-btn quiet xs icon-only" id="dlDismissClipBtn" aria-label="忽略">' + ICONS.close + '</button>' +
        '</div>'
      : '';

    const quickAddHTML =
      '<div class="dl-quick-add">' +
        '<div class="dl-quick-bar">' +
          '<div class="dl-url-input-wrap">' +
            ICONS.link +
            '<input type="text" id="dlQuickInput" placeholder="粘贴 HTTP(S) / Magnet 链接，回车立即下载…" value="' + esc(d.quickInput) + '">' +
          '</div>' +
          '<button type="button" class="prism-btn ' + (d.optionsOpen ? "secondary" : "quiet") + ' sm" id="dlToggleOptBtn">' + ICONS.sliders + '<span>选项 ' + (d.optionsOpen ? "▴" : "▾") + '</span></button>' +
          '<button type="button" class="prism-btn primary sm" id="dlQuickSubmitBtn">' + ICONS.download + '<span>下载</span></button>' +
        '</div>' +
        clipHTML +
        (d.optionsOpen
          ? '<div class="dl-options-drawer">' +
              '<div><label class="field-label">保存目录</label><input class="prism-input mono" id="dlOptDir" value="' + esc(d.optDir) + '"></div>' +
              '<div><label class="field-label">自定义文件名（可选）</label><input class="prism-input" id="dlOptFilename" placeholder="留空自动识别" value="' + esc(d.optFilename) + '"></div>' +
              '<div><label class="field-label">并发分片数</label><div class="pill-group">' + [4, 8, 16].map((n) => '<button type="button" class="choice-pill' + (d.optConns === n ? " active" : "") + '" data-opt-conn="' + n + '">' + n + ' 连接</button>').join("") + '</div></div>' +
              '<div><label class="field-label">期望 SHA-256（可选）</label><input class="prism-input mono" id="dlOptSHA" placeholder="sha256:..." value="' + esc(d.optSHA) + '"></div>' +
              '<div class="span-2" style="display:flex;align-items:center;justify-content:space-between;gap:8px">' +
                '<input class="prism-input mono" id="dlOptHeaders" placeholder="自定义 HTTP 请求头（如 Authorization: Bearer ...，仅保留在内存）" value="' + esc(d.optHeaders) + '">' +
                '<button type="button" class="prism-btn secondary sm" id="dlAddTorrentBtn">' + (d.optTorrent ? "已选 ubuntu.torrent ×" : "选 .torrent") + '</button>' +
              '</div>' +
            '</div>'
          : '') +
      '</div>';

    // Conditional Alert Banner
    const bannerHTML = d.scenario === "warning"
      ? '<div class="alert-banner check">' +
          '<span class="alert-banner-icon">' + ICONS.alertCircle + '</span>' +
          '<span class="flex-1">检测到未安装 aria2c 或仅配置了 SOCKS5 代理，当前使用原生单连接回退通道。</span>' +
          '<button type="button" class="prism-btn quiet sm" id="bannerChooseBinBtn">选路径</button>' +
          '<button type="button" class="prism-btn secondary sm" id="bannerCopyBrewBtn">复制 brew 命令</button>' +
        '</div>' +
        '<div class="alert-banner danger">' +
          '<span class="alert-banner-icon">' + ICONS.disk + '</span>' +
          '<span class="flex-1">下载卷可用空间不足 2.4 GB（Xcode-16.2-CLI.xip 需要 3.18 GB）。</span>' +
          '<button type="button" class="prism-btn secondary sm" id="bannerOpenDirBtn">打开下载目录</button>' +
        '</div>'
      : '';

    // List Card
    let listHTML = "";
    if (d.tasks.length === 0) {
      listHTML =
        '<div class="hero-stage">' +
          '<div class="hero-icon-box">' + ICONS.download + '</div>' +
          '<h2>统一、安静的多线程下载中心</h2>' +
          '<p>直接在上方的快捷栏粘贴 HTTP(S) 或 Magnet 链接回车即可下载。空闲时自动释放 aria2c 进程，零常驻负担。</p>' +
          '<div class="hero-highlights">' +
            '<span class="hero-chip">' + ICONS.bolt + '<span>16 线程分片加速</span></span>' +
            '<span class="hero-chip">' + ICONS.shield + '<span>自动 SHA-256 校验</span></span>' +
            '<span class="hero-chip">' + ICONS.archive + '<span>完成直达解压工作台</span></span>' +
          '</div>' +
          '<div class="hero-actions">' +
            '<button type="button" class="prism-btn primary" id="dlHeroSeedBtn">' + ICONS.plus + '<span>载入示例任务</span></button>' +
          '</div>' +
        '</div>';
    } else if (filtered.length === 0) {
      listHTML = '<div class="file-empty">' + ICONS.tray + '<span style="font-size:12.5px">当前筛选下暂无任务</span><button type="button" class="prism-btn secondary sm" id="dlClearFilterBtn">查看全部</button></div>';
    } else {
      listHTML = '<div class="dl-list-scroll">' + filtered.map((t) => {
        const sel = d.selectedIds.includes(t.id);
        const r = renderDownloadRowInner(t);
        const hasPrimary = t.status === "failed" || (t.status === "completed" && isArchiveFile(t.title));
        return '<div class="dl-row' + (sel ? " selected" : "") + (t.status === "failed" ? " failed" : "") + (hasPrimary ? " has-primary-action" : "") + '" data-dl-row="' + t.id + '">' +
          '<button type="button" class="row-check' + (sel ? " checked" : "") + '" data-dl-check="' + t.id + '" aria-label="选择任务">' + (sel ? ICONS.check : "") + '</button>' +
          '<div class="dl-file-icon">' + taskIconSVG(t) + '</div>' +
          '<div class="dl-row-main">' +
            '<div class="dl-row-top">' +
              '<span class="dl-title">' + esc(t.title) + '</span>' +
              '<span class="prism-badge ' + sourceBadgeTone(t.origin) + '">' + esc(t.source) + '</span>' +
              (t.engine === "native" ? '<span class="prism-badge check">原生通道</span>' : '') +
              '<div class="dl-row-right">' +
                '<div class="dl-hover-actions">' + r.actionBtns + '</div>' +
                '<span class="dl-speed-readout tabular" data-dl-speed="' + t.id + '">' + esc(r.speedText) + '</span>' +
              '</div>' +
            '</div>' +
            '<div data-dl-prog="' + t.id + '">' + r.progHTML + '</div>' +
            '<div class="dl-row-meta' + (t.status === "failed" ? " danger" : "") + ' tabular" data-dl-meta="' + t.id + '">' + esc(r.metaText) + '</div>' +
          '</div>' +
        '</div>';
      }).join("") + '</div>';
    }

    const batchBar = d.selectedIds.length > 1
      ? '<div class="floating-selection-bar">' +
          '<span class="dock-count tabular">已选 ' + d.selectedIds.length + ' 项</span>' +
          '<span class="dock-divider"></span>' +
          '<button type="button" class="prism-btn secondary sm" id="dlBatchPauseBtn">' + ICONS.pause + '<span>暂停所选</span></button>' +
          '<button type="button" class="prism-btn secondary sm" id="dlBatchResumeBtn">' + ICONS.play + '<span>继续所选</span></button>' +
          '<button type="button" class="prism-btn danger-soft sm" id="dlBatchDeleteBtn">' + ICONS.trash + '<span>删除所选</span></button>' +
          '<button type="button" class="prism-btn quiet sm icon-only" id="dlBatchClearBtn">' + ICONS.close + '</button>' +
        '</div>'
      : '';

    const inspectorHTML = d.inspectorOpen && inspTask ? renderDownloadInspector(inspTask) : "";

    rootEl.innerHTML =
      sidebarHTML +
      '<section class="workbench-main">' +
        toolbarHTML +
        quickAddHTML +
        '<div class="workspace-split">' +
          '<div class="workspace-primary">' +
            '<div class="prism-card flex-1' + (d.selectedIds.length > 1 ? " has-selection" : "") + '" style="position:relative">' +
              bannerHTML +
              listHTML +
              batchBar +
            '</div>' +
          '</div>' +
          inspectorHTML +
        '</div>' +
      '</section>';

    bindDownloadEvents();
  }

  function sidebarDlBtn(group, origin, icon, label, count, liveDot, danger) {
    const d = state.download;
    const selected = origin ? d.filterOrigin === origin : (!d.filterOrigin && d.filterGroup === group);
    return '<button type="button" class="prism-sidebar-row' + (selected ? " selected" : "") + '" data-dl-filter="' + (origin ? "origin:" + origin : "group:" + group) + '">' +
      '<span class="row-icon">' + icon + '</span>' +
      '<span class="row-label">' + esc(label) + '</span>' +
      (liveDot ? '<span class="status-dot info"></span>' : '') +
      (count > 0 ? '<span class="row-count-pill' + (danger ? " danger" : "") + '">' + count + '</span>' : '') +
    '</button>';
  }

  function renderDownloadInspector(t) {
    const itab = state.download.inspectorTab;
    const pct = t.totalBytes > 0 ? ((t.completedBytes / t.totalBytes) * 100).toFixed(1) : "0.0";
    const doneCount = t.pieces.filter((x) => x === "done").length;
    let body = "";

    if (itab === "overview") {
      const pieceTone = t.status === "completed" ? " safe" : t.status === "failed" ? " danger" : "";
      body =
        '<div class="insp-section">' +
          '<div class="pod-row" style="align-items:flex-start">' +
            '<div class="dl-file-icon">' + taskIconSVG(t) + '</div>' +
            '<div class="flex-1"><div style="font-size:12.5px;font-weight:650;word-break:break-word">' + esc(t.title) + '</div>' +
            '<div style="display:flex;gap:4px;margin-top:4px;flex-wrap:wrap"><span class="prism-badge ' + sourceBadgeTone(t.origin) + '">' + esc(t.source) + '</span>' + (t.engine === "native" ? '<span class="prism-badge check">原生通道</span>' : '<span class="prism-badge neutral">aria2c</span>') + '</div></div>' +
          '</div>' +
          '<div class="pod-meta tabular" id="inspDlProgressMeta">' + formatBytes(t.completedBytes) + ' / ' + formatBytes(t.totalBytes) + ' · ' + pct + '%</div>' +
          '<div style="display:flex;gap:5px;flex-wrap:wrap">' +
            (t.status === "active" ? '<button type="button" class="prism-btn secondary sm" data-dl-act="pause" data-dl-id="' + t.id + '">' + ICONS.pause + '<span>暂停</span></button>' : '') +
            (t.status === "paused" || t.status === "failed" ? '<button type="button" class="prism-btn primary sm" data-dl-act="resume" data-dl-id="' + t.id + '">' + (t.status === "paused" ? ICONS.play + '<span>继续</span>' : ICONS.retry + '<span>重试</span>') + '</button>' : '') +
            (t.status === "completed" && isArchiveFile(t.title) ? '<button type="button" class="prism-btn primary sm" data-dl-act="open-archive" data-dl-id="' + t.id + '">' + ICONS.archive + '<span>归档打开</span></button>' : '') +
            '<button type="button" class="prism-btn secondary sm" id="inspRevealBtn">访达定位</button>' +
          '</div>' +
        '</div>' +
        '<div class="insp-divider"></div>' +
        '<div class="insp-section">' +
          '<div class="insp-section-title"><span>分片热图（64 块）</span><span class="tabular muted" id="inspPieceCount">' + doneCount + '/64</span></div>' +
          '<div class="piece-grid" id="inspPieceGrid">' +
            t.pieces.map((p) => '<span class="piece-cell ' + p + (p === "done" ? pieceTone : "") + '"></span>').join("") +
          '</div>' +
          '<div class="insp-kv">' +
            '<span class="insp-k">当前速度</span><span class="insp-v tabular" id="inspDlSpeed">' + formatSpeed(t.speed) + '</span>' +
            '<span class="insp-k">活跃连接</span><span class="insp-v tabular">' + t.connections + ' 连接</span>' +
            '<span class="insp-k">下载通道</span><span class="insp-v">' + (t.engine === "aria2" ? "aria2c JSON-RPC" : "URLSession 原生") + '</span>' +
            '<span class="insp-k">代理状态</span><span class="insp-v">跟随系统 HTTP(S)</span>' +
          '</div>' +
        '</div>';
    } else if (itab === "pipeline") {
      const shaReady = Boolean(t.verifiedSHA);
      body =
        '<div class="insp-section">' +
          '<div class="insp-section-title"><span>三阶段校验管线</span></div>' +
          '<div class="pipeline-list">' +
            '<div class="pipeline-step"><span class="pipeline-icon" style="color:var(--status-safe-text)">' + ICONS.checkCircle + '</span><div><div style="font-size:12px;font-weight:600">磁盘空间预检通过</div><div class="pod-meta">目标卷剩余空间充足</div></div></div>' +
            '<div class="pipeline-step"><span class="pipeline-icon" style="color:' + (t.status === "completed" || t.status === "verifying" ? "var(--status-safe-text)" : t.status === "failed" ? "var(--status-danger-text)" : "var(--status-info-text)") + '">' + (t.status === "completed" || t.status === "verifying" ? ICONS.checkCircle : t.status === "failed" ? ICONS.alertCircle : ICONS.bolt) + '</span><div><div style="font-size:12px;font-weight:600">多线程分片下载（' + pct + '%）</div><div class="pod-meta tabular">' + formatBytes(t.completedBytes) + ' / ' + formatBytes(t.totalBytes) + '</div></div></div>' +
            '<div class="pipeline-step"><span class="pipeline-icon" style="color:' + (shaReady ? "var(--status-safe-text)" : "var(--text-tertiary)") + '">' + ICONS.shield + '</span><div class="flex-1"><div style="font-size:12px;font-weight:600">' + (shaReady ? "SHA-256 校验通过" : t.status === "verifying" ? "正在计算 SHA-256…" : "SHA-256 待校验") + '</div>' +
              (t.verifiedSHA || t.expectedSHA
                ? '<div class="mono muted" style="font-size:10px;margin-top:2px">' + esc((t.verifiedSHA || t.expectedSHA).slice(0, 12) + "…" + (t.verifiedSHA || t.expectedSHA).slice(-8)) + '</div>'
                : (t.status === "completed" ? '<button type="button" class="prism-btn secondary xs" id="inspComputeSHABtn" style="margin-top:5px">立即计算 SHA-256</button>' : '')) +
            '</div></div>' +
          '</div>' +
        '</div>' +
        '<div class="insp-divider"></div>' +
        '<div class="insp-section">' +
          '<div class="insp-section-title"><span>路径与来源</span></div>' +
          '<div class="field-label">本地保存位置</div>' +
          '<div class="mono" style="padding:7px 8px;border-radius:7px;background:var(--fill-secondary);word-break:break-all">' + esc(t.dest) + '</div>' +
          '<div class="field-label" style="margin-top:4px">来源地址（已脱敏）</div>' +
          '<div class="mono secondary" style="padding:7px 8px;border-radius:7px;background:var(--fill-secondary);word-break:break-all">' + esc(t.url) + '</div>' +
        '</div>';
    } else {
      body =
        '<div class="insp-section">' +
          '<div class="insp-section-title"><span>脱敏诊断日志</span><button type="button" class="prism-btn quiet xs" id="inspCopyLogBtn">' + ICONS.copy + '<span>复制诊断</span></button></div>' +
          (t.errorMessage ? '<div class="alert-banner danger" style="border-radius:8px;border:0.5px solid var(--border-subtle);padding:8px 10px;font-size:11.5px">' + esc(t.errorMessage) + '</div>' : '') +
          '<div class="log-box">' + esc(state.download.logs.join("\n")) + '</div>' +
        '</div>' +
        '<div style="margin-top:auto">' +
          '<button type="button" class="prism-btn danger-soft sm" data-dl-act="delete" data-dl-id="' + t.id + '">' + ICONS.trash + '<span>删除此任务</span></button>' +
        '</div>';
    }

    return '<aside class="inspector-drawer download" aria-label="任务详情检查器">' +
      '<div class="inspector-header">' +
        '<div class="inspector-tabs" role="tablist">' +
          '<button type="button" class="insp-tab' + (itab === "overview" ? " active" : "") + '" data-dl-insp="overview">概览</button>' +
          '<button type="button" class="insp-tab' + (itab === "pipeline" ? " active" : "") + '" data-dl-insp="pipeline">校验与路径</button>' +
          '<button type="button" class="insp-tab' + (itab === "logs" ? " active" : "") + '" data-dl-insp="logs">诊断</button>' +
        '</div>' +
        '<button type="button" class="prism-btn quiet xs icon-only" id="dlCloseInspBtn" aria-label="关闭详情">' + ICONS.close + '</button>' +
      '</div>' +
      '<div class="inspector-body">' + body + '</div>' +
    '</aside>';
  }

  function submitQuickDownload() {
    const d = state.download;
    const raw = d.quickInput.trim();
    if (!raw && !d.optTorrent) {
      showToast("请先粘贴 HTTP(S) / Magnet 链接或选择 .torrent", "check");
      return;
    }
    const isMagnet = /^magnet:/i.test(raw) || d.optTorrent;
    const nameFromURL = d.optFilename.trim() || (d.optTorrent ? "ubuntu-24.04-live-server.iso" : (raw.split("/").pop() || "download-file.bin").split("?")[0]);
    const newTask = {
      id: "dl-" + Date.now(),
      title: nameFromURL,
      source: isMagnet ? "磁力 / BT" : "手动下载",
      origin: isMagnet ? "magnet" : "manual",
      url: raw || "magnet:?xt=urn:btih:demo",
      dest: (d.optDir || "~/Downloads") + "/" + nameFromURL,
      engine: "aria2",
      status: "active",
      totalBytes: 842000000,
      completedBytes: 24000000,
      baseSpeed: 28500000,
      speed: 28500000,
      connections: d.optConns || 8,
      pieces: makeBitfield(0.04, 64, 6),
      expectedSHA: d.optSHA.trim() || null,
      verifiedSHA: null,
      createdAt: Date.now(),
      updatedAt: Date.now(),
      errorCode: null,
      errorMessage: null,
      childFiles: 1,
      completedFiles: 0
    };
    d.tasks.unshift(newTask);
    d.quickInput = "";
    d.optFilename = "";
    d.optSHA = "";
    d.optTorrent = false;
    d.optionsOpen = false;
    d.scenario = "active";
    d.selectedIds = [newTask.id];
    d.activeInspectorId = newTask.id;
    d.inspectorOpen = true;
    d.logs.push("[" + new Date().toTimeString().slice(0, 8) + "] added " + newTask.title + " (split=" + newTask.connections + ")");
    render();
    showToast("已加入下载队列：" + newTask.title, "safe");
  }

  function bindDownloadEvents() {
    const d = state.download;
    const bindId = (id, fn) => { const el = document.getElementById(id); if (el) el.addEventListener("click", fn); };

    // Filters
    rootEl.querySelectorAll("[data-dl-filter]").forEach((btn) => {
      btn.addEventListener("click", () => {
        const val = btn.dataset.dlFilter;
        if (val.startsWith("origin:")) { d.filterOrigin = val.slice(7); d.filterGroup = "all"; }
        else { d.filterOrigin = null; d.filterGroup = val.slice(6); }
        render();
      });
    });

    // Search
    const sr = document.getElementById("dlSearchInput");
    if (sr) {
      sr.addEventListener("input", () => {
        d.searchQuery = sr.value;
        render();
        const next = document.getElementById("dlSearchInput");
        if (next) { next.focus(); next.setSelectionRange(next.value.length, next.value.length); }
      });
    }
    bindId("dlClearFilterBtn", () => { d.filterGroup = "all"; d.filterOrigin = null; d.searchQuery = ""; render(); });

    // Quick add bar
    const qi = document.getElementById("dlQuickInput");
    if (qi) {
      qi.addEventListener("input", () => { d.quickInput = qi.value; });
      qi.addEventListener("keydown", (e) => {
        if (e.key === "Enter") { e.preventDefault(); submitQuickDownload(); }
      });
    }
    bindId("dlQuickSubmitBtn", submitQuickDownload);
    bindId("dlToggleOptBtn", () => { d.optionsOpen = !d.optionsOpen; render(); });
    bindId("dlFillClipBtn", () => { d.quickInput = d.clipboardSuggestion; render(); const n = document.getElementById("dlQuickInput"); if (n) n.focus(); });
    bindId("dlDismissClipBtn", () => { d.clipboardSuggestion = ""; render(); });

    rootEl.querySelectorAll("[data-opt-conn]").forEach((btn) => {
      btn.addEventListener("click", () => { d.optConns = Number(btn.dataset.optConn); render(); });
    });
    const od = document.getElementById("dlOptDir"); if (od) od.addEventListener("input", () => { d.optDir = od.value; });
    const of = document.getElementById("dlOptFilename"); if (of) of.addEventListener("input", () => { d.optFilename = of.value; });
    const os = document.getElementById("dlOptSHA"); if (os) os.addEventListener("input", () => { d.optSHA = os.value; });
    const oh = document.getElementById("dlOptHeaders"); if (oh) oh.addEventListener("input", () => { d.optHeaders = oh.value; });
    bindId("dlAddTorrentBtn", () => { d.optTorrent = !d.optTorrent; render(); });

    // Sidebar Pod
    const limBtn = document.getElementById("dlSpeedLimitBtn");
    if (limBtn) {
      limBtn.addEventListener("click", () => {
        const opts = [0, 5, 10, 20, 50];
        openPopoverMenu(limBtn, opts.map((m) => ({
          label: m === 0 ? "不限速" : m + " MB/s",
          active: d.speedLimitMBps === m,
          onClick: () => {
            d.speedLimitMBps = m;
            render();
            showToast(m === 0 ? "已解除全局限速" : "全局限速已设为 " + m + " MB/s", "info");
          }
        })));
      });
    }
    bindId("dlPauseAllBtn", () => {
      d.tasks.forEach((t) => { if (t.status === "active") { t.status = "paused"; t.speed = 0; t.connections = 0; } });
      render();
      showToast("已暂停全部活跃任务", "info");
    });
    bindId("dlResumeAllBtn", () => {
      d.tasks.forEach((t) => { if (t.status === "paused") { t.status = "active"; t.connections = 8; } });
      render();
      showToast("已恢复全部暂停任务", "safe");
    });
    bindId("dlFootLogBtn", () => { d.inspectorOpen = true; d.inspectorTab = "logs"; render(); });
    bindId("dlFootDirBtn", () => showToast("已在访达打开 ~/Downloads", "info"));
    bindId("dlFootSettingsBtn", () => showToast("打开设置 → 下载工具页签", "info"));

    // Toolbar
    bindId("dlToggleInspBtn", () => { d.inspectorOpen = !d.inspectorOpen; render(); });
    bindId("dlCloseInspBtn", () => { d.inspectorOpen = false; render(); });
    const moreBtn = document.getElementById("dlMoreBtn");
    if (moreBtn) {
      moreBtn.addEventListener("click", () => {
        openPopoverMenu(moreBtn, [
          { label: "全部暂停", onClick: () => { d.tasks.forEach((t) => { if (t.status === "active") { t.status = "paused"; t.speed = 0; t.connections = 0; } }); render(); } },
          { label: "全部继续", onClick: () => { d.tasks.forEach((t) => { if (t.status === "paused") { t.status = "active"; t.connections = 8; } }); render(); } },
          { sep: true },
          { label: "清理已完成记录", onClick: () => { d.tasks = d.tasks.filter((t) => t.status !== "completed"); render(); showToast("已清理已完成记录（保留本地文件）", "info"); } },
          { label: "查看引擎日志", onClick: () => { d.inspectorOpen = true; d.inspectorTab = "logs"; render(); } }
        ]);
      });
    }

    // Banner actions
    bindId("bannerCopyBrewBtn", () => showToast("已复制：brew install aria2", "safe"));
    bindId("bannerChooseBinBtn", () => showToast("打开文件选择器定位 aria2c 可执行文件", "info"));
    bindId("bannerOpenDirBtn", () => showToast("已打开 ~/Downloads 目录", "info"));
    bindId("dlHeroSeedBtn", () => {
      d.tasks = d.savedTasks || createDownloadTasks();
      d.savedTasks = null;
      d.scenario = "active";
      d.activeInspectorId = d.tasks[0].id;
      d.selectedIds = [d.tasks[0].id];
      render();
    });

    // Rows & Checkboxes
    rootEl.querySelectorAll("[data-dl-check]").forEach((btn) => {
      btn.addEventListener("click", (e) => {
        e.stopPropagation();
        const id = btn.dataset.dlCheck;
        if (d.selectedIds.includes(id)) d.selectedIds = d.selectedIds.filter((x) => x !== id);
        else d.selectedIds.push(id);
        render();
      });
    });
    rootEl.querySelectorAll("[data-dl-row]").forEach((row) => {
      row.addEventListener("click", (e) => {
        if (e.target.closest("[data-dl-act]") || e.target.closest("[data-dl-check]")) return;
        const id = row.dataset.dlRow;
        d.selectedIds = [id];
        d.activeInspectorId = id;
        d.inspectorOpen = true;
        render();
      });
    });

    // Row & Inspector Actions
    rootEl.querySelectorAll("[data-dl-act]").forEach((btn) => {
      btn.addEventListener("click", (e) => {
        e.stopPropagation();
        const act = btn.dataset.dlAct;
        const id = btn.dataset.dlId;
        const task = d.tasks.find((t) => t.id === id);
        if (!task) return;
        if (act === "pause") {
          task.status = "paused"; task.speed = 0; task.connections = 0;
          showToast("已暂停 " + task.title, "info");
        } else if (act === "resume") {
          task.status = "active"; task.connections = task.origin === "magnet" ? 12 : 8; task.errorCode = null; task.errorMessage = null;
          showToast("已恢复下载 " + task.title, "safe");
        } else if (act === "refresh-url") {
          d.quickInput = task.url.replace("[REDACTED]", "NEW_TOKEN");
          d.optionsOpen = true;
          showToast("已在顶部快捷栏填入链接，请替换为新签名地址", "info");
        } else if (act === "inspect") {
          d.activeInspectorId = id; d.selectedIds = [id]; d.inspectorOpen = true;
        } else if (act === "delete") {
          d.tasks = d.tasks.filter((t) => t.id !== id);
          d.selectedIds = d.selectedIds.filter((x) => x !== id);
          if (d.activeInspectorId === id) d.activeInspectorId = d.tasks[0] ? d.tasks[0].id : null;
          showToast("已移除记录：" + task.title, "info");
        } else if (act === "open-archive") {
          state.workbench = "archive";
          if (task.archiveTabId && state.archive.tabs.some((t) => t.id === task.archiveTabId)) {
            state.archive.activeTabId = task.archiveTabId;
            state.archive.scenario = task.archiveTabId === "tab-dmg" ? "dmg" : "normal";
          } else {
            state.archive.activeTabId = "tab-dmg";
            state.archive.scenario = "dmg";
          }
          render();
          showToast("已在归档工作台打开 " + task.title, "safe");
          return;
        }
        render();
      });
    });

    // Batch bar
    bindId("dlBatchPauseBtn", () => {
      d.tasks.forEach((t) => { if (d.selectedIds.includes(t.id) && t.status === "active") { t.status = "paused"; t.speed = 0; t.connections = 0; } });
      render();
    });
    bindId("dlBatchResumeBtn", () => {
      d.tasks.forEach((t) => { if (d.selectedIds.includes(t.id) && (t.status === "paused" || t.status === "failed")) { t.status = "active"; t.connections = 8; t.errorMessage = null; } });
      render();
    });
    bindId("dlBatchDeleteBtn", () => {
      d.tasks = d.tasks.filter((t) => !d.selectedIds.includes(t.id));
      d.selectedIds = [];
      d.activeInspectorId = d.tasks[0] ? d.tasks[0].id : null;
      render();
      showToast("已批量移除所选任务记录", "info");
    });
    bindId("dlBatchClearBtn", () => { d.selectedIds = []; render(); });

    // Inspector tabs
    rootEl.querySelectorAll("[data-dl-insp]").forEach((btn) => {
      btn.addEventListener("click", () => { d.inspectorTab = btn.dataset.dlInsp; render(); });
    });
    bindId("inspRevealBtn", () => showToast("已在访达中定位文件", "info"));
    bindId("inspCopyLogBtn", () => showToast("已复制脱敏诊断日志", "safe"));
    bindId("inspComputeSHABtn", () => {
      const task = d.tasks.find((t) => t.id === d.activeInspectorId);
      if (!task) return;
      task.verifiedSHA = "e2f4a6b8c0d2e4f6a3c1e7b2a9d4f6e8a0b2c4d6e8f0a2b4c6d8e0f2a4b6c8d0";
      render();
      showToast("SHA-256 校验完成", "safe");
    });
  }

  // ==================== Real-time Simulation Loop (~650ms) ====================
  function tickSimulation() {
    const d = state.download;
    const active = d.tasks.filter((t) => t.status === "active");
    const limitBps = d.speedLimitMBps > 0 ? d.speedLimitMBps * 1024 * 1024 : 0;
    let totalRaw = 0;

    active.forEach((t) => {
      const jitter = 0.86 + Math.random() * 0.28;
      t._rawSpeed = t.baseSpeed * jitter;
      totalRaw += t._rawSpeed;
    });

    const scale = limitBps > 0 && totalRaw > limitBps ? limitBps / totalRaw : 1;
    let needsFullRender = false;

    d.tasks.forEach((t) => {
      if (t.status === "active") {
        t.speed = t._rawSpeed * scale;
        // Slightly accelerated delta so user sees movement smoothly
        t.completedBytes = Math.min(t.totalBytes, t.completedBytes + t.speed * 1.15);
        const ratio = t.totalBytes > 0 ? t.completedBytes / t.totalBytes : 0;
        t.pieces = makeBitfield(ratio, 64, 7);
        if (t.childFiles > 1) {
          t.completedFiles = Math.min(t.childFiles, Math.floor(ratio * t.childFiles));
        }
        if (t.completedBytes >= t.totalBytes) {
          if (t.expectedSHA) {
            t.status = "verifying";
            t.verifyTicks = 4;
            t.speed = 0;
            t.connections = 0;
          } else {
            t.status = "completed";
            t.speed = 0;
            t.connections = 0;
            showToast("下载完成：" + t.title, "safe");
          }
          needsFullRender = true;
        }
      } else if (t.status === "verifying") {
        t.verifyTicks = (t.verifyTicks || 3) - 1;
        if (t.verifyTicks <= 0) {
          t.status = "completed";
          t.verifiedSHA = t.expectedSHA || "f4e2d1c0b9a876543210fedcba9876543210abcdef1234567890abcdef123456";
          d.logs.push("[" + new Date().toTimeString().slice(0, 8) + "] SHA-256 verified OK: " + t.title);
          showToast("校验通过，下载完成：" + t.title, "safe");
          needsFullRender = true;
        }
      }
    });

    const totalMBps = getTotalDownloadSpeed() / (1024 * 1024);
    d.sparkHistory.push(totalMBps);
    if (d.sparkHistory.length > 20) d.sparkHistory.shift();

    if (state.workbench !== "download") return;
    if (needsFullRender) {
      render();
      return;
    }

    // Lightweight targeted DOM updates (preserves focus / hover / scroll)
    const speedEl = document.getElementById("dlPodSpeed");
    if (speedEl) speedEl.textContent = active.length ? "↓ " + formatSpeed(getTotalDownloadSpeed()) : "无活跃下载";
    const connsEl = document.getElementById("dlPodConns");
    if (connsEl) connsEl.textContent = active.length + " 活跃 · " + getTotalActiveConns() + " 连接";
    const sparkEl = document.getElementById("dlSparkline");
    if (sparkEl) sparkEl.innerHTML = buildSparklineSVG(d.sparkHistory);

    d.tasks.forEach((t) => {
      if (t.status !== "active") return;
      const r = renderDownloadRowInner(t);
      const sp = rootEl.querySelector('[data-dl-speed="' + t.id + '"]');
      if (sp) sp.textContent = r.speedText;
      const pr = rootEl.querySelector('[data-dl-prog="' + t.id + '"]');
      if (pr) pr.innerHTML = r.progHTML;
      const mt = rootEl.querySelector('[data-dl-meta="' + t.id + '"]');
      if (mt) mt.textContent = r.metaText;

      if (d.activeInspectorId === t.id && d.inspectorOpen && d.inspectorTab === "overview") {
        const pct = t.totalBytes > 0 ? ((t.completedBytes / t.totalBytes) * 100).toFixed(1) : "0.0";
        const pm = document.getElementById("inspDlProgressMeta");
        if (pm) pm.textContent = formatBytes(t.completedBytes) + " / " + formatBytes(t.totalBytes) + " · " + pct + "%";
        const is = document.getElementById("inspDlSpeed");
        if (is) is.textContent = formatSpeed(t.speed);
        const pg = document.getElementById("inspPieceGrid");
        if (pg) pg.innerHTML = t.pieces.map((p) => '<span class="piece-cell ' + p + '"></span>').join("");
        const pc = document.getElementById("inspPieceCount");
        if (pc) pc.textContent = t.pieces.filter((x) => x === "done").length + "/64";
      }
    });
  }

  // ==================== Root Render & Global Bindings ====================
  function render() {
    applyTheme();
    renderStudioHeader();
    closePopover();
    if (state.workbench === "archive") {
      renderArchiveWorkbench();
    } else {
      renderDownloadWorkbench();
    }
  }

  document.querySelectorAll("[data-workbench]").forEach((btn) => {
    btn.addEventListener("click", () => {
      state.workbench = btn.dataset.workbench;
      render();
    });
  });

  document.querySelectorAll("[data-theme-set]").forEach((btn) => {
    btn.addEventListener("click", () => {
      state.theme = btn.dataset.themeSet;
      applyTheme();
    });
  });

  function setNotesOpen(open) {
    state.notesOpen = open;
    notesDrawer.classList.toggle("open", open);
    notesDrawer.setAttribute("aria-hidden", open ? "false" : "true");
    toggleNotesBtn.setAttribute("aria-expanded", open ? "true" : "false");
  }

  toggleNotesBtn.addEventListener("click", () => setNotesOpen(!state.notesOpen));
  closeNotesBtn.addEventListener("click", () => setNotesOpen(false));

  // Keyboard shortcuts inside prototype
  document.addEventListener("keydown", (e) => {
    if (e.key === "Escape") {
      if (state.popover) closePopover();
      else if (state.notesOpen) setNotesOpen(false);
      else if (state.workbench === "archive") {
        const tab = getActiveArchiveTab();
        if (tab && tab.selectedPaths.length) { tab.selectedPaths = []; render(); }
      }
    }
    if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "f") {
      const target = state.workbench === "archive" ? document.getElementById("arcSearchInput") : document.getElementById("dlSearchInput");
      if (target) { e.preventDefault(); target.focus(); }
    }
  });

  renderNotes();
  render();
  setInterval(tickSimulation, 650);
})();
