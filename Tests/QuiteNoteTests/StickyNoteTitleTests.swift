import XCTest
@testable import QuiteNote

/// 便利贴标题（issue #246）：存储、改标题、记录标题跟着走、从记录带回
@MainActor
final class StickyNoteTitleTests: StickyNoteTestCase {
    private var manager: StickyNoteManager!
    private var store: RecordStore!
    private var createdRecords: [QuiteNote.Record] = []

    override func setUp() {
        super.setUp()
        manager = warmUpStickyManager()
        store = makeIsolatedStore()
        manager.recordStore = store
    }

    override func tearDown() {
        manager.recordStore = nil
        for record in createdRecords { store.delete(record) }
        createdRecords = []
        manager = nil
        store = nil
        super.tearDown()
    }

    private func decode(_ json: String) throws -> [StickyNoteModel] {
        try JSONDecoder().decode([StickyNoteModel].self, from: Data(json.utf8))
    }

    private func addNote(_ content: String, title: String? = nil, syncRecordId: UUID? = nil) -> StickyNoteModel {
        let note = StickyNoteModel(pages: [StickyNotePage(content: content)], syncRecordId: syncRecordId, title: title)
        manager.notes.append(note)
        return note
    }

    // MARK: - 存储

    func testNotesSavedBeforeTitlesExistedDecodeWithoutATitle() throws {
        let legacy = """
        [{"id":"\(UUID().uuidString)","pages":[{"content":"旧便利贴"}],"currentPageIndex":0,
         "frame":[[100,200],[300,200]],"opacity":0.95}]
        """
        let note = try decode(legacy)[0]
        XCTAssertNil(note.title)
        XCTAssertEqual(StickyNoteCaption.caption(title: note.title, pages: note.pages, currentPageIndex: 0).text, "旧便利贴", "旧便签的蒙层仍取第一行")
    }

    func testWronglyTypedOrNullTitleIsTolerated() throws {
        for bad in ["null", "42", "[]"] {
            let note = try decode("[{\"pages\":[{\"content\":\"x\"}],\"title\":\(bad)}]")[0]
            XCTAssertNil(note.title, "title 为 \(bad) 时算没填")
        }
        XCTAssertEqual(try decode("[{\"pages\":[{\"content\":\"x\"}],\"title\":\"周会\"}]")[0].title, "周会")
    }

    func testTitleRoundTripsThroughStorage() throws {
        let note = StickyNoteModel(title: "周会记录")
        let data = try JSONEncoder().encode([note])
        XCTAssertEqual(try JSONDecoder().decode([StickyNoteModel].self, from: data)[0].title, "周会记录")
    }

    // MARK: - 改标题

    func testSetTitleIsStoredAsASingleLine() {
        let note = addNote("正文", title: "旧标题")
        manager.setTitle(noteID: note.id, title: "  周会\n记录  ")
        XCTAssertEqual(manager.notes.first { $0.id == note.id }?.title, "周会 记录")
    }

    func testClearingTheTitleFallsBackToTheFirstLine() {
        let note = addNote("正文", title: "旧标题")
        manager.setTitle(noteID: note.id, title: "  \n ")
        XCTAssertNil(manager.notes.first { $0.id == note.id }?.title)
    }

    func testCaptionPrefersTheTitle() {
        let note = StickyNoteModel(pages: [StickyNotePage(content: "第一行正文")], title: "周会记录")
        let caption = StickyNoteCaption.caption(title: note.title, pages: note.pages, currentPageIndex: 0)
        XCTAssertEqual(caption.text, "周会记录")
        XCTAssertEqual(caption.source, .title)
    }

    // MARK: - 记录标题

    func testRecordTitleFollowsTheUserTitleOnceSynced() throws {
        let note = addNote("正文第一行", title: "周会记录")
        guard case .success(let recordID) = manager.syncToRecord(noteID: note.id) else {
            return XCTFail("同步应成功")
        }
        drainMainQueue()
        createdRecords.append(contentsOf: store.records.filter { $0.id == recordID })
        XCTAssertEqual(try RecordRepository().find(id: recordID)?.title, "周会记录")
    }

    func testRecordTitleStillFollowsTheFirstLineWithoutAUserTitle() throws {
        let note = addNote("正文第一行")
        guard case .success(let recordID) = manager.syncToRecord(noteID: note.id) else {
            return XCTFail("同步应成功")
        }
        drainMainQueue()
        createdRecords.append(contentsOf: store.records.filter { $0.id == recordID })
        XCTAssertEqual(try RecordRepository().find(id: recordID)?.title, "正文第一行")
    }

    func testChangedTitleReachesTheRecordOnTheNextSync() throws {
        let note = addNote("正文", title: "旧标题")
        guard case .success(let recordID) = manager.syncToRecord(noteID: note.id) else {
            return XCTFail("同步应成功")
        }
        drainMainQueue()
        manager.setTitle(noteID: note.id, title: "新标题")
        _ = manager.syncToRecord(noteID: note.id)
        XCTAssertEqual(try RecordRepository().find(id: recordID)?.title, "新标题")
        createdRecords.append(contentsOf: store.records.filter { $0.id == recordID })
    }

    // MARK: - 从记录带回

    func testOpeningARecordKeepsATitleTheUserSet() {
        let note = StickyNoteManager.makeNote(
            from: Record(id: UUID(), title: "周会记录", content: "正文第一行", createdAt: Date(), hash: "t-\(UUID())", type: .note),
            defaultFrame: StickyNoteModel.defaultFrame
        )
        XCTAssertEqual(note.title, "周会记录")
    }

    func testOpeningAnOldRecordDoesNotInventATitle() {
        // 旧便签的记录标题一直是「第 1 页第一行」：这不是用户另填的标题
        let note = StickyNoteManager.makeNote(
            from: Record(id: UUID(), title: "正文第一行", content: "正文第一行", createdAt: Date(), hash: "t-\(UUID())", type: .note),
            defaultFrame: StickyNoteModel.defaultFrame
        )
        XCTAssertNil(note.title, "和首行一样的记录标题不算用户填的标题")
    }

    func testOpeningABlankRecordDoesNotInventATitle() {
        let note = StickyNoteManager.makeNote(
            from: Record(id: UUID(), title: "便签", content: "", createdAt: Date(), hash: "t-\(UUID())", type: .note),
            defaultFrame: StickyNoteModel.defaultFrame
        )
        XCTAssertNil(note.title)
    }
}
