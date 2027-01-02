import Darwin
import Foundation

/// One bounded data-fork write at a time. Callers retain their descriptors and
/// decide whether progress reporting is synchronous or requires an actor hop.
/// This is shared by verified data copies and older-libcopyfile bundle copies.
struct FileDataCopyStream {
    typealias ExtentSeek = @Sendable (Int32, off_t, Int32) -> off_t
    typealias TruncateOperation = @Sendable (Int32, off_t) -> Int32
    static let bufferByteCount = 1_048_576

    private let source: Int32
    private let destination: Int32
    private let size: Int64
    private let path: String
    private let extentSeek: ExtentSeek
    private let truncate: TruncateOperation
    private let startOffset: off_t
    private var offset: off_t = 0
    private var extentEnd: off_t = 0
    private var holes: [(off_t, off_t)] = []
    private var scannedPrefixHoles = false
    private var buffer: [UInt8]
    private var finished = false
    private(set) var usesExtentFallback = false

    /// A transparently compressed file (UF_COMPRESSED) stores a compressed
    /// data stream, and SEEK_DATA/SEEK_HOLE describe those physical extents.
    /// Reading them positionally hands back compressed bytes, so the logical
    /// content never arrives and verification fails. Such files take the plain
    /// sequential path, which decodes on read like any ordinary read(2).
    init(from source: Int32, to destination: Int32, size: Int64, path: String,
         extentSeek: @escaping ExtentSeek = { lseek($0, $1, $2) },
         truncate: @escaping TruncateOperation = { ftruncate($0, $1) },
         isCompressed: Bool = false, startOffset: Int64 = 0) {
        self.source = source
        self.destination = destination
        self.size = size
        self.path = path
        self.extentSeek = extentSeek
        self.truncate = truncate
        self.startOffset = off_t(startOffset)
        usesExtentFallback = isCompressed
        // A resumed copy keeps the already verified prefix in place and only
        // streams the remaining logical range.
        offset = off_t(startOffset)
        buffer = [UInt8](repeating: 0, count: max(1, min(Self.bufferByteCount, Int(clamping: size))))
    }

    /// Returns the logical end of the chunk just written. A nil result means
    /// logical size and sparse holes have also been applied successfully.
    mutating func copyNextChunk() throws -> Int64? {
        guard !finished else { return nil }
        try MigrationExecution.checkpoint()
        if !usesExtentFallback && startOffset > 0 && !scannedPrefixHoles {
            scannedPrefixHoles = true
            try scanPrefixHoles()
        }
        while offset < size {
            if usesExtentFallback || offset < extentEnd {
                let end = usesExtentFallback ? off_t(size) : extentEnd
                let count = try copyChunk(until: end)
                offset += off_t(count)
                return Int64(offset)
            }
            let data = try POSIXRetry.callOffT(checkpoint: { try MigrationExecution.checkpoint() }) {
                extentSeek(source, offset, SEEK_DATA)
            }
            if data < 0 {
                if errno == ENXIO { recordHole(from: offset, to: off_t(size)); offset = off_t(size); break }
                if errno == ENOTSUP || errno == EINVAL || errno == ENOTTY {
                    // HFS+ reports ENOTTY for SEEK_DATA, even on readable ordinary files.
                    // Restart from the resume boundary (0 for fresh copies);
                    // a failed seek never implies EOF.
                    holes.removeAll()
                    offset = startOffset
                    usesExtentFallback = true
                    continue
                }
                throw failure()
            }
            if data > offset { recordHole(from: offset, to: min(data, off_t(size))) }
            let hole = try POSIXRetry.callOffT(checkpoint: { try MigrationExecution.checkpoint() }) {
                extentSeek(source, data, SEEK_HOLE)
            }
            if hole < 0 {
                if errno == ENXIO { throw TreeCopyError.sourceChanged(path) }
                throw failure()
            }
            guard hole > data else { throw TreeCopyError.sourceChanged(path) }
            offset = data
            extentEnd = min(hole, off_t(size))
        }
        try finish()
        finished = true
        return nil
    }

    private mutating func scanPrefixHoles() throws {
        var cursor: off_t = 0
        let limit = min(startOffset, off_t(size))
        while cursor < limit {
            try MigrationExecution.checkpoint()
            let data = try POSIXRetry.callOffT(checkpoint: { try MigrationExecution.checkpoint() }) {
                extentSeek(source, cursor, SEEK_DATA)
            }
            if data < 0 {
                if errno == ENXIO {
                    recordHole(from: cursor, to: limit)
                    break
                }
                if errno == ENOTSUP || errno == EINVAL || errno == ENOTTY {
                    holes.removeAll()
                    usesExtentFallback = true
                    break
                }
                throw failure()
            }
            if data > cursor {
                recordHole(from: cursor, to: min(data, limit))
            }
            if data >= limit { break }
            let hole = try POSIXRetry.callOffT(checkpoint: { try MigrationExecution.checkpoint() }) {
                extentSeek(source, data, SEEK_HOLE)
            }
            if hole < 0 {
                if errno == ENXIO { throw TreeCopyError.sourceChanged(path) }
                throw failure()
            }
            guard hole > data else { throw TreeCopyError.sourceChanged(path) }
            cursor = min(hole, limit)
        }
    }

    private mutating func recordHole(from start: off_t, to end: off_t) {
        guard end > start else { return }
        if let last = holes.last, last.1 >= start {
            holes[holes.count - 1].1 = max(last.1, end)
        } else {
            holes.append((start, end))
        }
    }

    private mutating func copyChunk(until end: off_t) throws -> Int {
        let count: Int
        while true {
            try MigrationExecution.checkpoint()
            let wanted = min(buffer.count, Int(end - offset))
            let read = pread(source, &buffer, wanted, offset)
            if read < 0, errno == EINTR { continue }
            if read < 0 { throw failure() }
            guard read > 0 else { throw TreeCopyError.sourceChanged(path) }
            count = read
            break
        }
        try buffer.withUnsafeBytes { bytes in
            var written = 0
            while written < count {
                try MigrationExecution.checkpoint()
                let result = pwrite(destination, bytes.baseAddress!.advanced(by: written), count - written, offset + off_t(written))
                if result < 0, errno == EINTR { continue }
                guard result > 0 else { throw failure() }
                written += result
            }
        }
        return count
    }

    private func finish() throws {
        try MigrationExecution.checkpoint()
        if startOffset < off_t(size) || !holes.isEmpty {
            guard try POSIXRetry.callInt32(checkpoint: { try MigrationExecution.checkpoint() }, { truncate(destination, size) }) == 0 else {
                throw failure()
            }
        }
        guard !usesExtentFallback, !holes.isEmpty else { return }
        // APFS may eagerly allocate holes during extension. Re-punch only the
        // source's observed gaps, with the same alignment as the data copier.
        var filesystem = statfs()
        guard try POSIXRetry.callInt32(checkpoint: { try MigrationExecution.checkpoint() }, { fstatfs(destination, &filesystem) }) == 0 else {
            throw failure()
        }
        let block = off_t(filesystem.f_bsize)
        guard block > 0 else {
            throw TreeCopyError.unsupportedMetadata(path, details: String(format: "检查目标端存储块大小失败：fstatfs 返回 f_bsize=%@，无法处理稀疏文件。".localized, String(filesystem.f_bsize)))
        }
        for (start, end) in holes {
            let alignedStart = ((start + block - 1) / block) * block
            let alignedEnd = (end / block) * block
            guard alignedEnd > alignedStart else { continue }
            var hole = fpunchhole_t(fp_flags: 0, reserved: 0, fp_offset: alignedStart, fp_length: alignedEnd - alignedStart)
            let punched = try POSIXRetry.callInt32(checkpoint: { try MigrationExecution.checkpoint() }) {
                fcntl(destination, F_PUNCHHOLE, &hole)
            }
            if punched != 0, errno != ENOTSUP, errno != EINVAL { throw failure() }
        }
    }

    private func failure() -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: path])
    }
}
