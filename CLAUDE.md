# CLAUDE.md

This file gives Claude Code the context, constraints, and conventions it must follow when working in this repository. Read it fully before touching any code. Re-read it when starting a new session.

---

## 1. What this project is

**FreeTube iOS** — an account-free native SwiftUI YouTube client: subscription feed, search, playback, local subscriptions, local history, local playlists, read-only comments, favorites, and downloads.

**Distribution:** TestFlight internal, sideload, or personal use. **Not for public App Store submission.** Do not suggest changes that assume App Store distribution.

**Platforms:** iOS 17.0+, Swift 5.9+, Xcode 15+.

**Bundle identifier:** `com.leshko.freetube`. This is also the reverse-DNS namespace for the `os.Logger` subsystem, `UserDefaults` keys, and internal `Notification.Name`s. Keep them on this same domain. Changing the identifier invalidates provisioning profiles and resets local state for any prior install.

---

## 2. Non-negotiable constraints

These come first. Violating them breaks the project.

0. Don't overexplain stuff. Be it in code comments or in the app. Don't add useless obvious commebts. Don't add lines of comments. If a comment is optional, omit it. Only add comments where they are absolutely essential. Don't explain obvious stuff. Don't add unnecessary labels. Don't explain things that the code or a feature does not do. Don't leave any prompt residues.

1. **No Google Cloud YouTube Data API or YouTube account.** Anonymous feeds and metadata go through `b5i/YouTubeKit`; native playback resolution goes through the vendored `alexeichhorn/YouTubeKit` snapshot exposed as `FreeTubeStreamKit`. Never add login, authenticated account requests, `GoogleAPIClientForREST`, `YTPlayerView`, IFrame embeds, or `https://www.googleapis.com/youtube/v3/...`.
2. **No `dimitris-c/AudioStreaming`.** It is for raw audio streams (Icecast/Shoutcast). YouTube serves HLS/DASH. Playback uses `AVPlayer` only.
3. **No App Store assumptions.** Do not add capabilities, entitlements, or workarounds aimed at App Store review. Sideload-honest behavior is expected.
4. **No telemetry, analytics, or remote logging by default.** Logs go to `os.Logger` only. Never add SDKs that beacon out.
5. **Anonymous operation is mandatory.** Never add login, capture or store account cookies, or synchronize local state with a YouTube account. `YouTubeKitClient` explicitly keeps both models cookie-free.
6. **Signed stream URLs are sensitive and time-limited.** Never persist them. In-memory cache only (`StreamURLCache`), 30-minute TTL max.
7. **MVVM with service layer is mandatory.** Views do not import `YouTubeKit`. ViewModels do not perform networking directly — they call services in `Core/Networking/`.
8. **SwiftUI only for UI.** No UIKit `UIViewController` subclasses except where bridging is unavoidable (`AVPlayerViewController`, `AVPictureInPictureController`). Wrap those in `UIViewControllerRepresentable` / `UIViewRepresentable`. There is no login `WKWebView`.
9. **Swift Concurrency is the default.** Use `async`/`await` and `AsyncSequence`. Use Combine only inside `PlayerStateManager` for `AVPlayer` time observation. Do not introduce RxSwift.
10. **No force unwraps in production code.** Use `guard let`, `if let`, or proper `throw`. Force unwraps allowed only in test fixtures.
11. **`@Observable` is the default for view models, not `ObservableObject`.** Injected through SwiftUI `@Environment(...)`.

---

## 3. Tech stack (locked)

| Layer | Choice |
|---|---|
| UI | SwiftUI (`@Observable`, iOS 17 APIs) |
| Async | Swift Concurrency, `AsyncSequence` |
| Networking (YouTube) | `b5i/YouTubeKit` |
| Native stream resolution | `alexeichhorn/YouTubeKit` 0.4.9, vendored as `FreeTubeStreamKit` |
| Downloads | Native resolved HLS/direct/paired streams with `URLSession` and local FFmpeg muxing; YouTubeKit direct-format fallback |
| In-process ffmpeg | `FFmpegSupport` (Swift wrapper around ffmpeg C library) |
| Playback | `AVFoundation` / `AVKit` (`AVQueuePlayer`, `AVPlayerViewController`, `AVPictureInPictureController`) |
| Mini / expanded player | Native `SwiftUIPlayerContainer` (SwiftUI presentation and gestures) |
| Images | `Kingfisher` |
| Legacy credential cleanup | `Security` (deletes credentials left by older builds) |
| Persistence | `SwiftData` (`@Model`); `UserDefaults` for simple flags via `UserPreferences` |
| Background work | `BackgroundTasks` processing jobs + finite UIKit background runtime (`BackgroundDownloadCoordinator`) |
| Logging | `os.Logger` with subsystem `com.leshko.freetube` |

The `b5i/YouTubeKit` project reference tracks `main`, but Xcode and CI honor the revision in
`Package.resolved`. When updating playback extraction, update that resolved revision as well;
otherwise builds silently continue using the older pinned implementation.

Adding any other dependency requires an explicit ask in the PR description with justification.

---

## 4. Project structure

```
FreeTube/
├── App/
│   ├── AppEnvironment.swift
│   └── RootView.swift
├── FreeTubeApp.swift
├── Core/
│   ├── Networking/        # YouTubeKit wrappers, one Service per response family
│   ├── Player/            # PlayerStateManager, PlaybackResolver, QueueManager,
│   │                      # AudioSessionConfigurator, NowPlayingCenter,
│   │                      # RemoteCommandCenter, StreamURLCache, HLSResourceLoaderDelegate
│   ├── Download/          # DownloadManager, NativeHLSDownloadService,
│   │                      # BackgroundDownloadCoordinator, DownloadTaskSnapshot
│   ├── Persistence/       # @Model types, PersistenceController, PersistenceWriter
│   └── Models/            # Domain types: Video, Channel, Playlist, Comment,
│                          # VideoFormat, VideoQuality, ErrorState,
│                          # PlaybackSource, UserPreferences, YouTubeServiceError
├── Features/
│   ├── Home/              # HomeScreen: the Search tab's native searchable host
│   ├── Search/            # SearchContent, SearchSuggestionList, SearchViewModel
│   ├── Subscriptions/     # SubscriptionsScreen + ViewModel
│   ├── Library/           # LibraryScreen, HistoryScreen, SubscribedChannelsScreen, ViewModels
│   ├── Channel/           # ChannelScreen + ViewModel
│   ├── Playlist/          # PlaylistScreen + ViewModel
│   ├── VideoDetail/       # VideoDetailScreen, CommentsSection, SaveToPlaylistSheet, ViewModels
│   ├── Downloads/         # DownloadsScreen + ViewModel
│   └── Settings/          # SettingsScreen + ViewModel
├── UI/
│   ├── Player/            # FullScreenPlayer, PlayerSurface, DownloadProgressOverlay
│   ├── Components/        # VideoCard, VideoRow, ChannelRow, CommentRow,
│   │                      # PlaylistRow, AddToPlaylistSheet, ActivityShareSheet,
│   │                      # shared list/row chrome
│   └── Modifiers/         # ErrorToastModifier
├── Resources/
│   └── Localizable.xcstrings    # en / es / ru / fr / de
└── Assets.xcassets
```

When asked to "add a feature", create or extend a folder under `Features/`. Keep shared UI atoms in `UI/Components/`.

---

## 5. File and naming conventions

- One type per file. File name matches the type name.
- Service classes end in `Service` (`SearchService`, `VideoService`).
- View models end in `ViewModel`, declared `@Observable` (iOS 17+).
- SwiftUI views are nouns (`VideoCard`, `HomeScreen`). Use `Screen` suffix for top-level screens.
- Async functions return concrete types or throw — no `Result` returns from public service APIs.
- Use `// MARK: -` to separate logical sections in files over 100 lines.
- Annotate iOS-17-only types with `@available(iOS 17.0, *)` even though the deployment target is 17.0 — it documents the dependency and keeps the build clean if the target ever drops.

---

## 6. Mandatory mapping: YouTubeKit response → service method → ViewModel

Every YouTubeKit response type gets exactly one service method. Do not call `YouTubeKit` from anywhere except `Core/Networking/`. Source of truth:

| Response | Service method |
|---|---|
| `SearchResponse` (+Continuation) | `SearchService.search(query:)` / `fetchMore()` |
| `AutoCompletionResponse` | `SearchService.autocomplete(query:)` |
| `ChannelInfosResponse` (+Videos/Shorts/Directs/Playlists +Continuations) | `ChannelService.fetchChannel(id:)` / `fetchVideos()` / `fetchShorts()` / `fetchDirects()` / `fetchPlaylists()` |
| `PlaylistInfosResponse` (+Continuation) | `PlaylistService.fetchPlaylist(id:)` / `fetchMore()` |
| `VideoInfosResponse` | `VideoService.fetchInfo(id:)` (iOS client) — **also `VideoService.fetchInfoViaTVHTML5(id:)`** (TVHTML5_SIMPLY_EMBEDDED_PLAYER context for PoT-resistant URLs) |
| `VideoInfosWithDownloadFormatsResponse` | `VideoService.fetchInfoWithFormats(id:)` |
| `MoreVideoInfosResponse` (+RecommendedVideosContinuation) | `VideoService.fetchMoreInfo(id:)` / `fetchRecommendedVideos(continuation:)` |
| YouTube Music search (no YouTubeKit type; raw anonymous `WEB_REMIX` InnerTube request) | `MusicSearchService.search(query:)` — single page; songs/videos/artists/playlists map to `SearchHit`, albums/podcasts omitted |

If a feature seems to need data without a clear mapping above, stop and ask before improvising.

---

## 7. Playback pipeline (critical)

Playback is stream-first. `PlayerStateManager` calls `PlaybackResolver`, creates an `AVPlayerItem`
from the returned source, and never imports either extraction library itself. Resolution order is:

1. **Existing local file.** `DownloadManager.localFile(for:)` wins immediately, preserving offline playback.
2. **Native local extraction, HLS-first.** `NativeStreamService` uses `FreeTubeStreamKit` with `methods: [.local]`. A cold HLS request probes visionOS with anonymous visitor data from the cached context or watch page, without fetching player JavaScript or making a web player request. The context-free visionOS request was removed after device logs showed `LOGIN_REQUIRED` on every trial, while the visitor-backed request returned a playable manifest. On-demand videos then try iOS, followed by the existing multi-client extractor. The iOS probe is skipped for live streams because its live HLS may require a PO token. The resulting URL is still AVPlayer-validated; the original-audio-language lookup may require additional player context on videos with alternate dubs, so do not remove it solely to shorten resolution. HLS extraction never runs the JavaScriptCore signature/n-parameter solver, which re-parses the whole ~2.5 MB player.js once per InnerTube client and was costing ~4s per play for a result the resolver then discarded in favour of this same HLS URL. For `audioOnly`, it selects a separate audio media playlist from the HLS master; the master itself includes video and cannot serve as an audio-only source. Progressive selection is the fallback when HLS is unavailable or lacks a separate audio rendition. If no combined stream is available, native MP4 video-only and M4A audio-only URLs are paired in an in-memory `AVMutableComposition`; a rejected HLS candidate also tries this pair before b5i. The dependency's hosted remote extractor is never enabled. Candidates are AVPlayer-validated.
   The same cached player response also supplies `playerStoryboardSpecRenderer`; the native result carries that dependency-neutral storyboard with the stream candidate, so previews require no second player request. Its VISIONOS response also supplies source caption tracks. Carry their short-lived URLs in the same in-memory candidate/cache and fetch JSON3 or TTML cues only when selected. Do not decode custom InnerTube JSON through b5i's `VideoInfosResponse`, which expects watch-page HTML.
3. **b5i direct streams, validated by AVPlayer.** `PlaybackResolver` produces iOS and then TVHTML5 HLS/progressive candidates through `VideoService`. These sit *behind* the native resolver: for ordinary VOD, `VideoInfosResponse` reports no HLS URL and its formats carry metadata without usable URLs (upstream documents that real URLs require `VideoInfosWithDownloadFormatsResponse.deciphersURLs(player:)`), so running them first spent ~1.5s per play on candidates that could not be produced. `PlayerStateManager` only accepts a candidate after its `AVPlayerItem` reaches `.readyToPlay`; failure or a four-second readiness timeout advances to the next strategy.
4. **Failure without a side-effect download.** If every direct resolver fails, playback reports a stream failure. It must not start an offline download. Explicit Download actions remain unchanged and continue to call `DownloadManager` directly.

Because HLS is now the usual source, `PlayerStateManager.applyQualityCap` sets
`AVPlayerItem.preferredMaximumResolution` from `preferredQuality.heightCap` so the user's quality
setting still bounds ABR variant selection. `.auto` stays uncapped.

**High-speed experiment (`experiment/high-speed-progressive`).** Normal playback still resolves
HLS first. An explicit menu selection above 2x triggers `PlaybackResolver.resolveForFastPlayback`,
which uses a separate memory-only progressive cache and never falls back to HLS. The working item
continues at up to 2x while an alternative is prepared. A direct MP4 is checked in a paused,
muted, viewless AVPlayer probe. Paired remote MP4/M4A tracks, which stalled when probed directly
on device, are downloaded into an app-owned temporary directory, muxed to a local MP4 without
re-encoding, then probed. Both media transfers reuse the validated ranged downloader when the
source advertises its length, with the ordinary file transfer as fallback. This has a single
combined-byte progress bar, a Cancel control, an input cap of
1 GB or less on low-storage devices, and a 200 MB storage reserve. It does not enter Downloads;
before accepting the temporary mux, compressed samples must exist near its advertised end. Device
logs showed a specific doubled-timeline case: both adaptive source URLs declared the same duration
as the working HLS item and video metadata, but AVFoundation reported twice that duration for
both downloaded tracks; their compressed samples stopped at the URL-declared endpoint. Only when
both URL hints, the HLS duration, the 2x discrepancy, and sample probes agree does preparation
use the URL durations for composition. Other mismatches are rejected, and the exported duration
and sample tails are checked before swapping. Inputs are removed after
muxing, the output is removed on video replacement/dismissal, and
abandoned files are removed on next launch. Normal playback and holds never initiate this transfer,
nor does a saved high-speed preference on a newly opened video. Accept only a ready item with
fast-forward support and the required audio/video tracks. Never transfer the probe's `AVPlayerItem`
to the visible player: AVFoundation crashes when one item is associated with two players, even after
detachment. Create a distinct item from the prepared asset, then seek to the position at handoff and
restore current play/pause intent. Use time-domain audio pitch correction for speech. Replacing or
dismissing the video invalidates the preparation; failure keeps the working stream at up to 2x.
Successful progressive playback stays on that fixed-resolution source for the rest of the video,
even after lowering the rate. No new dependencies or persistent signed URLs. Settings owns the
saved default playback rate (`defaultPlaybackRate`); player-menu choices apply only to the current
video, and a new video resets to that default. The legacy `playbackRate` setting mixed default and
current-video choices and cannot be migrated unambiguously, so the distinct default starts at 1x.
Holds never write it either.

**Playback starts optimistically.** `resolveAndPlay` installs the candidate, sets
`loadState = .buffering`, and calls `play()` right away instead of waiting for `.readyToPlay`. This
is purely about perceived latency: warm resolution is ~0.4s but AVPlayer readiness is ~2s, i.e. ~80%
of the tap-to-video wait, and AVPlayer exposes no "first frame rendered" signal to key off.

**`automaticallyWaitsToMinimizeStalling` must stay `true`, and setting it to `false` breaks
playback outright.** It reads like the lever that makes an optimistic start take effect sooner; it is
the opposite. `AVPlayer.rate` ignores a nonzero rate set while the current item isn't ready, so the
only reason the early `play()` survives to readiness is that `true` parks the player in
`.waitingToPlayAtSpecifiedRate`, from which it starts on its own. With `false` there is no holding
state: the call is discarded, `timeControlStatus` never changes, and — because `play()` sets
`isPlaying = true` as a UI prediction — nothing downstream notices. The video sits on its thumbnail
until the user pauses and plays again. Correspondingly, the `.readyToPlay` retry is gated on
`player.timeControlStatus == .paused`, never on `isPlaying`, which is a prediction rather than an
observation and reads `true` whether or not AVPlayer honoured the request.

**Validation is unchanged.** A candidate is still only *accepted* on `.readyToPlay`; on `.failed` or
a readiness timeout the strategy goes into `excludedStrategies`, the transport is paused (the
optimistic `play()` left it playing or waiting-to-play on a stream we're abandoning, and `isPlaying`
/ NowPlaying must not keep advertising it), the queue is emptied, and the loop asks for the next
candidate. Readiness
is observed through KVO on `AVPlayerItem.status` — the single observation installed by
`observe(item:)`, never a second competing one — feeding a continuation, which replaced a 100ms
polling loop. That continuation is resumed exactly once, by whichever of KVO, the timeout task, or
task cancellation arrives first; every path funnels through the token-checked finish method in
`PlayerItemReadinessGate` on the main actor, so a late waker can't settle a newer candidate's wait.

After acceptance, a terminal item failure or `failedToPlayToEndTimeNotification` gets one bounded
resolver pass that excludes the failed strategy. Preserve the selected video, queue, presentation,
transport intent, and playback position (or distance behind the live edge). `PlayerPlaybackRecovery`
holds that immutable retry context and computes the live seek target; `PlayerStateManager` still
owns the retry decision, item swap, and seek. Do not retry on a transient stall alone, refetch
recommendations or details, or start a download. A second terminal
failure or exhausted alternatives surfaces a playback error. Log only error domain/code, never an
item error's `userInfo`, which can contain the signed stream URL.
The failed-player overlay offers a deliberate Retry action. It invalidates only that video's
in-memory stream URLs and starts a new resolver session without calling `load(_:)`, which would
reset the queue and playlist. A retry preserves the current position and player presentation.

Automatic next-item download prefetch is disabled. Recommendation queue filling remains independent
and still runs after playback begins. Signed URLs are used immediately or stored only in
`StreamURLCache` with its 30-minute maximum TTL. Rapid video changes cancel the prior resolution;
the player also checks the selected video ID before installing a result.

### Shape

```swift
enum PlaybackSource {
    case direct(URL)
    case localFile(URL)
    case composite(video: URL, audio: URL)
}
```

`PlaybackItemFactory` builds a direct `AVPlayerItem` for single URLs and composes the separate
tracks for `.composite`; `PlayerStateManager` alone installs and validates it. Its sole item-status
observer forwards readiness to `PlayerItemReadinessGate`, which owns the one pending continuation
and settles KVO, timeout, and cancellation through a single token-checked path. A returned source is a candidate, not proof of playback: resolver strategy names are logged (never signed URLs),
and a rejected strategy is excluded before requesting the next candidate.

---

## 8. Player UI rules

- **One `PlayerStateManager`** is the single source of truth for current playback. Injected via SwiftUI `@Environment(PlayerStateManager.self)`.
- **Explicit queue state stays observable in `PlayerStateManager`.** `PlayerManualQueueStore` owns its local serialization and ordering rules, including visible-row moves around blocked entries; it never owns an AVPlayer or presentation state.
- **Mini and expanded presentation is owned by `SwiftUIPlayerContainer`.** The same `AVQueuePlayer` instance remains mounted in `FullScreenPlayer`; the mini-player is lightweight SwiftUI chrome and artwork, never a second player. Interactive vertical drags track the finger and can be reversed before release. The container respects the details panel's scroll-origin flags and yields entirely while Chapters or portrait fullscreen owns vertical gestures. Floating-player placement is optionally saved as a corner plus a normalized vertical position, with its width clamped to the current viewport on restore; the default still returns a newly collapsed player to bottom-trailing.
- **Direct video selections open the expanded player immediately.** `PlayerStateManager.load` defaults `expandPlayer` to `true`; automatic next/previous transitions pass `false` so they preserve the presentation state the user chose. Downward mini-player dismissal must call `PlayerStateManager.dismiss()` so playback, resolution, Now Playing, and presentation state are torn down together. Upward drags and tapping the artwork/title expand it.
- **Mini-player title/subtitle are static SwiftUI labels.** Keep them single-line and vertically centred; do not add timer-driven marquee state because earlier implementations clipped, accelerated, or disappeared as playback metadata changed. Its explicit X remains before the thumbnail and calls `PlayerStateManager.dismiss()`.
- **Presentation polish stays independent of playback and gesture decisions.** `MiniPlayerArrivalModifier`
  adds a restrained, interruptible settling spring to mini chrome only. `PlayerZoomModifier` scales
  only media in fullscreen, leaving transport controls fixed. `PlayerZoomModel` combines native
  pinch and two-finger pan samples with a shared baseline and window-coordinate translation;
  gestures recognize on the existing AVPlayer bridge, with two-finger play/pause explicitly
  requiring pinch/pan to fail. Zoom follows the pinch focal point without animation and settles
  near centred normal/screen-fill detents, while larger arbitrary zooms retain bounded panning.
  Selection haptics and a brief scale label indicate the detents. Zoom
  resets on video/viewport changes and fullscreen exit. Respect Reduce Motion for settling effects.
- **Playback ticks belong to leaf views.** `PlayerTimelineOverlay` alone reads the live elapsed
  time for expanded controls; `PlayerTransportOverlay` observes infrequent transport changes.
  Do not pass the live playback clock back through `CustomPlayerControls` or its parent.
  Feed refresh counts similarly belong to `FeedRefreshProgress` in the navigation bar, rather
  than a changing List row that shifts videos and invalidates the feed on every channel update.
- **Automatic subscription-feed refresh is opt-in and foreground-only.** The Feed tab checks the
  last successful refresh and last in-session attempt against the selected interval (1, 6, 12,
  or 24 hours). It pauses when the tab is not selected or the scene is inactive, defers while
  the player is expanded, and uses the same deduplicated refresh path as pull-to-refresh. Automatic
  runs keep the current pagination while showing the same cancellable progress row as manual refresh. A separate
  opt-in view-count schedule rotates through four subscribed channels per chosen interval while
  Feed is visible; it updates only existing cached counts in place, leaving row order and upload
  estimates unchanged. Pull-to-refresh on a channel reloads that channel alone and refreshes its
  local feed entries when subscribed.
 Feed's filter menu mirrors Search's structure (Watch history, Upload date, Length, Views
 submenus; Reset disabled until something is set). `FeedVideoFilter` keeps Feed's watch-status
 choices but reuses Search's upload/length/view presets, matching, and range sheets; it is saved
 as one JSON preference and migrates the older separate watch/duration keys. A Browsing setting
 hides the toolbar icon without clearing filters already applied.
- **Loading feedback reflects real work.** Search and public-playlist pagination share a stable
  `MediaPaginationFooter`; after failure, preserve loaded rows and offer explicit retry instead
  of silently repeating lookahead requests. Search continuations and errors are generation-guarded
  so a cleared or newer query never receives old pages. `SubscriptionSectionIndex` keeps its
  drag state outside the grouped subscriptions List. Do not attach parent gestures to that List.
- **Browsing polish must preserve native navigation environments.** `ResponsiveButtonStyle`
  uses ordinary value-keyed animation for its opacity/scale feedback. Do not reintroduce scoped
  placeholder-content animation wrappers around List or navigation/button labels. Local playlist
  Lists remain mounted through their first read via `InitialContentLoadingModifier`, with an
  opacity handoff and no empty state until that read finishes. Library uses one native
  `NavigationStack` inside its tab, with direct `NavigationLink` rows and an item-based destination
  for external channel/playlist routes; Settings keeps its root-presented stack. Native List rows
  already provide the minimum touch height.
- **Settings presentation belongs to RootView, outside Library's NavigationStack.** On iOS 26.3.1
  inside LiveContainer, a Library-owned Settings sheet accepted navigation actions without showing
  destinations; the root-owned sheet navigated normally. Library's three rows are plain native
  links, but device tests showed they worked on a Library-first launch and failed on a Feed-first
  launch even after removing the path binding. Giving the Library tab direct ownership of its
  `NavigationStack` and using simple `@State` selection made all three rows work from Feed on device,
  but moving the player beside the tab made playback audio-only with no visible overlay. The known-good
  `SwiftUIPlayerContainer` layout is therefore restored while retaining the navigation changes;
  verify both Library and player on device before considering this issue resolved. Do not restore the
  failed blank-tab overlay, one-time remount, or temporary navigation probe. Library count work
  remains gated on root visibility. Download-cache observations belong to
  `DownloadsSettingsFooter`, not the whole Settings form.
- **Navigation titles use native title APIs.** The September 27 LiveContainer report trapped
  in SwiftUI's environment lookup while a custom navigation-title toolbar host was laid out.
  Channel titles still appear after header collapse and Downloads shows its selection count,
  but neither uses a custom `.principal` toolbar host. This hardens the reported path; the IPS
  does not include an application source line proving the precise originating view.
- **The optional portrait lock never applies to the expanded player.** `OrientationPolicy`
 feeds the app delegate's supported orientations: portrait-only while browsing with
 the Appearance lock on, everything while `fullScreenPresented` is true. `RootView` updates it
 on either change; collapsing the player while sideways returns the interface to portrait.
- **Tab selection must survive player and system presentations.** `RootTabShell` owns the native
  tab view separately from player rendering. `RootView` holds selection in `@State`; each app
  launch starts on Feed (or Search if Feed is hidden), not the last scene-restored tab. Within
  a session, player/context links route into the current tab's stack, not Feed. Minimization,
  alerts, and ordinary reappearance must not reset the selection.
  Library/Settings destination buttons keep a white tint rather than inheriting the red accent.
- **Channel initial loads are model-owned.** Concurrent/reopened callers await the same
  `ChannelViewModel.initialLoadTask`; cancelling a view appearance must not discard its channel
  result or strand a replacement caller. The skeleton represents pending/loading work only;
  a completed failure or interrupted request without data shows an explicit retry state.
- **Channel scroll tracking excludes negative overscroll.** Native rubber-band motion remains
  visual feedback; its rebound must not count as a positive header-collapse delta. Feed navigation
  consumes an initial context-menu request once, even if its tab mounts after delivery.
- **The player download control is stateful.** Available starts a download; active cancels through
  the shared manager; saved presents a native destructive confirmation and deletes the local file.
  Keep the selected video captured by that confirmation. Suppress errors caused by user cancellation
  and check cancellation again after the network gate before starting a transfer. Mini-player
  transport shows Replay when `hasEnded`, using the existing replay-capable transport action.
- **Download progress is overall, not per-track.** `DownloadOverallProgress` estimates weighted
  video/audio/finalization progress monotonically and reserves 100% for validated completion.
  Whole native transfers and audio-only downloads use a single transfer range. Phase changes
  do not remove the progress bar. The manager ignores recently cancelled snapshot IDs so late
  callbacks cannot resurrect removed rows or start a compatibility fallback after cancellation.
- **Short channel tabs reserve only the header-collapse range.** Subtract the tab bar and top
  spacing from their minimum content height; reserving a full viewport adds excess blank scroll.
  Fullscreen-exit swipes hide controls and do not reveal them during the orientation transition;
  explicit fullscreen-button exit retains its existing control behavior.
- **System-chrome clearance is measured, not guessed.** `PlayerLayoutMetrics` reads the existing key window and native `UITabBar` frames without creating UIKit UI. The expanded black canvas remains edge-to-edge while its portrait content starts below the status area; the custom SwiftUI mini-player sits immediately above the measured tab bar. Its default is Liquid Glass, with an independent OLED mini-player toggle.
- **`AVPlayerViewController`** wrapped in `UIViewControllerRepresentable` (`PlayerSurface.swift`) remains the video-rendering and automatic-PiP engine, with `showsPlaybackControls = false` and video-frame analysis disabled. `CustomPlayerControls` owns the visible YouTube-style play/pause/replay, previous/next buttons, auto-hide chrome, and `SponsorBlockTimeline`; `FullScreenPlayer` renders the configurable top-right controls. `PlayerStateManager.hasEnded` is the authoritative natural-end state. The underlying `AVQueuePlayer` must use `actionAtItemEnd = .pause`; its default `.advance` removes the sole finished item, producing a black surface and leaving replay with nothing to seek. The app's end observer owns automatic queue advancement instead. An exhausted item therefore remains on its final frame, replay seeks that existing item to zero without resolving again, and seeking backward resumes playback. The in-player quality menu presents a **preferred maximum**, never a guaranteed delivered resolution: AVPlayer's HLS selection can stay below the ceiling. HLS ceilings apply through `preferredMaximumResolution`, while fixed progressive/local assets retain their encoded quality and use the preference on the next resolution. Optional top-right controls are placed in one of three persisted groups—directly on the player (no fixed count; the row scrolls horizontally on narrow surfaces), in the native More menu, or hidden—with migration from the previous order/hidden preferences. The collapse button remains fixed at leading. Controls use unbacked white glyphs with shadows rather than dark button circles. Fullscreen requests landscape-right and toggles back to portrait. Loop is not duplicated in Up Next. Native icon-only Share and Download controls sit trailing on the uploader row. Share consolidates the system share sheet, browser, clipboard, timestamp, and downloaded-file actions. Download calls `DownloadManager.ensureDownloaded` and reflects active/completed state. There is no separate transport bar below the video and no bottom Close pill. The controls remain mounted and fade by opacity so their layout does not churn during auto-hide. The initial hide timer is scheduled when the first item reaches `.readyToPlay`, since the view normally appears before playback begins. During horizontal gesture seeking, the timeline alone becomes visible and follows the preview target even when the rest of the chrome is hidden. The video remains full-width in compact-height landscape; only the timeline is lifted by the portion of the 16:9 surface extending below the viewport. The timeline seeks only on drag end, places time labels above the track, emits one light haptic when a scrub crosses a chapter boundary, and renders enabled SponsorBlock segments at exactly the track's thickness. `PlayerStateManager.seek` pins its optimistic target until AVPlayer confirms the seek (plus a short stale-tick drain), preventing the scrubber from flashing back to the old periodic-observer position. Automatic PiP-on-background is enabled; reopening the expanded player cycles `allowsPictureInPicturePlayback` off long enough to terminate its internally owned PiP presentation, then restores eligibility for the next background transition. There is intentionally no AirPlay or manual PiP button.
- **Player gestures recognize on `AVPlayerViewController.view`.** `contentOverlayView` is used only to draw feedback; it does not receive player touches on iOS 26. `PlayerGestureCoordinator` attaches simultaneous, non-cancelling recognizers to the controller root for single-tap control toggling, a two-finger tap for play/pause, double-tap left/right seek by the chosen 5/10/15/30-second or custom 1–120-second interval (default 10), a direct horizontal-drag seek, and an optional 0.35-second hold for a configurable temporary playback rate (default 2×), restoring the prior rate on release. The Off setting disables double-tap seeking and restores immediate single-tap control toggling. Disabling hold-for-speed disables only that recognizer. Two-finger playback toggling routes through `PlayerStateManager`, not directly through `AVPlayer`, so observable and Now Playing state remain synchronized. Play-state observation must not reveal the controls; each visible control action already does so explicitly, while gesture, remote, and automatic changes preserve chrome visibility. Horizontal seeking direction-locks only when horizontal velocity dominates vertical velocity, previews the signed offset from the drag's starting playback position in a compact top capsule, feeds that temporary target into the custom timeline, and commits on release. A slow full-width drag spans 60 seconds for videos below 30 minutes, 90 seconds below one hour, and 120 seconds for longer videos; horizontal velocity smoothly boosts the range up to 3× while vertical drags remain available to collapse the player. The coordinator owns a strict 0.22-second tap-pairing window instead of UIKit's more generous fixed double-tap timeout. After the initial pair, a 0.22-second seek session counts each additional tap as another chosen interval and displays the cumulative offset; each tap resets the timeout. This single owner prevents successful seek taps from leaking into control visibility toggles.
- **Gesture feedback is compact and edge-biased.** Held-speed and horizontal-drag feedback use the same SwiftUI ultra-thin-material badge at 10% of the video surface height. The badge is 26 points high and grows to fit longer timestamps; live scrubbing shows the signed offset from the drag's start instead. The held-speed indicator alone has a style setting—Pill (default), Text only (shadowed white label, no capsule), or None, migrated from the old pill toggle—and can optionally hide after a typed 0.5–10 second delay (default 1 s) while the hold continues; seek feedback always keeps the pill. Double-tap feedback has no backing capsule: it uses bold white text with a subtle black shadow plus two drawn, lightly pulsing chevrons at 18%/82% of the width. Horizontal swipe seeking can be disabled independently without removing timeline scrubbing. The Save, Share, and Download shortcuts beneath the video can each be hidden without deleting their data.
- **SponsorBlock is opt-in and playback-independent.** `SponsorBlockService` performs a read-only
  k-anonymous hash-prefix lookup for only the selected video; it never submits skip/view telemetry
  and caches segment data in memory only. `PlayerSponsorBlockCoordinator` owns AVPlayer boundary-time
  observers and skip deduplication; `PlayerStateManager` owns fetching, notices, and seeking without
  blocking stream resolution. Duration categories independently support Disabled,
  Show only (timeline marker), or Automatically skip. `poi_highlight` is a point marker and instead
  supports Disabled, Show only, or Ask; Ask presents a configurable-duration prompt to jump to that timestamp
  as soon as the lookup returns. SponsorBlock's `full` action is a whole-video label, not a skip
  range. The supported labels are Sponsor, Exclusive access, and Self-promotion; show at most one
  beside the title in that priority order, plus a slim timeline stripe. `exclusive_access` supports
  Disabled or Show only. Never turn a `full` action into an automatic seek. `chapter`
  also supports Disabled or Show only; when enabled and submitted for a video, its named chapters
  replace YouTube chapters in the existing chapter browser, with YouTube chapters retained as the
  fallback. `hook` is an ordinary duration category. Manual seeks
  immediately evaluate their destination, and rewinding before a handled segment rearms it. Undo
  returns to the settled manual-seek position when the user landed inside a segment, while normal
  boundary skips return to the segment start; Undo is deliberately exempt from rearming so it can
  replay the segment without instantly skipping again. Automatic
  skips show the configurable-duration Undo banner using the category color. A user-selected
  minimum skip length filters automatic skips only, so shorter segments can still appear on the
  timeline. The defaults remain any length and five seconds.
  Prompt/Undo banners sit above the custom timeline using the same orientation-aware bottom inset,
  so they never cover its time labels.
  AVKit has no public API for adding ranges to its native scrubber, so do not inspect or mutate its
  private seek-bar hierarchy; markers require a separate public/custom UI in a future change.
- **DeArrow is optional presentation-only branding.** Independent title/thumbnail settings default
  off; random-frame fallback defaults on when thumbnail replacement is enabled. `DeArrowService`
  performs read-only hash-prefix branding lookups and low-priority thumbnail requests, with three
  concurrent videos, bounded in-memory caches, and rate-limit backoff. `DeArrowVideoContent` owns
  per-row observable state; originals remain visible until a valid replacement arrives. Never
  overwrite `Video` or saved metadata, or make playback wait for branding. The small per-video
  switch is a sibling of the playback tap target and shares original/replacement choices for the
  current session through `DeArrowOriginalsStore`. An approved original thumbnail suppresses
  random fallback; unknown-duration and live videos do not generate random frames.
- **Expanded player details are resilient and optionally prefetched.** Tapping the video title toggles the description
  with a short animation. It stays expanded while `VideoService.fetchMoreInfo` loads the full
  description, retains a non-empty feed snippet when the fetched description is empty, shows
  “Description unavailable” on a genuine miss/failure, and offers an explicit retry.
  The default-on “Prefetch details and comments” preference starts only after AVPlayer accepts its
  playback candidate. `VideoContentPrefetchStore` deduplicates the `MoreVideoInfosResponse` already
  used for recommendations, caches at most twelve videos in memory, and fetches only the initial
  comments response; continuations and replies stay explicit. Disabling it restores fully lazy loads.
  The pinned b5i response exposes chapter title, start time, timestamp text, and thumbnails via
  `MoreVideoInfosResponse.chapters`; `VideoService` maps those into app-owned `VideoChapter` values.
  The timeline punches transparent separators at chapter boundaries and shows the active chapter beside
  elapsed time. That label opens a thumbnail chapter browser over the lower feed in portrait and
  in a trailing split column in landscape, leaving the video interactive; rows seek directly. A
  only a fresh downward gesture that begins with the list already at the top may dismiss it—a
  gesture that merely scrolls back to the top must end first. Preserve roughly 34 points of native
  ScrollView rubber-banding before transferring into a mildly resisted sheet drag, then settle
  using panel-relative distance and projected velocity without haptics. The
  complete sheet background must move with that drag so it reveals the live feed underneath;
  use solid black for OLED mode and material otherwise. Portrait shows a
  native-style drag indicator; landscape has no swipe dismissal and retains only its close button.
  Suspend the SwiftUI container's global content drag only while that browser is presented so the gestures do
  not race; normal interactive feed-to-mini-player dragging must return as soon as it closes. In
  landscape, preserve the established video/sidebar geometry and constrain only the lower
  metadata/feed column to the width left of the chapter sidebar—never allow titles underneath it.
  Remove the landscape sidebar atomically (`.identity` transition): combining a trailing material
  transition with simultaneous player-column expansion leaves a one-frame strip on the right.
  Native extraction wraps `playerStoryboardSpecRenderer` in an app-owned `VideoStoryboard` and
  carries it with the successful playback candidate. The storyboard and signed stream URL share
  the existing 30-minute in-memory cache; no redundant b5i player request is made. b5i fallback
  candidates can still supply `VideoInfosResponse.storyboard`. Only a direct drag on the timeline shows the
  cropped sprite tile, positioned close above and following the scrubber while remaining clamped inside
  the video edges. The compact tile has no duplicate timestamp or dark card—only a thin white border.
  Horizontal swipe seeking still previews its target on the timeline without a tile.
  The stats row is always visible directly beneath the title, outside the expandable description.
  It shows views plus an explicitly labelled upload date/relative upload value, never the video
  duration (duration already belongs in the player timeline). Prefer the exact display strings from
  the prefetched response and fall back to the `Video` summary fields while that request is pending.
  Live streams are different: the player/list `viewCount` is not concurrent viewership. Display
  only the watch-page count whose renderer explicitly sets `isLive`, and refresh that text every
  60 seconds only while the live player is expanded in the foreground. If YouTube omits that
  marker, omit the viewer count rather than relabel a total view count.
- **Up Next and Comments are always present as independent collapsed sections.** There is no
  queue/comments mode switch. Mounting `CommentsSection` must not fetch comments: it defaults
  collapsed and performs its first request only when the user expands it, preserving the player's
  no-comment-load performance characteristics. Both section headers are tappable across their
  available width. Their order is configurable under Player settings and stored locally.
  Up Next alone supports compact, small, and full-width thumbnail rows, while the manual queue
  remains compact. The current video
  is hidden from the visible Up Next rows; compact autoplay and repeat icons appear beside the
  heading only while Up Next is expanded. The optional sticky Comments heading defaults off.
  Feed and Up Next channel navigation are separate opt-in preferences. In Feed and search rows
  only the channel avatar opens the channel; the channel name plays the video like the rest of
  the row. Up Next
  avatars have their own preference; channel actions use the player's existing collapse-and-route
  path, while video titles and thumbnails keep their playback action.
  When enabled, its pinned Section belongs to the panel's main lazy stack. Keep the unpinned
  scroll hierarchy stable and avoid nested pinned stacks or unbounded scroll-offset state writes.
  Queue deletion
  uses swipe actions rather than permanent edit-mode minus controls. Existing comment replies use
  YouTubeKit's reply continuation token and load only when their inline like-row control is expanded.
  YouTubeKit has no literal comments-disabled Boolean. Treat a `MoreVideoInfosResponse` with neither
  a continuation token nor a comments header/count as disabled and show that state after expansion;
  a present zero-count header is an available empty section, not disabled. Preserve its formatted
  comment count in `VideoInfo` and show it in the collapsed section heading. Keep expanded metadata
  app-owned: structured description runs map to `VideoDescriptionPart`; timestamp-shaped runs seek
  locally even when YouTube labels them as video links, while ordinary links use the system handler
  after unwrapping YouTube tracking redirects. AVPlayer's display-correct `presentationSize` expands
  tall portrait media. On iOS 18+, native `onScrollGeometryChange` progressively compresses it
  toward 16:9 over a scroll range equal to the height difference; retain the geometry probe only as
  the iOS 17 fallback. Saturate the observed offset at that range and update the player's top-edge
  flag only when it changes; raw offsets from ordinary comments scrolling must not invalidate the
  whole player every frame. Opt-in `PlayerScrollDiagnostics` records raw callback gaps without
  publishing them as view state. The lower panel reserves that range even when its content is short and
  counteracts its own content offset with measured top padding until the collapse completes, so
  player compression happens first and ordinary feed scrolling begins only at the compact player
  border. Do not use a visual offset here: it makes the bottom of long comment lists unreachable.
  Cached MoreVideoInfos metadata may replace
  direct-URL placeholder titles/uploader details without restarting playback.
- **Search is search-only and follows stock iOS search.** It must not request or render a
 home/trending/discovery feed. The field uses `.navigationBarDrawer(displayMode: .always)`.
 Recent channels and recent searches show whether or not search is active (the clean empty
 state appears only when both are empty). Their headings are ordinary scrolling rows, never
 pinned Section headers. Channels show three at a time with a More row revealing three more.
 Privacy settings set how many of each to keep by typing any value from 1 to 500 in a
 number-entry alert (the same pattern as the custom seek interval)
 (`RecentHistoryLimits`; defaults 20 searches, 12 channels); saving trims older entries and display honors a lowered limit immediately. Inactive, a recent search opens the field with that
 query filled in and its suggestions showing, ready to submit; it never runs from the inactive
 screen, because that would show results outside the active search. Active, a recent search runs
 immediately. Live suggestions appear while typing. A keyboard/suggestion/history submission swaps the content to results in place and
 search stays active—query and Cancel in the field, keyboard dismissed. Every search therefore
 starts from, and its results stay in, that one active state; never force `isPresented` or end
 presentation to change it. Cancel or the field's clear button empties the query and clears the
 results. Channels and playlists push over the active search (only the keyboard is resigned), and
 going back returns to the same query and results. Active search hides navigation-bar items, so
 the first results row is a custom "Search" title with a Feed-style result-type subtitle menu
 (All results / Videos / Channels / Playlists; type is not repeated in the filter menu, whose
 count and reset ignore it). The filter menu is a trailing text label with a chevron on that
 same subtitle row, where Feed shows its refresh age: "Filters", or "YouTube Music" for that
 source, with an accent color and narrowing-filter count when active. The layout mirrors Feed's
 native bar (an empty 44 pt toolbar-height row, then the large title and subtitle row, no
 divider; offsets were measured against a Feed/Search overlay), and it scrolls away with the
 list; do not pin it over the List or move it to the toolbar. The header row's height must not
 change with filter state, because a re-measured List row stutters; the filter label reserves
 its widest text so switching to YouTube Music never clips mid-layout. With compact rows,
 channel and playlist results take the compact video thumbnail height as centered padding,
 matching video rows without stretching their artwork. Its Source option switches between YouTube (default)
 and YouTube Music; the source is a mode that survives new queries and filter resets, and Music
 disables sort/upload-date/length. Results include videos, channels, and playlists. Mac uses an
 inline field because native search collapses awkwardly there. Search stays an ordinary peer
 tab—never assign `TabRole.search`, which detaches it visually on iOS 26. The live field value
 and last submitted query are tracked separately, so editing a displayed query reveals its live
 suggestions rather than leaving stale results in front.
  No UIKit tab gesture observer is
  installed. Selecting a suggestion or history entry passes that row's query explicitly
  to the search submission before resigning keyboard focus; never rely on a later read of field state.
  Selecting a video also resigns focus without dismissing the search UI. Never attach a parent tap
  or drag recognizer around the search `List`: even a simultaneous gesture mask can consume native
  row and Clear-all buttons on iOS 26. The true empty state handles its own background tap, and every
  Search scroll container uses immediate keyboard dismissal as soon as scrolling begins.
- **Direct YouTube URLs submitted through Search start playback immediately.** Accept `youtu.be`
  links plus YouTube `/watch?v=`, `/shorts/`, `/embed/`, and `/live/` forms, with or without a scheme.
  Validate the extracted 11-character ID before creating a lightweight playback seed. Metadata is
  fetched through `VideoService` only after `PlayerStateManager.load` starts resolution, then applied
  only if that ID is still current; metadata enrichment must never restart or delay stream resolution.
- **`AVQueuePlayer`**, not `AVPlayer`. Required for `advanceToNextItem()` and queue introspection. Important: `replaceCurrentItem(with:)` is a no-op on `AVQueuePlayer` when its internal queue is empty (our usual state). Use `removeAllItems()` + `insert(_:after:)` (see the `loadItem` helper).
- **Background audio:** `AudioSessionConfigurator` runs at app launch with `(.playback, .moviePlayback)`. The optional “Allow audio from other apps” preference adds `.mixWithOthers` and reapplies the session immediately; it defaults off so FreeTube retains normal primary-media behavior. While another source is active, FreeTube remains secondary and does not fight for Now Playing ownership. Starting or resuming FreeTube when `isOtherAudioPlaying` is false reactivates the unchanged mixable session and republishes its metadata; stopping the other source alone does not trigger an automatic takeover.
- **Now Playing:** `NowPlayingCenter` keeps `MPNowPlayingInfoCenter.default().nowPlayingInfo` in sync — title, channel as artist, thumbnail (downloaded via Kingfisher) as artwork, elapsed/duration. Metadata and `MPMediaItemArtwork` are cached per current image; the 0.5-second playback tick updates only elapsed time and rate.
- **Remote commands:** `RemoteCommandCenter` wires `MPRemoteCommandCenter` for play/pause/next/previous/skip ±15s/seek.
- **The player area never shows a spinner on black while starting.** `PlayerArtworkBackdrop` paints `PlayerStateManager.currentArtwork` — the Kingfisher-cached thumbnail the user just tapped — over the video surface for every state except `.idle` / `.readyToPlay`, and `DownloadProgressOverlay` contributes only a small unlabelled spinner during `.resolving` / `.buffering`. Two constraints on that layer: it must sit *above* `PlayerSurface` in the ZStack (`AVPlayerViewController` paints its own opaque black background, so anything below it is invisible), and it must be `.allowsHitTesting(false)` or it swallows taps meant for the system playback controls. The dimmed scrim + text label + determinate bar treatment is reserved for `.downloading` and `.failed`, which are minutes-long or terminal and genuinely need words.
- **`LoadState.buffering` means "URL installed, `play()` already issued, AVPlayer not ready yet".** In that state the mini-player shows the real thumbnail and the channel name, not a placeholder glyph and "Preparing…" — the point of the state existing is that there is nothing left to prepare. Only `.downloading` (a real file transfer the user can't preview) still swaps in the download glyph.
- **Queue and navigation history are separate:** ordinary video loads replace the visible queue with the current video, then append at most 5 fresh recommendations. A private, bounded (50 item) browser-style playback history powers Previous/Next: Previous walks backward without adding rows to Up Next, and Next first walks forward to the video the user came from before resuming queue recommendations. Curated Play all / Shuffle all queues retain their explicit ordering and skip recommendation replacement. The Up next rows are collapsed by default so they do not participate in normal player redraws. On end-of-queue with repeat off, `playNext()` may re-fire recommendations using the current item as the seed.
- **Comments paginate within their lazy section.** The default loads continuations when the
  bottom sentinel appears; a Player setting replaces that with an explicit Load more button.
  Do not restore an eager `VStack` inside the player's outer `ScrollView`: SwiftUI lays out every
  row immediately there, which chains continuation requests and causes playback UI lag.
- **Long comments stay compact by default.** `CommentRow` limits long bodies to three lines and exposes an inline Read more / Show less control. Its inexpensive character/newline heuristic may produce occasional false-positive controls by design. The explicit comment continuation remains a compact neutral Load more button; it must never become an eager scroll sentinel.
- **Playback progress is local and conservative.** `PlayerWatchHistoryTracker` owns the observed-playback qualification, resume rule, and deduplicated writes through `PersistenceWriter`; `PlayerStateManager` supplies player state and remains the single playback owner. Progress is saved at most every ten seconds and on pause, dismiss, or video replacement. Resume lookup runs concurrently with stream resolution and seeks only after the winning item is ready. Positions below ten seconds, within thirty seconds of the end, or beyond 95% are not resumed. Legacy Link downloads are excluded.
  Watch history normally starts only after actual playback reaches the lesser of 5% or ten
  seconds. The optional “Add to history when opened” preference creates the history row at launch
  without replacing any existing resume position; progress still waits for real playback.
- **Popup body backdrop is translucent unless OLED mode is enabled.** The expanded `FullScreenPlayer` normally paints a `.thinMaterial` rectangle behind the entire popup body. The explicit OLED preference replaces only that outer lower-player backdrop with true black; opaque black outside that preference is a regression. Common offenders + neutralizers:
  - **`NavigationStack` inside the popup body:** the nav bar paints an opaque system background even with the title hidden. `.toolbarBackground(.hidden, for: .navigationBar)` is NOT sufficient — use `.toolbar(.hidden, for: .navigationBar)` to remove the bar entirely. Supply your own back/close button.
  - **`List` / `ScrollView` default content background:** apply `.scrollContentBackground(.hidden)` on every list/scroll view in the popup body.
  - **`UIHostingController`-backed views (`NavigationStack` destinations):** add a defense-in-depth `.background { Rectangle().fill(.thinMaterial).ignoresSafeArea() }` on each destination root.
  - **Where you put `.background` matters.** Modifiers on `NavigationStack` itself (outside the trailing closure) paint *behind* its UIKit hosting container — its own opaque system background covers them. Backdrop must be applied *inside* the root content and again inside every `.navigationDestination { ... }` view.
  - **Don't replace the thinMaterial with `Color.black`** — that's not the intended look; the popup is designed as one continuous translucent surface over the tab content underneath.

---

## 9. Anonymous operation

- The app has no login, sign-out, account state, or authenticated YouTube endpoints.
- `YouTubeKitClient` explicitly sets empty cookies and disables `alwaysUseCookies` for both models.
- The vendored `FreeTubeStreamKit` has only local extraction; its upstream hosted extractor,
  redirect-cookie proxy, and OAuth placeholders were removed. Do not reintroduce them.
- Foundation's shared cookie jar rejects response cookies and is purged at launch.
- A one-way migration deletes the legacy Keychain credential created by older builds.
- Subscriptions, history, playlists, and favorites are device-local. Import/export is their backup mechanism.
- YouTube's anonymous `visitorData` token is request metadata, not an account credential; it remains memory-only.
- InnerTube requests always send `hl=en`/`gl=US` (`YouTubeKitClient.requestLocale` and custom
 request bodies). YouTube auto-translates titles into the request language, and device locales or
 VPN exit regions otherwise produced translated titles.

---

## 10. Downloads

### User-initiated (Download button)

- `DownloadManager.ensureDownloaded(video:quality:)` from the explicit Download button in the player menu.
- Files go to the app container's canonical `Documents/<videoID>.mp4` and are discovered through
  `DownloadsStore` filesystem metadata. Resolve that directory through `AppDirectories.documents`.
- Visible in the Downloads screen, playable offline.
- Native audio-only and direct-file transfers use `DirectFileDownloadService`, which writes through
  a `URLSessionDownloadTask` with delegate progress. Do not return to per-byte
  `URLSession.AsyncBytes` iteration: on device it limited an 18 MB audio file to about 32 KB/s.
  Native results explicitly distinguish HLS, direct-file, and paired MP4/M4A sources. HLS
  transfers use `NativeHLSDownloadService`; paired sources download both tracks and mux them with
  the serialized FFmpeg runner. All paths require final media validation before completion.

### Playback and downloads stay separate

- `PlaybackResolver` checks existing local files and direct streams only. Failed playback reports an error rather than calling `ensureDownloaded`.
- Ordinary playback never creates an offline file. Only an explicit >2x speed selection may prepare
  a cancellable temporary local file; it never appears in Downloads. The Downloads tab changes
  only after an explicit download.
- Automatic next-item download prefetch is disabled; recommendation queue filling does not initiate downloads.

### Network gate

- `allowCellularDownloads` setting checked via `NWPathMonitor` before every `ensureDownloaded` returns from queued state.

### Background downloads

- `BackgroundDownloadCoordinator` persists only the requested video and quality. It never stores a signed stream URL. On a normal launch or an iOS-granted `BGProcessingTask`, it re-resolves and retries interrupted requests through `DownloadManager`.
- `DownloadExecutionLease` gives an already-running transfer finite time to finish after the app backgrounds. An expired attempt is cancelled and stays queued for a fresh attempt. Neither API guarantees uninterrupted downloading or an immediate background launch.
- Do not use silent audio to keep the process alive. The `audio` background mode is for actual playback.

### Download storage

- Downloaded media stays on device until the user explicitly removes it. Settings displays current storage usage; there is no automatic cache eviction.
- Existing installs may have a cached yt-dlp module from older builds. `SecurityHardening` removes
  that known file on launch; new builds contain no Python downloader.

---

## 11. SwiftData models

```swift
@Model class WatchHistoryEntry       { videoID (unique), title, channelName, thumbnailURL, watchedAt, lastPosition }
@Model class SearchHistoryEntry      { key (unique, folded query), query, searchedAt }
@Model class FavoriteVideo           { videoID, title, channelName, thumbnailURL, savedAt }
@Model class FavoritePlaylist        { playlistID, title, thumbnailURL, savedAt }
@Model class LocalPlaylistRecord     { playlistID (unique), title, descriptionText, sortPosition, createdAt }
@Model class LocalPlaylistVideoRecord
@Model class LocalPlaylistRefreshJob
@Model class SubscriptionFeedEntry
```

Downloads are not a `@Model` — a finished file lives in Documents with its metadata in an xattr
(`DownloadsStore`).

**A model change must be migratable.** SwiftData can only fill a property it can derive: make a new
property optional or give it a default (as `WatchHistoryEntry.channelID` and `duration` do), and never add
a mandatory `@Attribute(.unique)` column. `PersistenceController` is the backstop, not the plan: a store the
model cannot read is renamed `<name>.unreadable-<timestamp>` and the app starts with an empty store (local
playlists included), while a transient open failure keeps the store and runs only that session in memory. Both
write a timestamp under `PersistenceController.recoveredAtKey` / `unavailableAtKey`. Nothing reads these yet:
the user is not told a reset happened, which is the open item for the store-notice change.


`PlaybackQueueSnapshot` (originally planned) was not implemented — the queue is reconstructed from recommendations on each play.

**Writes go through `PersistenceWriter` (an `@ModelActor`).** Views and view models never block on SwiftData saves; they call `PersistenceWriter.shared.upsertFoo(...)` and fire-and-forget. The actor owns a background `ModelContext`, batches writes, and keeps the SQLite queue off the main thread. Direct `modelContext.insert(...)` on the main actor is fine for trivial inserts (e.g. one-shot user actions) but avoid loops or burst inserts there.

Preferences live in `UserDefaults` via a `@AppStorage`-backed `UserPreferences` type. Don't over-engineer with SwiftData for primitive flags.

An explicit local-playlist detail refresh uses `LocalPlaylistRefreshJob` for its per-video
checkpoint. `LocalPlaylistRefreshCoordinator` owns the worker at app scope, resumes unfinished
jobs on launch, and saves each video's available metadata with the next checkpoint through
`LocalPlaylistWriter`. Screen dismissal must not cancel the job. Playlist order and user-edited
playlist details are not refreshed. The pinned `VideoInfosResponse` does not expose the player's
`videoDetails.lengthSeconds`; `VideoInfosWithRawDurationResponse` reads it from the same response
bytes so a refresh can restore missing playlist duration badges without a second request.

---

## 12. Error handling rules

- Public service methods are `async throws`. Define `YouTubeServiceError`: `rateLimited`, `videoUnavailable`, `streamExtractionFailed`, `network(Error)`, `decoding(Error)`, `unknown(Error)`.
- View models catch errors and translate to `@Published var errorState: ErrorState?` (or `var` on `@Observable`). Never let raw errors bubble to views.
- Show errors via the single `ErrorToastModifier`. Don't pepper alerts across screens.
- Stream extraction failure must always fall through to the next tier (see §7) before surfacing to the user.

---

## 13. Logging

Use the `AppLog` facade, which writes to `os.Logger` and optionally mirrors a rendered diagnostic file:

```swift
private let log = AppLog(subsystem: "com.leshko.freetube", category: "PlaybackResolver")
log.info("Resolving \(videoID, privacy: .public) at quality \(quality.rawValue, privacy: .public)")
log.error("Stream extraction failed: \(error.localizedDescription, privacy: .public)")
```

- Signed URLs and other authorization-bearing URLs: `privacy: .private` or omit entirely.
- Public IDs, response status, timing: `privacy: .public` is fine.
- Do not reconstruct file logs through `OSLogStore`; deferred interpolation can produce `<compose failure […]>`. `AppLog` mirrors already-rendered, privacy-filtered messages directly.
- **Do not log from SwiftUI body re-evaluation paths.** `DownloadManager.localFile(for:)` is called from `Menu` bodies that re-evaluate every player time tick; even a `log.debug` line floods the device log with hundreds of "miss" lines per second.

---

## 14. Localization

- `Localizable.xcstrings` (Apple String Catalog format), 236 keys, fully translated for **en / es / ru / fr / de**. `sourceLanguage: "en"`.
- Add new strings by using `String(localized:)` / `LocalizedStringKey` in code; Xcode's build-time extractor populates the catalog. After a build, open `Localizable.xcstrings` and translate any new `state: "new"` entries.
- **Non-translatable strings must never enter the catalog. Emit them with `Text(verbatim:)`, not a localizable `Text`.** A string whose entire content is format specifiers (`%@`, `%lld`, `%lld%%`), punctuation/symbols (`•`, `·`, `≈`, `,`), or brand names (`yt-dlp`, `freetube.io`) — with no actual words — has nothing to translate. The root cause is code: `Text("\(x) · \(n)%")` makes SwiftUI treat the literal as a `LocalizedStringKey`, so the extractor auto-adds junk keys like `%@ · %lld%%` on every build. Marking them `shouldTranslate: false` only suppresses *translation* — the key still gets re-added and clutters the catalog. **Fix at the source:** wrap these in `Text(verbatim: "...")` (for `.accessibilityLabel`, pass `Text(verbatim:)` explicitly). Then delete the orphaned keys from `Localizable.xcstrings`; once the code uses `verbatim`, the extractor won't recreate them. Keys removed this way (all now `verbatim` in code): `%lld%%` / `• %@` / `%lld %@ • %@` / `%lld` (DownloadsScreen), `%@, %@` (VideoCard accessibility), `yt-dlp` (SettingsScreen header). When you write a new pure-format/symbol/brand string, reach for `Text(verbatim:)` up front so it never reaches the catalog.
- Pluralization uses Apple's CLDR plural rules through the catalog's variation editor.
- If you add a string that contains a literal source-file reference (e.g. an internal debug view name), use a clean user-facing value in the translation columns even if the key looks debug-ish.

---

## 15. Critical workarounds (read before refactoring `Core/`)

### FFmpegRunner

`FFmpegSupport.ffmpeg(_:)` is not safe to call concurrently. The `+faststart` pass touches shared state and can crash when two downloads finish together. Route every ffmpeg invocation through `FFmpegRunner.shared.run(args)`, which serializes them with a chained task.

### AVQueuePlayer and an empty queue

`replaceCurrentItem` is a no-op when the queue is empty. Use `removeAllItems()` followed by `insert(_:after:)`.

### Account-free networking

Never add a login WebView or authenticated InnerTube mutations. `SecurityHardening` rejects shared response cookies and deletes legacy account credentials. Subscriptions, history, playlists, and favorites stay local.

### SwiftUI body work

Views can re-evaluate many times per second. Keep functions called from `body` allocation-light and log-free; even a cheap file-existence check becomes expensive when it logs on every evaluation.

### Native download pipeline

`DownloadManager` first uses `NativeStreamService` to resolve the same source family used by playback. `NativeHLSDownloadService` downloads a quality-bounded HLS rendition and its audio segments, then remuxes them on disk. Direct files transfer through `URLSession`; paired MP4/M4A tracks are downloaded separately and muxed locally. If that path fails, `DownloadSourceSelector` requests YouTubeKit direct formats and retries with those URLs. Every completed file is validated before publication. The app does not download or run yt-dlp or Python code.

### Default actor isolation

The project sets `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`. A plain `Task { ... }` inherits caller isolation and can accidentally perform slow I/O on main. Use an explicitly detached task for work that must run off main, and audit captured state before crossing actors.

Types that are used from off-main code say so: the domain models (`Video`, `Playlist`, `Channel`,
`Comment`, `VideoFormat`, `PlaybackTime`), the pure helpers (`Mappers`, `FileXattr`, the format
policies) and the `Core/Networking` services are `nonisolated`. A `nonisolated` type may not keep
unprotected mutable state: `LocalSubscriptionStore`, `LocalSubscriptionGroupStore` and
`ChannelDetailsCache` keep theirs private behind a lock. Everything else stays main-actor by default —
do not add `nonisolated` to a type that holds mutable state without guarding it.


---
## 16. Build priority (work top-down)

Current state of the implementation. Items marked ✓ are shipped.

- **P0 — MVP playback** ✓
  - YouTubeKit SPM setup and vendored FreeTubeStreamKit
  - `SearchService` (+ autocomplete), `VideoService`
  - Search-only `HomeScreen` host, search results, video detail screen
  - Native HLS/direct playback resolver with YouTubeKit fallback
  - `PlayerStateManager`, mini player + expanded SwiftUI player container
  - Background audio + Now Playing + Remote Command Center
- **P1 — Local library** ✓
  - Local subscriptions, history, playlists, and favorites
  - Channel screen and read-only public playlist screen
- **P2 — Engagement** ✓ (mostly)
  - `CommentService` (read-only comments and replies)
  - `DownloadManager` with native stream transfers and user-managed storage
  - Queue management UI
  - PiP, AirPlay
  - CarPlay audio mode — not yet
- **P3 — Polish** (in flight)
  - Localization en / es / ru / fr / de ✓
  - Custom video controls beyond AVPlayerViewController — not in scope for v1

---

## 17. When to ask before doing

Stop and ask when:

- A request implies adding a dependency not on the locked stack.
- A request implies App Store distribution accommodations.
- A YouTubeKit response type doesn't map cleanly to the service layer in §6.
- A request asks for login, authenticated account interaction, or persistent stream URLs.
- A request would require building custom video player controls from scratch before the AVPlayerViewController-based v1 is shipped.
- A request asks to integrate with Chromecast, Google Cast, or any non-AirPlay casting (not in scope).
- A request asks to drop the iOS deployment target below 17.0 — that's not a config change, it's a SwiftData → CoreData + `@Observable` → `ObservableObject` refactor across ~30 files.

Do not ask before:

- Adding a new feature folder under `Features/`.
- Adding shared components under `UI/Components/`.
- Refactoring within a single file.
- Writing or extending tests.
- Adding `os.Logger` lines (outside of hot view-body paths — see §15).

---

## 18. Code style

- Four-space indentation, matching SwiftFormat default.
- Trailing closures only when there's exactly one closure parameter.
- `self.` only when required by closure capture rules.
- Prefer `let` over `var`. Mark types `final` unless designed for subclassing.
- Group `import` statements: stdlib first, Apple frameworks next, third-party last, each block separated by a blank line.
- Doc comments (`///`) on all public service methods, view models, and non-trivial types — especially anything that encodes a workaround like §15. Future-you will thank you.

---

## 19. Known limitations to communicate

If asked to "make it more robust" or "production-ready", point to these realities first instead of inventing solutions:

- YouTube can change its internal API at any time and silently break extraction. There is no SLA.
- Some age-restricted or account-gated content is unavailable by design because the app is anonymous.
- Some videos expose no usable anonymous download URL. The native and YouTubeKit direct-format paths can both fail; report that failure instead of starting a hidden download.
- IP-level rate limiting from YouTube can hit users on shared networks (CGNAT, VPN). No client-side fix.
- This codebase intentionally does not implement App Store evasion techniques. Sideload distribution is the assumption.
- Playback is started before AVPlayer reports `.readyToPlay` (§7), so the transport can sit in `.waitingToPlayAtSpecifiedRate` for a moment after the thumbnail is up. AVPlayer still decides when it has buffered enough to begin, so this brings the start forward to the earliest instant AVPlayer allows rather than overriding its judgement.
- HLS variant selection is bounded by `preferredQuality.heightCap` via `AVPlayerItem.preferredMaximumResolution`, but we don't pre-pick a variant — AVPlayer's adaptive bitrate logic still chooses freely below that ceiling, so the played resolution can sit under the user's setting on a weak connection.

---

## 20. When in doubt

Re-read sections 2, 6, 7, and 15. Most architectural questions are answered there. If still unclear, ask in the PR or commit message rather than guessing — the cost of asking is one round-trip; the cost of guessing wrong is a refactor.
