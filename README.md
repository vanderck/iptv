# This is probably the last Xtream player you'll ever need on a Mac with an M chip.
It looks like the Apple app, only better.


Ah yes, Iptv is in a lot of cases illegal. I have nothing to do with that, just don't do it.

For security :
You can build it yourself easily and for free by:
Download the zip.
Go to the downloaded folder.
xcode-select --install
Scripts/make-xtreamtv-app.sh

The result is in your build folder.
You can move that to your apps folder - click it, it'll not want to start and even delete (for security reasons).
Click cancel, so the security setting on the settings and allow this app to run.
As you build this app yourself, and you see the code, it is totally safe to make this exception.

If you are stuck, just let me know.

Some Claude BS below:

An M3U/IPTV playlist player written in pure Swift, with no third-party dependencies.

It is four things in one package:

- **`M3UKit`** — a forgiving parser, model, and writer for extended M3U playlists.
- **`m3u`** — a command-line player with an interactive full-screen channel browser.
- **`M3UPlayerUI`** — a SwiftUI player built on AVKit, plus a ready-to-run app target.
- **`XtreamTV`** — an Xtream Codes player for macOS with an Apple TV–style interface.

```
┌─ M3UKit ──────────────┐   ┌─ M3UPlayback ────────────┐
│ parser · model        │──▶│ AVPlaybackEngine (Apple) │
│ writer · loader       │   │ ExternalPlayerEngine     │
│ stream probe          │   │   (mpv/IINA/VLC/ffplay)  │
└───────────────────────┘   └──────────────────────────┘
             │                          │
             ▼                          ▼
      m3u (CLI + TUI)          M3UPlayerUI (SwiftUI)
```

## Quick start

```bash
swift build -c release

# Browse channels interactively
.build/release/m3u ~/iptv.m3u

# Or work with it non-interactively
.build/release/m3u list https://example.com/list.m3u --group News --limit 20
.build/release/m3u play ~/iptv.m3u --search "bbc one" --fullscreen
.build/release/m3u check ~/iptv.m3u --only-dead
.build/release/m3u export ~/iptv.m3u --group Sports --dedupe -o sports.m3u
```

A playlist argument is a file path, an `http(s)` URL, or `-` for standard input.

## The interactive browser

`m3u browse <playlist>` (or just `m3u <playlist>`) opens a full-screen list:

| Key | Action |
| --- | --- |
| `j` / `k`, arrows | Move the selection |
| `space` / `b` | Page down / up |
| `g` / `G` | First / last entry |
| `enter` | Play the selected entry |
| `/` | Filter by name, group, `tvg-id`, or URL |
| `f` | Filter by group |
| `c` | Clear filters |
| `i` | Show entry details, including headers |
| `?` | Key reference |
| `q` / `esc` | Quit |

Playback shells out to the best player it finds on `PATH` — mpv, IINA, VLC,
mplayer, or ffplay — and passes the playlist's own `User-Agent`, `Referer`, and
cookie headers through, so authenticated provider streams keep working. Pick one
explicitly with `--player mpv`.

## Commands

| Command | What it does |
| --- | --- |
| `browse` | Interactive channel browser (the default) |
| `list` | Print entries, with `--group`, `--search`, `--limit` |
| `groups` | Print groups and their entry counts |
| `info` | Summarize the playlist and report parse diagnostics |
| `search` | Print entries matching a query |
| `play` | Play one entry by index or search |
| `check` | Probe streams and report which ones are dead |
| `export` | Write a filtered playlist back out as M3U |

Every command takes `--json` for machine-readable output, so `m3u list x.m3u --json`
pipes cleanly into `jq`. Colors turn themselves off when output is not a terminal,
and `NO_COLOR` is honored.

## Using the library

```swift
import M3UKit

let playlist = try await PlaylistLoader().load(
    PlaylistSource(argument: "https://example.com/list.m3u")
)

for item in playlist.items(inGroup: "News") {
    print(item.displayName, item.url, item.attributes.tvgID ?? "-")
}

// Filter, then write a new playlist
let sports = playlist
    .filtered { $0.group == "Sports" }
    .deduplicatedByURL()
try M3UWriter().write(sports, to: URL(fileURLWithPath: "sports.m3u"))
```

Parsing never throws on a merely untidy playlist. Use `parseWithDiagnostics` when
you want to see what was wrong without losing the entries that were fine:

```swift
let result = M3UParser().parseWithDiagnostics(text)
print(result.playlist.items.count, "entries")
for diagnostic in result.diagnostics {
    print(diagnostic)   // line 42: warning: #EXTINF duration is not a number…
}
```

Pass `M3UParser.Options(strict: true)` to turn those diagnostics into a thrown error.

### What the parser handles

Real playlists are hand-edited and stitched together from several providers, so
the parser is deliberately tolerant:

- `#EXTINF` durations, attributes, and titles — including **titles containing
  commas** and **attribute values containing commas**, which naive splitting gets
  wrong.
- Attribute values in double quotes, single quotes, or no quotes at all, with
  their order preserved for clean round-tripping.
- `#EXTGRP`, `#PLAYLIST`, `#EXTIMG`, `#EXTALBUMARTURL`.
- `#EXTVLCOPT`, `#KODIPROP`, and `#EXTHTTP`, with `User-Agent`, `Referer`, and
  `Cookie` normalized into `item.httpHeaders` no matter which form they arrived in
  (including Kodi's `inputstream.adaptive.stream_headers` query-string form).
- Plain M3U files with bare URLs and no `#EXTINF` lines at all.
- Missing `#EXTM3U` headers, CRLF line endings, UTF-8/UTF-16 BOMs, and Latin-1
  bytes — reported as diagnostics rather than failures.
- Relative stream URLs, resolved against the playlist's own location.
- HTML error pages and single-stream HLS manifests, which are rejected with an
  explanation instead of being parsed into nonsense.

## The SwiftUI player

`M3UPlayerUI` provides `M3UPlayerRootView`: groups in a sidebar, a searchable
channel list, and an AVKit video pane with transport controls.

```swift
import SwiftUI
import M3UPlayerUI

@main
struct MyApp: App {
    var body: some Scene {
        WindowGroup { M3UPlayerRootView() }
    }
}
```

The `M3UPlayerApp` executable target in this package is exactly that, and takes a
playlist path or URL as its first argument. Playback uses `AVPlaybackEngine`,
which forwards playlist headers to `AVURLAsset` and configures the iOS audio
session for playback.

Requires macOS 13 or iOS 16. On Linux the SwiftUI targets compile to nothing and
the CLI is the player.

## Xtream TV (macOS)

`XtreamTVApp` signs in to an Xtream Codes provider and presents its Live TV,
Movies, and Series in the look of the Apple TV app:

- a floating, centered tab bar (Home · Live TV · Movies · Series · Search · Settings);
- a full-bleed hero carousel on Home, then shelves for Up Next, Favorites, new
  movies and series, and live channels;
- one shelf per provider category, with posters for movies and series and 16:9
  logo tiles for channels, which lift and scale with a soft shadow on focus or hover;
- detail pages with a blurred backdrop, metadata, Play, a season picker, and
  episode cards;
- search that finds words anywhere in a name and in any order, so `sport uk`
  finds "UK: Sky Sports 1";
- a drag handle along the right edge of every page, for getting through long
  lists quickly; clicking above or below it jumps there;
- a full-window player: AVKit's floating transport for movies and episodes, and
  for live TV a tvOS-style banner with what's on now (with progress) and next
  from the provider's EPG. Arrow keys change channel within the category,
  Space/Return pauses, Esc closes.

```bash
swift run XtreamTVApp                  # run straight from the package
Scripts/make-xtreamtv-app.sh           # or build "build/Xtream TV.app"
```

Sign in with the server, username, and password from your provider, or paste an
`…/get.php?username=…&password=…` link into the server field and the credentials
are picked out of it. The channel, movie, and series lists are saved on the Mac, so
the app opens with them right away; lists older than six hours are refreshed in the
background, and Settings → Refresh Library does it on demand. Signing out deletes
them. The password is kept in the keychain; favorites and recently
watched live in `UserDefaults`. Live channels are requested as HLS when the account
allows it, because AVFoundation cannot play raw MPEG-TS over HTTP. The bundled
`Info.plist` allows plain-HTTP loads, since most panels do not serve HTTPS.

AVFoundation plays HLS and MP4 but not MKV, AVI, or raw MPEG-TS, so the app also
embeds libmpv (the engine inside IINA) through [MPVKit](https://github.com/mpvkit/MPVKit),
which Swift Package Manager downloads on the first build — no Homebrew needed.
Settings → Player: **Automatic** (the default) uses Apple's player where it can and
mpv in-app for everything else, including any stream Apple's player rejects;
**mpv (in app)** uses mpv for everything; **Apple only** never uses mpv. If IINA or
VLC is installed it is offered too, and right-clicking a card plays that one stream
in it. MPVKit is used in its GPL build, which matters only if you redistribute the app.

The API client is in `M3UKit` and works on Linux too:

```swift
let client = XtreamClient(credentials: XtreamCredentials(server: "tv.example:8080",
                                                         username: "me", password: "pw")!)
let account = try await client.authenticate()
let movies = try await client.streams(.movies)
let item = client.playlistItem(for: movies[0])   // play with any PlaybackEngine
```

It decodes leniently — ids and ratings as numbers or strings, `[]` where an object
was expected, base64 EPG text — because Xtream panels disagree on all of it.

## Testing

```bash
swift test
```

The suite covers the parser's awkward cases (commas in titles and attributes,
mixed quoting, header extraction from three different tag families, malformed
durations, tolerant recovery) and round-tripping through the writer, against a
fixture playlist that carries every quirk in one file.

CI (`.github/workflows/ci.yml`) builds every target and runs the suite on macOS
and on Linux against Swift 5.10 and 6.0, which is where the cross-platform
differences show up — the Latin-1 fallback and the CRLF handling were both
caught there.

## Layout

```
Sources/
  M3UKit/          Attributes, PlaylistItem, Playlist, parser, writer, loader, probe,
                   Xtream Codes API client
  M3UPlayback/     PlaybackEngine protocol, AVFoundation engine, external-player engine
  M3UPlayerUI/     SwiftUI views and the observable player model
  m3u/             CLI: argument parsing, commands, interactive browser
  M3UPlayerApp/    The SwiftUI app entry point
  XtreamTV/        Apple TV–style SwiftUI interface for Xtream Codes (macOS)
  XtreamTVApp/     The Xtream TV app entry point
Tests/M3UKitTests/ Parser, playlist, writer, fixture, and Xtream decoding tests
```
