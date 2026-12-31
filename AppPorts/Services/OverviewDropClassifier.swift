//
//  OverviewDropClassifier.swift
//  AppPorts
//
//  Pure classifier for drag-and-drop items dropped onto the Overview dashboard.
//  Separates local .app bundles and valid local folders while enforcing the
//  existing safety boundaries (no symlinks, no external/volume paths, no plain files).
//

import Foundation

struct OverviewDropClassifier {
    struct RejectedItem: Equatable, Sendable {
        let url: URL
        let reason: String
    }

    struct Result: Equatable, Sendable {
        let applications: [URL]
        let folders: [URL]
        let rejected: [RejectedItem]

        var hasValidItems: Bool {
            !applications.isEmpty || !folders.isEmpty
        }
    }

    static func classify(
        urls: [URL],
        externalDriveURL: URL?,
        existingCustomDirConfigs: [CustomDirConfig],
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) -> Result {
        var applications: [URL] = []
        var folders: [URL] = []
        var rejected: [RejectedItem] = []
        var seenPaths: Set<String> = []

        let standardizedExternal = externalDriveURL.map { DiskEjectionController.standardizedPath($0.path) }

        for rawURL in urls {
            guard rawURL.isFileURL else { continue }
            let url = rawURL.standardizedFileURL
            let path = DiskEjectionController.standardizedPath(url.path)
            guard !path.isEmpty, seenPaths.insert(path).inserted else { continue }

            // Reject anything already residing on an external volume or the selected external target.
            if path.hasPrefix("/Volumes/")
                || (standardizedExternal.map { DiskEjectionController.path(path, isWithin: $0) } ?? false) {
                rejected.append(RejectedItem(
                    url: url,
                    reason: "该路径已在外置存储上，如需迁回请前往应用或目录页。".localized
                ))
                continue
            }

            // Reject symlinks explicitly before inspecting directory type.
            if let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey]),
               values.isSymbolicLink == true {
                rejected.append(RejectedItem(
                    url: url,
                    reason: "不支持直接拖入符号链接或已链接的入口。".localized
                ))
                continue
            }

            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: path, isDirectory: &isDir) else {
                rejected.append(RejectedItem(
                    url: url,
                    reason: "找不到该项目，可能已被移动或删除。".localized
                ))
                continue
            }

            guard isDir.boolValue else {
                rejected.append(RejectedItem(
                    url: url,
                    reason: "仅支持拖入 .app 应用或本地文件夹，不支持单个普通文件。".localized
                ))
                continue
            }

            // Classify .app bundle vs local directory.
            if url.pathExtension.lowercased() == "app" {
                let infoPlist = url.appendingPathComponent("Contents/Info.plist")
                let wrappedPlist = url.appendingPathComponent("WrappedBundle/Info.plist")
                let wrapperURL = url.appendingPathComponent("Wrapper")
                let hasWrapperBundle = (try? fileManager.contentsOfDirectory(
                    at: wrapperURL,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: .skipsHiddenFiles
                ))?.contains(where: { $0.pathExtension.lowercased() == "app" }) == true
                if !fileManager.fileExists(atPath: infoPlist.path)
                    && !fileManager.fileExists(atPath: wrappedPlist.path)
                    && !hasWrapperBundle {
                    rejected.append(RejectedItem(
                        url: url,
                        reason: "该 .app 目录缺少有效的应用程序包结构。".localized
                    ))
                    continue
                }
                if path.hasPrefix("/System/") {
                    rejected.append(RejectedItem(
                        url: url,
                        reason: "系统自带应用无法迁移。".localized
                    ))
                    continue
                }
                applications.append(url)
                continue
            }

            // Regular local directory: enforce full CustomDirValidator boundary checks,
            // including pairwise overlap against folders already accepted in the same drop batch.
            let batchPlaceholderExternal = externalDriveURL?.standardizedFileURL.path
                ?? "/Volumes/.appports-drop-batch"
            let batchConfigs = existingCustomDirConfigs + folders.map { accepted in
                CustomDirConfig(
                    localPath: accepted.standardizedFileURL.path,
                    externalBasePath: batchPlaceholderExternal,
                    carrier: .link
                )
            }
            do {
                try CustomDirValidator.validateLocalDirectory(
                    url,
                    existingConfigs: batchConfigs,
                    homeURL: homeURL,
                    fileManager: fileManager
                )
                folders.append(url)
            } catch {
                rejected.append(RejectedItem(
                    url: url,
                    reason: error.localizedDescription
                ))
            }
        }

        return Result(applications: applications, folders: folders, rejected: rejected)
    }

    /// Formats a concise user-facing summary of rejected dropped items.
    static func rejectedSummary(_ rejected: [RejectedItem]) -> String {
        let lines = rejected.prefix(5).map { item in
            "• \(item.url.lastPathComponent)：\(item.reason)"
        }
        if rejected.count > 5 {
            let more = "以及其他 %d 项不支持的对象。".localizedFormat(rejected.count - 5)
            return (lines + [more]).joined(separator: "\n")
        }
        return lines.joined(separator: "\n")
    }
}
