import Foundation

extension AppScanner {
    /// 检测是否为 App Store 应用和 iOS 应用
    ///
    /// 通过检查以下标识来判断应用类型：
    /// 1. _MASReceipt 目录（Mac App Store 收据）
    /// 2. Info.plist 中的 UIDeviceFamily（iOS 应用标识）
    /// 3. WrappedBundle 目录（iOS 应用容器）
    ///
    /// - Parameter appURL: 应用包 URL
    /// - Returns: (isAppStore: 是否为 App Store 应用, isIOS: 是否为 iOS 应用)
    ///
    /// - Note: iOS 应用通常同时也是 App Store 应用
    func detectAppStoreAndIOSApp(at appURL: URL) -> (isAppStore: Bool, isIOS: Bool) {
        let fileManager = FileManager.default

        // 1. 检测 _MASReceipt（Mac App Store 收据目录）
        let receiptURL = appURL.appendingPathComponent("Contents/_MASReceipt")
        let hasMASReceipt = fileManager.fileExists(atPath: receiptURL.path)

        // 2. 检测 WrappedBundle / Wrapper/*.app（iOS 应用容器）
        let wrappedBundleURL = appURL.appendingPathComponent("WrappedBundle")
        let hasWrappedBundle = fileManager.fileExists(atPath: wrappedBundleURL.path)
        let wrapperURL = appURL.appendingPathComponent("Wrapper")
        let hasWrapperBundle = (try? fileManager.contentsOfDirectory(
            at: wrapperURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: .skipsHiddenFiles
        ))?.contains(where: { $0.pathExtension.lowercased() == "app" }) == true

        var isIOSApp = false
        var isAppStore = hasMASReceipt

        // 3. 解析 Info.plist 检测 UIDeviceFamily
        if let plist = readInfoPlist(for: appURL) {
            // 检测 UIDeviceFamily（iOS 设备系列标识）
            // 1 = iPhone, 2 = iPad
            if let deviceFamily = plist["UIDeviceFamily"] as? [Int], !deviceFamily.isEmpty {
                isIOSApp = true
                isAppStore = true // iOS 应用必然来自 App Store
            }

            // 检测 DTCompiler（Xcode 编译器版本）
            // 某些 iOS 应用可能没有 UIDeviceFamily，但有 DTCompiler
            if let dtCompiler = plist["DTCompiler"] as? String,
               dtCompiler.contains("com.apple.compilers") {
                // 进一步检查是否为 iOS 平台
                if let platformName = plist["DTPlatformName"] as? String,
                   platformName == "iphoneos" {
                    isIOSApp = true
                    isAppStore = true
                }
            }
        }

        // 4. 如果有 WrappedBundle 或 Wrapper/*.app，肯定是 iOS 应用
        if hasWrappedBundle || hasWrapperBundle {
            isIOSApp = true
            isAppStore = true
        }

        return (isAppStore, isIOSApp)
    }

    /// 检测是否为 Electron 或 Sparkle 自更新应用
    func detectElectronAndSparkle(at appURL: URL) -> (isElectron: Bool, isSparkle: Bool) {
        let fm = FileManager.default
        let frameworks = appURL.appendingPathComponent("Contents/Frameworks")
        let plist = readInfoPlist(for: appURL)

        // Electron 检测
        var isElectron = false
        if fm.fileExists(atPath: frameworks.appendingPathComponent("Electron Framework.framework").path) {
            isElectron = true
        }
        if !isElectron, let items = try? fm.contentsOfDirectory(at: frameworks, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) {
            isElectron = items.contains { $0.lastPathComponent.contains("Electron Helper") }
        }
        if !isElectron, let plist {
            isElectron = plist["ElectronDefaultApp"] != nil || plist["electron"] != nil
        }

        // Sparkle 检测
        var isSparkle = false
        let sparkleFrameworks = ["Sparkle.framework", "Squirrel.framework"]
        for name in sparkleFrameworks {
            if fm.fileExists(atPath: frameworks.appendingPathComponent(name).path) {
                isSparkle = true
                break
            }
        }
        // 二进制文件名检测（仅对非 Electron 应用，避免 electron-updater 的 "updater" 误判）
        if !isSparkle && !isElectron {
            let updaterNames = ["shipit", "autoupdate", "updater", "update"]
            let searchRoots = [appURL.appendingPathComponent("Contents/MacOS"), frameworks]
            for root in searchRoots {
                let items = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
                if items.contains(where: { item in
                    let name = item.lastPathComponent.lowercased()
                    return updaterNames.contains(where: { name.contains($0) })
                }) {
                    isSparkle = true
                    break
                }
            }
        }
        if !isSparkle, let plist {
            let sparkleKeys = ["SUFeedURL", "SUPublicDSAKeyFile", "SUPublicEDKey", "SUScheduledCheckInterval", "SUAllowsAutomaticUpdates"]
            isSparkle = sparkleKeys.contains { plist[$0] != nil }
        }

        return (isElectron, isSparkle)
    }

    /// 检测 Electron 应用是否有 electron-updater
    func hasElectronUpdater(at appURL: URL) -> Bool {
        FileManager.default.fileExists(atPath: appURL.appendingPathComponent("Contents/Resources/app-update.yml").path)
    }

    /// 检测是否有自定义更新机制（非 Sparkle、非 Electron）
    func hasCustomUpdater(at appURL: URL) -> Bool {
        let fm = FileManager.default
        let contents = appURL.appendingPathComponent("Contents")

        // 1. LaunchServices 特权助手（Chrome、Edge、Thunderbird 等）
        let launchServices = contents.appendingPathComponent("Library/LaunchServices")
        if let items = try? fm.contentsOfDirectory(at: launchServices, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) {
            if items.contains(where: { $0.lastPathComponent.lowercased().contains("update") }) {
                return true
            }
        }

        // 2. MacOS/ 下的更新二进制（Parallels、Thunderbird 等）
        let macOS = contents.appendingPathComponent("MacOS")
        if let items = try? fm.contentsOfDirectory(at: macOS, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) {
            if items.contains(where: {
                let name = $0.lastPathComponent.lowercased()
                return (name.contains("update") || name.contains("upgrade")) && !name.contains("electron")
            }) {
                return true
            }
        }

        // 3. SharedSupport/ 更新工具（wpsoffice 等）
        let sharedSupport = contents.appendingPathComponent("SharedSupport")
        if let items = try? fm.contentsOfDirectory(at: sharedSupport, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) {
            if items.contains(where: { $0.lastPathComponent.lowercased().contains("update") }) {
                return true
            }
        }

        // 4. Keystone plist 键（Google Chrome）
        if let plist = readInfoPlist(for: appURL),
           plist["KSProductID"] != nil {
            return true
        }

        return false
    }

    func makeExternalComparisonIndex(for externalAppsDir: URL?) -> ExternalComparisonIndex? {
        guard let externalAppsDir else { return nil }

        var index = ExternalComparisonIndex()
        let items = AppSearchExclusionService.applicationItems(in: externalAppsDir)

        func addComparable(bundleURL: URL, containerURL: URL) {
            let bundleID = readBundleIdentifier(from: bundleURL)
            let version = readBundleVersion(from: bundleURL)
            let comparable = ExternalComparableApp(
                bundleURL: bundleURL.standardizedFileURL,
                containerURL: containerURL.standardizedFileURL,
                bundleID: bundleID,
                version: version
            )

            if let bundleID, !bundleID.isEmpty {
                index.byBundleID[bundleID.lowercased()] = comparable
            }
            index.byName[normalizedAppName(bundleURL.lastPathComponent)] = comparable
            index.byName[normalizedAppName(containerURL.lastPathComponent)] = comparable
        }

        for itemURL in items {
            if itemURL.pathExtension == "app" {
                addComparable(bundleURL: itemURL, containerURL: itemURL)
                continue
            }

            let appsInFolder = appBundlesInsideFolderPortal(at: itemURL)
            if appsInFolder.count == 1, let bundleURL = appsInFolder.first {
                addComparable(bundleURL: bundleURL, containerURL: itemURL)
            }
        }

        return index
    }

    func statusForLocalApp(
        baseStatus: String,
        localBundleURL: URL,
        fallbackName: String,
        externalComparisonIndex: ExternalComparisonIndex?
    ) -> String {
        guard baseStatus == AppStatus.local,
              let externalComparisonIndex,
              let localVersion = readBundleVersion(from: localBundleURL),
              let externalApp = matchingExternalApp(for: localBundleURL, fallbackName: fallbackName, in: externalComparisonIndex),
              let externalVersion = externalApp.version,
              compareBundleVersions(localVersion, externalVersion) == .orderedDescending else {
            return baseStatus
        }

        return AppStatus.pendingMoveOut
    }

    func matchingExternalApp(
        for localBundleURL: URL,
        fallbackName: String,
        in index: ExternalComparisonIndex
    ) -> ExternalComparableApp? {
        if let bundleID = readBundleIdentifier(from: localBundleURL)?.lowercased(),
           !bundleID.isEmpty {
            return index.byBundleID[bundleID]
        }

        return index.byName[normalizedAppName(fallbackName)]
            ?? index.byName[normalizedAppName(localBundleURL.lastPathComponent)]
    }

    func compareBundleVersions(_ lhs: String, _ rhs: String) -> ComparisonResult? {
        guard let lhsComponents = parseBundleVersion(lhs),
              let rhsComponents = parseBundleVersion(rhs) else {
            return nil
        }

        let maxCount = max(lhsComponents.count, rhsComponents.count)
        for index in 0..<maxCount {
            let left = index < lhsComponents.count ? lhsComponents[index] : 0
            let right = index < rhsComponents.count ? rhsComponents[index] : 0

            if left < right { return .orderedAscending }
            if left > right { return .orderedDescending }
        }

        return .orderedSame
    }

    func parseBundleVersion(_ version: String) -> [Int]? {
        let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return nil }

        var components: [Int] = []
        for part in parts {
            guard !part.isEmpty,
                  part.allSatisfy(\.isNumber),
                  let value = Int(part) else {
                return nil
            }
            components.append(value)
        }

        return components
    }

}
