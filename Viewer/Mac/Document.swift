//
//  Document.swift
//  Viewer
//
//  Created by Nick Lockwood on 09/09/2018.
//  Copyright © 2018 Nick Lockwood. All rights reserved.
//

import Cocoa
import Euclid
import SceneKit
import ShapeScript

final class Document: NSDocument, @preconcurrency DocumentProtocol, @unchecked Sendable {
    static var backgroundColor: NSColor {
        let resolveColor = {
            var color: NSColor = .underPageBackgroundColor
            NSApp.effectiveAppearance.performAsCurrentDrawingAppearance {
                color = color.usingColorSpace(.deviceRGB) ?? color
            }
            return color
        }
        guard !Thread.isMainThread else {
            return resolveColor()
        }
        return DispatchQueue.main.sync(execute: resolveColor)
    }

    var documentFileURL: URL? {
        fileURL
    }

    let cache = GeometryCache()
    var refreshCacheOnReload = false
    private(set) var fileMonitor: FileMonitor?

    var viewController: DocumentViewController? {
        let viewController = windowControllers.compactMap {
            $0.window?.contentViewController as? DocumentViewController
        }.first
        viewController?.document = self
        return viewController
    }

    var scene: Scene? {
        didSet {
            updateCameras()
            updateViews()
        }
    }

    var loadingProgress: LoadingProgress? {
        didSet { updateViews() }
    }

    var exportProgress: LoadingProgress?

    private var observer: Any?

    var sourceString: String = "" {
        didSet { didUpdateSource() }
    }

    var errorMessage: NSAttributedString?
    var error: ProgramError? {
        didSet { errorMessage = error?.message(with: sourceString) }
    }

    let warningQueue = WarningQueue()

    override var fileURL: URL? {
        didSet {
            MainActor.assumeIsolated {
                if let fileURL, let fileMonitor {
                    fileMonitor.move(to: fileURL)
                } else {
                    fileMonitor = FileMonitor(fileURL) { [weak self] change in
                        switch change {
                        case let .source(url):
                            try self?.read(from: url, ofType: url.pathExtension)
                        case .linkedResource:
                            self?.didUpdateSource()
                        }
                    }
                }
            }
        }
    }

    override func makeWindowControllers() {
        dismissOpenSavePanel()

        if fileURL == nil {
            showNewDocumentPanel()
            return
        }

        let viewController = DocumentViewController()
        viewController.document = self
        let window = NSWindow(
            contentRect: NSRect(x: 172, y: 381, width: 640, height: 480),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Viewer"
        window.minSize = NSSize(width: 200, height: 150)
        window.contentViewController = viewController
        let windowController = NSWindowController(window: window)
        windowController.shouldCascadeWindows = true
        addWindowController(windowController)
        guard let newWindow = windowController.window else {
            return
        }
        newWindow.delegate = viewController
        if let currentWindow = NSDocumentController.shared.currentDocument?
            .windowControllers.first?.window, currentWindow.tabbedWindows != nil
        {
            currentWindow.addTabbedWindow(newWindow, ordered: .above)
        }
        updateViews()

        // Observe settings changes.
        observer = NotificationCenter.default.addObserver(
            forName: .settingsUpdated,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.rerender()
                self?.updateViews()
            }
        }
    }

    override func close() {
        warningQueue.reset()
        super.close()
        observer.map(NotificationCenter.default.removeObserver)
        loadingProgress?.cancel()
        exportProgress?.cancel()
        fileMonitor = nil
    }

    override func read(from url: URL, ofType _: String) throws {
        try load(Data(contentsOf: url), fileURL: url)
    }

    override func presentedItemDidMove(to newURL: URL) {
        super.presentedItemDidMove(to: newURL)
        Task { @MainActor [weak self] in
            self?.refreshAfterDocumentURLChange()
            self?.didUpdateSource()
        }
    }

    @objc private func didSelectEditor(_ sender: NSPopUpButton) {
        handleEditorPopupAction(for: sender, in: windowForSheet)
    }

    var editorDocumentURL: URL? {
        guard let fileURL, !FileManager.default.fileExists(atPath: fileURL.path) else {
            return fileURL
        }
        // AppKit can still report the old path while handling a move notification.
        return fileMonitor?.resolveBookmarkedURL() ?? fileURL
    }

    private func openFileInEditor(_ sourceURL: URL?) {
        let sourceURL = sourceURL == fileURL ? nil : sourceURL
        guard let fileURL = sourceURL ?? editorDocumentURL else {
            return
        }
        guard settings.userDidChooseEditor, let editor = settings.selectedEditor else {
            let popup = NSPopUpButton(title: "", target: self, action: #selector(didSelectEditor))
            configureEditorPopup(popup)
            popup.sizeToFit()

            let actionSheet = NSAlert()
            actionSheet.messageText = "Open in External Editor"
            actionSheet.informativeText = """
            ShapeScript does not include a built-in editor. Choose an external editor to use from the menu below.

            You can choose a different editor later from ShapeScript > Preferences…
            """
            actionSheet.accessoryView = popup
            actionSheet.addButton(withTitle: "Open")
            actionSheet.addButton(withTitle: "Cancel")
            showSheet(actionSheet, in: windowForSheet) { response in
                switch response {
                case .alertFirstButtonReturn:
                    self.settings.userDidChooseEditor = true
                    self.didSelectEditor(popup)
                    self.openFileInEditor(sourceURL)
                default:
                    break
                }
            }
            return
        }

        let configuration = NSWorkspace.OpenConfiguration()
        let accessingFile = fileURL.startAccessingSecurityScopedResource()
        NSWorkspace.shared.open(
            [fileURL],
            withApplicationAt: editor.url,
            configuration: configuration
        ) { [weak self] _, error in
            if accessingFile {
                fileURL.stopAccessingSecurityScopedResource()
            }
            guard let error else {
                return
            }
            Task { @MainActor in
                self?.settings.userDidChooseEditor = false
                self?.presentError(error)
            }
        }
    }

    @objc func openInEditor(_: AnyObject) {
        openFileInEditor(errorURL ?? selectedGeometry?.sourceLocation?.file)
    }

    @objc func grantAccess(_: Any?) {
        let dialog = NSOpenPanel()
        dialog.title = "Grant Access"
        dialog.showsHiddenFiles = false
        dialog.directoryURL = error?.accessErrorURL
        dialog.canChooseDirectories = true
        showSheet(dialog, in: viewController?.view.window ?? windowForSheet) { response in
            guard response == .OK, let fileURL = self.fileURL, let url = dialog.url else {
                return
            }
            self.bookmarkURL(url)
            do {
                _ = try self.read(from: fileURL, ofType: fileURL.pathExtension)
            } catch {}
        }
    }

    @objc func reloadScene(_: AnyObject) {
        do {
            if let fileURL {
                try read(from: fileURL, ofType: fileURL.pathExtension)
            } else {
                didUpdateSource()
            }
        } catch {
            refreshCacheOnReload = false
            presentError(error)
        }
    }

    @objc func reloadSceneIgnoringCache(_ sender: AnyObject) {
        loadingProgress?.cancel()
        refreshCacheOnReload = true
        reloadScene(sender)
    }

    @objc func revealInFinder(_: AnyObject) {
        if let fileURL {
            NSWorkspace.shared.activateFileViewerSelecting([fileURL])
        }
    }

    @objc func showModelInfo(_: AnyObject) {
        let actionSheet = NSAlert()
        actionSheet.messageText = selectedGeometry.map { _ in
            "Selected Shape Info"
        } ?? "Scene Info"
        actionSheet.informativeText = modelInfo
        actionSheet.addButton(withTitle: "OK")
        actionSheet.addButton(withTitle: "Open in Editor")
        let sourceURL = selectedGeometry?.sourceLocation?.file
        let window = windowForSheet
        var escapeKeyMonitor: Any?
        if let window {
            escapeKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard actionSheet.window.sheetParent === window, event.keyCode == 53 else {
                    return event
                }
                window.endSheet(actionSheet.window, returnCode: .alertFirstButtonReturn)
                return nil
            }
        }
        showSheet(actionSheet, in: window) { [weak self] response in
            if let escapeKeyMonitor {
                NSEvent.removeMonitor(escapeKeyMonitor)
            }
            switch response {
            case .alertSecondButtonReturn:
                self?.openFileInEditor(sourceURL)
            default:
                break
            }
        }
    }

    // MARK: Selection

    private var selectMenu: NSMenu?

    private func addSelectMenuItems(
        _ menu: NSMenu,
        for entries: [SelectionMenuEntry],
        with index: inout Int
    ) -> Bool {
        menu.removeAllItems()
        var containsSelection = false
        for entry in entries {
            let shape = entry.geometry
            let menuItem = menu.addItem(
                withTitle: entry.title,
                action: entry.isSelectable ? #selector(selectShape(_:)) : nil,
                keyEquivalent: ""
            )
            menuItem.isEnabled = entry.isSelectable
            if entry.isSelectable {
                index += 1
                menuItem.tag = index
                menuItem.representedObject = shape
                menuItem.state = (selectedGeometry === shape) ? .on : .off
                if !containsSelection {
                    containsSelection = (selectedGeometry === shape)
                }
            }
            if !entry.children.isEmpty {
                let submenu = NSMenu()
                if addSelectMenuItems(
                    submenu,
                    for: entry.children,
                    with: &index
                ) {
                    containsSelection = true
                    if menuItem.state != .on {
                        menuItem.state = .mixed
                    }
                }
                menuItem.submenu = submenu
            }
        }
        return containsSelection
    }

    func configureSelectMenu(_ menu: NSMenu) {
        selectMenu = menu
        var index = 0
        _ = addSelectMenuItems(
            menu,
            for: selectionMenuEntries,
            with: &index
        )
    }

    @objc func selectShape(_ menuItem: NSMenuItem) {
        if let shape = menuItem.representedObject as? Geometry {
            viewController?.selectGeometry(shape)
            return
        }
        if menuItem.tag > 0 {
            selectShape(at: menuItem.tag - 1)
        }
    }

    @objc func clearSelection(_: NSMenuItem) {
        viewController?.selectGeometry(nil)
    }

    // MARK: Cameras

    var cameras: [Camera] = CameraType.allCases.map {
        Camera(type: $0)
    }

    private var camerasMenu: NSMenu?

    func configureCameraMenu(_ menu: NSMenu) {
        camerasMenu = menu
        while menu.item(at: 0)?.isSeparatorItem == false {
            menu.removeItem(at: 0)
        }
        for (i, camera) in cameras.enumerated() {
            let menuItem = menu.insertItem(
                withTitle: camera.name,
                action: #selector(selectCamera(_:)),
                keyEquivalent: i < 9 ? "\(i + 1)" : "",
                at: i
            )
            menuItem.tag = i
            menuItem.keyEquivalentModifierMask = .command
        }
    }

    @objc func selectCamera(_ menuItem: NSMenuItem) {
        if !selectCamera(at: menuItem.tag) {
            NSSound.beep()
        }
    }

    @objc func copyCamera(_: NSMenuItem) {
        viewController?.copyCamera()
    }

    @objc func showWireframe(_: NSMenuItem) {
        showWireframe.toggle()
    }

    @objc func showAxes(_: NSMenuItem) {
        showAxes.toggle()
    }

    @objc func setOrthographic(_: NSMenuItem) {
        isOrthographic.toggle()
    }

    @objc func toggleRendererKind(_: NSMenuItem) {
        viewController?.toggleRendererKind()
    }

    // MARK: Menus

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(showWireframe(_:)):
            menuItem.state = showWireframe ? .on : .off
        case #selector(showAxes(_:)):
            menuItem.state = showAxes ? .on : .off
        case #selector(setOrthographic(_:)):
            menuItem.state = camera.isOrthographic ?? isOrthographic ? .on : .off
            return camera.isOrthographic == nil
        case #selector(toggleRendererKind(_:)):
            menuItem.state = viewController?.rendererKind == .realityKit ? .on : .off
            return SceneRendererKind.realityKit.isSupported
        case #selector(selectCamera(_:)) where menuItem.tag < cameras.count:
            if camera == cameras[menuItem.tag] {
                menuItem.state = cameraHasMoved ? .mixed : .on
            } else {
                menuItem.state = (camera == cameras[menuItem.tag]) ? .on : .off
            }
        case #selector(clearSelection(_:)):
            return selectedGeometry != nil
        case #selector(showModelInfo(_:)):
            menuItem.title = selectedGeometry == nil ? "Scene Info" : "Selected Shape Info"
        default:
            break
        }
        return super.validateMenuItem(menuItem)
    }
}

extension NSView {
    var contentScaleFactor: CGFloat {
        window?.backingScaleFactor ?? 1
    }
}
