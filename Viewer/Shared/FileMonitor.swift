//
//  FileMonitor.swift
//  ShapeScript
//
//  Created by Nick Lockwood on 06/11/2022.
//  Copyright © 2022 Nick Lockwood. All rights reserved.
//

import Foundation

final class FileMonitor: @unchecked Sendable {
    private(set) var url: URL
    var linkedResources: Set<URL> { Set(resourceDates.keys) }
    var securityScopedResources = Set<URL>()

    enum Change: Equatable {
        case source(URL)
        case linkedResource
    }

    private var modified: Date?
    private var resourceDates = [URL: Date?]()
    private var timer: Timer?
    private var reload: (Change) throws -> Void

    #if os(macOS)
    private var bookmark: Data?
    #endif

    init?(_ url: URL?, reload: @escaping (Change) throws -> Void) {
        guard let url, url.isFileURL,
              FileManager.default.fileExists(atPath: url.path)
        else {
            return nil
        }
        self.url = url
        self.reload = reload
        self.modified = Self.getModifiedDate(url)
        #if os(macOS)
        self.bookmark = try? url.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        #endif
        startMonitoring()
    }

    private func startMonitoring() {
        timer = Timer.scheduledTimer(
            withTimeInterval: 0.5,
            repeats: true
        ) { [weak self] _ in
            self?.checkForUpdates()
        }
    }

    func markUpdated() {
        modified = Self.getModifiedDate(url)
    }

    #if os(macOS)

    func resolveBookmarkedURL() -> URL? {
        guard let bookmark else { return nil }
        var isStale = false
        return try? URL(
            resolvingBookmarkData: bookmark,
            options: [.withSecurityScope, .withoutUI],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
    }
    
    #endif

    func move(to url: URL) {
        #if os(macOS)
        // Renew access using the bookmark from before the move
        var bookmarkURL = url
        if let resolvedURL = resolveBookmarkedURL(),
           resolvedURL.standardizedFileURL == url.standardizedFileURL
        {
            if !securityScopedResources.contains(resolvedURL), resolvedURL.startAccessingSecurityScopedResource() {
                securityScopedResources.insert(resolvedURL)
            }
            bookmarkURL = resolvedURL
        }
        bookmark = (try? bookmarkURL.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )) ?? bookmark
        #endif
        self.url = url
        markUpdated()
    }

    private static func getModifiedDate(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    func addLinkedResource(_ url: URL) {
        guard !resourceDates.keys.contains(url) else { return }
        // Keep an entry for missing files so creating them triggers a reload.
        resourceDates.updateValue(Self.getModifiedDate(url), forKey: url)
    }

    func removeAllLinkedResources() {
        resourceDates.removeAll()
    }

    func checkForUpdates() {
        let previous = modified
        markUpdated()
        var resourceChanged = false
        for (url, date) in resourceDates {
            let current = Self.getModifiedDate(url)
            if current != date {
                resourceDates.updateValue(current, forKey: url)
                resourceChanged = true
            }
        }
        if modified != nil, modified != previous {
            try? reload(.source(url))
        } else if resourceChanged {
            try? reload(.linkedResource)
        }
    }

    deinit {
        timer?.invalidate()
        for resource in securityScopedResources {
            resource.stopAccessingSecurityScopedResource()
        }
    }
}
