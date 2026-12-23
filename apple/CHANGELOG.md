# Changelog: Eddy for Mac

All notable changes to the Mac app are recorded here. The core it is built on has its own changelog ([core](../CHANGELOG.md)); each release below names the core version it was built with.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the app follows [Semantic Versioning](https://semver.org/spec/v2.0.0.html). Its version is `MARKETING_VERSION` in `apple/project.yml`; releases are tagged `mac-vX.Y.Z`.

## [Unreleased]

### Added

- On iPhone and iPad, scan an Eddy Server QR code or open a `eddy://pair` link to pair your current library or add a new one after confirming the server address.
- Multi-server and multi-library profiles on Mac, iPhone and iPad: manage multiple Eddy Server or local libraries in Settings → Accounts & Servers (iOS: Servers & Libraries) and switch libraries quickly from the sidebar footer, with isolated local storage and Keychain credentials per profile while preserving existing libraries on upgrade.
- Unified 4-preset Page Margin (`Compact`, `Standard`, `Wide`, `Extra Wide`) stored per device across Mac, iPhone and iPad in both the Reader Typography panel and Reading settings (Mac migrates existing `reader.width` preferences automatically).
- Independent `Enable Local Provider` toggles for Translation and Summaries (default off; existing configured local providers stay enabled). Turning a local provider off hides local endpoint fields and priority controls while keeping saved provider settings and Keychain API keys intact.
- Optional `Daily Limit` toggle for automatic Translation and Summary requests (default off = unlimited), showing daily request caps and today’s usage only when enabled.
- Direct 8-language dropdown picker (`简体中文`, `繁體中文`, `English`, `日本語`, `한국어`, `Français`, `Deutsch`, `Español`, plus `Other…` for custom input) across Translation, Summaries and Video settings on Mac, iPhone and iPad.
- Comfort reading appearance is now available on Mac as well as iPhone and iPad, and automatically switches to a dimmed warm-paper palette (without switching to a dark background) when the app is in Dark Mode.
- Click or tap article and table images on Mac, iPhone and iPad to view them fullscreen with zoom, pan, multi-image switching, captions and animated GIF playback. Press Esc on Mac or iPad keyboards, or swipe down on iPhone and iPad, to close.
- Explicit Unread, Reading and Read states on Mac, iPhone and iPad: adds a Reading filter alongside Starred, Unread and All, keeps opened unread articles unread until you scroll or finish single-screen items, and sets progress to 100% when marked Read.
- On iPhone Duo in half-fold portrait, pulling past the top or bottom of an article on the trackpad shows the same glass pull indicator with haptic feedback to switch to the previous or next article.

- Read side by side on iPhone Duo, switch to a focused article, or browse a book's chapters alongside the text. Reader controls sit below the status icons in the same side bar, leaving the full reading width available.
- On an unfolded iPhone Duo in landscape, swipe right from a focused article to show the list. Swipe right again on the list to fill the screen with the sidebar and list. Swipe left to close one pane at a time.
- Drag the iPhone Duo divider to preview a new list width with both panes blurred. Release to reflow the text, or drag past the minimum width and release for full-screen reading. Reopening the list restores its previous width.
- On iPhone Duo, list controls move below the status icons when the sidebar and list fill the screen. On the cover display, the same controls switch between the list, sidebar and reader as you swipe.
- On an unfolded iPhone Duo in landscape, the sidebar gives its bottom controls more room. Drag the divider between the sidebar and the list to resize them. Eddy remembers this width separately from the article list width.
- Half-fold iPhone Duo in landscape to put each open pane on its own side of the hinge. Unfold to restore your preferred list and sidebar widths. Focused reading stays full screen.
- Half-fold iPhone Duo in portrait to read above the hinge. Below it, choose an article or chapter, resize the list, or use the trackpad to scroll, switch articles with a two-finger swipe, and adjust your position in text, PDFs and web pages.
- On iOS, open web pages in Eddy with reader mode, Local translation and summaries, URL saving and a Safari shortcut. Clear website data or allow local capture to use a specific site's login.
- Choose Local or Server separately for translations and summaries. Each Mac, iPhone and iPad keeps its provider settings. Live pages use Local.
- Tap Translate to start, stop, continue or return to the original. Hold the button or right-click on Mac for bilingual or translation-only reading. Eddy remembers your choices per article version on this device.

- On iPhone and iPad, search articles and books, browse by tag and use Find in Article. In discussions, follow nested replies and quotes, filter by author of the original post, and fold or expand branches.
- The mobile reader typesets formulas and displays horizontally scrollable tables with images. On Mac, iPhone and iPad, table cells follow the original, bilingual or translated reading mode.
- Manage tags and save a selection as a separate note on Mac, iPhone and iPad. On mobile, tap the language above code to copy it or change the highlighting language.
- After picking up an article from another device on iPhone or iPad, choose Go Back to return to your previous position on this device.

- On Mac, right-click a subscription or periodical and choose Translate Rules to set a minimum article length or translate only foreign-language articles. For an RSS article, choose Subscription → Translate Rules. The editor also lists rules inherited from folders and the library.
- iPhone and iPad development preview with Feeds, Library and Gallery, shared reading positions and stars, EPUB and PDF import, web saving, FreshRSS, optional Eddy server pairing and server video jobs.
- On iPhone and iPad, a glass control grows as you pull past an article or chapter and expands to show when to release or when you've reached the start or end.
- In Gallery on iPhone and iPad, swipe right from the left edge to shrink the current post back into its thumbnail. A short swipe springs back to the same full-screen photo.
- In the iPhone and iPad reader, pull past an article or chapter to slide the next one up or the previous one down. With Reduce Motion on, the text fades between items.
- The mobile reader defaults to a serif typeface and [LXGW WenKai Lite](https://github.com/lxgw/LxgwWenKai-Lite) for Chinese. Typography now previews separate Latin and Chinese font choices, four weights, letter and paragraph spacing, and spacing between Chinese and Latin text.
- Choose [Source Han Serif](https://github.com/adobe-fonts/source-han-serif) for Chinese text on iPhone and iPad, including offline. Bold is available for all reading fonts.
- On iPhone and iPad, collapse subscription folders in Feeds and Eddy remembers them. Long-press a subscription, article or periodical to change its source’s Full Text rule.
- Mobile Settings now lets you order Full Text rules and set automatic translation rules by subscription, folder or across the library. Long-press a subscription, article or periodical and choose Translate to see and edit the rules for that source.
- On iPhone and iPad, the progress ring turns into a green check at the end and turns back as you scroll up.
- On iPhone and iPad, tap the checkmark below a subscription list to see how many articles will be marked read. Tap Mark All Read to confirm. Articles that arrive while you decide stay unread.
- In the mobile reader, hold the progress ring and confirm Mark as Read to finish the current article or chapter. A green check appears before the next item slides in. At the end of the list the reader stays on the last item.
- The mobile app can follow the system appearance or stay light or dark. The reader can follow the app on Auto or use its own light or dark setting. Preview Chinese and English together in Settings → Typography or the reader’s More menu.
- Reader Appearance on iPhone and iPad adds Comfort, with reddish-brown text on a pale yellow-green page. Preview each appearance with your current fonts before returning to the article.
- Configure translation and summary providers separately in mobile Settings or from the reader. Read bilingual or translated text, continue interrupted translations, and open or regenerate a summary from the bottom controls. Saved results remain available offline.
- AI Summary: adds a Regenerate button in the summary header (and "Regenerate Summary" in the Command Palette) that keeps the existing summary visible while regenerating and preserves it if the retry fails. Both the Summary panel and exported PDF summary cards now render inline and display LaTeX formulas natively.
- Translation: adds Retranslate in the Language menu, compact More menu, and Command Palette, plus a Retry button alongside Continue on the "Translation stopped" banner, covering both reflowed articles and in-place web / linked page translations.
- Library: adds the Full Text submenu to subscription context menus, matching Three-Pane's sidebar.
- Settings → Video: in server mode, adds an Eddy Server / This Mac switch (defaulting to Eddy Server when ready) that displays the server's real `ffmpeg` and `yt-dlp` versions, read-only effective stage configuration with masked key sources, per-stage server connectivity tests, and a shortcut to open the server's `/admin` page. In Convert Presentation Video to Book, choosing Eddy Server now probes remote video links and detects ASR availability through the server instead of requiring local `yt-dlp`.
- Discussion Reader: threads from NGA, Hacker News, V2EX, Reddit, and Lobsters render with reply dividers, compact author/OP/floor/time/score headers, nested thread guide rails separate from blockquotes, and inline smilies that stay within lines of text. Click any reply header to collapse or expand its branch, or use the Thread menu in the reader strip for OP Only filtering and Collapse All / Collapse Nested Replies; top-level replies also appear in Contents for quick jumping.
- Video Conversions: completed and stopped jobs now offer a Regenerate menu (Rewrite Chapters & Overview, Re-plan Visuals & Rewrite, or Run Again from Scratch) reusing saved transcripts and extracted slides, and show cached checkpoint size; Settings → Storage adds a Video conversion cache row with Clear Video Cache.
- The `eddy` command line comes inside the app, for working on your library from Terminal and for agents: listing and searching items, reading their text as Markdown, saving pages, files and text, managing subscriptions and tags, reading and setting reading positions. It asks the running app to do the work, so changes show at once, and starts Eddy in the background when it is not running. `eddy guide` explains it to an agent; every command takes `--json`.
- Settings → Agents, a new page under Intelligence, sets Eddy up for agents such as Claude Code, Codex, Gemini CLI, Cursor and GitHub Copilot. Set Up Agents installs a skill that tells them how to use the `eddy` command on your library, in the places agents read skills from; the page lists the agents found on this Mac and how the skill stands with each, updates it after Eddy has moved, and removes it again. It needs no password and works whether or not the command is on your `PATH`.
- Settings → Agents → Install Command Line Tool links the command into `/usr/local/bin` (macOS asks for an administrator's password), shows whether it is installed and for which copy of Eddy, and removes it again.
- Settings → Accounts shows whether the sync server is online, its version, and how many changes are waiting to upload.
- In server mode the FreshRSS section shows the server's account and lets this Mac keep it for refreshing while the server is offline; a server without an account can be given one here.
- Settings → About shows the app version and the core version.
- Lists reload when changes arrive from the server in the background.
- Settings → Accounts → Sign Out and Erase Data: removes accounts, library, downloaded articles, API keys and website sign-ins from this Mac and restarts Eddy as new. Changes not uploaded yet are sent first, and Eddy asks before losing any that cannot be. Appearance and layout settings are kept.
- A long sync shows its progress in Settings → Accounts and at the bottom of the sidebar, which also says when the sync server is offline.
- Gallery: View → Zoom In (⌘+) and Zoom Out (⌘−) change the size of the thumbnails.
- Three-Pane fits the window's width, and the window can be as narrow as 480 points. As it narrows, the sidebar goes first: the back button over the list, or a swipe to the right on the list, shows it in the list's place. Narrower, the article has the whole window, and a swipe to the right on it slides the sidebar and list in over it; a click on the article, Esc or a swipe to the left sends them away. The narrowest window shows one column at a time, and a swipe to the right goes back: article, list, sidebar. The columns move with the fingers and settle where the swipe was heading once it has gone far enough, or go back where they were. The first button of the toolbar does the same without a trackpad. Where the sidebar takes the list's place or the whole window, it is set in larger type under bolder section titles.
- In the narrowest Three-Pane window, a book's contents open over the text from the Contents button and close when a chapter is picked.
- Opening an article or chapter brings its text in with a short rise and fade. Going on to another, the text comes up from below when the new one lies after the one before (lower in the list, or a later chapter) and settles from above when it lies before it. With Reduce Motion on it only fades.
- Continue Reading can show everything, only subscription articles, or only what is in the collection, with a switch under the list in Three-Pane and under the shelf in the Library. The Library's Continue Reading also shelves the subscriptions that have part-read articles.
- Mark as Read in more places: a button beside the star over the article, Reader → Mark as Read (⇧⌘U) and Mark All as Read… (⇧⌘K) in the menu bar, Mark All as Read… on a subscription or folder in the sidebar and on a subscription on the Library's shelf, and Mark as Read on books, chapters, saved pages and PDFs.
- Continue Reading: an article read to its end shows a check where its progress was, and stays listed until the list is opened again.
- The row the keys are at carries a bar in the accent colour at its start: the folder or subscription chosen while the keys are in the sidebar, the article or entry while they are in the list or the text, the chapter in a book’s contents. It follows clicks as well as keys.
- Three-Pane by keyboard: Right goes on a column and Left back one, as Return and Esc do. Return or Right in the sidebar goes to the list and opens its first row, unless one of its rows is open already. Left on a subscription goes to its folder. Space folds the folder chosen, and unfolds it.
- Gallery by keyboard: Up and Down choose in the sidebar, Return or Right goes to the pictures, the arrows move among them, Space or Return opens the one framed and Esc closes it; Esc again, or Left from the start of a row, goes back to the sidebar.
- Switching between Three-Pane, Library and Gallery puts the keys in the first column, at what is chosen there; in the Library with a book carried over from another mode, in its contents.
- Settings → Shortcuts lists the keys the app answers to. They can’t be changed yet.
- View → Show Contents / Hide Contents (⌘B) shows or hides a book’s contents beside the text.
- Shift with Left or Right turns to the previous or next chapter or article while reading, as a swipe that way does in a book. ⌘← and ⌘→ still do.
- Three-Pane: Space on a subscription folds the folder it is in. Going from the sidebar to the list with Return or Right scrolls the list to the article open, if it had been scrolled away.
- Add Feed… in the Add menu (and under File): subscribes to a feed from its address, or from a website's address when the site names its feed, into a folder chosen from the ones there are, a new one, or none. FreshRSS does the subscribing, through the sync server when Eddy is paired with one; while the server is offline the sheet says so. What FreshRSS answers (not a feed, subscribed already) is shown beside the address. The new subscription is listed at once and its articles follow.
- Chrome extension 0.2.0: the popup lists the feeds the page names, each with a button that opens Add Feed in Eddy on that feed; a page that names none offers its own address to start from. `eddy://add-feed?url=…` opens the same sheet.
- Subscriptions show their site's icon, in colour: in the sidebars of Three-Pane and the Gallery in place of the feed symbol, before the feed's name on each article in a list, and beside the title of a subscription opened in the Library. A subscription whose site has no icon keeps the symbol. Icons drawn in black or white alone are set on a small plate of the other tone where they would vanish into the background. They are fetched once from the sites themselves and then shown offline.
- Settings → Storage → Clear Cache removes what the offline cache holds beyond what is always kept (unread, starred, saved and in-progress articles), and says how much it freed. A large cache takes a little while; Eddy stays usable meanwhile.
- Unsubscribe… on a subscription, in Three-Pane's sidebar and on the Library's shelf. After a question, FreshRSS unsubscribes (through the sync server when Eddy is paired with one; not while it is offline) and the feed leaves with its articles, starred ones included. Pages saved from it stay.
- Library: a subscription's cover is made from its site's icon. The icon sits near its own size at the top, not blown up, on a soft field of its own colours, with the name below in dark or light type as the field asks. Subscriptions whose site has no icon keep the cover they had. In the list layout a subscription's row shows its icon too.
- Chrome extension 0.3.0: it has Eddy's icon in the toolbar. It finds more feeds: those RSSHub can make for the page (by the rules RSSHub Radar uses, fetched daily from the RSSHub instance set in the extension's options, `rsshub.app` to begin with), links in a page's text that point to a feed, and a feed opened in a tab. Chrome asks to allow the new version, which may read `rsshub.app`; an instance of your own is allowed when you enter it.
- Chrome extension 0.5.0: the toolbar icon carries the number of feeds the page in a tab has, its own and RSSHub's together, and its tooltip says so. To count them the extension now runs in every page you open and looks for feed links there, so Chrome lists it as able to read all sites; nothing it finds leaves the browser. The number can be switched off in the extension's settings.

### Changed

- Reorganized iOS and iPadOS Settings into native grouped lists across four sections (`Accounts & Sync`, `Reading`, `AI`, `Storage & About`), embedding Translation Rules directly inside Translation settings and Summary & Tagging Rules inside Summaries settings, with labeled layout and language pickers.
- Reorganized macOS Settings into cleaner grouped tabs (`Accounts & Servers`, `Reading`, `Capture & Rules` including Website Sign-ins, `Storage`, `Translation`, `Summaries`, `Video`, `Agents`, and `Shortcuts & About`) and enabled hot library switching without restarting the app.
- Removed the cross-device sync pause state in favor of per-device protocol compatibility checks.
- On iPhone Duo in half-fold portrait, the screen now stays in top-and-bottom split with the reader above the hinge and three horizontal panes below (sidebar, middle list and trackpad); swipe horizontally on the bottom middle pane or tap its sidebar button to animate between Sidebar + List and List + Trackpad.
- On an unfolded iPhone Duo in landscape, dragging the middle-pane divider past minimum width now adds rubber-band resistance, haptic detents and a floating cue showing whether releasing reflows at minimum width or enters full-screen reading.
- On iPhone and iPad, Gallery images now support pinch-to-zoom, panning while zoomed, animated GIF playback and Esc to close.
- On iPhone Duo in half-fold portrait, the reading progress scrubber moves to a vertical bar on the right side of the trackpad filling top to bottom without numeric labels, with a compact completion indicator below it (hold to Mark as Read). Entering or leaving half-fold portrait now transitions smoothly behind a Gaussian blur veil.
- On an unfolded iPhone Duo in portrait, the article list controls and title and the reader's top controls sit on the same top row to the left of the status icons instead of occupying a separate row below them.
- On a folded iPhone Duo, reader side-rail icons stay expanded while scrolling just as they do when unfolded.
- On Mac, the Video2Book sidebar status badge only appears when jobs are active, failed, or newly finished and unviewed; on iPhone and iPad, finished video jobs no longer show a progress bar and can be dismissed.

- The mobile list title stays large as you scroll, with the sidebar button at the top left. On iOS and iPadOS 26 or later, rows fade beneath the title using the system scroll edge effect.
- List headings and article titles now use lighter weights and slightly smaller type on iPhone and iPad. Article titles and excerpts share up to three lines.
- In the mobile reader’s Typography settings, the selected Chinese font name stays on one line.
- On iPhone and iPad, confirming or cancelling Mark All Read brings the filters back after the button folds away.
- Tap outside Mark All Read or Mark as Read on iPhone and iPad to cancel. That tap leaves the article or control underneath untouched.
- In Feeds on iPhone and iPad, subscription folders expand and collapse smoothly as the rows below slide into place.
- The Add menu is available in both the sidebar and middle column on iPhone and iPad. In Gallery, thumbnail size sits beside Add.
- Mobile Settings now opens from the lower left of the sidebar and groups appearance, reading, AI and accounts on separate pages.
- The taller mobile reader bar spaces its buttons evenly and includes Full Text on RSS articles. Scroll down to leave progress at the bottom left and Contents at the bottom right, then scroll up or tap the text to reunite the controls. On the way back to the list, reader controls fade before the list controls come in.
- A new look throughout: flat surfaces in two tones, square corners, large titles. The window has no title bar or toolbar; each column carries its own controls along its top, and the window's buttons sit in the first column.
- The mode switch (Three-Pane, Library, Gallery) is at the bottom of the sidebar, with video conversions beside it.
- Three-Pane: the list's name and unread count head the list in large type. Under the list a switch shows starred articles, unread ones, or all; it replaces the Unread Only button. Mark All as Read and search are over the list; Refresh and Add are over the sidebar.
- Three-Pane, in a window with room for the list and the article: the sidebar comes in beside the list, over the article, instead of taking the list's place. A swipe to the right on the article brings it in too; a click on the article, Esc, or choosing something sends it away.
- Library and Gallery fit a narrow window too, down to 480 points wide. Under 940 points the sidebar tucks away: the button at the start of the row of controls, or a swipe to the right, brings it in over the page, which sinks back behind it. A swipe to the left, a click on the page or Esc sends it away. A book's contents do the same while reading, and a swipe to the right on the text brings them in.
- When a window is resized past a point where a column tucks away or comes back, the columns glide to their new places.
- Choosing something in a sidebar that is in over the page leaves the sidebar in, and so does switching between Three-Pane, Library and Gallery from the switch at its foot. Picking a chapter from a book's contents still closes them.
- Three-Pane in its narrowest window: the sidebar is as wide as everywhere else and comes in beside the list, which moves along and sinks back, instead of taking the whole window. The button over the list shows it.
- The Library's covers are smaller in a narrow window, so a screen of the shelf still holds about a dozen books.
- While reading in the Library, the contents column has the mode switch at its foot.
- An article the columns have come in over sinks back behind them: a little smaller, with rounded corners, and dimmed.
- The reader's controls are over the article, with a button that closes it. Where they don't all fit, translation, summary, text style, full text and export move into a menu.
- Library and Gallery: the name of what is shown and how many items heads the page. The Library's filter field, sort order and covers-or-list switch are over the shelf.
- Settings open as a panel in the main window (⌘, or the command palette), with the window dimmed behind it; Esc or a click outside closes it. In a narrow window its categories become a row of icons down the side.
- Settings pages have a new look: a large title, bold section headings over ruled rows, square switches, and a segmented switch wherever there are only a few choices (Open in, Content appearance, Protocol, Keep up to, a full-text rule's mode).
- Articles and the Gallery glide further after a flick on the trackpad, and spring back when the glide reaches an end. Touching the trackpad stops it.
- Disconnect from Server also removes this Mac from the server's devices.
- Pairing with a sync server finishes as soon as this Mac is connected. The first sync runs in the background while the app stays usable, and articles appear as they arrive.
- An unreachable server is a quiet status, not an error banner. Refresh says when new articles came from FreshRSS directly; search says when it only covered this Mac.
- A data directory chosen with `EDDY_DATA_DIR` keeps its secrets in its own keychain item, apart from the real installation's.
- Open in Browser, in the reader's toolbar and the media viewer, shows the mark of your default browser: Chrome, Safari, Firefox, Edge, Arc, Opera or Vivaldi, and a globe for any other.
- Three-Pane's list buttons (Unread Only, Mark All as Read, Refresh, Sort By) sit at the start of the toolbar, over the list. The list keeps a width of its own, 360 points until the line beside it is dragged; the width it had before isn't carried over.
- In a Three-Pane window too narrow for the list, a swipe to the right on a book's chapter shows the list instead of the previous chapter. Pull down past the top of the chapter or press ⌘← for the previous one.
- Mark as Read, chosen by hand, also finishes the item, so it leaves Continue Reading. An item that is part read offers both Mark as Read and Mark as Unread. Opening an article still only marks it read.
- Moving to the next or previous article or chapter fades the text in from the side it lies on, like every other way of opening one, instead of sliding the whole reader.
- The row of the article being read shows its progress as reading goes on, not only after leaving it.
- The sidebars of Three-Pane and the Library follow each other. A folder, a kind of the collection, Saved or Continue Reading chosen in one is what the other shows when switched to; a subscription chosen in Three-Pane is the one picked on the Library's shelf, and a subscription opened in the Library is the list Three-Pane shows. Unread, Starred and tags, which the Library has no shelf for, leave its shelf as it was.
- Three-Pane keeps what its sidebar had chosen when coming back from another mode, instead of starting at All Articles, and scrolls the sidebar to it.
- Going back to the Library's shelf closes the book: switching mode after that no longer brings its last article back.
- Three-Pane: a folder’s arrow stands in its row beside the folder icon, not at the sidebar’s edge, and a folder folds with the same slide whether its arrow is clicked or Space pressed. Left and Right no longer fold folders.
- Three-Pane: Left in an article goes back to the list instead of up a page; Up still scrolls. The Library’s reader keeps Left and Right for paging.
- While reading, Up and Down move a page at a time, not a line.
- Three-Pane: while the keys are in the article, the bar that marks its row in the list is at the row’s end, on the article’s side.
- The media viewer: Up and Down slide the next item in from below or above, as a swipe does, instead of swapping it in place.
- A page turned with Up or Down keeps a fifth of what was showing in view, to go on reading from.
- A book’s contents, and a subscription’s articles beside the text in the Library, mark the row open the way Three-Pane’s list does: the bar at the row’s start while the keys are in the contents, at its end while they are in the text. In Three-Pane with a book’s contents showing, the chapter carries the bar while reading, not the book in the list.
- Three-Pane: Left in the sidebar no longer sends it away where it lies over the other columns; Esc does.
- Reading: Right, held, does what a swipe to the left does and acts when let go: an article’s web page, or the next chapter of a book. Left held in the web page goes back to the text; in the Library’s reader it turns to the previous chapter. Neither pages any more; Up and Down do.
- The media viewer: in an item with several pictures, Left and Right and a sideways swipe slide the next picture in, and a swipe follows the fingers and can be held part-way, as between items.
- The media viewer: Left and Right on a single picture no longer go to another item; Up and Down do.
- The media viewer works out the items before and after ahead of time and has their pictures decoded, so the one slid to is there at once; a video shows its poster until its first frame.
- View → Show or Hide Contents (⌘B) replaces Show Contents / Hide Contents.
- Library and Gallery: Esc on the shelf or among the pictures brings the sidebar in where it was away (hidden, or off the edge of a narrow window), with the keys in it. Return or Right from a sidebar that lies over the shelf or the pictures sends it away again. Switching to either mode puts the keys in the sidebar only if it shows.
- Chrome extension: the toolbar button no longer saves the page as soon as its popup opens. The popup shows the page's title and waits for Save (Return presses it), so ⌘⇧E followed by Return saves. The right-click menu's items still save at once. Reload the extension in `chrome://extensions` after updating.
- Subscriptions that FreshRSS keeps in its default category are listed outside any folder, instead of in a folder named "Uncategorized".
- Settings → Translation, Summaries and Video: the language is picked from a menu, Chinese (Simplified) or English for now, instead of typed. Video's can be left to follow Summaries. A language typed in earlier stays chosen until another is picked.
- A feed that is removed in FreshRSS itself now takes its articles out of the lists too, instead of leaving them behind as read articles of no feed.
- Chrome extension 0.4.0: its words are in English, like the app's. Its settings open as a page in a tab of their own, with a Test button that asks the RSSHub instance typed in for its rules and says how many came back, or what went wrong, without saving anything; Save and Update Rules are separate buttons.

### Removed

- The Home button while reading in the Library: the arrow at the start of the row of controls goes back to the shelf.
- The Share button in the reader's toolbar. Copy Link is still in the article list's context menu and the command palette.

### Fixed

- Fixed iOS Sign Out and Erase timing out with “Couldn’t Open Library” after 15 seconds by deterministically dismissing sheets and releasing active tasks, icon loaders and reader sessions before reopening.
- On iPhone and iPad, Saved Media items now open and play inline (images, animated GIFs, videos and embeds) from Feeds and Library with fullscreen zoom, article video posters and direct media links play natively on tap, and local-network HTTP media and web content work on physical devices.
- Saved Web and other standalone collection entries now step through their surrounding list or shelf order on Mac (Three-Pane and Library) and iPhone/iPad instead of showing "End of article" on every item.
- On Mac, iPhone and iPad, opening links or original web pages inside Eddy while Comfort mode is active now matches the app’s light or dark appearance instead of framing the embedded browser in Comfort colors.
- On Mac, already-completed Video2Book jobs no longer pop up completion notices on app launch or when reconnecting to the sync server.
- On Mac, iPhone and iPad, the "Continued from another device" banner now dismisses automatically after 6 seconds or as soon as you scroll, while keeping "Back to This Device’s Position" available in the reader menu.
- On iPhone and iPad, multi-image article scrolling is smoother with bounded image decoding, reduced layout invalidation and throttled scroll reporting, and small standalone images/emojis no longer stretch to full column width.
- On iPhone Duo, returning from the reader to the article list on the cover display is no longer sluggish, and middle-pane buttons in unfolded side-by-side mode stay inside visible bounds across pane widths and orientations.
- On Mac, iPhone and iPad, translations no longer repeat the original paragraph on a separate line. This also applies to saved translations.

- Unfolding iPhone Duo into landscape with the sidebar open shows it alongside the article list at the saved width. Folding again keeps the list on the cover display, even when an article is open behind it.
- On iPhone Duo, switching between full-screen reading and the article list keeps your place in the text.
- On iPhone Duo, holding the progress ring expands it into Mark as Read. In landscape, reader controls stay visible while scrolling, and the sidebar button stays with the list.
- On iPhone Duo, original pages and article links open inside the reader. The side controls switch to web actions, and closing the page takes you back to the same reading position.
- On iPhone Duo, the entire side bar matches the reading page in Comfort mode. Translate and reading progress use the same round buttons as the other controls. Tap progress to hide or show extra actions.
- On Mac, folding a branch while showing only the original poster’s replies no longer hides replies in another branch.
- Reading positions on Mac, iPhone and iPad no longer send offsets within a translation as though they were offsets in the original paragraph.

- On iPhone and iPad, rotating the device keeps the current paragraph, translation mode and translations in progress.
- The Mac and iOS projects can now run side by side in Xcode. Building either app keeps the other app's libraries available.

- On iPhone and iPad, All Articles opens while Eddy counts unread items and prepares the library. Swiping between the sidebar, list and reader is smoother with many subscriptions.

- The Mac reader now shows Full Text even when the download finishes as an article opens. Link-only feeds offer a retry if the download fails. Automatic translation uses the final article and responds to rule changes while you read.
- On iPhone and iPad, Full Text stays in the reader toolbar after automatic extraction. Tap it to refresh a link-only article or switch back to the original feed text when available.

- On iPhone and iPad, the reader picks up Full Text even when the background download finishes while opening an article. Changes to translation rules also take effect on the article in view.

- The iPhone and iPad reader now applies Full Text rules to subscriptions that supply only a link. If the article is still unavailable, you can load it manually without marking it read first.
- The iOS Home Screen icon fills its frame without the black border. Swiping back from a reader with a different appearance keeps the list in the app’s colors.
- On iPhone and iPad, subscription icons now appear in the sidebar, article rows and Library lists. Eddy falls back to a feed symbol when a site has no icon.
- Images in articles and EPUB chapters on iPhone and iPad now appear in place of empty gaps, even when their dimensions are missing.
- Opening an item without a web URL (such as an imported EPUB chapter) whose text could not be loaded no longer spins indefinitely: the reader now shows an unavailable state with a Retry button, or prompts to update Eddy when the item requires a newer document schema. Settings → About now displays the document schema version, and Settings → Accounts and the sidebar status footer notify you when the paired `eddy-server` and this Mac use different document schemas.
- Subscriptions set to Full Text → Always from the context menu now reliably save their rule and trigger full-text fetching when opening articles (as well as immediately for an article already open from that feed).
- Math formulas containing Unicode Greek letters or math symbols (such as `$α_g$`, `$α_b = 0$`) now render properly via SwiftMath instead of dropping non-ASCII symbols.
- Library and Gallery in a narrow window: Esc could leave the keys in a sidebar that was out of sight, and nothing brought it in.
- Three-Pane, in a window where the sidebar and list come in over the article: Left in the list sent them away instead of going on to the sidebar.
- ⌘B did nothing where a book’s contents lie over the text instead of beside it: Three-Pane in its narrowest window, and the Library under 940 points.
- Three-Pane, in a window with room for the list and the article: Right from the sidebar and Left from the list only showed and hid the sidebar. The keys now go to the list with the sidebar left in place, and back to it.
- Three-Pane, in a window too narrow to show the sidebar beside the other columns: the keys could start in the sidebar while it was out of sight.
- The media viewer: after a few items, a swipe up or down on the trackpad slid towards the next item and then came back to the one it started from.
- Three-Pane: rows of the sidebar could stand at two different distances from its edge.
- Switching from the Library to Three-Pane closed the article or chapter being read.
- Three-Pane: a subscription folder in the sidebar didn’t fold or unfold when its arrow was clicked or Left or Right pressed, until something else was chosen.
- An article without pictures opened at its top instead of where it was left, and the top was then saved as its position, so the place was lost; it also dropped out of Continue Reading.
- Opening an article again saved a position a paragraph further back each time.
- After Mark as Unread on the article being read, reading on is saved again when leaving it. Leaving without reading on still leaves it unread and unstarted.
- Continue Reading in Three-Pane: pulling past the end or the top of an article said “This is the last article” or “This is the first article” instead of moving on. Reading an article moved it to the top of the list, and reaching its end took it out; the rows now stay where they were while the list is on screen.
- A sideways swipe over the sidebar or a list is picked up when the fingers don't travel perfectly level, and no longer nudges the list up or down before the columns move.
- Swiping columns in and back is smooth: they no longer stutter while following the fingers, or hitch as the swipe ends.
- Scrolling an article no longer stops when the pointer reaches a table. A table wider than the text still scrolls sideways.
- A table on the first screen of an article shows when the article opens, not only after scrolling away and back.
- The Gallery scrolls without hitching: its list no longer reloads while the grid is moving, and thumbnails are decoded at the size they are shown.
- An article keeps its place when the window is resized: the line at the top stays at the top while the text wraps to the new width.
- Articles from sites that guard their pictures against hotlinking (少数派 among them) show their images in Reader. A picture that can't be loaded is noted in the log.
- Opening an unread article and turning to its web page straight away no longer stops in the middle of the slide. The lists used to be counted again on the main thread a moment after an article was marked read, a fifth of a second in a large library; they are now read in the background and redrawn once the slide is over. The first web page of a session no longer starts with a pause either.
- Settings: the line between the categories and the page no longer shows the window behind the panel through it.
- Reader: arXiv HTML papers and other scientific articles render more LaTeX formulas natively (including `\coloneqq`, `\eqqcolon`, `\mathop`, `\dots`, `\underbrace`, `\overbrace`, `\cancel`, `\hskip`, `\boldsymbol`, `\cal*` macros, and `align*`/`array` environments) instead of falling back to raw TeX.
- Reader: tables now follow the flat two-tone design with full-width rows and dividers, a tinted header band, no trailing bottom divider, tabular digits, inline run styles and rendered math, and support for multi-panel image comparison grids (such as arXiv figures).
- Double-clicking the empty space of any column's top bar (or the media viewer's top bar) now performs the system title-bar double-click action: filling the screen (and restoring the previous size on the next double-click) by default, or minimizing / doing nothing according to macOS Desktop & Dock settings.

[Unreleased]: https://github.com/WheheoHu/eddy/commits/dev
