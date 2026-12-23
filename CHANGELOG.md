# Changelog: core

All notable changes to the Eddy core are recorded here: the engine the apps link, `eddy-server` and `eddy-cli`. The apps have their own changelogs ([Mac](apple/CHANGELOG.md)).

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the core follows [Semantic Versioning](https://semver.org/spec/v2.0.0.html). Its version is `[workspace.package] version` in `Cargo.toml`; releases are tagged `core-vX.Y.Z`. A change to the sync protocol version is called out, because that, not the version number, decides which servers and devices can sync ([ADR 0009](docs/adr/0009-versions-and-compatibility.md)).

## [Unreleased]

### Added

- Turn local translation and summaries on or off independently on each device. Turning a role off keeps its model, connection settings and API key available for later use.
- The Web settings API supports editing shared automatic rules and server request limits, and reports today’s translation and summary usage.
- The server’s Devices page shows each device’s last reported sync protocol and whether it needs an update.

- Filter items by Unread, Reading or Read. The CLI supports `eddy items --reading` and `--status unread|reading|read`, and includes `reading_state` in item and progress JSON.
- Continue Reading includes every in-progress item, even near the beginning or end. Unread counts and Mark All Read exclude items in progress. FreshRSS keeps those items unread until completion.
- Reaching the end, including a single-page PDF, or marking an item read sets progress to 100%. Revisiting the item keeps it complete and saves your position. Marking it unread clears the position.
- Web reader: adds the Comfort reading appearance (matching the light warm-paper palette and switching to a dimmed warm-paper palette when the browser is in dark mode), a Reading filter alongside Starred, Unread and All, and a fullscreen zoomable multi-image viewer for article and table images (mouse wheel/pinch zoom, pan, captions, Esc to close on desktop, swipe down to close on touch devices).

- Use a paired server to translate and summarize matching saved articles without configuring a model on every device. Shared requests reuse the same job and completed results. Turning off result sync keeps new server results private until another device requests them.
- In the web reader, click Translate to start, stop, continue or return to the original. Right-click or hold to choose a layout. Each browser remembers the layout and which articles you translated.

- The web reader shows reply authors, floor numbers, timestamps, scores and nested branches in discussions. Filter to the original poster, fold one branch or collapse and expand replies together.
- The web reader displays inline and table images, including smileys, and caches them for offline reading. After continuing from another device, choose Go Back to return to this browser’s previous position when available.

- Server Web Reader (PWA): installable Progressive Web App support (`/manifest.webmanifest`, 180/192/512/maskable icons, versioned `/sw.js` Service Worker, and in-app Install App prompt in Settings and sidebar), offline reading and caching (IndexedDB cache for navigation, lists, articles, translations, summaries, and inline images/PDFs; background auto-prefetch of recent/unread articles, Continue Reading, and upcoming chapters; manual "Save Offline" for articles, PDFs, and full books/series; offline reading progress, read/unread, and star queue syncing automatically on reconnect; offline cache stats/controls in Settings and full local wipe on sign-out/revocation), and automatic restoration of your last reading view, open article, mobile pane, and latest synced chapter on reopen.
- The web reader reports new subscription articles across the library after a refresh or a live update, without moving the article you're reading. The next article preview also shows its source.
- Server: Video-to-Book configuration overrides and stage testing on `/admin` (shows detected container `ffmpeg`/`yt-dlp` versions and each field's `EDDY_VIDEO_*` ENV value alongside persistent field-level overrides, encrypts override API keys in `secrets.json` with masked previews only, supports testing unsaved draft values per stage before saving, and resets individual fields/stages or all overrides back to ENV). Added paired-device endpoints `GET /v1/video/status`, `POST /v1/video/test`, and `POST /v1/video/probe` so clients can inspect server toolchain/config, run stage connectivity tests, and probe remote video links through the server (no sync protocol version bump required).
- Discussion threads: dedicated extraction and typed document blocks (`CommentHeader`, `comment_depth`, and inline image runs for small forum smilies) for NGA, Hacker News, V2EX, Reddit, and Lobsters, preserving reply hierarchies, OP attribution, floor numbers, timestamps, scores, and quoted replies while stripping navigation chrome and skipping comment metadata during translation. Document schema advances to 16 so saved threads regenerate automatically from their raw pages.
- Video-to-Book: completed jobs now keep their reusable transcript, visual plan, and extracted 1080p slides on disk (after removing heavy raw video/audio) and support stage-aware retries (`Resume`, `WriteChapters`, `PlanVisuals`, `Full`) so you can switch writer models or languages and regenerate a new book version without re-running ASR or slide capture. Added `video_cache_usage` and `clear_video_cache` to inspect and clear cached job checkpoints while keeping imported books intact; server `/v1/video-jobs/{id}/retry` and `/admin` accept an optional `from_stage`.
- Windows: the Rust core and `eddy-cli` build and run on Windows (MSVC). `scripts/fetch-pdfium.sh windows` fetches the shared pdfium build, which `eddy-pdf` loads from next to the executable; the macOS app keeps its static link.
- Server: admin page at `/admin`, on when `EDDY_ADMIN_PASSWORD` is set: pairing codes, devices, FreshRSS status and account, video jobs, service status.
- Server: `eddy-server --version`; `/v1/info` reports the version; `/v1/health` checks the database.
- Engine: works with the server offline. Changes queue and upload on their own, search and video job lists answer locally at once, and refresh fetches new articles from FreshRSS directly when the device has the account.
- Engine: status reports whether the server is reachable and how many changes are waiting or were refused.
- Engine: pairing with a server the device has not synced with before uploads its whole history.
- Server: `EDDY_PUBLISH_ADDRESS` in `deploy/.env` chooses the host address the port is published on, for devices on the local network. The default stays `127.0.0.1`.
- A long sync (the first one after pairing, or after a long time offline) reports how far it is: uploading, downloading, fetching articles. `eddy-cli` prints it.
- Server: the log says when a device starts catching up, how far it is, and when it is up to date, and counts each upload. The admin page shows for each device whether it is up to date or how many changes behind.
- Signing a device out and erasing it (`sign_out_and_erase`, `eddy-cli sign-out`): changes not sent yet are sent first, and when some cannot be nothing happens unless losing them is accepted; the server forgets the device; library, downloaded content, search index, rule packs, accounts and every stored secret are erased the next time the data directory is opened.
- Server: `DELETE /v1/device` lets a device remove itself. This needs no protocol change; a device leaving an older server is simply not removed from its list.
- `eddy-cli`: `status`, `disconnect`, `freshrss`, `server-account`, `tag`, `tags`, `star`, `--version`.
- Engine: `overview` reads what the sidebars and shelves are drawn from (status, sources and their counts, series, collection, tags, Gallery folders) in one call, on a read-only connection of its own, so counting a large library in the background no longer keeps other calls waiting.
- `eddy-cli image URL [PAGE]` fetches one image the way the reader does.
- Subscribing to a feed (`add_feed`, `eddy-cli feed add URL [FOLDER]`): FreshRSS subscribes to the address, or to the feed the page there names, and files it in the folder given, making the folder if there is none by that name. A device paired with a server asks the server, which is the one that writes to FreshRSS (`POST /v1/subscriptions`); with the server out of reach the answer is that it is offline, and nothing is queued. The feed reaches every device as a source like any other. This needs no protocol change: a device asking an older server is told the server must be updated.
- Engine: `mark_read` marks items read and finished by hand, leaving the reading position; it is what the apps' Mark as Read does. Opening an item still only marks it read. A Continue Reading query lists the items named in `keep` even once they are finished.
- Engine: `feed_icon` gives the icon of a subscription's site. It is looked for on the device, from the site's address the feed carries: the icons the page names (or the site's front page, when the feed gives its own address as its site's), then `/favicon.ico`; what comes back is only taken if it is an image. The icon is kept in the cache and found again if evicted; a site without one is asked again after a week, and one that can't be reached, the next time. Nothing about icons is synced. The local data format goes to 8.
- Engine: `clear_cache` empties the offline cache now, whatever its limit: articles already read, cached pictures and feed icons go; unread, starred, saved and in-progress content and imported files stay.
- Unsubscribing from a feed (`remove_feed`, `eddy-cli feed remove ID`, with `feed list` for the IDs): FreshRSS unsubscribes, and the feed leaves Eddy with its articles. A device paired with a server asks the server (`DELETE /v1/subscriptions/{id}`); with the server out of reach the answer is that it is offline. A feed FreshRSS no longer has is simply removed here.
- Engine: `save_text` saves Markdown or HTML handed over as it is (notes, a compiled summary) as a document of its own in Saved. Formulas between `$` and `$$` are kept as TeX. It syncs like any saved page and needs no protocol change.
- Engine: a document can be written out as Markdown (`Document::to_markdown`), with tables, nested lists, code and formulas; what is written out saves back as the same document.
- `eddy-cli` is now the command line for people and agents, `eddy` once installed from the app: `items` (list by feed, folder, tag, series, title, unread; `get`, `read`, `unread`, `star`, `finish`, `read-all`, `delete`, `fetch`, `tag`), `doc` (an item's text as Markdown, plain text, blocks or the document model; `--pages` for a PDF), `add url|file|text`, `feeds`, `folders`, `search`, `progress get|set`, `tags`, `series`, `collection`, `summary`, `translation`, `export epub`. Every command takes `--json` and answers with one object; errors carry a code (`not_found`, `offline`, `invalid`, …) and the exit status tells a failed command (1) from one that was not understood (2) and from Eddy not answering (3). `eddy guide` prints instructions for an agent.
- The copy of the command line inside Eddy.app works on the user's library through the app, over a socket in the data directory, and starts the app in the background when it is not running. The app stays the only process that opens the data ([ADR 0011](docs/adr/0011-cli-through-the-app.md)). A copy built from the repository keeps working on `build/cli-data` in its own process and cannot reach the library.
- `eddy skill setup` tells agents that the command exists: it installs a skill in `~/.agents/skills` (read by Codex, Gemini CLI, Cursor, GitHub Copilot, opencode and most other agents) and in Claude Code's `~/.claude/skills`. The skill is a few lines that send the agent to `eddy guide`, so what agents are told always matches the installed Eddy; it names the command's full path for agents that do not have `eddy` on their `PATH`. `eddy skill status` lists the agents found and how the skill stands with each, `remove` takes it out again, `show` prints it. A skill named `eddy` that Eddy did not install is left alone unless `--force` is given.

### Changed

- Sync protocol 5 now checks each device independently. Older clients keep local changes queued until they update. Compatible devices continue syncing. Refresh older Web and PWA tabs to resume sending offline changes.
- Automatic translation and summary requests default to unlimited. Existing limits are preserved. A limit of zero pauses automatic requests while manual requests remain available.
- The mobile and desktop web readers now start in Serif with [LXGW WenKai](https://github.com/lxgw/LxgwWenKai/releases/tag/v1.530) for Chinese text. This update selects Serif once for existing browsers. Later font choices are remembered.
- To switch articles by touch, pull past the threshold at either end, hold briefly, then release when prompted. Devices with vibration support give a short confirmation pulse.
- On phones, the web reader puts each column's controls at the bottom, including direct access to translation and summaries. Below the source and time, the title and preview share up to three lines. The title takes priority and the preview uses at most one line.
- Server: redesigned the `/admin` console into a flat sidebar layout (Overview, Devices, FreshRSS, and Video to Book with separate Jobs and Configuration views) matching Eddy's visual language, modularized its static assets with strict CSP (no `'unsafe-inline'`), prefilled existing FreshRSS account fields when editing, and simplified Video-to-Book configuration so active (`ENV` / `Override` / `Inherited` / default) values and masked API keys appear directly inside the input fields without separate `Active:` hint rows while preserving untouched ENV/inherited values on save.
- Sync: the operation log now compacts in place to keep only the latest winning change per field on both clients and servers, and existing databases compact automatically on open (local data format goes to 9). Switching to a new server no longer re-uploads hundreds of thousands of historical FreshRSS article bodies that have no user interaction (the new server pulls them from FreshRSS directly, while starred, annotated, tagged, full-text, in-progress, AI-annotated, and personal saved/imported items still upload in full). Server pushes now apply each batch in a single transaction, and admin `behind` counts and download progress report live compacted changes instead of raw sequence gaps. No sync protocol version bump is required.
- Video-to-Book: long videos split across chunks now synthesize one concise whole-book overview instead of concatenating per-part summaries and dropping later takeaways. The opening overview chapter now separates the summary, bold-headed key takeaways, and a clickable chapter guide with timestamps.
- `eddy-cli`: `--data DIR` is refused for the app's own data directory, and for a directory an app is running on. `doc ID` prints the text as Markdown (the block counts it used to print are `doc ID --format summary`); `series URL` is `series detect URL`; `gallery FOLDER COUNT` is `dev gallery-probe`; `text ID` lines start with the block's ID; the progress of fetching older articles goes to standard error with the rest. The other commands keep their old spellings and output.
- Sync protocol 2: clients send their protocol version and servers report the oldest they accept; either side tells the other to update when they are too far apart (HTTP 426 from the server).
- A change the server cannot use (unknown kind, wrong value, a clock far ahead) is refused on its own; the rest of the upload goes through.
- Pairing keeps the FreshRSS account on the device and refuses a server that manages a different account.
- The server refreshes FreshRSS right after starting instead of one interval later.
- Data written by a newer version is refused instead of being opened.
- Disconnecting from a server asks it to forget the device, so the device no longer stays listed with a token that still works.
- A first sync is several times faster: pages are larger and compressed, each is stored in one step, and the next downloads while the current one is applied. Pulled pages now say how many changes the server has; this needs no protocol change, and older servers and devices ignore it.
- After a long sync the articles fetched for offline reading are the newest, several at a time.
- Feeds that FreshRSS keeps in its default category ("Uncategorized", or its name in the language FreshRSS is set to) are in no folder, instead of in a folder of that name. The name in another language is learned the first time a feed is added without a folder.
- Refreshing from FreshRSS while the server is offline takes only feeds not listed yet; what the server said of the others stands.
- Trimming the offline cache deletes files several at a time and records them in batches: emptying a cache of two hundred thousand files took a minute and now takes about half that.
- Translation and summary providers, concurrency and daily limits stay on each device. Manage the server's providers in Web. Target languages, glossary and rules still sync.
- Removing a subscription also removes its articles from lists, including starred articles. Separately saved copies remain available.

### Fixed

- Feed and web emoji/smiley images (such as WordPress and Twemoji icons whose classes are stripped during extraction) stay inline with text instead of rendering as full-width block figures. Document schema advances to 19 so cached articles regenerate automatically from their raw pages.
- In the web reader, the "Continued from another device" banner now dismisses automatically after 6 seconds or as soon as you scroll, while keeping Go Back available in the reader's More menu.
- Translations now retry when the model repeats the original paragraph alongside its translation. Eddy also hides separate copies of the source in previously saved translations, even offline.
- In the web reader, bilingual mode shows unchanged paragraphs, captions and table cells only once.

- Web reading positions can now land on reply headers. Opening a post during the mobile pane animation no longer leaves the intended text far below the top, and inline images and formulas each count as one position.

- The web reader keeps its single-column layout, navigation controls and reading position when you rotate a phone.
- Saved articles now keep illustrations and equations embedded as lazy-loaded images, including those on LinkedIn. Eddy rebuilds previously saved articles from their stored pages when opened.

- Large libraries reopen faster after syncing. Eddy remembers how far it has checked the local change log between launches.

- The web reader applies a subscription’s Full Text rule on open and when the rule changes. Failed downloads leave the feed text available for another attempt. Offline prefetching does not fetch linked pages.

- Opening an RSS item now shares any background Full Text download, recovers missing or empty copies, and retries after a failed request. Automatic translation and summary rules use the resulting article.

- On phones, the page-turn indicator now fills smoothly when you keep pulling up or down past the threshold. Small finger movements no longer restart the confirmation delay.
- Web readers can move through Collection entries in the order shown when reading began. Saved can continue across groups, individual categories stay within their filter, and the original PDF view has previous and next controls.
- In the mobile web reader, swiping right from the left edge of the article list opens the sidebar. Returning from an article no longer replays the slide or resets the list to its first page. Swiping between articles is smoother, especially near the end of long articles.
- On phones, a fresh swipe up can open the next article immediately after scrolling to the bottom. The web reader shows the next title as a tappable link, loads more articles at page boundaries and indicates the end of the list.
- Synced items whose cached document was produced by an older document schema (such as EPUB books generated on an older `eddy-server`) now fetch their raw blob on sync and on demand to regenerate and upgrade to the current document schema automatically, fall back to rendering the cached document when offline, and return `UpgradeRequired` when an unreadable item requires a newer version of Eddy. `/v1/info`, `/admin`, and `eddy status` now report the server's document schema version and warn when client and server document schemas differ (no sync protocol version bump required).
- Math formulas written with whitespace around single `$ … $` delimiters (such as `<p class="math">$\n…\n$</p>`), short numeric or relational expressions (`$1$`, `$0$`, `$x > 0$`), literal Unicode Greek/math symbols (`$α_g$`, `$α_b = 0$`), and MathJax v4 SVG containers (`<mjx-container>` with assistive MathML and no TeX annotation) are now recognized and converted to LaTeX cleanly. Document schema advances to 17 so previously saved articles regenerate automatically from their raw HTML.
- Setting a subscription's full-text rule to Always now fetches the original page on open even when the feed body is not much shorter than the web page, clears previously skipped items for the session when full-text rules change, and avoids persisting an unused extracted version when a fetched page is rejected as too short.
- Forcing a re-translation (`force: true`) now clears cached translation batches for that content version so cancelling and continuing never mixes stale cached batches back in.
- Storing the same content from two threads at once no longer fails one of them with a file error: each write of a blob uses a temporary file of its own.
- A read/star change that loses to a newer one is no longer pushed to FreshRSS, where it used to come back as the newest state.
- Removing a rule pack on one device removes it on the others.
- Revoking a device closes its open live connection.
- The server stops cleanly on SIGTERM.
- Articles stored but not published when the server stopped are ingested again.
- Live sync no longer stacks up connections, times out and pings, and uploads waiting changes when it reconnects.
- Images on hosts that refuse requests without a `Referer` (sspai's among them) load: a refused image is asked for once more the way a browser showing the article would.
- arXiv HTML (LaTeXML) papers keep their figures, vector diagrams, tables, and multi-line equations: pages wrapped in `article.ltx_document` are extracted intact instead of losing tables and figures to Readability, raster images inside `<svg><foreignObject>` and standalone vector `<svg>` diagrams are extracted as figure images, multi-panel figure comparison tables keep their grid layout with images and sub-figure labels in their cells, and `ltx_eqn_table` / `ltx_equationgroup` tables convert into displayed equations with their equation numbers instead of tables or orphaned labels. Document schema goes to 15 so previously saved papers regenerate from their stored HTML.

[Unreleased]: https://github.com/WheheoHu/eddy/commits/dev
