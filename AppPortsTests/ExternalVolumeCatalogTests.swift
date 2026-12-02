import Foundation
import Testing
@testable import AppPorts

@Suite("External volume catalog")
struct ExternalVolumeCatalogTests {
    /// 物理存储名里带着分区号，必须收敛到整块盘；否则同一块盘的多个分区会被列成多项。
    @Test("Physical store identifiers collapse to the whole disk")
    func wholeDiskFromPhysicalStore() {
        #expect(ExternalVolumeCatalog.wholeDiskIdentifier(fromPhysicalStore: "disk4s2") == "disk4")
        #expect(ExternalVolumeCatalog.wholeDiskIdentifier(fromPhysicalStore: "disk11") == "disk11")
        #expect(ExternalVolumeCatalog.wholeDiskIdentifier(fromPhysicalStore: "disk7s1s2") == "disk7")
        #expect(ExternalVolumeCatalog.wholeDiskIdentifier(fromPhysicalStore: "") == nil)
        #expect(ExternalVolumeCatalog.wholeDiskIdentifier(fromPhysicalStore: "rdisk4s2") == nil)
    }
}
