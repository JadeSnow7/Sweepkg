// This file is linked only by macOS/test-window.sh. Neither the desktop package nor
// the CLI ships event injection or an automated path through the confirmation sheet.
import AppKit
import ApplicationServices
import SwiftUI
import SweepPkgCore

@MainActor
enum WindowTest {
    private struct CheckFailed: Error, CustomStringConvertible {
        let description: String
        init(_ text: String) { description = text }
    }

    private static var entered = false
    private static let live = CommandLine.arguments.dropFirst().contains("--live")
    private static let render = CommandLine.arguments.dropFirst().contains("--render")
    private static let screenshots = CommandLine.arguments.dropFirst().contains("--capture")
    private static let buttons = CommandLine.arguments.dropFirst().contains("--buttons")
    private static let pointer = CommandLine.arguments.dropFirst().contains("--pointer")
    private static let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)

    static func start(model: WorkspaceModel) {
        guard !entered else { return }
        entered = true
        NSApp.appearance = NSAppearance(named: .aqua)
        Task {
            do {
                if live { try await liveRun(model) }
                else { try await run(model) }
                print("PASS SweepPkg native window")
                NSApp.terminate(nil)
            } catch {
                print(live ? "FAIL live window · " + ((error as? CheckFailed)?.description ?? "read error") : "FAIL \(error)")
                model.data?.source.example?.releaseGeneratedFiles()
                exit(1)
            }
        }
    }

    private static func check(_ condition: Bool, _ label: String) throws {
        guard condition else { throw CheckFailed(label) }
        print("PASS \(label)")
    }

    private static func settle(_ milliseconds: Int = 380) async throws {
        try await Task.sleep(for: .milliseconds(milliseconds))
    }

    private static func views(_ root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap { views($0) }
    }

    private static func table(_ root: NSView, rows: Int) throws -> NSTableView {
        let tables = views(root).compactMap { $0 as? NSTableView }.filter { $0.numberOfRows == rows }
        guard tables.count == 1, let control = tables.first else {
            throw CheckFailed("Expected one \(rows)-row table (found \(tables.count))")
        }
        return control
    }

    private static func select(_ table: NSTableView, row: Int) async throws {
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        try await settle()
    }

    private static func segment(_ root: NSView, _ index: Int) async throws {
        guard let picker = views(root).compactMap({ $0 as? NSSegmentedControl }).first(where: {
            $0.segmentCount == 3 && $0.selectedSegment >= 0
        }) else { throw CheckFailed("Missing view switcher") }
        picker.selectedSegment = index
        guard picker.sendAction(picker.action, to: picker.target) else { throw CheckFailed("Switcher action failed") }
        try await settle()
    }

    private static func inspector(_ root: NSView, shows text: String) throws {
        let panels = views(root).compactMap { $0 as? NSScrollView }.filter { abs($0.frame.width - 264) < 1 }
        guard let panel = panels.first, !panel.isHiddenOrHasHiddenAncestor else {
            throw CheckFailed("Inspector is missing")
        }
        let values = (panel.accessibilityChildren() ?? []).compactMap {
            ($0 as? NSAccessibilityProtocol)?.accessibilityValue() as? String
        }
        try check(values.contains(text), "inspector shows \(text)")
    }

    private static var desktopAvailable: Bool {
        let state = CGSessionCopyCurrentDictionary() as? [String: Any]
        return state != nil && state?["CGSSessionScreenIsLocked"] as? Bool != true && CGDisplayIsAsleep(CGMainDisplayID()) == 0
    }

    /// Queue only local events in the fixture's own key window. This never moves the
    /// system cursor or sends clicks to another process. Points use the top-left origin.
    private static func click(_ window: NSWindow, at point: CGPoint, count: Int = 1) async throws {
        let location = NSPoint(x: point.x, y: window.frame.height - point.y)
        for number in 1...count {
            guard pointer, desktopAvailable, NSApp.isActive, window.isKeyWindow,
                  window.isVisible, window.contentView?.superview?.hitTest(location) != nil,
                  NSApp.windows.contains(where: { $0 === window }) else {
                throw CheckFailed("The sample window needs to be frontmost for the pointer check.")
            }
            let time = ProcessInfo.processInfo.systemUptime
            for down in [true, false] {
                guard let event = NSEvent.mouseEvent(
                    with: down ? .leftMouseDown : .leftMouseUp, location: location, modifierFlags: [],
                    timestamp: time + (down ? 0 : 0.025), windowNumber: window.windowNumber, context: nil,
                    eventNumber: number * 2 + (down ? 0 : 1), clickCount: number, pressure: down ? 1 : 0
                ) else { throw CheckFailed("Could not construct a local mouse event") }
                NSApp.postEvent(event, atStart: false)
            }
            try await settle(90)
        }
        try await settle(620)
    }

    /// Ask AppKit to materialize this test process's own SwiftUI accessibility
    /// tree. No prompt, system-wide element, other application or cursor is used.
    private static func prepareButtons() async throws {
        guard AXIsProcessTrusted() else {
            throw CheckFailed("Button checks require existing accessibility access. No access was requested.")
        }
        let ready = await Task.detached {
            let app = AXUIElementCreateApplication(getpid())
            AXUIElementSetMessagingTimeout(app, 2)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows) == .success
        }.value
        guard ready else { throw CheckFailed("Could not initialize test window accessibility") }
        try await settle()
    }

    private static func controls(_ key: String, in window: NSWindow) throws -> [AnyObject] {
        guard buttons, window.isVisible, NSApp.windows.contains(where: { $0 === window }),
              let root = window.contentView else { throw CheckFailed("Missing local test window") }
        var seen = Set<ObjectIdentifier>()
        var matches: [AnyObject] = []
        func find(_ element: AnyObject) {
            guard seen.insert(ObjectIdentifier(element)).inserted else { return }
            if element.accessibilityIdentifier?() == key || element.accessibilityLabel?() == key {
                matches.append(element)
            }
            for child in element.accessibilityChildren?() ?? [] { find(child as AnyObject) }
        }
        for view in views(root) { find(view) }
        if key == "reload-current" {
            for item in window.toolbar?.items ?? [] {
                if let itemView = item.view { for view in views(itemView) { find(view) } }
            }
        }
        return matches
    }

    private static func press(_ key: String, in window: NSWindow) async throws {
        let label = live && key.hasPrefix("star-") ? "public star" : key
        let matches = try controls(key, in: window).filter {
            guard let role = $0.accessibilityRole?() else { return false }
            return role == .button || role == .checkBox || role.rawValue == "AXLink"
        }
        guard matches.count == 1, let control = matches.first,
              control.accessibilityPerformPress?() == true else {
            throw CheckFailed("Could not press \(label) in the test window (\(matches.count) matches)")
        }
        print("PASS native button " + label)
        try await settle(450)
    }

    private static func requireComparison(in sheet: NSWindow, totals: String) async throws {
        for _ in 0..<30 {
            if try controls("comparison-summary", in: sheet).contains(where: {
                let text = (($0 as? NSAccessibilityProtocol)?.accessibilityValue() as? String) ?? $0.accessibilityLabel?()
                return text == totals
            }) {
                try check(true, "live comparison shows the observed counts")
                return
            }
            try await settle(100)
        }
        throw CheckFailed("Comparison panel did not display the expected summary")
    }

    private static func capture(_ window: NSWindow, _ name: String, _ model: WorkspaceModel, _ files: SampleFiles) async throws {
        guard model.data?.source.example === files else { throw CheckFailed("Fixture changed before capture") }
        try await saveWindow(window, name)
    }

    private static func saveWindow(_ window: NSWindow, _ name: String) async throws {
        guard screenshots || render else { return }
        try await settle(350)
        guard window.isVisible, window.windowNumber > 0, NSApp.windows.contains(where: { $0 === window }),
              let view = window.contentView, live == name.hasPrefix("live-") else { throw CheckFailed("Missing owned window") }
        let target = output.appending(path: name + ".png")
        if render {
            // Draw AppKit's live content into a fresh window-sized context. When
            // occluded, macOS skips scroll documents in the containing view's pass.
            let frame = window.sheetParent == nil ? view.superview ?? view : view
            frame.layoutSubtreeIfNeeded()
            frame.displayIfNeeded()
            let bounds = frame.bounds
            guard let bitmap = frame.bitmapImageRepForCachingDisplay(in: bounds),
                  let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw CheckFailed("Window drawing unavailable") }
            let origin = frame.convert(bounds, to: nil).origin
            func draw(_ item: NSView, _ area: NSRect) throws {
                guard !area.isEmpty else { return }
                guard let layer = item.bitmapImageRepForCachingDisplay(in: area) else { throw CheckFailed("No visible view") }
                item.cacheDisplay(in: area, to: layer)
                let position = item.convert(area, to: nil).offsetBy(dx: -origin.x, dy: -origin.y)
                guard let image = layer.cgImage else { throw CheckFailed("Missing AppKit window image") }
                context.cgContext.draw(image, in: position)
            }
            do {
                NSGraphicsContext.saveGraphicsState()
                defer { NSGraphicsContext.restoreGraphicsState() }
                NSGraphicsContext.current = context
                context.cgContext.setFillColor(NSColor.windowBackgroundColor.withAlphaComponent(1).cgColor)
                context.cgContext.fill(bounds)
                try draw(frame, bounds)
                for scroll in views(frame).compactMap({ $0 as? NSScrollView }) where !scroll.isHiddenOrHasHiddenAncestor {
                    guard let doc = scroll.documentView else { continue }
                    doc.prepareContent(in: doc.visibleRect)
                    doc.displayIfNeeded()
                    try draw(doc, doc.visibleRect)
                }
            }
            context.flushGraphics()
            guard let data = bitmap.representation(using: .png, properties: [:]) else { throw CheckFailed("No window PNG") }
            try data.write(to: target, options: .withoutOverwriting)
            try check(bitmap.pixelsWide > 0 && bitmap.pixelsHigh > 0, "native view \(name)")
            return
        }
        guard desktopAvailable, CGPreflightScreenCaptureAccess() else {
            throw CheckFailed("Screen capture unavailable. No authorization was requested.")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", "-o", "-l", String(window.windowNumber), target.path]
        try process.run()
        process.waitUntilExit()
        try check(process.terminationStatus == 0 && FileManager.default.fileExists(atPath: target.path), "window \(name)")
    }

    private static func sheet(_ window: NSWindow) throws -> NSWindow {
        guard let sheet = window.attachedSheet, sheet.isVisible else { throw CheckFailed("Missing native sheet") }
        return sheet
    }

    // The exact same window, restricted to this package's own macOS directory.
    // No user-selected folders, PATH scans, clipboard, remote services or mutations.
    private static func liveRun(_ model: WorkspaceModel) async throws {
        guard Bundle.main.bundleIdentifier == "com.jadesnow7.sweeppkg.windowcheck",
              !pointer else { throw CheckFailed("Invalid live check mode") }
        await model.waitForRequest()
        try await settle(650)
        let expected = output.deletingLastPathComponent().deletingLastPathComponent().appending(path: "macOS")
        guard let data = model.data, let graph = model.graph, let space = model.space, !model.isExample,
              data.source.folder?.path == expected.path, data.source.options.metadataOnly, !data.source.options.includeSizes,
              data.source.providers == LocalPackageInventory.providers,
              let window = NSApp.windows.first(where: { $0.frame.width > 900 && $0.isVisible }),
              let root = window.contentView else { throw CheckFailed("Missing read-only scope or window") }
        let permitted = Set(["Resources", "Sources", "Tests", "Package.resolved", "Package.swift", ".gitignore", "build-app.sh", "test-window.sh"])
        // Approval to display the public project does not extend to other nested
        // projects, worktrees, resource groups, arbitrary errors or names hidden by folding.
        let inventory = space.inventory.report.document
        guard data.folderFailure == nil, data.packageFailure == nil, model.message == nil,
              space.root.path == expected.path, inventory.scanRoot == expected.path,
              inventory.projects?.allSatisfy({ project in
                  project.root == expected.path && [project.workspaceRoot, project.worktreeRoot, project.repositoryRoot]
                      .compactMap { $0 }.allSatisfy { $0 == expected.path }
              }) == true,
              space.inventory.rows.allSatisfy({ row in
                  row.source == expected.path && [row.projectRoot, row.worktreeRoot].compactMap { $0 }.allSatisfy { $0 == expected.path }
              }),
              let entries = space.root.children, entries.allSatisfy({ $0.isCollapsedOther == true || permitted.contains($0.name) }),
              let sources = entries.first(where: { $0.name == "Sources" }),
              sources.children?.allSatisfy({ $0.name == "SweepPkgMac" || $0.isCollapsedOther == true }) == true else {
            throw CheckFailed("Unexpected contents in the project. No live captures.")
        }
        window.setContentSize(NSSize(width: 1_220, height: 750))
        if buttons { try await prepareButtons() }
        try await settle()
        let sidebar = try table(root, rows: 3)
        try check(model.page == .overview && !graph.report.executionAllowed, "live scope and read-only launch")
        try await saveWindow(window, "live-01-overview")

        try await select(sidebar, row: 1)
        model.selectDisk(sources.id)
        try await settle()
        try check(model.page == .space && model.diskID == sources.id, "live disk selection")
        try await saveWindow(window, "live-02-space")
        if buttons { try await press("查看内容", in: window) }
        else { model.browse(sources.id); try await settle() }
        try check(model.folderID == sources.id, "live drill-down")
        try await saveWindow(window, "live-03-folder")
        if buttons { try await press("macOS", in: window) }
        else { model.returnTo(space.root.id); try await settle() }
        try check(model.folderID == space.root.id && model.diskID == sources.id, "live breadcrumb")
        try await segment(root, 1)
        try check(model.spaceMode == .list, "live list")
        try await segment(root, 2)
        try check(model.spaceMode == .projects, "live project groups")
        try await saveWindow(window, "live-04-projects")
        try await segment(root, 0)
        model.selectDisk(sources.id)
        try await settle()
        if buttons {
            try await press("toggle-estimate", in: window)
            try await press("toggle-protect", in: window)
            try await press("joint-estimate", in: window)
        } else {
            model.toggleEstimate(sources.id)
            model.toggleProtection(sources.id)
            model.estimate()
        }
        await model.waitForRequest()
        try await settle()
        try check(model.estimateResult?.targets.map(\.path) == [sources.path]
                  && model.estimateResult?.report.executionAllowed == false, "live estimate is not execution")
        try await saveWindow(sheet(window), "live-05-estimate")
        if buttons { try await press("完成", in: sheet(window)) }
        else { model.panel = nil; try await settle() }
        if buttons { try await press("preview", in: window) }
        else { model.preview() }
        await model.waitForRequest()
        try await settle()
        guard case .preview(let plan) = model.review else { throw CheckFailed("No live preview") }
        try check(plan.report.document.scope.protect == [sources.path] && !data.eligible(for: plan)
                  && plan.report.gaps.contains { $0.code == "activity_not_queried" }, "live preview remains read-only and scoped")
        guard plan.report.document.scope.roots == [expected.path], plan.report.gaps.allSatisfy({ $0.code == "activity_not_queried" }),
              plan.choices.allSatisfy({ choice in
                  (choice.excluded + choice.proposed).allSatisfy { $0.path == expected.path || $0.path == sources.path }
              }) else { throw CheckFailed("Unexpected preview scope or diagnostics. No preview capture.") }
        try await saveWindow(sheet(window), "live-06-preview")
        if buttons { try await press("关闭", in: sheet(window)) }
        else { model.closeReview(); try await settle() }
        try check(model.review == nil && model.panel == nil, "live preview dismissed")
        model.message = nil

        // Limit the visible selection to a known public dependency closure. Never
        // render an unfiltered list or write raw report data to the evidence directory.
        let allowed = Set(["wget", "gettext", "libidn2", "libpsl", "libunistring", "openssl", "ca-certificates",
                           "llvm", "xz", "z3", "zstd", "libpng", "freetype", "zlib", "libiconv"])
        func isPublic(_ name: String) -> Bool {
            let parts = name.split(separator: "@")
            return parts.count <= 2 && parts.first.map { allowed.contains(String($0)) } == true
                && !name.hasPrefix("@") && !name.hasSuffix("@") && !name.contains("@@")
                && parts.dropFirst().allSatisfy { $0.allSatisfy { $0.isNumber || $0 == "." } }
        }
        let publicRoots = ["wget", "llvm", "freetype"]
        let candidate = publicRoots.lazy.compactMap { name in
            graph.report.document.nodes.first { node in
                guard node.provider == "homebrew_formula", node.name == name,
                      let detail = graph.neighborhood(of: node.id), !detail.dependencies.isEmpty,
                      detail.duplicates.isEmpty, detail.providedClusters.isEmpty,
                      detail.unresolved.allSatisfy(isPublic) else { return false }
                return (graph.transitiveDependencies(of: node.id) + detail.dependents + [node]).allSatisfy {
                    isPublic($0.name) && $0.version.allSatisfy { $0.isNumber || "._-".contains($0) }
                    && $0.provider == "homebrew_formula" && $0.environmentLabel == "/opt/homebrew"
                    && $0.installPath == "/opt/homebrew/Cellar/" + $0.name + "/" + $0.version
                }
            }
        }.first
        guard let candidate else { throw CheckFailed("No approved public example installed. Package captures skipped.") }
        model.packageFilter.nameOnly = true
        model.query = candidate.name
        model.selectPackage(candidate.id)
        try await select(sidebar, row: 2)
        try check(model.page == .packages && model.packageMode == .list, "live sidebar selects packages")
        if buttons { try await press("focus-dependencies", in: window) }
        else { model.focusDependencies(); try await settle() }
        guard model.filtered.count > 1, model.filtered.allSatisfy({ isPublic($0.name) }),
              model.packageFilter.dependencyRoot == candidate.id else { throw CheckFailed("Public subgraph not isolated") }
        let packages = try table(root, rows: model.filtered.count)
        let rows = model.filtered.sorted { a, b in
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
        guard let index = rows.firstIndex(where: { $0.id == candidate.id }) else { throw CheckFailed("Missing selection") }
        try await select(packages, row: index)
        try check(model.selection?.node.id == candidate.id, "live package row")
        try await saveWindow(window, "live-07-packages")
        try await segment(root, 1)
        try check(model.packageMode == .dependencies && model.packageID == candidate.id, "live dependencies preserve ID")
        try await saveWindow(window, "live-08-dependencies")
        try await segment(root, 2)
        try check(model.packageMode == .galaxy && model.packageID == candidate.id, "live galaxy preserves ID")
        try await saveWindow(window, "live-09-galaxy")
        if buttons, let child = model.selection?.dependencies.first {
            try await press("star-" + child.id, in: window)
            try check(model.packageID == child.id, "live star selects same instance in inspector")
            try await press("star-" + candidate.id, in: window)
        }
        model.pinBaseline()
        model.reload()
        model.cancel()
        try check(model.busy == nil && model.packageID == candidate.id && model.baseline != nil, "live refresh cancellation")
        if buttons { try await press("reload-current", in: window) }
        else { model.reload() }
        await model.waitForRequest()
        try await settle()
        try check(model.packageID == candidate.id && model.packageFilter.dependencyRoot == candidate.id
                  && model.data?.source.folder?.path == expected.path && model.message == nil, "live refresh keeps scope, filter and ID")
        model.panel = .comparison
        try await settle()
        if buttons {
            try await press("compare-records", in: sheet(window))
            try await settle()
            // Nothing but counts and timestamps is captured for a stable pair.
            if let before = model.baseline, let after = model.graph?.observation?.snapshot {
                let diff = SnapshotDiffer.compare(before: before, after: after, beforeFile: "a", afterFile: "b")
                let counts = diff.summary
                try await requireComparison(in: sheet(window), totals: "新增 \(counts.added)   移除 \(counts.removed)   版本变化 \(counts.changed)   不可比较 \(counts.incomparable)")
                if diff.changes.isEmpty && diff.incomparable.isEmpty && diff.dependencyChanges == nil {
                    try await saveWindow(sheet(window), "live-10-compare")
                }
            } else { throw CheckFailed("Missing comparison inputs") }
            try await press("完成", in: sheet(window))
            let beforeSwitch = model.space?.disk.report.document.generatedAt
            for expectedIDs in [["homebrew_formula"], LocalPackageInventory.providers] {
                model.panel = .providers
                try await settle()
                let picker = try sheet(window)
                try await press("source-homebrew_cask", in: picker)
                try await press("source-npm", in: picker)
                try await press("读取所选来源", in: picker)
                await model.waitForRequest()
                try check(Set(model.data?.source.providers ?? []) == Set(expectedIDs)
                          && model.data?.source.options.metadataOnly == true && model.graph?.sizesRequested == false
                          && model.packageID == candidate.id && model.space?.disk.report.document.generatedAt == beforeSwitch,
                          "live native source switch preserves disk reading and instance selection")
            }
        } else { model.panel = nil }
        try check(!model.isExample && model.panel == nil && model.review == nil, "live comparison dismissed with no execution path")
    }

    private static func run(_ model: WorkspaceModel) async throws {
        guard Bundle.main.bundleIdentifier == "com.jadesnow7.sweeppkg.windowcheck" else {
            throw CheckFailed("Only the dedicated test bundle can run this check")
        }
        await model.waitForRequest()
        try await settle(650)
        guard let files = model.data?.source.example, let space = model.space,
              let window = NSApp.windows.first(where: { $0.frame.width > 900 && $0.isVisible }),
              let root = window.contentView else { throw CheckFailed("Missing example or application window") }
        window.setContentSize(NSSize(width: 1_220, height: 750))
        if buttons { try await prepareButtons() }
        if screenshots || pointer {
            guard desktopAvailable, !screenshots || CGPreflightScreenCaptureAccess() else {
                throw CheckFailed("Desktop or capture unavailable. No authorization was requested.")
            }
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        }
        try await settle()
        print("SweepPkg window \(window.windowNumber) · \(Int(window.frame.width)) × \(Int(window.frame.height))")
        try inspector(root, shows: "示例/Orchid")
        try await capture(window, "01-overview", model, files)
        try check(space.isComplete && model.graph?.report.coverage == .partial
                  && model.data?.gaps.contains(where: { $0.code == "package_size_unavailable" }) == true,
                  "partial size evidence is scoped to packages")
        if buttons { try await press("查看读取提示", in: window) }
        else { model.panel = .coverage }
        try await settle(520)
        _ = try sheet(window)
        try await capture(sheet(window), "01b-coverage", model, files)
        if buttons { try await press("完成", in: sheet(window)) }
        else { model.panel = nil }
        try await settle(550)
        model.panel = .providers
        try await settle(520)
        _ = try sheet(window)
        try await capture(sheet(window), "01c-providers", model, files)
        if buttons { try await press("取消", in: sheet(window)) }
        else { model.panel = nil }
        try await settle(550)
        try check(model.data?.source.example === files && model.data?.source.providers == []
                  && window.attachedSheet == nil, "dismissing providers keeps the fixture and no host scope")

        let sidebar = try table(root, rows: 3)
        try await select(sidebar, row: 1)
        try check(model.page == .space && model.spaceMode == .map, "sidebar → space")
        try inspector(root, shows: "示例/Orchid/.build")
        try await capture(window, "02-space", model, files)
        guard let build = space.root.children?.first(where: { $0.name == ".build" }),
              let resources = space.root.children?.first(where: { $0.name == "Resources" }) else {
            throw CheckFailed("Missing synthetic tree nodes")
        }
        if pointer {
            // Both points are well inside their tiles in the fixed 1220 × 750 sample.
            try await click(window, at: CGPoint(x: 350, y: 518))
            try check(model.folderID == space.root.id && model.diskItem?.node.name == ".pytest_cache",
                      "single click selects without navigation")
            try await click(window, at: CGPoint(x: 350, y: 270), count: 2)
            try check(model.folderID == build.id, "native double click enters the folder")
        } else if buttons {
            try await press("查看内容", in: window)
        } else {
            model.browse(build.id)
            try await settle()
        }
        try check(model.folder?.id == build.id && model.folder?.children.count == 3, "drill into .build")
        try await capture(window, "03-folder", model, files)
        if pointer {
            let strip = views(root).compactMap { $0 as? NSScrollView }.first {
                (20...28).contains($0.frame.height) && $0.frame.width > 250
            }
            guard let strip else { throw CheckFailed("No breadcrumb strip") }
            let rect = strip.convert(strip.bounds, to: nil)
            try await click(window, at: CGPoint(x: rect.minX + 20, y: window.frame.height - rect.midY))
            try check(model.folderID == space.root.id, "native breadcrumb click returns to Orchid")
        } else if buttons {
            try await press("Orchid", in: window)
        } else {
            model.returnTo(space.root.id)
            try await settle()
        }
        try check(model.diskID == build.id && model.folderID == space.root.id, "breadcrumb restores child selection")
        try await segment(root, 1)
        try check(model.spaceMode == .list, "native disk list switch")
        let entries = try table(root, rows: space.root.children?.count ?? 0)
        guard let row = space.root.children?.firstIndex(where: { $0.id == resources.id }) else {
            throw CheckFailed("No protected row")
        }
        try await select(entries, row: row)
        try check(model.diskID == resources.id && model.diskItem?.node.safety == .protected, "protected item selection")
        try inspector(root, shows: "示例/Orchid/Resources")
        try await capture(window, "04-protected", model, files)
        try await segment(root, 2)
        try check(model.spaceMode == .projects, "native project grouping")
        try await capture(window, "05-projects", model, files)
        try await segment(root, 0)
        try files.checkPayload()

        try await select(sidebar, row: 2)
        try check(model.page == .packages && model.packageMode == .list, "sidebar → packages")
        try inspector(root, shows: "npm · Web")
        try await capture(window, "06-packages", model, files)
        let packages = try table(root, rows: 20)
        let unknown = try await selectUnknown(model, table: packages)
        try check(unknown.ownBytes == nil, "unknown package occupancy")
        try inspector(root, shows: "未知")
        try await capture(window, "07-unknown", model, files)
        model.query = "vite"
        try await settle()
        try await select(table(root, rows: 2), row: 0)
        try check(model.packageID == "sample:studio:vite", "duplicate instance via table")
        try await segment(root, 1)
        try check(model.packageMode == .dependencies && model.query == "vite"
                  && model.packageID == "sample:studio:vite", "same instance and query in dependencies")
        try inspector(root, shows: "npm · Studio")
        try await capture(window, "08-dependencies", model, files)
        try await segment(root, 2)
        try check(model.packageMode == .galaxy && model.packageID == "sample:studio:vite", "same instance in galaxy")
        if buttons {
            try await press("清空搜索", in: window)
            try check(model.query.isEmpty && model.packageID == "sample:studio:vite", "clear search keeps the instance")
        } else {
            model.query = ""
            try await settle()
        }
        try await capture(window, "09-galaxy", model, files)
        if buttons {
            try await press("star-sample:brew:node", in: window)
            try check(model.packageID == "sample:brew:node", "native star selects the runtime")
        } else {
            model.selectPackage("sample:brew:node")
            try await settle()
        }
        try check(model.selection?.providedClusters.count == 2, "runtime provides two environments")
        try inspector(root, shows: "Homebrew · 默认环境")
        try await capture(window, "10-runtime", model, files)
        try files.checkPayload()

        try await select(sidebar, row: 1)
        if buttons { try await press("preview", in: window) }
        else { model.preview() }
        await model.waitForRequest()
        try await settle(550)
        guard case .preview(let plan) = model.review, model.data?.eligible(for: plan) == true else {
            if case .preview(let plan) = model.review {
                print("coverage", plan.report.coverage, "gaps", plan.report.gaps.map(\.code))
            }
            throw CheckFailed("Missing eligible preview")
        }
        _ = try sheet(window)
        print("Sample plan · goal \(plan.choices[0].plan.goalBytes) bytes · estimate \(plan.choices[0].estimatedBytes ?? -1) bytes")
        try await capture(sheet(window), "11-preview", model, files)
        if buttons { try await press("review-example", in: sheet(window)) }
        else { model.requestConfirmation() }
        try await settle()
        guard case .confirmation = model.review else { throw CheckFailed("Review button did not open confirmation") }
        try await capture(sheet(window), "12-confirm", model, files)
        if buttons { try await press("取消", in: sheet(window)) }
        else { model.closeReview() }
        try await settle(550)
        try files.checkPayload()
        try check(model.panel == nil && window.attachedSheet == nil, "cancel leaves file intact")
        try await capture(window, "13-cancel", model, files)

        // This compiled-in test action has no target argument. Only this session's
        // generated test-index.bin can satisfy the model's separate confirmation.
        if buttons { try await press("preview", in: window) }
        else { model.preview() }
        await model.waitForRequest()
        try await settle(550)
        if buttons { try await press("review-example", in: sheet(window)) }
        else { model.requestConfirmation() }
        guard case .confirmation = model.review, model.data?.source.example === files else {
            throw CheckFailed("Expected new confirmation for the original fixture")
        }
        try await settle()
        if buttons { try await press("confirm-example", in: sheet(window)) }
        else { model.confirmExample() }
        await model.waitForRequest()
        try await settle()
        guard case .executed = model.review else { throw CheckFailed("No sample receipt") }
        try check(!FileManager.default.fileExists(atPath: files.file.path), "single generated payload removed")
        try await capture(sheet(window), "14-executed", model, files)
        if buttons { try await press("measure", in: sheet(window)) }
        else { model.measure() }
        await model.waitForRequest()
        try await settle()
        guard case .measured(_, let result) = model.review else { throw CheckFailed("No independent measurement") }
        try check(result.integrity.passed && result.integrity.checkedProtectedFileCount == 1, "protected source intact")
        try check(result.footprintReducedBytes > 0 && result.volumeDeltas.first?.availableDeltaBytes == nil,
                  "positive measured file reduction and unknown volume delta")
        print("Sample verification · file reduction \(result.footprintReducedBytes) bytes · volume unknown")
        try await capture(sheet(window), "15-measured", model, files)
        // The wire timestamp uses whole seconds. A failed or ignored second
        // request leaves the previous .measured in place, so require fresh evidence.
        try await settle(1_050)
        if buttons { try await press("measure", in: sheet(window)) }
        else {
            model.measure()
            try check(model.busy != nil, "second measurement started")
        }
        await model.waitForRequest()
        try await settle()
        guard case .measured(_, let repeated) = model.review else { throw CheckFailed("No repeat verification") }
        let original = result.report.document
        let next = repeated.report.document
        try check(model.busy == nil && model.message == nil && next.beforeAt == original.beforeAt
                  && next.afterAt != original.afterAt && next.footprintBeforeBytes == original.footprintBeforeBytes
                  && repeated.footprintReducedBytes == result.footprintReducedBytes && repeated.integrity.passed,
                  "fresh measurement keeps the same baseline")
        print("Sample verification · baseline \(next.beforeAt) · observations \(original.afterAt), \(next.afterAt)")
        if buttons {
            try await press("完成", in: sheet(window))
            try check(model.panel == nil && model.review == nil && window.attachedSheet == nil,
                      "preview, review, cancel, confirm, measure and finish buttons")
        } else {
            model.closeReview()
            try await settle()
        }
        model.reload()
        model.cancel()
        try await settle()
        try check(model.busy == nil && model.message?.contains("已取消") == true, "read cancellation")
        model.message = nil
        window.setContentSize(NSSize(width: 1_040, height: 650))
        NSApp.appearance = NSAppearance(named: .darkAqua)
        try await settle()
        try inspector(root, shows: "示例/Orchid/Resources")
        try await capture(window, "16-compact-dark", model, files)
        try await longBreadcrumbs(model, files, root: root, window: window)
    }

    private static func longBreadcrumbs(_ model: WorkspaceModel, _ files: SampleFiles,
                                        root: NSView, window: NSWindow) async throws {
        let names = ["Orchid-example-with-a-long-workspace-name",
                     "Development-assets-for-the-document-editor",
                     "Presentation-components-for-the-current-document"]
        var directories: [URL] = []
        var directory = files.project
        defer { for url in directories.reversed() { _ = rmdir(url.path) } }
        for name in names {
            directory = directory.appending(path: name)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            directories.append(directory)
        }
        let item = directory.appending(path: "leaf.bin")
        try Data(repeating: 31, count: 262_144).write(to: item, options: .withoutOverwriting)
        defer { _ = unlink(item.path) }
        model.reload()
        await model.waitForRequest()
        try await settle()
        for name in names {
            guard let next = model.folder?.children.first(where: { $0.name == name }) else {
                throw CheckFailed("Missing breadcrumb \(name)")
            }
            model.browse(next.id)
            try await settle()
        }
        let strips = views(root).compactMap { $0 as? NSScrollView }.filter {
            $0.frame.height < 50 && $0.frame.width > 140 && ($0.documentView?.frame.width ?? 0) > $0.frame.width + 24
        }
        guard let strip = strips.first, let document = strip.documentView else {
            throw CheckFailed("Long path did not overflow the compact window")
        }
        let remaining = document.frame.width - strip.documentVisibleRect.maxX
        try check(remaining < 4, "current breadcrumb visible in narrow window (remaining \(Int(remaining)) pt)")
        try await capture(window, "17-breadcrumbs", model, files)
    }

    private static func selectUnknown(_ model: WorkspaceModel, table: NSTableView) async throws -> GraphNode {
        guard let matches = model.graph?.report.document.nodes.sorted(by: { a, b in
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }), let index = matches.firstIndex(where: { $0.id == "sample:cask:orchid" }) else {
            throw CheckFailed("Missing unknown-size fixture")
        }
        try await select(table, row: index)
        guard let node = model.selection?.node, node.id == "sample:cask:orchid" else {
            throw CheckFailed("Native package selection did not reach the inspector")
        }
        return node
    }
}
