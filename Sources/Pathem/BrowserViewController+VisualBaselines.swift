#if DEBUG
import AppKit
import PathemEngine

/// Mission 53 task 1 (docs/VISUAL_BASELINES.md). A fixed-geometry, fixed-appearance render of a
/// few surfaces, written as PNGs for `test/e2e/visual_compare.swift`. Nothing here decides pass
/// or fail; it only produces images and the environment key they are valid under.
///
/// Environment: PATHEM_VISUAL_BASELINE_TEST=1, PATHEM_VISUAL_BASELINE_OUT=<dir>,
/// PATHEM_VISUAL_BASELINE_REPEAT=<n renders per surface, default 1>, plus PATHEM_DEMO=1,
/// PATHEM_DEMO_ROOT and PATHEM_DEMO_ANCHOR. PATHEM_LAYOUT_MATRIX_INJECT is honored.
@MainActor
extension BrowserViewController {
    /// macOS major.minor, backing scale, appearance, accent, time zone and locale: everything that
    /// changes text or color pixels without a code change.
    static func visualBaselineEnvironmentKey(scale: CGFloat, appearance: String) -> String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let accent =
            (UserDefaults.standard.object(forKey: "AppleAccentColor") as? Int).map(String.init)
            ?? "default"
        let screen = NSScreen.main?.frame.size ?? .zero
        return "macos\(os.majorVersion).\(os.minorVersion)-\(Int(scale))x-\(appearance)"
            + "-screen\(Int(screen.width))x\(Int(screen.height))"
            + "-accent\(accent)-\(TimeZone.current.identifier)-\(Locale.current.identifier)"
    }

    func runVisualBaselineAutomation(demo: DemoWorkspace.Layout) -> Never {
        let env = ProcessInfo.processInfo.environment
        guard let output = env["PATHEM_VISUAL_BASELINE_OUT"] else {
            print("RESULT: FAIL PATHEM_VISUAL_BASELINE_OUT is required")
            exit(64)
        }
        let repeats = max(1, Int(env["PATHEM_VISUAL_BASELINE_REPEAT"] ?? "1") ?? 1)
        try? FileManager.default.createDirectory(
            atPath: output, withIntermediateDirectories: true)
        var failures = 0
        func fail(_ message: String) {
            failures += 1
            print("VISUALBASELINE: FAIL \(message)")
        }
        func settle(_ condition: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(8)
            repeat {
                view.layoutSubtreeIfNeeded()
                if condition() { return true }
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            } while Date() < deadline
            return condition()
        }
        func finish() -> Never {
            terminateTerminal()
            print("RESULT: \(failures == 0 ? "PASS" : "FAIL") visual baseline render")
            fflush(stdout)
            exit(failures == 0 ? 0 : 1)
        }
        guard
            settle({
                view.window != nil && leftTabs.activePane != nil && rightTabs.activePane != nil
            }),
            let window = view.window
        else {
            fail("no window or panes")
            finish()
        }
        // Fixed geometry and appearance, set here and never read from preferences.
        window.appearance = NSAppearance(named: .darkAqua)
        // The size must fit the smallest screen the baselines are recorded on (the VM's 1024x768,
        // menu bar included): a window larger than the screen is clamped by the window server at
        // an unpredictable moment, and controls past the screen edge then drew differently from
        // launch to launch (the new-tab and hidden-files buttons, 2026-11-30 determinism runs).
        window.setContentSize(NSSize(width: 960, height: 600))
        if let visible = window.screen?.visibleFrame {
            window.setFrameOrigin(NSPoint(x: visible.minX + 20, y: visible.minY + 20))
        }
        if !terminal.view.isHidden { toggleTerminal() }
        hideTorrentsDrawer()
        hideTorrentDetail()
        if previewPane.isVisible { togglePreviewPane() }
        setShelfVisible(false)
        sidebarWidthConstraint?.constant = 200
        vSplit.adjustSubviews()
        outerSplit.adjustSubviews()
        view.layoutSubtreeIfNeeded()
        outerSplit.setPosition(200, ofDividerAt: 0)
        setRightPaneFraction(0.5)
        view.layoutSubtreeIfNeeded()
        let key = Self.visualBaselineEnvironmentKey(
            scale: window.backingScaleFactor, appearance: "dark")
        print("VISUALBASELINE: KEY \(key)")
        print(
            "VISUALBASELINE: POINTER mouse=\(NSEvent.mouseLocation) window=\(window.frame) screen=\(window.screen?.frame ?? .zero) key=\(window.isKeyWindow)"
        )

        let photos = demo.root.appendingPathComponent("Photos", isDirectory: true)
        func freshPanes(leftMode: ViewFormat.ViewMode) -> Bool {
            folderFormats = FolderFormats(defaultFormat: prefs.defaultFormat)
            leftTabs.restoreTabs([photos.path], active: 0)
            rightTabs.restoreTabs([photos.path], active: 0)
            guard let left = leftTabs.activePane, let right = rightTabs.activePane else {
                return false
            }
            var delivered = true
            for pane in [left, right] {
                pane.setViewMode(.list)
                let generation = pane.debugListingCompletions
                pane.navigate(to: photos)
                delivered =
                    settle {
                        pane.debugListingCompletions > generation
                            && pane.debugHasEntry("Big Sur Coast.jpg")
                    } && delivered
            }
            if let ancestor = BreadcrumbBar.ancestors(of: left.currentURL).first(where: {
                $0.resolvingSymlinksInPath().path == demo.root.resolvingSymlinksInPath().path
            }) {
                BreadcrumbBar.demoRoot = ancestor
            }
            for (pane, mode) in [(left, leftMode), (right, ViewFormat.ViewMode.list)] {
                pane.debugClickViewSwitcher(mode)
                delivered =
                    settle {
                        window.displayIfNeeded()
                        return pane.viewMode == mode && pane.debugHasEntry("Big Sur Coast.jpg")
                            && pane.debugMatrixTagsReady()
                    } && delivered
            }
            applyPreferences()
            for pane in [left, right] {
                pane.debugMatrixRefreshBreadcrumb()
                // No selection: a selected row is drawn in the user's accent color.
                (pane.keyView as? NSTableView)?.deselectAll(nil)
            }
            outerSplit.setPosition(200, ofDividerAt: 0)
            // Planted defect (control): the divider 3 pt off. Every window baseline must go red.
            if LayoutMatrixGeometry.injection == "plant-pane-shift" {
                LayoutMatrixGeometry.traceInjection("plant-pane-shift", "divider moved 3 pt")
                setRightPaneFraction(0.5 + 3.0 / 760.0)
            } else {
                setRightPaneFraction(0.5)
            }
            return delivered
        }
        /// The layout is settled when two consecutive layouts give identical window frames for
        /// both panes and the divider; readiness of the content was already awaited above.
        func settledLayout() -> Bool {
            var previous: [NSRect] = []
            var unchanged = 0
            return settle {
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                let now = [
                    self.leftTabs.activePane?.containerView.frame ?? .zero,
                    self.rightTabs.activePane?.containerView.frame ?? .zero,
                    self.sidebar.containerView.frame,
                ]
                unchanged = now == previous ? unchanged + 1 : 0
                previous = now
                return unchanged >= 5
            }
        }

        /// Evidence for determinism diagnosis: exact window-space frames of the panes and of every
        /// image-only button, so a launch that renders differently can be told apart by geometry.
        func traceGeometry(_ surface: String) {
            guard env["PATHEM_VISUAL_BASELINE_TRACE"] != nil else { return }
            func win(_ v: NSView) -> NSRect { v.convert(v.bounds, to: nil) }
            var parts: [String] = []
            for (name, pane) in [("L", leftTabs.activePane), ("R", rightTabs.activePane)] {
                guard let pane else { continue }
                parts.append("\(name)pane=\(win(pane.containerView))")
                var stack: [NSView] = [pane.containerView]
                while let v = stack.popLast() {
                    stack.append(contentsOf: v.subviews)
                    if let b = v as? NSButton, b.image != nil, !b.isHidden {
                        parts.append(
                            "\(name)btn[\(b.image?.accessibilityDescription ?? "?")]=\(win(b)) tint=\(String(describing: b.contentTintColor))"
                        )
                    }
                }
            }
            print("VISUALBASELINE: GEOMETRY \(surface) " + parts.sorted().joined(separator: " | "))
        }

        /// Two image-only buttons in the right pane draw their glyph one of two ways, chosen per
        /// launch, in the VM (the new-tab "+" and the hidden-files eye; up to 67 of 255 levels, a
        /// 14 x 24 px glyph). Ruled out by evidence on 2026-11-30: window key state (identical in
        /// 10 launches), pointer position (constant, far away), window clamping to the screen,
        /// pane geometry (identical between differing launches), and a transient settle (a
        /// 50 ms re-render loop saw no change inside a launch while launches still differed).
        /// The cause is not proven (backdrop sampling behind the occluded window is the remaining
        /// suspect). As a last resort, per docs/VISUAL_BASELINES.md, exactly those two controls are
        /// masked, as the smallest rectangles around them. Nothing else is masked.
        func unstableButtonMasks() -> [NSRect] {
            guard let frameView = window.contentView?.superview else { return [] }
            var rects: [NSRect] = []
            // The tab bar (with the "+") is a sibling above the pane, inside the tab container.
            var stack: [NSView] = [rightTabs.containerView]
            let wanted = [
                L("tabs.newTab", "New Tab"), L("pane.showHidden", "Show Hidden Files"),
                L("pane.hideHidden", "Hide Hidden Files"),
            ]
            while let v = stack.popLast() {
                stack.append(contentsOf: v.subviews)
                guard let b = v as? NSButton, !b.isHidden,
                    let name = b.image?.accessibilityDescription, wanted.contains(name)
                else { continue }
                let r = b.convert(b.bounds, to: frameView).insetBy(dx: -2, dy: -2)
                let top = frameView.isFlipped ? r.minY : frameView.bounds.height - r.maxY
                rects.append(
                    NSRect(x: r.minX * 2, y: top * 2, width: r.width * 2, height: r.height * 2))
            }
            // Both controls must be found, exactly once each, or the masks are not trustworthy:
            // a renamed or removed button must fail the run, not silently unmask nothing.
            if rects.count != 2 {
                fail(
                    "expected exactly 2 unstable buttons (new tab, hidden files), found \(rects.count)"
                )
            }
            return rects.sorted { $0.minX < $1.minX }
        }

        func render(_ surface: String, mask: [NSRect] = [], draw: (String) -> Void) {
            print(
                "VISUALBASELINE: STATE \(surface) key=\(window.isKeyWindow) main=\(window.isMainWindow) appActive=\(NSApp.isActive) occluded=\(!window.occlusionState.contains(.visible)) firstResponder=\(String(describing: window.firstResponder.map { type(of: $0) }))"
            )
            for index in 0..<repeats {
                draw(output + "/\(surface).\(index).png")
            }
            for rect in mask {
                print(
                    "VISUALBASELINE: MASK \(surface) \(Int(rect.minX)) \(Int(rect.minY)) \(Int(rect.width)) \(Int(rect.height))"
                )
            }
            print("VISUALBASELINE: SURFACE \(surface) renders=\(repeats)")
            fflush(stdout)
        }
        func renderWindow(_ path: String) { debugRenderWindowAt2x(to: path) }

        // 1. List view, dark.
        if freshPanes(leftMode: .list), settledLayout() {
            traceGeometry("list-dark")
            render("list-dark", mask: unstableButtonMasks(), draw: renderWindow)
        } else {
            fail("list-dark not settled")
        }
        // 2. Icon view, dark (the clipped-name defect).
        if freshPanes(leftMode: .icon), settledLayout() {
            render("icon-dark", mask: unstableButtonMasks(), draw: renderWindow)
        } else {
            fail("icon-dark not settled")
        }
        // 3. Rename sheet, first frame, with the production suggestion accessory.
        _ = freshPanes(leftMode: .list)
        let dialog = RenameDialogController(
            name: "fixture.txt", url: demo.root.appendingPathComponent("fixture.txt"),
            dataless: false, offerSuggestions: true, generateAutomatically: false)
        dialog.alert.beginSheetModal(for: window) { _ in }
        dialog.alert.window.contentView?.layoutSubtreeIfNeeded()
        if let content = dialog.alert.window.contentView {
            render("rename-sheet") { path in
                let scale = 2
                let size = content.bounds.size
                guard
                    let rep = NSBitmapImageRep(
                        bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale,
                        pixelsHigh: Int(size.height) * scale, bitsPerSample: 8,
                        samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
                else { return }
                rep.size = size
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                window.effectiveAppearance.performAsCurrentDrawingAppearance {
                    NSColor.windowBackgroundColor.setFill()
                    NSRect(origin: .zero, size: size).fill()
                }
                NSGraphicsContext.restoreGraphicsState()
                content.cacheDisplay(in: content.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(
                    to: URL(fileURLWithPath: path))
            }
        } else {
            fail("rename sheet has no content view")
        }
        window.endSheet(dialog.alert.window)
        dialog.alert.window.orderOut(nil)
        dialog.cancel()

        // 4. List with the terminal drawer; the live shell is masked. Added so the
        //    terminal-collapse injection has a baseline to turn red.
        _ = freshPanes(leftMode: .list)
        toggleTerminal()
        view.layoutSubtreeIfNeeded()
        _ = settle { terminal.view.frame.height >= 40 }
        _ = settledLayout()
        var masks: [NSRect] = unstableButtonMasks()
        if let frameView = window.contentView?.superview, terminal.view.frame.height > 0 {
            let r = terminal.view.convert(terminal.view.bounds, to: frameView)
            let top = frameView.isFlipped ? r.minY : frameView.bounds.height - r.maxY
            masks.append(
                NSRect(x: r.minX * 2, y: top * 2, width: r.width * 2, height: r.height * 2))
        }
        render("terminal-list-dark", mask: masks, draw: renderWindow)
        // Put the drawer away, and re-split by hand: under the terminal-collapse injection the
        // toggle deliberately skips that, and the surfaces after this one must not inherit the
        // collapse.
        if !terminal.view.isHidden { toggleTerminal() }
        vSplit.adjustSubviews()
        view.layoutSubtreeIfNeeded()

        // Unit 2 surfaces. They come after the Unit 1 surfaces so those render exactly as when
        // they were approved. Every window surface carries the same two unstable-button masks.
        // 5. Tree view, dark, with empty space below the last row (the ghost-stripe defect).
        if freshPanes(leftMode: .tree), settledLayout() {
            render("tree-dark", mask: unstableButtonMasks(), draw: renderWindow)
        } else {
            fail("tree-dark not settled")
        }
        // 6. List view, light.
        window.appearance = NSAppearance(named: .aqua)
        if freshPanes(leftMode: .list), settledLayout() {
            render("list-light", draw: renderWindow)
        } else {
            fail("list-light not settled")
        }
        window.appearance = NSAppearance(named: .darkAqua)
        // 7. Compact sidebar, dark.
        toggleCompactSidebar()
        if freshPanes(leftMode: .list), settledLayout() {
            render("sidebar-compact-dark", draw: renderWindow)
        } else {
            fail("sidebar-compact-dark not settled")
        }
        toggleCompactSidebar()
        // 8. Settings, General pane, dark (its own window, rendered in process).
        let shift: CGFloat = LayoutMatrixGeometry.injection == "plant-settings-shift" ? 3 : 0
        if shift != 0 {
            LayoutMatrixGeometry.traceInjection("plant-settings-shift", "content 3 pt wider")
        }
        render("settings-general") { path in
            SettingsWindowController().debugRenderGeneral(to: path, widthShift: shift)
        }
        finish()
    }
}
#endif
