// Zen Browser — Portable Low-RAM / Low-zram Tuning (Gecko / Firefox-based)
// Append to or source from your Zen profile's user.js.
// Zero hardcoded paths, zero secrets; preserves sessions, workspaces, bookmarks,
// logins, extensions, and Fission site isolation for high-value/authenticated origins.

// 1. Bounded content process pool & preallocation
// Keep Fission site isolation for credentialed/COOP high-value sites (strategy 2),
// bound shared read-only origins to 2 processes, share 1 isolated process per site,
// and rely on Zen's forkserver instead of keeping 3 idle prelaunched processes.
user_pref("fission.webContentIsolationStrategy", 2);
user_pref("dom.ipc.processCount", 2);
user_pref("dom.ipc.processCount.webIsolated", 1);
user_pref("dom.ipc.processPrelaunch.enabled", false);
user_pref("dom.ipc.processPrelaunch.fission.number", 0);
user_pref("dom.ipc.keepProcessesAlive.privilegedabout", 0);

// 2. Native tab unloading, lazy session restore, and bounded bfcache/history
// Linux defaults browser.tabs.unloadOnLowMemory to false; enable automatic
// unloading of inactive tabs (after 5 min) and cap bfcache (default -1 keeps
// up to 8 full rendered DOM/JS trees in RAM on 30+ GiB hosts).
user_pref("browser.tabs.unloadOnLowMemory", true);
user_pref("browser.tabs.min_inactive_duration_before_unload", 300000);
user_pref("browser.tabs.fadeOutUnloadedTabs", true);
user_pref("browser.tabs.remote.warmup.enabled", false);
user_pref("browser.tabs.hoverPreview.enabled", false);
user_pref("browser.sessionstore.restore_on_demand", true);
user_pref("browser.sessionstore.restore_pinned_tabs_on_demand", true);
user_pref("browser.sessionstore.restore_tabs_lazily", true);
user_pref("browser.sessionstore.interval", 60000);
user_pref("browser.sessionhistory.max_total_viewers", 1);
user_pref("browser.sessionhistory.max_entries", 15);
user_pref("browser.sessionstore.max_tabs_undo", 10);
user_pref("browser.sessionstore.max_windows_undo", 1);

// 3. Bounded RAM, media, decoded image surface, canvas, font, and disk caches
// Default auto-scaling allocates hundreds of MiB to multi-GiB caches on 30 GiB RAM.
user_pref("browser.cache.memory.enable", true);
user_pref("browser.cache.memory.capacity", 16384);
user_pref("browser.cache.memory.max_entry_size", 2048);
user_pref("browser.cache.disk.smart_size.enabled", false);
user_pref("browser.cache.disk.capacity", 262144);
user_pref("media.memory_cache_max_size", 16384);
user_pref("media.memory_caches_combined_limit_kb", 65536);
user_pref("media.cache_readahead_limit", 30);
user_pref("media.cache_resume_threshold", 15);
user_pref("image.mem.discardable", true);
user_pref("image.mem.animated.discardable", true);
user_pref("image.mem.surfacecache.max_size_kb", 65536);
user_pref("image.mem.surfacecache.min_expiration_ms", 15000);
user_pref("image.mem.surfacecache.discard_factor", 2);
user_pref("image.mem.shared.unmap.min_expiration_ms", 15000);
user_pref("gfx.canvas.accelerated.cache-size", 64);
user_pref("gfx.content.skia-font-cache-size", 10);

// 4. SpiderMonkey JS GC, nursery caps, and eager mozjemalloc page purging
// Default nursery is 64 MiB per process with 300% small-heap growth; cap to 4 MiB
// while preserving 5 ms incremental GC slices for smooth UI responsiveness.
user_pref("javascript.options.discardSystemSource", true);
user_pref("javascript.options.mem.gc_balanced_heap_limits", true);
user_pref("javascript.options.mem.nursery.max_kb", 4096);
user_pref("javascript.options.mem.gc_small_heap_size_max_mb", 40);
user_pref("javascript.options.mem.gc_large_heap_size_min_mb", 200);
user_pref("javascript.options.mem.gc_high_frequency_small_heap_growth", 150);
user_pref("javascript.options.mem.gc_low_frequency_heap_growth", 125);
user_pref("javascript.options.mem.gc_allocation_threshold_mb", 12);
user_pref("javascript.options.mem.gc_malloc_threshold_base_mb", 16);
user_pref("javascript.options.mem.gc_incremental_slice_ms", 5);
user_pref("memory.ghost_window_timeout_seconds", 30);
user_pref("memory.lazypurge.enable", false);

// 5. Disable background speculation, prefetch, accessibility mirror, and local ML
user_pref("accessibility.force_disabled", 1);
user_pref("network.prefetch-next", false);
user_pref("network.dns.disablePrefetch", true);
user_pref("network.predictor.enabled", false);
user_pref("network.http.speculative-parallel-limit", 0);
user_pref("browser.urlbar.speculativeConnect.enabled", false);
user_pref("browser.places.speculativeConnect.enabled", false);
user_pref("browser.urlbar.quicksuggest.enabled", false);
user_pref("browser.ml.enable", false);
user_pref("browser.ml.chat.enabled", false);
user_pref("browser.ml.linkPreview.enabled", false);

// 6. Wayland + hardware video decode & DMA-BUF (leaves native EGL WebRender intact)
user_pref("widget.dmabuf.force-enabled", true);
user_pref("media.hardware-video-decoding.enabled", true);
user_pref("media.rdd-ffmpeg.enabled", true);
