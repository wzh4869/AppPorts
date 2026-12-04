import Foundation
import Testing
@testable import AppPorts

@Suite("DataOperationIssue access permission detection")
struct DataOperationIssueTests {
    @Test("Recognizes diskutil APFS volume creation sandbox restriction (-69464)")
    func recognizesDiskutilSandboxRestriction() {
        let diskutilError = DiskUtility.Failure.commandFailed(
            command: "diskutil apfs addVolume disk7 APFS AppPorts-Gradle-aa2244 -nomount",
            output: """
            Will export new APFS Volume "AppPorts-Gradle-aa2244" from APFS Container Reference disk7
            Error starting APFS Volume creation: This operation is restricted by Sandbox; check your settings in System Settings > Privacy & Security > Files and Folders (-69464)
            """
        )

        #expect(DataOperationIssue.needsAccessPermission(diskutilError))

        let wrapped = ContainerVolumeMigrator.AutomaticRecoveryError.restored(
            operation: diskutilError,
            retainedDetails: ""
        )
        #expect(DataOperationIssue.needsAccessPermission(wrapped))
    }

    @Test("Recognizes POSIX EPERM and EACCES while ignoring unrelated errors and user cancellations")
    func distinguishesPermissionErrorsFromOtherFailures() {
        let eperm = NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))
        let eacces = NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))
        let noSpace = DiskUtility.Failure.commandFailed(
            command: "diskutil apfs addVolume disk7 APFS AppPorts-Demo -nomount",
            output: "Error starting APFS Volume creation: Insufficient space (-69519)"
        )

        #expect(DataOperationIssue.needsAccessPermission(eperm))
        #expect(DataOperationIssue.needsAccessPermission(eacces))
        #expect(!DataOperationIssue.needsAccessPermission(DiskUtility.Failure.administratorPromptCancelled(command: "diskutil")))
        #expect(!DataOperationIssue.needsAccessPermission(DiskUtility.Failure.privilegeRequired(command: "diskutil")))
        #expect(!DataOperationIssue.needsAccessPermission(noSpace))
    }
}
