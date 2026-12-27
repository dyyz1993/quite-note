import XCTest
import AppKit
import CoreData
import QuiteNoteSharedStorage
@testable import QuiteNote

/// 数据隔离红线：测试进程启动时把存储根重定向到临时目录
/// 必须在任何存储单例（FileCoordinator / CoreDataStack / DiagnosticCenter）首次访问前调用
enum TestStorageIsolation {
    static let activate: Void = {
        let root = NSTemporaryDirectory() + "qn-isolated-storage-\(UUID().uuidString)"
        setenv("QN_TEST_STORAGE_ROOT", root, 1)
        print("🧪 测试存储隔离已激活: \(root)")
    }()

    /// 每个需要写入的用例独占一份 SQLite，避免清空其他用例的剪贴板历史。
    static func makeClipboardPersistence(for testCase: XCTestCase) -> ClipboardHistoryPersistence {
        activate
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("qn-clipboard-test-\(UUID().uuidString)", isDirectory: true)
        let persistence = ClipboardHistoryPersistence(
            databaseURL: root.appendingPathComponent("ClipboardHistory.sqlite")
        )
        testCase.addTeardownBlock {
            // Finish queued context work, close SQLite through Core Data, then
            // remove the files. Unlinking an open WAL store causes later I/O errors.
            let context = persistence.context
            await context.perform(schedule: .enqueued) { context.reset() }
            let coordinator = persistence.container.persistentStoreCoordinator
            try coordinator.performAndWait {
                for store in coordinator.persistentStores {
                    try coordinator.remove(store)
                }
            }
            try FileManager.default.removeItem(at: root)
        }
        return persistence
    }
}

/// 守卫测试：确保测试进程中的所有存储都落在隔离目录，绝不触碰真实生产数据
final class StorageIsolationTests: XCTestCase {

    override func setUp() {
        super.setUp()
        TestStorageIsolation.activate
    }

    func testClipboardHistoryOpensItsOwnStoreInTestRoot() throws {
        let root = try XCTUnwrap(ProcessInfo.processInfo.environment["QN_TEST_STORAGE_ROOT"])
        let history = ClipboardHistoryPersistence.shared
        XCTAssertNil(history.storageLoadErrorDescription)
        let stores = history.container.persistentStoreCoordinator.persistentStores
        XCTAssertEqual(stores.count, 1)
        let url = try XCTUnwrap(stores.first?.url).resolvingSymlinksInPath()
        XCTAssertEqual(url, history.storeURL.resolvingSymlinksInPath())
        let expectedRoot = URL(fileURLWithPath: root).resolvingSymlinksInPath()
        XCTAssertEqual(url.deletingLastPathComponent().path, expectedRoot.path)
        XCTAssertTrue(["ClipboardHistory.sqlite", "ClipboardHistory-Debug.sqlite"].contains(url.lastPathComponent))
    }

    func testClipboardHistoryKeepsMigrationAndCrossProcessUpdatesEnabled() throws {
        let history = ClipboardHistoryPersistence.shared
        let description = try XCTUnwrap(history.container.persistentStoreDescriptions.first)
        XCTAssertTrue(description.shouldMigrateStoreAutomatically)
        XCTAssertTrue(description.shouldInferMappingModelAutomatically)
        for key in [NSPersistentHistoryTrackingKey, NSPersistentStoreRemoteChangeNotificationPostOptionKey] {
            XCTAssertEqual((description.options[key] as? NSNumber)?.boolValue, true, key)
        }
        XCTAssertTrue(history.context.automaticallyMergesChangesFromParent)
        let policy = try XCTUnwrap(history.context.mergePolicy as? NSMergePolicy)
        XCTAssertEqual(policy.mergeType, .mergeByPropertyObjectTrumpMergePolicyType)
    }

    func testFileCoordinatorUsesIsolatedRoot() {
        let prodRoot = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("com.quitenote.app").path

        let screenshotDir = FileCoordinator.shared.getDirectoryURL(for: .screenshot).path
        XCTAssertFalse(screenshotDir.hasPrefix(prodRoot),
                       "测试中的 FileCoordinator 绝不能指向生产目录，实际: \(screenshotDir)")
        XCTAssertTrue(screenshotDir.contains("qn-isolated-storage"),
                      "应落在 QN_TEST_STORAGE_ROOT 隔离目录内，实际: \(screenshotDir)")
    }

    func testDiagnosticCenterUsesIsolatedRoot() {
        let center = DiagnosticCenter()
        let logDir = center.logDirectoryURL.path
        XCTAssertFalse(logDir.hasPrefix(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!.path),
                       "测试中的日志目录必须离开 Application Support，实际: \(logDir)")
        XCTAssertTrue(logDir.contains("qn-isolated-storage"),
                      "应落在隔离目录内，实际: \(logDir)")
    }
}
