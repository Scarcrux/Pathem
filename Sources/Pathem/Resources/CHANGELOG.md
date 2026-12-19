# Pathem changelog

This is the in-app changelog. It is shown on demand from Help > Release Notes;
Pathem never forces it in front of you. Author new versions at the top,
newest-first, as `## <version> - <date>` followed by `-` bullet lines. This file
is bundled into the app and read by the Release Notes window.

## 0.10.1 - 2026-12-15
- New: when you browse a connected iPhone, Pathem shows its name, model, iOS version, free and total storage, and battery level. Open in Finder takes you to Finder for backups and syncing.
- New: choose where Finder keeps your iPhone backups, for example on an external drive, in Settings > Integrations. Pathem copies and checks your existing backups before moving them, and you can switch back to the default location at any time.
- Keep browsing while files copy or move. Each transfer has its own progress and Cancel button, and transfers using separate source items and destination folders can run together.
- The Pathem app icon is sharper at small sizes.
- Combine migrated iCloud Desktop or Documents folders into the current folder, including when iCloud Drive links to your home Desktop or Documents.
- Run a shortcut from the file context menu using the selected items.
- Activity now records Combine PDF, image rotation, and Batch Rename undo and redo.

## 0.10.0 - 2026-12-09
- Extensions: Pathem can now run extensions that add commands to its menus, the List view and the command palette. Each runs in its own sandboxed process through Apple's ExtensionKit, so it reads only the files you select and a crash cannot take Pathem down.
- Manage extensions in Settings > Extensions. A third-party extension does nothing until you approve it, your approval is tied to the developer's signing identity, and updates from the same developer keep it. You can revoke approval at any time.
- An extension that keeps crashing is switched off automatically, and Settings shows why. Your other extensions keep working.
- For developers: a Swift extension SDK and a companion app template.
- The Activity log now records nearly everything Pathem does to files, including Duplicate, rename, Put Back, permanent delete, tag and attribute changes, split and merge, backups, encrypted disk images, media conversion, remote transfers, and undo and redo.
- Safer file operations: extracting and compressing never overwrite existing items, a drop never replaces an existing file at the destination, and remote uploads and renames refuse unsafe names and never overwrite.
- Free-form tags: remove any tag, edit the tag list, and see mixed tags in pane Actions.
- The Name column stays pinned when the List view scrolls sideways.
- The Services menu works with your selection in the List and Icon views, and Quick Look stays on your local selection.
- Long names fit in sheets, panels and the transfer progress and queue windows, and ejecting a volume leaves unrelated panes in place.

## 0.9.6 - 2026-11-26
- Stack the two panes top and bottom (View > Stack Panes Vertically), and show an always-visible folder tree with multiple roots, pinned folders, Reveal in Folder Tree and drop targets.
- Tabs can be locked, closed tabs can be reopened, Control-Tab switches between recent tabs, and sets of tabs can be saved as groups.
- Paired folders: browse two related folder trees side by side and keep the other pane in step.
- Find as you type: start typing in a folder to jump to a file. Prefix with / or ~ to go to a path, > to run a command, or ? for semantic search.
- Copy, move or trash only the files that match a filter, with a live preview of what will be affected.
- New selection commands (invert, same extension, same kind, compare with the other pane), a selection summary by kind, and Export or Print Listing.
- New list columns for photos, audio and video: dimensions, date taken, camera, duration, artist, album, pages, codec and bit rate.
- An Activity log of file operations, kept only on your Mac, with Reveal and Undo.
- Admin Mode: unlock with your administrator password to rename, move or delete files you don't own. Every admin operation is recorded in the Activity log.
- Android browsing over ADB now shows real sizes and dates and streams transfers with progress.

## 0.9.5 - 2026-11-25
- Themes for everyone: open Settings, Appearance, Themes… to browse the community gallery as a grid of cards, filter it by Light or Dark, and install a theme in one click. The gallery is downloaded only when you open it.
- 27 community themes at launch, including six with their own icon sets: Folio, Gilt Lacquer, Gumdrop, Neon Circuit, Spun Sugar and Dracula.
- Share your own theme from the same window.
- Import now accepts VS Code .jsonc theme files as well as iTerm2 presets.
- The built-in Dracula theme moved to the community gallery, with its own icons. If you were using it, your colors stay the same.
- A theme's file icons now stay in place when icon previews are on, in every view. Photos, videos and PDFs still show real previews.
- Copying or moving a folder to another disk keeps hard links between the files inside it.
- Date columns now fit a full date in your language.
- The settings window is called Settings everywhere, and typing Preferences in the command palette still finds it.
- Theme credits for ported color palettes are now listed in About.

## 0.9.4 - 2026-11-20
- Pathem now quits normally while the Full Disk Access guide is open, including when you log out, restart or another app asks it to quit, so a waiting update can install. The guide is now a panel over the window instead of a sheet.

## 0.9.3 - 2026-11-20
- Copying and moving no longer lose files when a copy fails. Copying into a read-only folder, copying an unreadable file, or running out of space now stops with an error instead of reporting success, and a move between disks keeps the original until the copy is complete.
- A move between disks that can't remove every original now keeps the complete copy and lists what stayed behind, instead of deleting files from both places.
- Running out of disk space during a copy now stops right away instead of hanging.
- Replace keeps your existing file if the replacement can't be copied.
- Secure Delete no longer overwrites a file that other hard links still point to.
- The Full Disk Access guide has clearer steps, no longer blocks Quit or a pending update, and can be reopened from Help > Full Disk Access Guide.
- More of Pathem is translated: built-in names, smart folders, tag colors and the copy and move conflict alert. Settings text no longer gets cut off in several languages.
- Batch Rename rejects names that would move a file out of its folder, catches names that differ only by case, and can be undone.
- Undoing a Replace restores the original name exactly, and redoing Make Link recreates a link instead of a copy.

## 0.9.2 - 2026-11-18
- Settings, Updates has a new switch, Automatically download and install updates. It is off by default, so Pathem still asks before installing an update.

## 0.9.1 - 2026-11-18
- Fixed a crash when opening the Size Browser on a folder with contents.
- The Photos browser opens again after you close it.
- File names under the Gallery preview and in the Column view's preview stay visible in short panes, for example with both the terminal and torrent drawers open.
- The "no such path" suggestions sheet now fits the window: long paths are shortened in the middle, and the full path is still available.
- About now names Scarcrux LLC as the copyright holder.

## 0.9.0 - 2026-11-17
- Finder parity: the full set of Finder sort and group options, per-folder view options, in-place rename in every view, a Finder-style Dock menu with recent folders, spring-loaded path segments and navigation buttons during a drag, and Compress, Quick Look, Make Alias, Show Original and Show Package Contents in the right-click menu.
- Search: one search window for filenames or file contents, with This Folder, This Mac and Other Folder scopes. Replace in files now only ever changes files inside the folder you chose.
- Always Open With works for files with no extension, such as .env and Makefile, and opens the file as soon as you set it.
- PDF and image viewing in a pane, with Preview-style markup. Unsaved markup is kept if a save fails, instead of being lost when you navigate away.
- Photos library browsing and export, Remove Background, Auto-Tag by Content, a near-duplicate photo culler, a crop editor, and audio and video conversion.
- A bulk metadata editor (EXIF, IPTC, Finder tags and comments), Remove Location, batch-rename presets with date, parent-folder and EXIF tokens, and a grouped duplicate resolver.
- Customizable pane header: show, hide and reorder its buttons. Tabs can be reordered, moved between panes and torn off into a window.
- Reveal in Pathem for VS Code and Cursor, alongside the existing editor integrations. Jupyter notebooks preview safely inside Pathem.
- Live Quick Look previews in the column and gallery views.
- A visible update button in the window title bar when a new version is ready, and this Release Notes window.
- Confirmation popovers no longer cancel themselves when one follows another quickly, and closing a tab can no longer close a tab you are not looking at.
- Themes: 22 built-in themes, grouped Light and Dark with a swatch for each, and a theme now tints the whole window, title bar, column headers and sidebar included. The terminal's System theme follows it.
- Find in Files and semantic search say what they are doing: indexing and ranking states, a failed search with its reason, and when a result cap was reached. Semantic search is also a mode of the Cmd-F search window.
- macOS Services in the file context menu, and Download Now and Remove Download for iCloud files.
- Torrents: magnet links use their web seeds and .torrent sources, a magnet still looking for its file list says so, and the progress bars in the Torrents drawer and window are visible again.
- The Network view now shows its own name in the tab and window title.
- Folder size calculation skips cache and temporary folders by default (configurable), stops when you leave the folder, and uses fewer threads at once.
- Closing a window, quitting or leaving a PDF with unsaved markup asks to save, with an option to save automatically instead. In a name conflict, Return keeps both files.
- The Photos browser can now ask for access to your library; before, macOS refused it without asking. About shows the build's source commit and the open-source licenses Pathem includes.
- Fixed a crash on some Japanese and Chinese alerts.
- Leaving an edited archive now offers Cancel as well as Save and Discard: Cancel keeps your edits unsaved, and reopening the archive picks them up again.
- Pathem now has 12 interface languages. English is the source; the other 11 (French, German, Spanish, Japanese, Simplified and Traditional Chinese, Italian, Brazilian Portuguese, Korean, Russian, Dutch) are AI-drafted and have not been reviewed by native speakers.

## 0.8.0 - 2026-07-20
- Native Swift BitTorrent engine with an optional confirm for inbound magnet and torrent links and a configurable download folder.
- Reveal in Pathem integrations for JetBrains IDEs, Sublime Text, and TextMate, plus a one-click `pathem` command-line tool.
- Per-folder saved views and layouts, an embedded themeable terminal, and a command palette with an on-device AI bar.
