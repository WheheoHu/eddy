# Eddy

Eddy is a local-first personal reader for news feeds, saved web pages, books and PDFs. Subscriptions come from FreshRSS (or any Google Reader-compatible service), anything on the web can be saved for later, and reading progress is remembered the way a book app remembers it.

- **One Rust core, native interfaces.** All business logic lives in a Rust workspace and reaches the UI through UniFFI. The Mac and [iPhone and iPad](#iphone-and-ipad) clients use SwiftUI and TextKit 2.
- **Works without a server.** Every client is complete on its own. The optional `eddy-server` adds cross-device sync and search over the full history.
- **Processing stays on your device.** Full-text extraction, truncation detection, fetch strategies and AI translation, summaries and tagging all run on the client. API keys stay in the system keychain.

Eddy is in early development. The iOS and iPadOS client is a development preview. Both native interfaces are in English.

## Features

- **Feeds** — a three-pane reader for FreshRSS subscriptions, with read state, stars and reading position kept per article. Feeds are added from Eddy, into a folder or none; FreshRSS does the subscribing.
- **Collection** — saved web pages, web series built from a table of contents, imported EPUB books and PDFs, side by side with your feeds.
- **Reflowed reading** — articles, EPUB chapters and PDF text are converted into one block-based document model and laid out with TextKit 2: formulas, code, tables, images, bilingual text, and Chinese typography.
- **Gallery** — a separate view for image- and video-heavy feeds and saved media links.
- **AI on the client** — paragraph translation, summaries and tags from a controlled vocabulary, against any OpenAI-compatible or Gemini-native endpoint you configure.
- **Video to book** — turns a talk or presentation (an online link or a local file) into a multi-chapter illustrated EPUB in your Collection.
- **Save from Chrome** — a browser extension hands the page you are looking at, including pages you are signed in to, over to Eddy, even while Eddy is closed. It also lists the feeds a page has, and the ones [RSSHub](https://docs.rsshub.app) can make for it, and opens Eddy's Add Feed sheet on the one you pick.
- **Search** — full-text search with Chinese word segmentation; local data on the client, the whole history on the server.

## Repository layout

| Path | Contents |
| --- | --- |
| `crates/` | The Rust workspace (see below) |
| `apple/` | The macOS and iOS apps (XcodeGen projects) and the shared `EddyKit` Swift package |
| `extensions/chrome/` | The "Save to Eddy" Chrome extension |
| `deploy/` | Dockerfile and compose file for `eddy-server` |
| `scripts/` | Build and install scripts |
| `tools/` | `eddy-cli`, a headless developer tool, and the UniFFI binding generator |
| `docs/adr/` | Architecture decision records (in Chinese) |

### Crates

| Crate | Role |
| --- | --- |
| `eddy-model` | Domain types shared by every crate: identifiers, the document model, locators, items, the operation log |
| `eddy-doc` | Converts HTML into the reflowable document model; translation segments, locators and re-anchoring |
| `eddy-store` | SQLite store: items, content versions, the operation log with last-writer-wins merging, content-addressed blobs |
| `eddy-source-greader` | Google Reader API client (FreshRSS, Miniflux and compatible services) |
| `eddy-extract` | Full-text extraction (site rules, then Readability), truncation and series detection |
| `eddy-fetch` | Generic page-fetching pipeline and the rule pack format; contains no site rules |
| `eddy-media` | Resolves an item's link into images and videos that can be shown directly |
| `eddy-epub` | EPUB container parsing for imports |
| `eddy-pdf` | Reads PDF text and images with a statically linked pdfium |
| `eddy-ai` | Translation, summaries and tagging over OpenAI-compatible and Gemini-native endpoints |
| `eddy-video` | The video-to-book pipeline, shared by the client and the server |
| `eddy-search` | Full-text search with jieba segmentation |
| `eddy-sync` | The sync protocol between clients and `eddy-server` |
| `eddy-core` | The engine: owns the store, talks to the upstream, exposes the operations the apps call |
| `eddy-ffi` | The UniFFI surface for Swift and Kotlin |
| `eddy-server` | The optional sync hub |
| `eddy-capture-host` | Chrome native messaging host behind the browser extension |

## Building

Requirements:

- Rust 1.85 or newer (via rustup)
- Xcode 26.3 or newer, on macOS 15 or newer
- XcodeGen: `brew install xcodegen`
- Optional, for video to book: `brew install ffmpeg yt-dlp`

```sh
scripts/fetch-pdfium.sh         # once: downloads the static pdfium library into build/
cargo test --workspace          # Rust tests
scripts/build-mac-app.sh        # builds the Rust core, generates bindings, builds Eddy.app
open apple/DerivedData/Build/Products/Debug/Eddy.app
```

Both app scripts run `scripts/build-apple.sh` to generate one `EddyFFI.xcframework` and one set of Swift bindings for EddyKit. With both iOS Rust targets installed, either script builds all three arm64 slices (macOS, iOS device and iOS Simulator). A Mac build also works with just the macOS target. The Xcode projects, XCFramework and bindings are generated locally.

To try the app without touching your real library, point it at a scratch data directory:

```sh
open --env EDDY_DATA_DIR=$PWD/build/app-test apple/DerivedData/Build/Products/Debug/Eddy.app
```

### iPhone and iPad

On an Apple silicon Mac with Xcode, XcodeGen and Rust installed, build the mobile app from the repository root.

```sh
rustup target add aarch64-apple-ios aarch64-apple-ios-sim
scripts/build-ios-app.sh
open apple/EddyMobile.xcodeproj
```

Choose the EddyMobile scheme and a simulator, then press Run. For a connected device, choose your team under Signing & Capabilities and use a unique bundle identifier if required. To keep signing choices across project regeneration, set `DEVELOPMENT_TEAM` and `EDDY_MOBILE_BUNDLE_ID` in the ignored `apple/Mobile.local.xcconfig`.

The app targets iOS and iPadOS 18 or later. Glass controls use system APIs on version 26 and later. The preview has its own empty library. Use + to import an EPUB or PDF, or open the sidebar settings to pair a server or connect FreshRSS. Video conversion requires a configured Eddy server.

In Feeds, tap the sidebar button at the top left to see subscriptions. Tap the arrow beside a folder to collapse it. Tap the checkmark under the article list to see how many articles will be marked read. Tap **Mark All Read** to confirm. Articles that arrive after the first tap stay unread.

Long-press a subscription, article or Library periodical and choose **Full Text** to set the policy for that subscription. **Use Rules** removes its override. In **Settings → Full Text Rules**, add rules for all subscriptions, a folder or one source. The first matching rule wins. Use **Edit** to reorder rules.

When a subscription supplies only a link, Automatic can fetch the article as you open it. If automatic fetching is off or fails, tap **Load Full Text** or **Open in Browser**. The item stays unread until the reader has content. Tap the page icon in the bottom bar to refresh a link-only article. When both versions are available, the same button switches between them.

Scroll down to keep the progress ring on the left and Contents on the right. Scroll back up or tap the article to bring the controls back. Hold the ring and tap **Mark as Read** to finish the current article or chapter and move to the next one. At the end of the list, the reader stays on the current page.

For either read confirmation, tap outside the button to cancel. This tap only dismisses the confirmation, even when you tap an article or another control.

Open **Settings** at the lower left of the sidebar. **App Appearance** can follow the system or stay light or dark. **Reader Appearance** follows the app on Auto, or you can choose Light, Dark or Comfort. Comfort uses reddish-brown text on a pale yellow-green page for articles, EPUBs and reflowed PDFs. **Reader Appearance** and **Typography** both preview Chinese and English in your current fonts.

Configure **Translation** and **Summaries** separately in Settings. Each provider needs an API URL, model ID and a key stored in the device keychain. The reader’s **Translate** and **Summary** buttons can also open setup. Generating a new result sends text to the configured provider. Saved translations and summaries can be read offline.

Under **Settings → Translation Rules**, choose a scope, minimum character count and whether to translate only articles detected in another language. Any matching rule can start a translation. Set the daily automatic request limit to zero to pause it. Long-press a subscription, article or Library periodical and choose **Translate** to edit that subscription’s rules and see which folder and global rules also apply.

Under **Typography**, choose LXGW WenKai, Source Han Serif or System for Chinese text. Light, Regular, Medium and Bold apply to the preview and reader. Source Han Serif uses its variable weight axis. WenKai Lite has three original weights, so Bold adds a small stroke to Medium when drawing text.

The first build downloads and verifies [LXGW WenKai Lite v1.530](https://github.com/lxgw/LxgwWenKai-Lite/releases/tag/v1.530) and the Simplified Chinese variable font from [Source Han Serif 2.003](https://github.com/adobe-fonts/source-han-serif/releases/tag/2.003R). Both are bundled for offline reading under the SIL Open Font License 1.1. Open **More → Typography → Font License** for the [WenKai](apple/EddyMobile/Fonts/OFL.txt) and [Source Han Serif](apple/EddyMobile/Fonts/SourceHanSerif-OFL.txt) notices.

The iOS script builds for the simulator by default. Use `scripts/build-ios-app.sh debug device` for an unsigned device build.

To debug both apps, run `scripts/build-mac-app.sh` and `scripts/build-ios-app.sh` once in either order. Open `apple/Eddy.xcodeproj` and `apple/EddyMobile.xcodeproj` in separate Xcode windows. Each project picks its own slice, so you can run both at once. After changing Rust code or the UniFFI interface, run `scripts/build-apple.sh` once and rebuild both apps in Xcode. After adding Swift files, rerun the corresponding app script to regenerate its project. Both projects use the same Rust build profile, which defaults to debug.

Use Product → Test on a simulator to run the navigation and persistence tests. The tests use temporary libraries and separate keychain services.

### Windows (Rust core and CLI)

The macOS app is Apple-only, but the Rust core and the headless CLI build on Windows (MSVC toolchain, from a Visual Studio developer shell). `fetch-pdfium.sh` is a bash script, so run it from Git Bash or another shell with `curl`, `sha256sum` (or `shasum`) and `unzip` (or `bsdtar`, which Windows ships in `System32`); the cargo commands work from either shell:

```sh
scripts/fetch-pdfium.sh windows   # downloads the Windows pdfium build into build/
cargo build -p eddy-cli
cargo run -p eddy-cli -- save https://example.com/article
```

On Windows pdfium is a shared library: copy `build/pdfium/windows/release/lib/x64/pdfium.dll` next to the built exe (`target/debug/`). `eddy-pdf` loads it from there by full path; the import library in the archive is not needed. Debug builds and tests also fall back to the unpacked copy under `build/`, so `cargo test -p eddy-pdf` works without the copy; release binaries only ever load the DLL next to the exe.

### Chrome extension

Open `chrome://extensions`, turn on Developer mode and load the `extensions/chrome/` folder unpacked. Then click **Connect Chrome** in Eddy's settings.

The toolbar button (⌘⇧E) opens a popup that shows the page and waits: **Save Page to Eddy** saves it (Return does too), and each feed the page names has a button that opens Eddy's Add Feed sheet on it, where the folder is chosen and the subscription confirmed. The two items in the page's right-click menu save at once. After updating Eddy, press the reload button on the extension's card in `chrome://extensions` so Chrome picks up the new version.

Feeds come from three places: the links in a page's head that name a feed, links in its text that look like one, and RSSHub's rules for the site (the same rules RSSHub Radar uses), which the extension fetches from an RSSHub instance once a day. The instance is `https://rsshub.app` until you set your own on the extension's settings page (the Settings link in the popup, or Options on its card in `chrome://extensions`), where Test asks the instance for its rules without saving anything; the public one is meant for trying things out. The toolbar icon shows how many feeds the page in a tab has; to count them the extension looks for feed links in every page as it loads, which is why Chrome lists it as able to read all sites. The count can be switched off on the settings page. The extension's logic has tests that run with Node: `for t in extensions/tests/*.test.js; do node "$t" || break; done`.

### Command line

`eddy` works on your library from a terminal, and is how an agent works on it: add pages, files and text, manage subscriptions, look up items and read their text, read and set reading positions. It ships inside the app. In **Settings → Agents**, Install Command Line Tool puts it on your `PATH` as `/usr/local/bin/eddy`, and Set Up Agents tells Claude Code, Codex, Gemini CLI, Cursor, GitHub Copilot and other agents that it is there, by installing a skill where they look for them (`eddy skill setup` does the same from a terminal).

```sh
eddy items --unread --limit 20          # newest unread
eddy search "path tracing"
eddy doc ID                             # an item's text as Markdown
eddy add url https://example.com/article
eddy add text notes.md --title "Reading notes"
eddy feeds add https://example.com/feed --folder Tech
eddy progress get ID
eddy guide                              # the whole thing, written for an agent
```

Every command prints text, or one JSON object with `--json`. It works through the app, which it starts in the background when it is not running, so the app is the only process that opens your data and shows changes at once ([ADR 0011](docs/adr/0011-cli-through-the-app.md)).

The same program built from the repository (`tools/eddy-cli`) runs the engine in its own process on a directory of its own, for checking real network behaviour without the UI. It keeps its data and secrets under `build/`, separate from the app, and cannot reach your library:

```sh
cargo run -p eddy-cli -- add url https://example.com/article
cargo run -p eddy-cli -- items
cargo run -p eddy-cli -- --data build/other search "query"
```

### Server (optional)

```sh
cd deploy
cp .env.example .env            # set EDDY_MASTER_KEY
docker compose up -d --build    # listens on 127.0.0.1:8787 only
docker compose exec eddy-server eddy-server pairing-code
```

See [`deploy/README.md`](deploy/README.md) for pairing, backups and the video job settings.

## Design notes

The decisions behind the architecture are recorded in [`docs/adr/`](docs/adr/). The short version:

- Local changes are written to an operation log with a hybrid logical clock first, then applied to state. Standalone and server modes share that path, so connecting a server later uploads and merges the log; a server the device has not synced with before gets all of it.
- The server is optional at every moment, not just at setup: while it is unreachable a device keeps working, queues its changes, and fetches new articles from FreshRSS itself.
- The core (the Rust crates, `eddy-server` included) and each app have their own version numbers. What decides whether two sides can sync is the sync protocol version, not either of those.
- Item IDs are deterministic: feed articles derive a UUIDv5 from the source account and the upstream ID; saved pages and series use UUIDv7.
- Text offsets are UTF-16 code units everywhere, matching Swift and Kotlin strings.
- Site-specific fetch rules are never part of this repository. It ships only the generic strategy engine and the rule pack format; rule packs live on your own machine or your own server. See [`crates/eddy-fetch/README.md`](crates/eddy-fetch/README.md).

## License

Licensed under either of [Apache-2.0](LICENSE-APACHE) or [MIT](LICENSE-MIT), at your option.
