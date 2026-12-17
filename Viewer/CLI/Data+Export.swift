//
//  Data+Export.swift
//  ShapeScript CLI
//

import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

extension Data {
    func export(to url: URL) throws {
        #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        let fileManager = FileManager.default
        // Keep both the write and the atomic rename inside the authorized output directory.
        let stagingDirectory = url.deletingLastPathComponent()
            .appendingPathComponent(".shapescript-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: stagingDirectory, withIntermediateDirectories: false)
        defer { try? fileManager.removeItem(at: stagingDirectory) }

        let stagedFile = stagingDirectory.appendingPathComponent("export")
        try write(to: stagedFile, options: .withoutOverwriting)

        let errorCode = url.withUnsafeFileSystemRepresentation { destination in
            stagedFile.withUnsafeFileSystemRepresentation { source in
                guard let source, let destination else { return EINVAL }
                return rename(source, destination) == 0 ? 0 : errno
            }
        }
        if errorCode != 0 {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errorCode), userInfo: [NSFilePathErrorKey: url.path])
        }
        #else
        try write(to: url, options: .atomic)
        #endif
    }
}
