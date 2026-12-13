# FreeTubeStreamKit provenance

This is a source snapshot of
[`alexeichhorn/YouTubeKit`](https://github.com/alexeichhorn/YouTubeKit) release
`0.4.12` (`7618e15c0fe10c8b0aff86b7241cd90cbe447f35`). The Swift package,
product, and target names were changed to `FreeTubeStreamKit`, with the local changes below.

The rename lets FreeTube use this stream extractor alongside the unrelated
`b5i/YouTubeKit` package, which exports the same package and module name and is
still used by the app's feeds and metadata services.

Source-level changes:

- Two force unwraps removed and cipher solver output redacted from error logs,
  so the dependency follows FreeTube's production-safety and signed-URL rules.
- `PlayerContextCache.swift` (new) plus the `playerContext` / `loadPlayerContext`
  rework in `YouTube.swift`. Upstream caches only the player *script source*, and
  re-derives the script URL, signature timestamp, and `ytcfg` per `YouTube`
  instance — meaning a 1–2 MB watch-page download and two regex scans over the
  multi-megabyte script before every playback. None of those values are
  video-specific, so they are now shared process-wide behind a 6-hour TTL, with
  invalidation on signature-deciphering failure. This also replaced a force
  unwrap of `URL(string:)` with a thrown `YouTubeKitError.extractError`.
- `InnerTube+PrerollAds.swift` (new) and the matching `receivedAt`/`adSlots`/`adPlacements`
  fields adopted from upstream `0.4.10`–`0.4.12`. The app waits out
  `Stream.availableAt` in `NativeStreamService` before using a signed URL, matching
  upstream's `waitUntilAvailable()` guidance for preroll-gated streams.
- The upstream `tvSamsung` client was adopted as the first player client; it is paired with
  the Samsung requests before the visionOS one.
- `Extraction.YtCfg` and its nested types gained `Sendable` so the cache can
  return a decoded config across its actor boundary.
- `SignatureSolver` loads the `yt-ejs` 0.9.0 `meriyah`/`astring` bundles and calls
  their `jsc.default` export. That bundle resolves its two dependencies with a
  `require` call and clones AST nodes with `structuredClone`, neither of which
  JavaScriptCore provides, so the app installs both shims before the helper
  loads. Without them the solver throws before it can decipher anything.
- `YouTube.probeVisionOSHLS()` requests an HLS manifest with only anonymous
  visitor data from the cached context or watch page, not the script or
  signature timestamp. `probeIOSHLS()` requests a manifest without loading
  watch HTML, player JavaScript, or the web client. These probes cache a valid response for nearby
  metadata reads; callers retain the full extractor as fallback. They use
  request-specific timeouts, and legacy player requests expose URL-free
  per-client diagnostics to the app log. The iOS client profile follows
  yt-dlp's 21.26.4 definition (October 2026).

When re-pulling upstream, reapply these rather than discarding them; the caching
change is the difference between ~2s and ~0.3s per playback resolution.

The upstream MIT license is preserved in `LICENSE`. The remote extraction
method is intentionally not used by FreeTube; playback requests local
extraction only.
