import Darwin
import Foundation
import Testing
@testable import AppPorts

struct DiskEjectionTests {
    static let main = "EBDC9D56-CE50-4DB8-9013-A41D182DBC11"
    static let data = "9C35A76E-DB4B-47D6-BC7A-27C2FA6A057C"
    static func media(connection: String = "boot:1", device: String = "disk6") -> ExternalDiskInventory.Disk {
        .init(deviceIdentifier: device, connectionID: connection, displayName: "USB",
            volumeUUIDs: [main, data], containerUUIDs: ["CONTAINER"], mountPaths: ["/Volumes/USB", "/tmp/container"], deviceIdentifiers: [device, "disk7"])
    }

    @Test("Pause survives a separate reader and only affects the intended disk")
    func durableScope() throws {
        let f = try Fixture(); defer { f.remove() }
        let saved = try f.pauses.pause(Self.media())
        let read = try DiskEjectionPauseStore(directory: f.root).snapshot()
        #expect(read.pauses == [saved])
        #expect(read.blocks(volumeUUIDs: [Self.data.lowercased()]))
        #expect(read.blocks(paths: ["/Volumes/USB/Apps/Example.app"]))
        #expect(!read.blocks(paths: ["/Volumes/USB2/Apps/Example.app"]))
        #expect(!read.blocks(volumeUUIDs: ["OTHER"], paths: ["/Volumes/Other/Example.app"]))
        #expect(read.blocks(containerUUID: "container"))
    }

    @Test("Missing media, diskN changes and mount notifications do not resume a pause")
    func connectionIdentity() throws {
        let f = try Fixture(); defer { f.remove() }
        let pause = try f.pauses.pause(Self.media())
        #expect(try f.pauses.reconcile(.init(disks: [])).pauses == [pause])
        #expect(try f.pauses.reconcile(.init(disks: [Self.media(device: "disk42")])).pauses == [pause])
        #expect(try f.pauses.reconcile(.init(disks: [Self.media(connection: "boot:2", device: "disk42")])).pauses.isEmpty)
    }

    @Test("Reconnecting one disk removes only its pause")
    func independentReconnection() throws {
        let f = try Fixture(); defer { f.remove() }
        _ = try f.pauses.pause(Self.media())
        let other = ExternalDiskInventory.Disk(deviceIdentifier: "disk8", connectionID: "boot:8", displayName: "Other",
            volumeUUIDs: ["OTHER"], containerUUIDs: [], mountPaths: ["/Volumes/Other"])
        let second = try f.pauses.pause(other)
        _ = try f.pauses.reconcile(.init(disks: [Self.media(connection: "boot:2"), other]))
        #expect(try f.pauses.snapshot().pauses == [second])
    }

    @Test("A contended first UI refresh remains retryable until persisted pause status is loaded")
    @MainActor
    func refreshAfterContention() async throws {
        let f = try Fixture(); defer { f.remove() }
        let pause = try f.pauses.pause(Self.media())
        let controller = DiskEjectionController(service: DiskEjectionService(disk: f.disk, store: f.store))
        let lock = OperationLock(fileURL: f.root.appendingPathComponent("operation.lock"))
        #expect(lock.tryAcquire())
        await controller.refresh()
        #expect(controller.needsRefresh)
        lock.release()
        await controller.refresh()
        #expect(!controller.needsRefresh)
        #expect(controller.pauses == [pause])
    }

    @Test("Saved pause stays visible when disk inventory is unavailable")
    @MainActor
    func refreshWithUnavailableInventory() async throws {
        let f = try Fixture(); defer { f.remove() }
        let pause = try f.pauses.pause(Self.media())
        let service = DiskEjectionService(disk: f.disk, store: f.store,
            inventory: { throw DiskEjectionError.unavailable })
        let controller = DiskEjectionController(service: service)
        await controller.refresh()
        #expect(controller.pauses == [pause])
        #expect(controller.connected.isEmpty)
        #expect(controller.needsRefresh)
        #expect(try f.pauses.snapshot().pauses == [pause])
    }

    @Test("Physical observation distinguishes an online disk, offline media, and an unknown query", arguments: [PhysicalDiskState.online, .offline, .unknown])
    @MainActor
    func independentPhysicalObservation(_ state: PhysicalDiskState) async throws {
        let f = try Fixture(); defer { f.remove() }
        let pause = try f.pauses.pause(Self.media())
        // An absent eligible APFS disk is not proof that physical media vanished.
        let service = DiskEjectionService(disk: f.disk, store: f.store,
            inventory: { .init(disks: []) }, physicalState: { _ in state })
        let controller = DiskEjectionController(service: service)
        await controller.refresh()
        #expect(controller.state(for: pause) == (state == .online ? .unknown : state))
        #expect(controller.needsRefresh == (state != .offline))
        #expect(try f.pauses.snapshot().pauses == [pause])
        #expect(!controller.offersInitialEjection(at: URL(fileURLWithPath: "/Volumes/USB")))
        #expect(controller.offersInitialEjection(at: URL(fileURLWithPath: "/Volumes/Other")))
        #expect(!controller.offersInitialEjection(at: nil))
    }

    @Test("A returned Finder request and a cancelled or pending native dialog do not prove ejection")
    @MainActor
    func acceptedRequestRemainsOnline() async throws {
        let f = try Fixture(); defer { f.remove() }
        let service = DiskEjectionService(disk: f.disk, store: f.store,
            physicalState: { _ in .online }, mountedDevices: { ["/dev/disk7s1"] }, requestFinderEject: { _ in })
        try await service.request(at: URL(fileURLWithPath: "/Volumes/USB"))
        let pause = try #require(try f.pauses.snapshot().pauses.first)
        let controller = DiskEjectionController(service: service)
        await controller.refresh()
        #expect(controller.state(for: pause) == .online)
        #expect(!controller.offersInitialEjection(at: URL(fileURLWithPath: "/Volumes/USB/Apps")))
        #expect(try f.pauses.snapshot().pauses == [pause])
    }

    @Test("Physical state remains observable while another process holds the operation lock")
    @MainActor
    func observationDuringOperation() async throws {
        let f = try Fixture(); defer { f.remove() }
        let pause = try f.pauses.pause(Self.media())
        let service = DiskEjectionService(disk: f.disk, store: f.store,
            inventory: { Issue.record("A busy observation must not query or reconcile inventory"); throw DiskEjectionError.busy },
            physicalState: { _ in .offline })
        let lock = service.makeLock()
        #expect(lock.tryAcquire()); defer { lock.release() }
        let controller = DiskEjectionController(service: service)
        await controller.refresh()
        #expect(controller.state(for: pause) == .offline)
        #expect(controller.needsRefresh)
        #expect(try f.pauses.snapshot().pauses == [pause])
    }

    @Test("An unrelated disk at the old mount path keeps its own initial eject action")
    @MainActor
    func replacementMenuTarget() async throws {
        let f = try Fixture(); defer { f.remove() }
        let pause = try f.pauses.pause(Self.media())
        let replacement = ExternalDiskInventory.Disk(deviceIdentifier: "disk8", connectionID: "boot:8", displayName: "Replacement",
            volumeUUIDs: ["OTHER"], containerUUIDs: ["OTHER-CONTAINER"], mountPaths: ["/Volumes/USB"])
        let service = DiskEjectionService(disk: f.disk, store: f.store,
            inventory: { .init(disks: [replacement]) }, physicalState: { _ in .offline })
        let controller = DiskEjectionController(service: service)
        await controller.refresh()
        #expect(controller.state(for: pause) == .offline)
        #expect(controller.offersInitialEjection(at: URL(fileURLWithPath: "/Volumes/USB")))
        #expect(try f.pauses.snapshot().pauses == [pause])
    }

    @Test("Real reconnection clears the paused menu rather than leaving a stale retry action")
    @MainActor
    func reconnectedMenu() async throws {
        let f = try Fixture(); defer { f.remove() }
        _ = try f.pauses.pause(Self.media())
        let reconnected = Self.media(connection: "boot:2")
        let service = DiskEjectionService(disk: f.disk, store: f.store,
            inventory: { .init(disks: [reconnected]) }, physicalState: { _ in .offline })
        let controller = DiskEjectionController(service: service)
        await controller.refresh()
        #expect(controller.pauses.isEmpty)
        #expect(controller.offersInitialEjection(at: URL(fileURLWithPath: "/Volumes/USB")))
    }

    @Test("A failed inventory cannot turn an unknown physical state into offline")
    @MainActor
    func failedObservationIsUnknown() async throws {
        let f = try Fixture(); defer { f.remove() }
        let pause = try f.pauses.pause(Self.media())
        let controller = DiskEjectionController(service: DiskEjectionService(disk: f.disk, store: f.store,
            inventory: { throw DiskEjectionError.unavailable }, physicalState: { _ in .unknown }))
        await controller.refresh()
        #expect(controller.state(for: pause) == .unknown)
        #expect(controller.pauses == [pause])
        #expect(controller.needsRefresh)
    }

    @Test("Unmounted volumes on a connected bridge no longer display a failed eject")
    @MainActor
    func unmountedBridge() async throws {
        let f = try Fixture(); defer { f.remove() }
        let pause = try f.pauses.pause(Self.media())
        var bridge = Self.media()
        bridge.mountPaths = []
        let inventory = ExternalDiskInventory(disks: [bridge])
        let service = DiskEjectionService(disk: f.disk, store: f.store,
            inventory: { inventory }, physicalState: { _ in .online }, mountedDevices: { ["/dev/disk3s5"] })
        let controller = DiskEjectionController(service: service)
        await controller.refresh()
        #expect(controller.state(for: pause) == .unmounted)
        #expect(controller.connected.contains(pause.connectionID))
        #expect(!controller.needsRefresh)
        #expect(!controller.offersInitialEjection(at: URL(fileURLWithPath: "/Volumes/USB")))
        #expect(try f.pauses.snapshot().pauses == [pause])
    }

    @Test("Failed kernel mount reads never prove that a connected bridge is unmounted")
    @MainActor
    func failedKernelMountRead() async throws {
        let f = try Fixture(); defer { f.remove() }
        let pause = try f.pauses.pause(Self.media())
        let controller = DiskEjectionController(service: DiskEjectionService(disk: f.disk, store: f.store,
            physicalState: { _ in .online }, mountedDevices: { throw DiskEjectionError.unavailable }))
        await controller.refresh()
        #expect(controller.state(for: pause) == .unknown)
        #expect(controller.needsRefresh)
        #expect(try f.pauses.snapshot().pauses == [pause])
    }

    @Test("New automatic signature backup destinations exclude paused volumes")
    func backupDestinationSelection() throws {
        let f = try Fixture(); defer { f.remove() }
        _ = try f.pauses.pause(Self.media())
        let volumes = [
            SignatureBackupStorage.Volume(url: URL(fileURLWithPath: "/Volumes/USB"), uuid: Self.main,
                availableBytes: 1000, isExternal: true, isLocal: true, isWritable: true),
            SignatureBackupStorage.Volume(url: URL(fileURLWithPath: "/Volumes/Other"), uuid: "OTHER",
                availableBytes: 1000, isExternal: true, isLocal: true, isWritable: true)
        ]
        let candidates = SignatureBackupStorage.candidates(volumes, applicationVolume: Self.main, knownVolume: Self.main,
            requiredBytes: 1, excluding: try f.pauses.snapshot())
        #expect(candidates.map(\.uuid) == ["OTHER"])
    }

    @Test("Malformed and symlinked pause documents fail closed")
    func invalidPauseState() throws {
        let f = try Fixture(); defer { f.remove() }
        try Data("corrupt".utf8).write(to: f.pauses.fileURL)
        #expect(throws: DiskEjectionError.self) { try f.pauses.snapshot() }
        try FileManager.default.removeItem(at: f.pauses.fileURL)
        let victim = f.root.appendingPathComponent("victim")
        try Data("keep".utf8).write(to: victim)
        try FileManager.default.createSymbolicLink(at: f.pauses.fileURL, withDestinationURL: victim)
        #expect(throws: DiskEjectionError.self) { try f.pauses.snapshot() }
        #expect(try String(contentsOf: victim) == "keep")
    }

    @Test("Finder is called only after the pause is readable by a separate process-equivalent reader")
    func pauseBeforeDispatch() async throws {
        let f = try Fixture(); defer { f.remove() }
        let calls = Calls()
        let directory = f.root
        let service = DiskEjectionService(disk: f.disk, store: f.store, requestFinderEject: { url async throws in
            let snapshot = try DiskEjectionPauseStore(directory: directory).snapshot()
            #expect(snapshot.blocks(volumeUUIDs: [Self.data]))
            await calls.append(url.path)
        })
        try await service.request(at: URL(fileURLWithPath: "/Volumes/USB/Apps"))
        #expect(await calls.paths == ["/Volumes/USB"])
        #expect(try f.pauses.snapshot().pauses.count == 1)
    }

    @Test("Finder failure retains the pause so a partially unmounted disk is not remounted")
    func dispatchFailure() async throws {
        let f = try Fixture(); defer { f.remove() }
        let service = DiskEjectionService(disk: f.disk, store: f.store, requestFinderEject: { _ in throw DiskEjectionError.finder("denied") })
        await #expect(throws: DiskEjectionError.self) { try await service.request(at: URL(fileURLWithPath: "/Volumes/USB")) }
        #expect(try f.pauses.snapshot().blocks(volumeUUIDs: [Self.data]))
    }

    @Test("A replaced physical connection is rejected before sending Finder an eject event")
    func replacementDuringDispatch() async throws {
        let f = try Fixture(); defer { f.remove() }
        let sequence = Inventories([.init(disks: [Self.media()]), .init(disks: [Self.media(connection: "boot:2")])])
        let calls = Calls()
        let service = DiskEjectionService(disk: f.disk, store: f.store, inventory: { await sequence.next() },
            requestFinderEject: { await calls.append($0.path) })
        await #expect(throws: DiskEjectionError.self) { try await service.request(at: URL(fileURLWithPath: "/Volumes/USB")) }
        #expect(await calls.paths.isEmpty)
    }

    @Test("A held migration lock prevents ejection before a pause is published")
    func operationExclusion() async throws {
        let f = try Fixture(); defer { f.remove() }
        let lock = OperationLock(fileURL: f.root.appendingPathComponent("operation.lock"))
        #expect(lock.tryAcquire()); defer { lock.release() }
        let calls = Calls()
        let service = DiskEjectionService(disk: f.disk, store: f.store, lockWaitTimeout: 0.2,
            requestFinderEject: { await calls.append($0.path) })
        await #expect(throws: DiskEjectionError.self) { try await service.request(at: URL(fileURLWithPath: "/Volumes/USB")) }
        #expect(try f.pauses.snapshot().pauses.isEmpty)
        #expect(await calls.paths.isEmpty)
    }

    @Test("Brief operation lock contention succeeds once the lock is released within the wait budget")
    func transientLockContentionSucceeds() async throws {
        let f = try Fixture(); defer { f.remove() }
        let lock = OperationLock(fileURL: f.root.appendingPathComponent("operation.lock"))
        #expect(lock.tryAcquire())
        let releaser = Task.detached {
            try? await Task.sleep(nanoseconds: 200_000_000)
            lock.release()
        }
        defer { releaser.cancel(); lock.release() }
        let calls = Calls()
        let service = DiskEjectionService(disk: f.disk, store: f.store, lockWaitTimeout: 2,
            requestFinderEject: { await calls.append($0.path) })
        try await service.request(at: URL(fileURLWithPath: "/Volumes/USB"))
        #expect(await calls.paths == ["/Volumes/USB"])
        #expect(try f.pauses.snapshot().pauses.count == 1)
    }

    @Test("A busy ejection refusal does not bump recordsRevision or trigger spurious refreshes")
    @MainActor
    func busyEjectionSkipsRecordsRevisionCascade() async throws {
        let f = try Fixture(); defer { f.remove() }
        let lock = OperationLock(fileURL: f.root.appendingPathComponent("operation.lock"))
        #expect(lock.tryAcquire()); defer { lock.release() }
        let calls = Calls()
        let state = AppOperationState(notificationCenter: NotificationCenter())
        let service = DiskEjectionService(disk: f.disk, store: f.store, lockWaitTimeout: 0.15,
            requestFinderEject: { await calls.append($0.path) })
        let controller = DiskEjectionController(service: service, operationState: state)
        controller.eject(at: URL(fileURLWithPath: "/Volumes/USB"))
        let deadline = Date().addingTimeInterval(3)
        while (controller.isWorking || state.isBusy) && Date() < deadline {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        #expect(!controller.isWorking)
        #expect(!state.isBusy)
        #expect(controller.errorMessage == DiskEjectionError.busy.localizedDescription)
        #expect(state.recordsRevision == 0)
        #expect(try f.pauses.snapshot().pauses.isEmpty)
        #expect(await calls.paths.isEmpty)
    }

    @Test("Cancelling an ejection waiting for the operation lock exits promptly without reporting a busy error")
    @MainActor
    func quitCancelsLockWaitPromptly() async throws {
        let f = try Fixture(); defer { f.remove() }
        let lock = OperationLock(fileURL: f.root.appendingPathComponent("operation.lock"))
        #expect(lock.tryAcquire()); defer { lock.release() }
        let calls = Calls()
        let state = AppOperationState(notificationCenter: NotificationCenter())
        let service = DiskEjectionService(disk: f.disk, store: f.store, lockWaitTimeout: 5,
            requestFinderEject: { await calls.append($0.path) })
        let controller = DiskEjectionController(service: service, operationState: state)
        controller.eject(at: URL(fileURLWithPath: "/Volumes/USB"))
        try await Task.sleep(nanoseconds: 100_000_000)
        let started = Date()
        var replied = false
        #expect(state.finishBeforeTerminating { replied = true })
        let deadline = Date().addingTimeInterval(2)
        while (!replied || controller.isWorking || state.isBusy) && Date() < deadline {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        #expect(replied)
        #expect(Date().timeIntervalSince(started) < 2)
        #expect(!controller.isWorking)
        #expect(!state.isBusy)
        #expect(controller.errorMessage == nil)
        #expect(state.recordsRevision == 0)
        #expect(try f.pauses.snapshot().pauses.isEmpty)
        #expect(await calls.paths.isEmpty)
    }

    @Test("Physical disk ejection yields target volume access immediately and skips recordsRevision cascade")
    @MainActor
    func physicalDiskEjectionYieldsAndSkipsRecordsRevision() async throws {
        let f = try Fixture(); defer { f.remove() }
        let calls = Calls()
        let state = AppOperationState(notificationCenter: NotificationCenter())
        let service = DiskEjectionService(disk: f.disk, store: f.store,
            mountedVolumePath: { url in url.path.hasPrefix("/Volumes/USB") ? "/Volumes/USB" : nil },
            requestFinderEject: { url in
                try? await Task.sleep(nanoseconds: 150_000_000)
                await calls.append(url.path)
            })
        let controller = DiskEjectionController(service: service, operationState: state)
        #expect(controller.yieldRevision == 0)
        #expect(!controller.suppressesVolumeAccess(at: URL(fileURLWithPath: "/Volumes/USB/Apps")))

        controller.eject(at: URL(fileURLWithPath: "/Volumes/USB/Apps"))
        #expect(controller.yieldRevision == 1)
        #expect(controller.suppressesVolumeAccess(at: URL(fileURLWithPath: "/Volumes/USB")))
        #expect(controller.suppressesVolumeAccess(at: URL(fileURLWithPath: "/Volumes/USB/Apps")))
        #expect(!controller.suppressesVolumeAccess(at: URL(fileURLWithPath: "/Volumes/USB2/Apps")))
        #expect(!controller.suppressesVolumeAccess(at: URL(fileURLWithPath: "/Volumes/Other")))

        let deadline = Date().addingTimeInterval(3)
        while (controller.isWorking || state.isBusy || controller.connectionStates.isEmpty) && Date() < deadline {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        #expect(!controller.isWorking)
        #expect(!state.isBusy)
        #expect(!controller.connectionStates.isEmpty)
        #expect(controller.errorMessage == nil)
        #expect(state.recordsRevision == 0)
        #expect(await calls.paths == ["/Volumes/USB"])
        #expect(controller.pauses.count == 1)
        #expect(controller.suppressesVolumeAccess(at: URL(fileURLWithPath: "/Volumes/USB/Apps")))
        #expect(!controller.suppressesVolumeAccess(at: URL(fileURLWithPath: "/Volumes/Other")))

        // An unrelated replacement disk mounted at the same path must not be suppressed.
        let replacement = ExternalDiskInventory.Disk(deviceIdentifier: "disk8", connectionID: "boot:8", displayName: "Replacement",
            volumeUUIDs: ["OTHER"], containerUUIDs: ["OTHER-CONTAINER"], mountPaths: ["/Volumes/USB"])
        let replacedController = DiskEjectionController(
            service: DiskEjectionService(disk: f.disk, store: f.store,
                inventory: { .init(disks: [replacement]) }, physicalState: { _ in .offline }),
            operationState: state
        )
        await replacedController.refresh()
        #expect(!replacedController.needsRefresh)
        #expect(!replacedController.suppressesVolumeAccess(at: URL(fileURLWithPath: "/Volumes/USB/Apps")))
    }

    @Test("A corrupt pause document cannot silently permit ejection")
    func noDispatchWithUnreadableState() async throws {
        let f = try Fixture(); defer { f.remove() }
        try Data("bad".utf8).write(to: f.pauses.fileURL)
        let calls = Calls()
        let service = DiskEjectionService(disk: f.disk, store: f.store, requestFinderEject: { await calls.append($0.path) })
        await #expect(throws: DiskEjectionError.self) { try await service.request(at: URL(fileURLWithPath: "/Volumes/USB")) }
        #expect(await calls.paths.isEmpty)
    }

    @Test("Failure to durably publish a pause prevents the Finder request")
    func noDispatchAfterWriteFailure() async throws {
        let f = try Fixture(); defer { f.remove() }
        let lock = OperationLock(fileURL: f.root.appendingPathComponent("operation.lock"))
        #expect(lock.tryAcquire()); lock.release()
        #expect(chmod(f.root.path, 0o500) == 0)
        defer { _ = chmod(f.root.path, 0o700) }
        let calls = Calls()
        let service = DiskEjectionService(disk: f.disk, store: f.store, requestFinderEject: { await calls.append($0.path) })
        await #expect(throws: (any Error).self) { try await service.request(at: URL(fileURLWithPath: "/Volumes/USB")) }
        #expect(await calls.paths.isEmpty)
        #expect(try f.pauses.snapshot().pauses.isEmpty)
    }

    @Test("Production remount and bottom-level mount both honor the same pause")
    func remountGate() async throws {
        let f = try Fixture(); defer { f.remove() }
        _ = try f.pauses.pause(Self.media())
        let record = ContainerMountRecord(appName: "Fixture", bundleIdentifier: nil, dataDirType: DataDirType.containers.rawValue,
            mountPointPath: f.root.appendingPathComponent("container").path, volumeUUID: Self.data,
            volumeName: "AppPorts-Fixture", externalRootPath: "/Volumes/USB")
        try f.store.upsert(record)
        let migrator = ContainerVolumeMigrator(disk: f.disk, store: f.store, synchronizeAgent: { _ in })
        let result = await migrator.remountAvailableRecords()
        #expect(result.count == 1)
        #expect(result.first?.state == .requiresIntervention(DiskEjectionError.paused.localizedDescription))
        #expect(ContainerRemountLoop.pendingRecords(in: result).isEmpty)
        await #expect(throws: DiskEjectionError.self) {
            try await migrator.mountVolume(Self.data, at: record.mountPointURL, operationID: "fixture")
        }
    }

    @Test("Inventory follows APFS physical stores rather than synthesized disk numbers")
    func apfsMapping() throws {
        let list: [String: Any] = ["AllDisksAndPartitions": [
            ["DeviceIdentifier": "disk6", "Partitions": [["DeviceIdentifier": "disk6s2"]]],
            ["DeviceIdentifier": "disk99", "APFSPhysicalStores": [["DeviceIdentifier": "disk6s2"]],
             "APFSVolumes": [["VolumeUUID": Self.main, "MountPoint": "/Volumes/USB"]]]
        ]]
        let apfs: [String: Any] = ["Containers": [["APFSContainerUUID": "CONTAINER", "PhysicalStores": [["DeviceIdentifier": "disk6s2"]],
            "Volumes": [["APFSVolumeUUID": Self.main, "Name": "USB"], ["APFSVolumeUUID": Self.data, "Name": "AppPorts-Data"]]]]]
        let inventory = try ExternalDiskInventory.parse(list: list, apfs: apfs, connection: { $0 == "disk6" ? "boot:1" : nil })
        let found = try inventory.disk(volumeUUID: Self.data)
        #expect(found.deviceIdentifier == "disk6")
        #expect(found.volumeUUIDs == [Self.main, Self.data])
        #expect(found.mountPaths == ["/Volumes/USB"])
        #expect(throws: DiskEjectionError.self) { try ExternalDiskInventory(disks: []).disk(volumeUUID: Self.main) }
    }

    @Test("Shared EFI UUIDs on unrelated disks do not prevent physical reconnect recovery")
    func excludesEFIIdentity() throws {
        let f = try Fixture(); defer { f.remove() }
        let list: [String: Any] = ["AllDisksAndPartitions": [
            ["DeviceIdentifier": "disk6", "Partitions": [
                ["DeviceIdentifier": "disk6s1", "Content": "EFI", "VolumeUUID": "SHARED-EFI"],
                ["DeviceIdentifier": "disk6s2", "Content": "Microsoft Basic Data", "VolumeUUID": Self.main]]],
            ["DeviceIdentifier": "disk8", "Partitions": [
                ["DeviceIdentifier": "disk8s1", "Content": "EFI", "VolumeUUID": "SHARED-EFI"],
                ["DeviceIdentifier": "disk8s2", "Content": "Microsoft Basic Data", "VolumeUUID": "OTHER"]]]
        ]]
        let initial = try ExternalDiskInventory.parse(list: list, apfs: ["Containers": []], connection: { "old:" + $0 })
        _ = try f.pauses.pause(initial.disk(volumeUUID: Self.main))
        #expect(initial.disks.allSatisfy { !$0.volumeUUIDs.contains("SHARED-EFI") })
        let reconnected = try ExternalDiskInventory.parse(list: list, apfs: ["Containers": []],
            connection: { ($0 == "disk6" ? "new:" : "old:") + $0 })
        #expect(try f.pauses.reconcile(reconnected).pauses.isEmpty)
    }

    @Test("Incomplete APFS device mappings remain unknown even when no known node is mounted", arguments: ["complete", "container", "volume", "omitted"])
    func incompleteMountMapping(_ missing: String) throws {
        let list: [String: Any] = ["AllDisksAndPartitions": [["DeviceIdentifier": "disk6", "Partitions": [
            ["DeviceIdentifier": "disk6s2", "Content": "Apple_APFS"],
            ["DeviceIdentifier": "disk6s3", "Content": "Microsoft Basic Data", "VolumeUUID": "BASE"]
        ]]]]
        var volume: [String: Any] = ["DeviceIdentifier": "disk99s1", "APFSVolumeUUID": Self.main]
        var container: [String: Any] = ["ContainerReference": "disk99", "APFSContainerUUID": "CONTAINER",
            "PhysicalStores": [["DeviceIdentifier": "disk6s2"]]]
        if missing == "container" { container.removeValue(forKey: "ContainerReference") }
        if missing == "volume" { volume.removeValue(forKey: "DeviceIdentifier") }
        container["Volumes"] = [volume]
        let apfs: [String: Any] = ["Containers": missing == "omitted" ? [] : [container]]
        let inventory = try ExternalDiskInventory.parse(list: list, apfs: apfs, connection: { _ in "boot:1" })
        let disk = try #require(inventory.disks.first)
        #expect(disk.mountMappingComplete == (missing == "complete"))
        #expect(PhysicalDiskState.observed(physical: .online, disk: disk, mountedDevices: [])
            == (missing == "complete" ? .unmounted : .unknown))
        #expect(PhysicalDiskState.observed(physical: .online, disk: disk, mountedDevices: ["/dev/disk99s1"])
            == (missing == "complete" ? .online : .unknown))
    }

    @Test("Every member of multi-device APFS storage is excluded, including mixed-partition members")
    func excludesMultiDeviceMembers() throws {
        let list: [String: Any] = ["AllDisksAndPartitions": [
            ["DeviceIdentifier": "disk6", "Partitions": [["DeviceIdentifier": "disk6s1", "VolumeUUID": "BASE"], ["DeviceIdentifier": "disk6s2"]]],
            ["DeviceIdentifier": "disk8", "Partitions": [["DeviceIdentifier": "disk8s2"]]]
        ]]
        let apfs: [String: Any] = ["Containers": [["APFSContainerUUID": "SHARED", "PhysicalStores": [
            ["DeviceIdentifier": "disk6s2"], ["DeviceIdentifier": "disk8s2"]],
            "Volumes": [["APFSVolumeUUID": "SHARED-VOLUME"]]]]]
        let inventory = try ExternalDiskInventory.parse(list: list, apfs: apfs, connection: { "boot:" + $0 })
        #expect(inventory.disks.isEmpty)
    }

    @Test("Signature history and deletion matching uses saved volume identity after path changes")
    func signatureMaterialScope() throws {
        let f = try Fixture(); defer { f.remove() }
        _ = try f.pauses.pause(Self.media())
        let snapshot = try f.pauses.snapshot()
        let identity = DataPathIdentity(device: 1, inode: 2, volumeUUID: Self.data)
        let location = SignatureDirectoryLocation(path: "/Volumes/Renamed/Backups", volumeUUID: Self.data,
            relativePath: "Backups", identity: identity)
        let backup = SignatureBackup(bundleIdentifier: "fixture", signingIdentity: "developer", originalPath: "/Applications/Fixture.app",
            backupDate: Date(), snapshotLocation: location)
        #expect(snapshot.blocks(backup))
        let manifest = SignatureRemovalManifest(rootIdentity: identity, entries: [])
        let deletion = SignatureMaterialDeletion(id: UUID(), targetPath: "/Volumes/Renamed/Backups/Old.app", parentIdentity: identity,
            targetIdentity: identity, manifest: manifest, recordPath: nil, recordDigest: nil, moveToTrash: false)
        #expect(snapshot.blocks(deletion))
    }

    @Test("Subdirectory external library path resolves to mount point before diskutil info")
    func subdirectoryTargetResolvesToMountPoint() async throws {
        let f = try Fixture(); defer { f.remove() }
        let calls = Calls()
        let viaMount = DiskEjectionService(disk: f.disk, store: f.store,
            mountedVolumePath: { _ in "/Volumes/USB" },
            requestFinderEject: { await calls.append($0.path) })
        try await viaMount.request(at: URL(fileURLWithPath: "/Volumes/USB/Apps"))
        #expect(await calls.paths == ["/Volumes/USB"])

        let f2 = try Fixture(); defer { f2.remove() }
        let calls2 = Calls()
        let viaInventory = DiskEjectionService(disk: f2.disk, store: f2.store,
            mountedVolumePath: { _ in nil },
            requestFinderEject: { await calls2.append($0.path) })
        try await viaInventory.request(at: URL(fileURLWithPath: "/Volumes/USB/Apps"))
        #expect(await calls2.paths == ["/Volumes/USB"])

        let plistData = try PropertyListSerialization.data(
            fromPropertyList: ["Error": true, "ErrorMessage": "Could not find disk: /Volumes/USB/Apps", "ExitCode": 1],
            format: .xml, options: 0
        )
        let failure = DiskUtility.Failure.commandFailed(command: "diskutil info -plist /Volumes/USB/Apps",
                                                        output: String(decoding: plistData, as: UTF8.self))
        let description = try #require(failure.errorDescription)
        #expect(description.contains("Could not find disk: /Volumes/USB/Apps"))
        #expect(!description.contains("<plist"))
    }

    @Test("Default network share detection ignores local volumes")
    func defaultNetworkShareRootIgnoresLocalVolumes() {
        #expect(DiskEjectionService.defaultNetworkShareRoot(for: FileManager.default.temporaryDirectory) == nil)
        #expect(DiskEjectionService.defaultNetworkShareRoot(for: URL(fileURLWithPath: "/")) == nil)
    }

    @Test("Ejecting an SMB share drains managed data sparsebundles before Finder eject")
    func networkShareEjectDrainsManagedImages() async throws {
        let f = try ShareFixture(); defer { f.remove() }
        let state = ShareMountState()
        let engine = ShareEngine()
        let calls = Calls()
        engine.pauses = f.pauses
        engine.mountState = state
        let secondUUID = "EA5A45C7-E35A-458D-830F-090D74C68888"
        let firstImage = "/Volumes/NAS/AppPorts/A.sparsebundle"
        let secondImage = "/Volumes/NAS/AppPorts/B.sparsebundle"
        try f.store.upsert(f.record(volumeUUID: Self.data, mountPoint: f.mountPoint, imagePath: firstImage))
        try f.store.upsert(f.record(volumeUUID: secondUUID, mountPoint: f.secondMountPoint, imagePath: secondImage))
        state.mount(f.mountPoint, f.secondMountPoint)

        let outcome = try await f.service(engine: engine, state: state, calls: calls)
            .request(at: URL(fileURLWithPath: "/Volumes/NAS/Projects"))

        #expect(outcome == .networkShareRequested("/Volumes/NAS"))
        #expect(engine.events == [
            "writer:\(f.mountPoint.path)", "writer:\(f.secondMountPoint.path)",
            "unmount:\(f.mountPoint.path)", "unmount:\(f.secondMountPoint.path)",
            "detach:\(firstImage)", "detach:\(secondImage)",
            "finder:/Volumes/NAS",
        ], "\(engine.events)")
        #expect(engine.unmounts.map(\.mountPoint.path) == [f.mountPoint.path, f.secondMountPoint.path])
        #expect(engine.unmounts.allSatisfy { !$0.force })
        #expect(engine.detaches.allSatisfy { !$0.force })
        #expect(engine.lockedPaths == [f.mountPoint.path, f.secondMountPoint.path])
        #expect(engine.blockedAtUnmount == [true, true])
        #expect(engine.pausedAtWriterCheck == [false, false])
        #expect(await calls.paths == ["/Volumes/NAS"])

        let snapshot = try DiskEjectionPauseStore(directory: f.root).snapshot()
        #expect(snapshot.images.map(\.imagePath) == [firstImage, secondImage])
        #expect(snapshot.images.allSatisfy { $0.shareMountSessionID == "boot-1:50:1" })
        #expect(snapshot.images.allSatisfy { $0.shareRoot == "/Volumes/NAS" })
        #expect(snapshot.images.allSatisfy { $0.networkShareURL == "smb://alice@nas.local/Share" })
        #expect(snapshot.blocks(volumeUUIDs: [Self.data]))
        #expect(snapshot.blocks(volumeUUIDs: [secondUUID]))
        #expect(snapshot.blocks(paths: ["/Volumes/NAS/Projects", "/Volumes/NAS/Anything.sparsebundle"]))
        #expect(snapshot.blocks(paths: [f.mountPoint.path, f.secondMountPoint.path]))
        #expect(!snapshot.blocks(paths: ["/Volumes/NAS2/Anything.sparsebundle"]))
        #expect(try f.store.recordsStrict().allSatisfy { $0.imageHealth == .clean })
    }

    @Test("An active writer on an SMB sparsebundle stops eject before pausing, unmounting, detaching or Finder eject")
    func networkShareEjectStopsForActiveWriter() async throws {
        let f = try ShareFixture(); defer { f.remove() }
        let state = ShareMountState()
        let engine = ShareEngine()
        let calls = Calls()
        engine.pauses = f.pauses
        engine.mountState = state
        try f.store.upsert(f.record(volumeUUID: Self.data, mountPoint: f.mountPoint,
                                    imagePath: "/Volumes/NAS/AppPorts/Image.sparsebundle"))
        state.mount(f.mountPoint)

        let thrown = await catchError {
            try await f.service(engine: engine, state: state, calls: calls,
                                writerError: DataOperationSafety.Failure.occupied(f.mountPoint.path))
                .request(at: URL(fileURLWithPath: "/Volumes/NAS"))
        }

        guard case .sparseBundleInUse(let path)? = thrown as? DiskEjectionError else {
            Issue.record("expected sparseBundleInUse, got \(String(describing: thrown))")
            return
        }
        #expect(path == f.mountPoint.path)
        #expect(engine.events == ["writer:\(f.mountPoint.path)"])
        #expect(engine.lockedPaths.isEmpty)
        #expect(engine.unmounts.isEmpty)
        #expect(engine.detaches.isEmpty)
        #expect(try f.pauses.snapshot().images.isEmpty)
        #expect(await calls.paths.isEmpty)
    }

    @Test("An SMB unmount or detach failure never forces, keeps the pause and skips Finder eject",
          arguments: ["unmount", "detach"])
    func networkShareFailureKeepsPause(stage: String) async throws {
        let f = try ShareFixture(); defer { f.remove() }
        let state = ShareMountState()
        let engine = ShareEngine()
        let calls = Calls()
        engine.pauses = f.pauses
        engine.mountState = state
        try f.store.upsert(f.record(volumeUUID: Self.data, mountPoint: f.mountPoint,
                                    imagePath: "/Volumes/NAS/AppPorts/Image.sparsebundle", imageHealth: .dirty))
        state.mount(f.mountPoint)
        let failure = BackingVolumeError.commandFailed("busy")
        if stage == "unmount" { engine.unmountError = failure } else { engine.detachError = failure }

        let thrown = await catchError {
            try await f.service(engine: engine, state: state, calls: calls)
                .request(at: URL(fileURLWithPath: "/Volumes/NAS"))
        }

        guard case .sparseBundleBlocked? = thrown as? DiskEjectionError else {
            Issue.record("expected sparseBundleBlocked, got \(String(describing: thrown))")
            return
        }
        #expect(engine.unmounts.allSatisfy { !$0.force })
        #expect(engine.detaches.allSatisfy { !$0.force })
        let snapshot = try f.pauses.snapshot()
        #expect(snapshot.images.count == 1)
        #expect(snapshot.blocks(volumeUUIDs: [Self.data]))
        #expect(snapshot.blocks(paths: ["/Volumes/NAS/Projects"]))
        #expect(try f.store.recordsStrict().first?.imageHealth == .dirty)
        #expect(await calls.paths.isEmpty)
    }

    @Test("Managed image pauses block the share and subvolumes while staying schema version 2")
    func managedImagePauseStoreRoundTrip() throws {
        let f = try ShareFixture(); defer { f.remove() }
        let imagePath = "/Volumes/NAS/AppPorts/Shared.sparsebundle"
        let secondUUID = "EA5A45C7-E35A-458D-830F-090D74C68888"
        let otherImage = "/Volumes/OTHER/Other.sparsebundle"
        try f.pauses.pauseManagedImages(shareRoot: "/Volumes/OTHER/", records: [
            f.record(volumeUUID: "F047582E-E7B1-4D37-9709-2B0FC083AA26",
                     mountPoint: f.root.appendingPathComponent("other"), imagePath: otherImage)
        ])
        try f.pauses.pauseManagedImages(shareRoot: "/Volumes/NAS/", records: [
            f.record(volumeUUID: Self.data, mountPoint: f.mountPoint, imagePath: imagePath),
            f.record(volumeUUID: secondUUID, mountPoint: f.secondMountPoint, imagePath: imagePath),
            f.record(volumeUUID: "11111111-2222-3333-4444-555555555555",
                     mountPoint: f.root.appendingPathComponent("relative"), imagePath: "relative.sparsebundle"),
            f.record(volumeUUID: "not-a-uuid",
                     mountPoint: f.root.appendingPathComponent("invalid-uuid"),
                     imagePath: "/Volumes/NAS/AppPorts/Invalid.sparsebundle"),
        ])

        let snapshot = try DiskEjectionPauseStore(directory: f.root).snapshot()
        #expect(snapshot.images.count == 2)
        let shared = try #require(snapshot.images.first { $0.imagePath == imagePath })
        #expect(shared.volumeUUIDs == [Self.data, secondUUID])
        #expect(shared.mountPaths == [f.mountPoint.path, f.secondMountPoint.path, "/Volumes/NAS"])
        #expect(snapshot.blocks(volumeUUIDs: [Self.data]))
        #expect(snapshot.blocks(volumeUUIDs: [secondUUID.lowercased()]))
        #expect(snapshot.blocks(paths: ["/Volumes/NAS/Projects", "/Volumes/NAS/AppPorts/Shared.sparsebundle"]))
        #expect(snapshot.blocks(paths: [f.mountPoint.path, f.secondMountPoint.path]))
        #expect(!snapshot.blocks(paths: ["/Volumes/NAS2/AppPorts/Shared.sparsebundle"]))
        #expect(!snapshot.blocks(volumeUUIDs: ["11111111-2222-3333-4444-555555555555"]))

        let raw = try #require(try PropertyListSerialization.propertyList(
            from: Data(contentsOf: f.pauses.fileURL), format: nil) as? [String: Any])
        #expect(raw["schemaVersion"] as? Int == 2)
        #expect((raw["images"] as? [Any])?.count == 2)
        #expect(try DiskEjectionPauseStore(directory: f.root).snapshot().images == snapshot.images)

        #expect(try f.pauses.resumeManagedImages(under: "/Volumes/NAS/"))
        let afterResume = try DiskEjectionPauseStore(directory: f.root).snapshot()
        #expect(afterResume.images.map(\.imagePath) == [otherImage])
        #expect(!afterResume.blocks(paths: ["/Volumes/NAS/Projects"]))
        #expect(afterResume.blocks(paths: ["/Volumes/OTHER/Projects"]))
        let resumeRaw = try #require(try PropertyListSerialization.propertyList(
            from: Data(contentsOf: f.pauses.fileURL), format: nil) as? [String: Any])
        #expect(resumeRaw["schemaVersion"] as? Int == 2)
        #expect(try !f.pauses.resumeManagedImages(under: "/Volumes/NAS/"))

        #expect(try f.pauses.resumeManagedImages(under: otherImage))
        #expect(try DiskEjectionPauseStore(directory: f.root).snapshot().images.isEmpty)
        let emptyRaw = try #require(try PropertyListSerialization.propertyList(
            from: Data(contentsOf: f.pauses.fileURL), format: nil) as? [String: Any])
        #expect(emptyRaw["schemaVersion"] as? Int == 1)
    }

    @Test("Ejecting an SMB share without sparsebundles still requests Finder eject")
    func networkShareWithoutImagesStillRequestsFinderEject() async throws {
        let f = try ShareFixture(); defer { f.remove() }
        let state = ShareMountState()
        let engine = ShareEngine()
        let calls = Calls()
        engine.pauses = f.pauses
        engine.mountState = state

        let outcome = try await f.service(engine: engine, state: state, calls: calls)
            .request(at: URL(fileURLWithPath: "/Volumes/NAS/Projects"))

        #expect(outcome == .networkShareRequested("/Volumes/NAS"))
        #expect(engine.events == ["finder:/Volumes/NAS"])
        #expect(engine.unmounts.isEmpty)
        #expect(engine.detaches.isEmpty)
        #expect(try f.pauses.snapshot().images.isEmpty)
        #expect(await calls.paths == ["/Volumes/NAS"])
    }

    @Test("Paused SMB share is marked paused and can resume managed images from the controller")
    @MainActor
    func networkShareControllerResume() async throws {
        let f = try ShareFixture(); defer { f.remove() }
        let state = ShareMountState()
        let engine = ShareEngine()
        let calls = Calls()
        engine.pauses = f.pauses
        engine.mountState = state
        try f.store.upsert(f.record(volumeUUID: Self.data, mountPoint: f.mountPoint,
                                    imagePath: "/Volumes/NAS/AppPorts/Image.sparsebundle"))
        try f.pauses.pauseManagedImages(shareRoot: ShareFixture.shareRoot, records: try f.store.recordsStrict())
        let service = f.service(engine: engine, state: state, calls: calls)
        let controller = DiskEjectionController(service: service,
                                                operationState: AppOperationState(notificationCenter: NotificationCenter()))
        let shareURL = URL(fileURLWithPath: "/Volumes/NAS/Projects")
        await controller.refresh()
        #expect(controller.imagePauses.count == 1)
        #expect(controller.hasManagedImagePause(at: shareURL))
        #expect(!controller.offersInitialEjection(at: shareURL))
        #expect(controller.suppressesVolumeAccess(at: shareURL))

        var resumed = false
        controller.resumePausedImages(under: shareURL) { resumed = true }
        let deadline = Date().addingTimeInterval(3)
        while controller.isWorking && Date() < deadline {
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        #expect(resumed)
        #expect(controller.imagePauses.isEmpty)
        #expect(!controller.hasManagedImagePause(at: shareURL))
        #expect(controller.offersInitialEjection(at: shareURL))
        #expect(!controller.suppressesVolumeAccess(at: shareURL))
        #expect(try f.pauses.snapshot().images.isEmpty)
    }

    private func catchError(_ operation: () async throws -> Void) async -> (any Error)? {
        do {
            try await operation()
            return nil
        } catch {
            return error
        }
    }

    private actor Calls {
        var paths: [String] = []
        func append(_ path: String) { paths.append(path) }
    }
    private actor Inventories {
        var values: [ExternalDiskInventory]
        init(_ values: [ExternalDiskInventory]) { self.values = values }
        func next() -> ExternalDiskInventory { values.removeFirst() }
    }
    private final class ShareMountState: @unchecked Sendable {
        private let lock = NSLock()
        private var mounted: Set<String> = []
        func mount(_ urls: URL...) {
            lock.lock(); mounted.formUnion(urls.map(\.path)); lock.unlock()
        }
        func isMounted(_ url: URL) -> Bool {
            lock.lock(); defer { lock.unlock() }; return mounted.contains(url.path)
        }
        func didUnmount(_ url: URL) {
            lock.lock(); mounted.remove(url.path); lock.unlock()
        }
    }

    private final class ShareEngine: BackingVolumeEngine, @unchecked Sendable {
        let kind = BackingEngineKind.sparseBundle
        var pauses: DiskEjectionPauseStore?
        var mountState: ShareMountState?
        var unmountError: Error?
        var detachError: Error?
        private let lock = NSLock()
        private var eventLog: [String] = []
        private var unmountLog: [(mountPoint: URL, force: Bool)] = []
        private var detachLog: [(volume: ProvisionedBackingVolume, force: Bool)] = []
        private var lockedLog: [String] = []
        private var blockedAtUnmountLog: [Bool] = []
        private var pausedAtWriterCheckLog: [Bool] = []

        private func mutate(_ body: () -> Void) {
            lock.lock(); body(); lock.unlock()
        }
        func recordEvent(_ event: String) { mutate { eventLog.append(event) } }
        func recordLockedPath(_ path: String) { mutate { lockedLog.append(path) } }
        func recordWriterCheck(pausePersisted: Bool) {
            mutate { pausedAtWriterCheckLog.append(pausePersisted) }
        }
        var events: [String] { lock.lock(); defer { lock.unlock() }; return eventLog }
        var unmounts: [(mountPoint: URL, force: Bool)] {
            lock.lock(); defer { lock.unlock() }; return unmountLog
        }
        var detaches: [(volume: ProvisionedBackingVolume, force: Bool)] {
            lock.lock(); defer { lock.unlock() }; return detachLog
        }
        var lockedPaths: [String] { lock.lock(); defer { lock.unlock() }; return lockedLog }
        var blockedAtUnmount: [Bool] {
            lock.lock(); defer { lock.unlock() }; return blockedAtUnmountLog
        }
        var pausedAtWriterCheck: [Bool] {
            lock.lock(); defer { lock.unlock() }; return pausedAtWriterCheckLog
        }

        func provision(_ request: BackingProvisionRequest) async throws -> ProvisionedBackingVolume {
            throw BackingVolumeError.unsupportedStrategy(request.strategy)
        }
        func attach(_ volume: ProvisionedBackingVolume, passphrase: String?) async throws -> AttachedBackingVolume {
            throw BackingVolumeError.missingImagePath
        }
        func verifyBeforeMount(_ volume: ProvisionedBackingVolume, device: String) async throws -> BackingHealthReport {
            BackingHealthReport(status: .clean, toolUsed: "fsck_apfs", summary: "")
        }
        func mount(_ volume: ProvisionedBackingVolume, at mountPoint: URL, requireOwnership: Bool) async throws {}
        func unmount(at mountPoint: URL, force: Bool) async throws {
            let blocked = (try? pauses?.snapshot().blocks(paths: [mountPoint.path])) ?? false
            mutate {
                eventLog.append("unmount:\(mountPoint.path)")
                unmountLog.append((mountPoint, force))
                blockedAtUnmountLog.append(blocked)
            }
            if let unmountError { throw unmountError }
            mountState?.didUnmount(mountPoint)
        }
        func detach(_ volume: ProvisionedBackingVolume, force: Bool) async throws {
            mutate {
                eventLog.append("detach:\(volume.imagePath ?? "")")
                detachLog.append((volume, force))
            }
            if let detachError { throw detachError }
        }
        func release(
            _ volume: ProvisionedBackingVolume,
            requireUnmounted: Bool,
            evidence: DiskUtility.DeletionAuthorizationEvidence?,
            beforeRelease: @escaping @Sendable () throws -> Void
        ) async throws {}
        func evaluateCompactNeed(_ volume: ProvisionedBackingVolume,
                                 logicalUsedBytes: Int64) async throws -> CompactEvaluation {
            CompactEvaluation(logicalUsedBytes: 0, bandsPhysicalBytes: 0)
        }
        func reclaim(
            _ volume: ProvisionedBackingVolume,
            passphrase: String?,
            progress: (@Sendable (Int64, Int64) -> Void)?
        ) async throws -> BackingReclaimReport {
            throw BackingVolumeError.missingImagePath
        }
        func repair(_ volume: ProvisionedBackingVolume, device: String) async throws -> BackingHealthReport {
            BackingHealthReport(status: .clean, toolUsed: "fsck_apfs", summary: "")
        }
    }

    @Test("SMB URL sanitization strips passwords from kernel statfs mount sources")
    func sanitizedNetworkShareURLStripsCredentials() {
        #expect(DiskUtility.sanitizedNetworkShareURL(fsType: "smbfs", mountSource: "//alice:secret@NAS.local/Share")
            == "smb://alice@nas.local/Share")
        #expect(DiskUtility.sanitizedNetworkShareURL(fsType: "smbfs", mountSource: "//nas.local/Backups")
            == "smb://nas.local/Backups")
        #expect(DiskUtility.sanitizedNetworkShareURL(fsType: "nfs", mountSource: "nas.local:/export") == nil)
    }

    @Test("SMB image pause stays paused on same session or offline, auto-resumes on new session or rename, and never clears legacy App Library Image pause")
    func networkShareSessionFingerprintLifecycle() async throws {
        let f = try ShareFixture(); defer { f.remove() }
        let imagePath = "/Volumes/NAS/AppPorts/Data.sparsebundle"
        var rec = f.record(volumeUUID: Self.data, mountPoint: f.mountPoint, imagePath: imagePath)
        rec.networkShareURL = "smb://alice@nas.local/Share"
        try f.pauses.pauseManagedImages(
            shareRoot: "/Volumes/NAS",
            records: [rec],
            mountSessionID: "boot-1:50:1",
            networkShareURL: "smb://alice@nas.local/Share"
        )
        // Legacy App Library Image pause (no shareMountSessionID) must stay untouched throughout.
        var legacy = AppLibraryImageService.Record(imageURL: URL(fileURLWithPath: "/Volumes/NAS/AppLibrary.sparsebundle"))
        legacy.volumeUUID = Self.main
        try f.pauses.pauseImage(legacy, volumeUUIDs: [Self.main], mountPaths: ["/Volumes/AppLibrary"])

        // 1. Same mount session still online (eject blocked/cancelled) -> keep pause
        let sameSession = [DiskUtility.NetworkMountSession(
            mountPath: "/Volumes/NAS",
            mountSource: "//alice@nas.local/Share",
            fsType: "smbfs",
            sessionID: "boot-1:50:1",
            sanitizedShareURL: "smb://alice@nas.local/Share"
        )]
        let initialManaged = try #require(try f.pauses.snapshot().images.first { $0.imagePath == imagePath })
        #expect(DiskEjectionPauseStore.observeNetworkSharePause(initialManaged, in: sameSession) == .sameSessionOnline)
        let afterSame = try f.pauses.reconcileNetworkShares(sameSession)
        #expect(afterSame.images.count == 2)

        // 2. Share disconnected (offline) -> MUST keep pause to prevent NetFS auto-reconnect
        #expect(DiskEjectionPauseStore.observeNetworkSharePause(initialManaged, in: []) == .offline)
        let afterOffline = try f.pauses.reconcileNetworkShares([])
        #expect(afterOffline.images.count == 2)

        // 3. Ambiguous multi-session match -> unknown & fail-closed keep pause
        let ambiguous = [
            DiskUtility.NetworkMountSession(
                mountPath: "/Volumes/NAS", mountSource: "//alice@nas.local/Share",
                fsType: "smbfs", sessionID: "boot-1:50:1", sanitizedShareURL: "smb://alice@nas.local/Share"
            ),
            DiskUtility.NetworkMountSession(
                mountPath: "/Volumes/NAS-1", mountSource: "//alice@nas.local/Share",
                fsType: "smbfs", sessionID: "boot-1:51:1", sanitizedShareURL: "smb://alice@nas.local/Share"
            )
        ]
        #expect(DiskEjectionPauseStore.observeNetworkSharePause(initialManaged, in: ambiguous) == .unknown)
        #expect(try f.pauses.reconcileNetworkShares(ambiguous).images.count == 2)

        // 4. Reconnected under a new session (even with Finder collision rename `/Volumes/NAS-1`) -> auto-clears SMB pause only!
        let reconnectedRenamed = [DiskUtility.NetworkMountSession(
            mountPath: "/Volumes/NAS-1",
            mountSource: "//alice@nas.local/Share",
            fsType: "smbfs",
            sessionID: "boot-1:52:1",
            sanitizedShareURL: "smb://alice@nas.local/Share"
        )]
        #expect(DiskEjectionPauseStore.observeNetworkSharePause(initialManaged, in: reconnectedRenamed) == .reconnected)
        let afterReconnected = try f.pauses.reconcileNetworkShares(reconnectedRenamed)
        #expect(afterReconnected.images.map(\.imagePath) == ["/Volumes/NAS/AppLibrary.sparsebundle"])
    }

    @Test("DiskEjectionController observes SMB same-session -> offline -> auto-resumes on new mount session")
    @MainActor
    func controllerObservesAndAutoResumesNetworkSharePause() async throws {
        let f = try ShareFixture(); defer { f.remove() }
        let state = ShareMountState()
        let engine = ShareEngine()
        let calls = Calls()
        engine.pauses = f.pauses
        engine.mountState = state
        let imagePath = "/Volumes/NAS/AppPorts/Data.sparsebundle"
        try f.store.upsert(f.record(volumeUUID: Self.data, mountPoint: f.mountPoint, imagePath: imagePath))
        state.mount(f.mountPoint)

        final class SessionBox: @unchecked Sendable {
            private let lock = NSLock()
            var sessions: [DiskUtility.NetworkMountSession] = [
                DiskUtility.NetworkMountSession(
                    mountPath: "/Volumes/NAS",
                    mountSource: "//alice@nas.local/Share",
                    fsType: "smbfs",
                    sessionID: "boot-1:50:1",
                    sanitizedShareURL: "smb://alice@nas.local/Share"
                )
            ]
            func get() -> [DiskUtility.NetworkMountSession] { lock.lock(); defer { lock.unlock() }; return sessions }
            func set(_ next: [DiskUtility.NetworkMountSession]) { lock.lock(); sessions = next; lock.unlock() }
        }
        let sessionBox = SessionBox()
        let service = f.service(engine: engine, state: state, calls: calls, networkSessions: { sessionBox.get() })
        _ = try await service.request(at: URL(fileURLWithPath: "/Volumes/NAS"))

        var autoResumedCount = 0
        let controller = DiskEjectionController(
            service: service,
            operationState: AppOperationState(),
            onNetworkShareAutoResumed: { autoResumedCount += 1 }
        )

        // Same session still online -> `.sameSessionOnline`, stays paused
        await controller.refresh()
        #expect(controller.hasManagedImagePause(at: URL(fileURLWithPath: "/Volumes/NAS")))
        #expect(controller.managedImagePauseState(at: URL(fileURLWithPath: "/Volumes/NAS")) == .sameSessionOnline)
        #expect(autoResumedCount == 0)

        // Finder finished ejecting -> `.offline`, stays paused (blocks NetFS reconnect)
        sessionBox.set([])
        await controller.refresh()
        #expect(controller.hasManagedImagePause(at: URL(fileURLWithPath: "/Volumes/NAS")))
        #expect(controller.managedImagePauseState(at: URL(fileURLWithPath: "/Volumes/NAS")) == .offline)
        #expect(autoResumedCount == 0)

        // User reconnects SMB in Finder -> new session ID -> auto-clears pause and triggers remount callback
        sessionBox.set([
            DiskUtility.NetworkMountSession(
                mountPath: "/Volumes/NAS",
                mountSource: "//alice@nas.local/Share",
                fsType: "smbfs",
                sessionID: "boot-1:99:1",
                sanitizedShareURL: "smb://alice@nas.local/Share"
            )
        ])
        await controller.refresh()
        #expect(!controller.hasManagedImagePause(at: URL(fileURLWithPath: "/Volumes/NAS")))
        #expect(controller.managedImagePauseState(at: URL(fileURLWithPath: "/Volumes/NAS")) == nil)
        #expect(autoResumedCount == 1)
    }

    private struct ShareFixture {
        static let shareRoot = "/Volumes/NAS"
        let root: URL
        let store: ContainerMountStore
        let mountPoint: URL
        let secondMountPoint: URL

        var pauses: DiskEjectionPauseStore { .init(directory: root) }

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("DiskEjectionShareTests-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            store = ContainerMountStore(fileURL: root.appendingPathComponent("container-mounts.plist"))
            mountPoint = root.appendingPathComponent("container")
            secondMountPoint = root.appendingPathComponent("container-2")
        }
        func remove() { try? FileManager.default.removeItem(at: root) }

        func record(volumeUUID: String, mountPoint: URL, imagePath: String,
                    imageHealth: SparseBundleHealthState = .clean) -> ContainerMountRecord {
            ContainerMountRecord(appName: "Fixture", bundleIdentifier: "com.example.app",
                dataDirType: DataDirType.containers.rawValue, mountPointPath: mountPoint.path,
                volumeUUID: volumeUUID, volumeName: "AppPorts-Fixture",
                externalRootPath: Self.shareRoot, backingEngine: .sparseBundle,
                imagePath: imagePath, imageHealth: imageHealth)
        }

        func service(
            engine: ShareEngine,
            state: ShareMountState,
            calls: Calls,
            writerError: Error? = nil,
            networkSessions: @escaping @Sendable () throws -> [DiskUtility.NetworkMountSession] = {
                [DiskUtility.NetworkMountSession(
                    mountPath: Self.shareRoot,
                    mountSource: "//alice@nas.local/Share",
                    fsType: "smbfs",
                    sessionID: "boot-1:50:1",
                    sanitizedShareURL: "smb://alice@nas.local/Share"
                )]
            }
        ) -> DiskEjectionService {
            let directory = root
            return DiskEjectionService(
                store: store,
                inventory: {
                    Issue.record("Network share ejection must not query physical disk inventory")
                    throw DiskEjectionError.unavailable
                },
                networkMountSessions: networkSessions,
                networkShareRoot: { url in
                    DiskEjectionController.path(url.path, isWithin: Self.shareRoot) ? Self.shareRoot : nil
                },
                requestFinderEject: { url in
                    engine.recordEvent("finder:\(url.path)")
                    await calls.append(url.path)
                },
                selectedImage: { nil },
                sparseBundleEngine: engine,
                writerCheck: { url, _ in
                    engine.recordEvent("writer:\(url.path)")
                    let snapshot = try DiskEjectionPauseStore(directory: directory).snapshot()
                    engine.recordWriterCheck(pausePersisted: !snapshot.images.isEmpty)
                    if let writerError { throw writerError }
                },
                lockOfflineMountPoint: { engine.recordLockedPath($0.path) },
                isMountPoint: { state.isMounted($0) }
            )
        }
    }

    private struct Fixture {
        let root: URL
        let store: ContainerMountStore
        var pauses: DiskEjectionPauseStore { .init(directory: root) }
        var disk: DiskUtility {
            DiskUtility(runner: InfoRunner(), ejectionInventory: { .init(disks: [DiskEjectionTests.media()]) }, administratorRunner: nil)
        }
        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("DiskEjectionTests-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            store = ContainerMountStore(fileURL: root.appendingPathComponent("container-mounts.plist"))
        }
        func remove() { try? FileManager.default.removeItem(at: root) }
    }
    private struct InfoRunner: ShellCommandRunning {
        func run(executable: String, arguments: [String], timeout: TimeInterval) async throws -> ShellCommandResult {
            guard arguments.starts(with: ["info", "-plist"]), let target = arguments.last else {
                throw DiskEjectionError.unavailable
            }
            guard [DiskEjectionTests.main, DiskEjectionTests.data, "/Volumes/USB", "/tmp/container"].contains(target) else {
                let errorPlist: [String: Any] = [
                    "Error": true,
                    "ErrorMessage": "Could not find disk: \(target)",
                    "ExitCode": 1
                ]
                return ShellCommandResult(status: 1,
                    standardOutput: try PropertyListSerialization.data(fromPropertyList: errorPlist, format: .xml, options: 0),
                    standardError: Data(), timedOut: false)
            }
            let isData = target == DiskEjectionTests.data || target == "/tmp/container"
            let info: [String: Any] = ["DeviceIdentifier": isData ? "disk7s2" : "disk7s1",
                "VolumeUUID": isData ? DiskEjectionTests.data : DiskEjectionTests.main,
                "VolumeName": "USB", "FilesystemType": "apfs", "APFSContainerReference": "disk7",
                "MountPoint": isData ? "/tmp/container" : "/Volumes/USB"]
            return ShellCommandResult(status: 0, standardOutput: try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0),
                standardError: Data(), timedOut: false)
        }
    }
}
