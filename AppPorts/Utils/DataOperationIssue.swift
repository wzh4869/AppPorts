import Darwin
import Foundation

enum DataOperationIssue {
    static func needsAccessPermission(_ error: Error, depth: Int = 0) -> Bool {
        guard depth < 6 else { return false }
        switch error {
        case DataOperationSafety.Failure.accessDenied:
            return true
        case ContainerVolumeMigrator.AutomaticRecoveryError.restored(let operation, _):
            return needsAccessPermission(operation, depth: depth + 1)
        case ContainerVolumeMigrator.AutomaticRecoveryError.incomplete(let operation, let recovery):
            return needsAccessPermission(operation, depth: depth + 1) || needsAccessPermission(recovery, depth: depth + 1)
        case ContainerVolumeMigrator.MigrationError.copyFailed(let underlying):
            return needsAccessPermission(underlying, depth: depth + 1)
        case ContainerVolumeMigrator.MigrationError.ownershipRollbackFailed(_, let operation, let rollback):
            return needsAccessPermission(operation, depth: depth + 1) || needsAccessPermission(rollback, depth: depth + 1)
        case DiskUtility.Failure.administratorPromptCancelled, DiskUtility.Failure.privilegeRequired:
            return false
        default: break
        }
        let value = error as NSError
        if value.domain == NSPOSIXErrorDomain, [Int(EACCES), Int(EPERM)].contains(value.code) { return true }
        if value.domain == NSCocoaErrorDomain,
           [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains(value.code) { return true }
        if let underlying = value.userInfo[NSUnderlyingErrorKey] as? Error,
           needsAccessPermission(underlying, depth: depth + 1) { return true }
        let message = error.localizedDescription.lowercased()
        return message.contains("operation not permitted")
            || message.contains("permission denied")
            || message.contains("restricted by sandbox")
            || message.contains("(-69464)")
    }

    /// 穿透恢复包装错误，提取因进程占用（文件句柄或活跃 Unix socket）而被阻断的目标路径，
    /// 供失败弹窗一键唤起 `WriterInterventionPanel` 结束占用进程后重试。
    static func occupiedPath(_ error: Error, depth: Int = 0) -> String? {
        guard depth < 6 else { return nil }
        switch error {
        case DataOperationSafety.Failure.writers(let path, _),
             DataOperationSafety.Failure.volumeHolders(let path, _):
            return path
        case ContainerVolumeMigrator.AutomaticRecoveryError.restored(let operation, _):
            return occupiedPath(operation, depth: depth + 1)
        case ContainerVolumeMigrator.AutomaticRecoveryError.incomplete(let operation, let recovery):
            return occupiedPath(operation, depth: depth + 1) ?? occupiedPath(recovery, depth: depth + 1)
        case ContainerVolumeMigrator.MigrationError.copyFailed(let underlying),
             ContainerVolumeMigrator.MigrationError.switchFailed(let underlying):
            return occupiedPath(underlying, depth: depth + 1)
        case ContainerVolumeMigrator.MigrationError.ownershipRollbackFailed(_, let operation, let rollback):
            return occupiedPath(operation, depth: depth + 1) ?? occupiedPath(rollback, depth: depth + 1)
        case DataDirError.copyFailed(let underlying):
            return occupiedPath(underlying, depth: depth + 1)
        default: break
        }
        if let underlying = (error as NSError).userInfo[NSUnderlyingErrorKey] as? Error {
            return occupiedPath(underlying, depth: depth + 1)
        }
        return nil
    }
}
