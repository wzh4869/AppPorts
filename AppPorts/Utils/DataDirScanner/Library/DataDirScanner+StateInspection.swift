import Darwin
import Foundation

extension DataDirScanner {
    func applyInspectionResult(
        to item: inout DataDirItem,
        inspection: (status: String, linkedDestination: URL?),
        externalRootURL: URL?
    ) {
        item.status = inspection.status
        item.autoMountPaused = mountRecord(for: item.path).map { (try? mountStore.isManuallyUnmounted($0)) == true } ?? false
        item.linkedDestination = inspection.linkedDestination

        guard inspection.status == "已链接",
              let linkedDestination = inspection.linkedDestination else {
            return
        }

        // 先从真实软链目标学习实际在用的目录名，再做规范化判定。
        // 这样旧的「已链接」项不会被新的目录名解析误判成「待规范」：
        // 学习会补上历史，解析随即能回退到磁盘上真实存在的那个目录。
        if let externalRootURL {
            ExternalDirectoryNaming.learnDirectoryName(
                from: linkedDestination, externalRoot: externalRootURL, for: item.type
            )
        }

        guard needsNormalization(for: item, currentTarget: linkedDestination, externalRootURL: externalRootURL) else {
            return
        }

        item.status = "待规范"
    }

    func needsNormalization(for item: DataDirItem, currentTarget: URL, externalRootURL: URL?) -> Bool {
        if let externalRootURL,
           let slot = ExternalDirectorySlot.slot(for: item.type) {
            return !ExternalDirectoryNaming.matchesAnyCandidateDestination(
                currentTarget,
                itemName: item.path.lastPathComponent,
                for: slot,
                externalRoot: externalRootURL
            )
        }
        return normalizedManagementDestination(for: item, currentTarget: currentTarget, externalRootURL: externalRootURL).standardizedFileURL.path
            != currentTarget.standardizedFileURL.path
    }

    func normalizedManagementDestination(for item: DataDirItem, currentTarget: URL, externalRootURL: URL?) -> URL {
        if let externalRootURL {
            return suggestedDestinationPath(for: item, under: externalRootURL)
        }

        if item.type != .dotFolder {
            let libraryRoot = homeDir.appendingPathComponent("Library").standardizedFileURL.path
            let localPath = item.path.standardizedFileURL.path

            if localPath.hasPrefix(libraryRoot + "/") {
                let relativePath = String(localPath.dropFirst(libraryRoot.count + 1))
                if let range = currentTarget.standardizedFileURL.path.range(of: "/Library/\(relativePath)") {
                    let basePath = String(currentTarget.standardizedFileURL.path[..<range.lowerBound])
                    return URL(fileURLWithPath: basePath).appendingPathComponent(relativePath)
                }
            }
        }

        return currentTarget.standardizedFileURL
    }

    func suggestedDestinationPath(for item: DataDirItem, under externalRoot: URL) -> URL {
        guard item.type != .dotFolder else {
            return externalRoot.appendingPathComponent(ExternalDirectoryNaming.targetDirectoryName(for: item.type)).appendingPathComponent(item.path.lastPathComponent)
        }

        let standardizedPath = item.path.standardizedFileURL.path
        let libraryRoot = homeDir.appendingPathComponent("Library").standardizedFileURL.path

        if standardizedPath.hasPrefix(libraryRoot + "/") {
            let relativePath = String(standardizedPath.dropFirst(libraryRoot.count + 1))
            return externalRoot.appendingPathComponent(relativePath)
        }

        return externalRoot.appendingPathComponent(ExternalDirectoryNaming.targetDirectoryName(for: item.type)).appendingPathComponent(item.path.lastPathComponent)
    }


    func volumeState(for volumeUUID: String) -> DiskUtility.VolumePresenceAndLockState {
        let key = volumeUUID.uppercased()
        if let cached = volumeStateCache[key] {
            return cached
        }
        let state: DiskUtility.VolumePresenceAndLockState
        if isVolumeOnlineOverride == nil && isVolumeLockedOverride == nil {
            state = DiskUtility.volumePresenceAndLockState(volumeUUID)
        } else {
            let online = (isVolumeOnlineOverride ?? { DiskUtility.isVolumeOnline($0) })(volumeUUID)
            let locked = online ? (isVolumeLockedOverride ?? { DiskUtility.isVolumeLocked($0) })(volumeUUID) : false
            state = DiskUtility.VolumePresenceAndLockState(isOnline: online, isLocked: locked)
        }
        volumeStateCache[key] = state
        return state
    }

    /// 检测目录当前状态，并区分 AppPorts 受管链接、挂载迁移项和已有符号链接。
    func inspectItem(at url: URL, type: DataDirType) -> (status: String, linkedDestination: URL?) {
        if let record = mountRecord(for: url) {
            if isMountPoint(url) {
                return (DataDirStatus.mounted, nil)
            }
            let volume = volumeState(for: record.volumeUUID)
            guard volume.isOnline else { return (DataDirStatus.volumeMissing, nil) }
            if record.isEncrypted == true, volume.isLocked {
                return (DataDirStatus.waitingForUnlock, nil)
            }
            return (DataDirStatus.pendingMount, nil)
        }

        if isSymbolicLinkPath(at: url) {
            let linkedDestination = resolveSymlinkDestination(at: url)
            guard let linkedDestination else {
                AppLogger.shared.logError(
                    "DataDirScanner 检测到无法解析目标的软链",
                    context: [("path", url.path), ("type", type.rawValue)],
                    relatedURLs: [("path", url)]
                )
                return ("现有软链", nil)
            }

            if isAppPortsManagedLink(from: url, to: linkedDestination, type: type) {
                AppLogger.shared.logContext(
                    "DataDirScanner 识别到受管软链",
                    details: [("path", url.path), ("target", linkedDestination.path), ("type", type.rawValue)],
                    level: "TRACE"
                )
                return ("已链接", linkedDestination)
            }

            AppLogger.shared.logContext(
                "DataDirScanner 识别到现有软链",
                details: [("path", url.path), ("target", linkedDestination.path), ("type", type.rawValue)],
                level: "TRACE"
            )
            return ("现有软链", linkedDestination)
        }

        guard let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]) else {
            return (fileManager.fileExists(atPath: url.path) ? "本地" : "未找到", nil)
        }

        if values.isDirectory == true {
            return ("本地", nil)
        }

        return ("未找到", nil)
    }

    func directoryExistsOrIsSymlink(at url: URL) -> Bool {
        existingDirectory(at: url) || isSymbolicLinkPath(at: url)
    }

    func existingDirectory(at url: URL) -> Bool {
        var isDirectory = ObjCBool(false)
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    func isSymbolicLinkPath(at url: URL) -> Bool {
        (try? fileManager.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    func resolveSymlinkDestination(at url: URL) -> URL? {
        guard let rawPath = try? fileManager.destinationOfSymbolicLink(atPath: url.path) else { return nil }
        return URL(fileURLWithPath: rawPath, relativeTo: url.deletingLastPathComponent()).standardizedFileURL
    }

    func isManagedLegacySymlink(at url: URL, type: DataDirType) -> Bool {
        guard let destination = resolveSymlinkDestination(at: url) else { return false }
        return isAppPortsManagedLink(from: url, to: destination, type: type)
    }

    /// AppPorts 管理的数据目录链接会落在：
    /// AppPorts 管理的数据目录链接必须命中目标目录中的元数据标记。
    ///
    /// 历史日志会轮转、截断，也可能被复制到其他机器，不能作为受管状态的权威来源。
    /// 这里宁可把缺少标记的旧链接降级成“现有软链”，也不能误判成受管对象。
    func isAppPortsManagedLink(from sourceURL: URL, to destinationURL: URL, type: DataDirType) -> Bool {
        let standardizedSource = sourceURL.standardizedFileURL
        let standardizedDestination = destinationURL.standardizedFileURL

        if let metadata = readManagedLinkMetadata(in: standardizedDestination) {
            return metadata.schemaVersion == managedLinkSchemaVersion
                && metadata.managedBy == managedLinkIdentifier
                && metadata.sourcePath == standardizedSource.path
                && metadata.destinationPath == standardizedDestination.path
                && metadata.dataDirType == type.rawValue
        }

        return false
    }

    func readManagedLinkMetadata(in destinationURL: URL) -> ManagedLinkMetadata? {
        let markerURL = markerURL(for: destinationURL)
        guard let data = try? Data(contentsOf: markerURL) else { return nil }
        return try? PropertyListDecoder().decode(ManagedLinkMetadata.self, from: data)
    }

    func markerURL(for directoryURL: URL) -> URL {
        let standardizedURL = directoryURL.standardizedFileURL
        let values = try? standardizedURL.resourceValues(forKeys: [.isDirectoryKey])

        if values?.isDirectory == true {
            return standardizedURL.appendingPathComponent(managedLinkMarkerFileName)
        }

        return standardizedURL
            .deletingLastPathComponent()
            .appendingPathComponent(".\(standardizedURL.lastPathComponent)\(managedLinkMetadataSidecarSuffix)")
    }

    func isManagedLinkMetadataFile(_ fileName: String) -> Bool {
        fileName == managedLinkMarkerFileName
            || (fileName.hasPrefix(".") && fileName.hasSuffix(managedLinkMetadataSidecarSuffix))
    }
}
