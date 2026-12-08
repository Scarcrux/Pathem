# Finder parity: shipped surfaces and remaining boundaries

This is an inventory, not a claim that every Finder feature has end-to-end coverage.
The pre-release batch adds bounded slices; the broad roadmap task stays pending.

| Feature | Pathem surface / evidence | Remaining boundary |
| --- | --- | --- |
| Compress ZIP / 7-Zip | Signed macOS 27 VM used the native List right-click menu with two files selected. Both archive formats contained both original names and exact bytes, and the originals remained. The empty-space menu hid both actions. | Native menu tracking in the other views |
| Alias/original, package contents, Quick Look | Shared context menu in five actual views; disposable operations and async selection races in `PATHEM_FINDER_UI_TEST` | Native appearance and menu tracking |
| Color tags, named labels | Named tags, mixed/all-selected checkmarks, and the editable tag list use Finder-compatible xattrs. The macOS 27 VM verified create, remove, rename, recolor, and delete with independent xattr reads. See [Tags UI verification](TAGS_UI_VERIFICATION.md). | Keyboard and VoiceOver coverage, localized/dark renders, large selections |
| Unsupported tag selection | Handlers reject remote and cross-folder smart selections; batch makes command/menu enablement agree | Live remote-provider acceptance, not inferred from fixture capability checks |
| Background view actions | Blank-selection View/Arrange By submenus reuse existing commands; 263 real-window validation/dispatch/layout checks cover all five views and 25 delivered view transitions. List/Icons render grouping; other views refuse unsupported grouping | Native popup enablement/physical tracking; grouping is not implemented in Gallery/Columns/Tree |
| Context-menu customization | Hiding/ordering dispatch through real content witnesses in five views; duplicate/obsolete entries filtered, new defaults appended. New-tab inheritance checked in the 132-check configuration matrix | Native popup tracking/appearance |
| Content preferences | Previously ignored color/format/middle-click hooks now dispatch; all five views render matching filename rules, including Gallery filmstrip color/font traits. List formats and real middle-button folder tabs work; new tabs inherit font/density, formats, menu and click settings. Styling preserves selection/viewport across five modes, expanded Tree and drilled Column. Initial configured tabs honor the saved global view; later navigation stays sticky and explicit folder views win. Settings/menu default-view and sort fields agree, with 588 mounted-control checks across 50 combinations and three startup-store variants | Column font/density support remains unsupported; other Settings controls, physical input, native baselines and broader legacy-config acceptance |
| Services / Quick Actions | App exports Open/Preview/Reveal. Finder UI tests verify selection-backed Services requestors and file URL delivery in all five views. Automator Services use the same native menu. | Installed provider verified in List through both native menus and in Icons through the application menu; remaining native menu routes and Shortcuts Quick Actions are open |
| Cloud Download | Download Now and Remove Download use the same state rule for menu entries and command validation. See [Finder parity](FINDER_PARITY.md). | Live provider acceptance. Keep Downloaded needs a public client API |
| Eject | Sidebar, context menu, and active-folder command share the volume capability policy. Signed VM sample routed the real menu, kept Eject hidden on the boot volume, unmounted a disposable image, and kept a prefix-named sibling pane in place. | Physical storage acceptance; the first baseline's unmount timeout did not recur |
| Open With / Always Open With | Choose selection now dispatches immediately to a native application picker nested on the opener alert. 35 mounted-control checks cover cancel/retry, empty candidate state, and scratch file/folder/session saves | Physical menu/picker acceptance and system-wide LaunchServices writes are not exercised; custom URL completion state is injected |
| Share | Native sharing picker exists, including system-dependent destinations | Live Messages/share-extension acceptance remains environmental |

Sources of truth: `FileContextMenu.swift`, `BrowserViewController+CommandRegistry.swift`,
`BrowserViewController+MenuValidation.swift`, `PaneController.swift`,
`BrowserViewController+RevealAndInspect.swift`, `SidebarController.swift`,
`BrowserViewController+SelectionTransforms.swift`, and `PathemApp.swift`.

Acceptance for the named-label slice: menu presence in all five actual views, delivered
mixed two-item selection, real tag writes to both disposable items, toggle removal,
empty/smart disabled controls and hiding Tags also hiding its named labels. Initial
baseline fails all five menu-presence checks and the smart-result capability check.
