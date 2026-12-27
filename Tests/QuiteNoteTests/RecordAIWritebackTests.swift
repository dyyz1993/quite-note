import Combine
import XCTest
@testable import QuiteNote

@MainActor
final class RecordAIWritebackTests: StickyNoteTestCase {
    private let response = SummaryResult(
        title: "标题", summary: "摘要", confidence: 0.75,
        tags: [" #swift ", "swift", "#ai"], keywords: [" test ", " #swift "]
    )

    /// 预置一条跳过 AI 的记录，等首屏落地，避免后台查询覆盖刚写入的结果。
    private func makeFixture() -> (RecordStore, RecordRepository, RoutingSpyAIService) {
        let seed = Record(id: UUID(), content: "保留", createdAt: Date(), hash: "seed", skipAI: true)
        let (store, repository, _) = makePrivateStore(initialRecords: [seed])
        let service = RoutingSpyAIService()
        service.response = .success(response)
        store.enableAI = true
        store.summaryTrigger = 5
        store.attachAI(service: service)
        return (store, repository, service)
    }

    private func assertWriteback(_ status: String, id: UUID, store: RecordStore, repository: RecordRepository,
                                 file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(waitUntil(timeout: 30) {
            store.record(id: id)?.aiStatus == status && (try? repository.find(id: id))?.aiStatus == status
        }, "内存和数据库应同时更新到 " + status, file: file, line: line)
    }

    func testNewSummaryAndFailedRetryKeepFieldsInMemoryAndDatabase() throws {
        let (store, repository, service) = makeFixture()
        let record = try XCTUnwrap(store.addRecord(content: "这段文字会触发总结", hash: "new", synchronousSave: true))
        let id = record.id
        assertWriteback("success", id: id, store: store, repository: repository)
        XCTAssertTrue(store.shouldShowAISuccessAnimation())
        XCTAssertFalse(store.shouldShowAISuccessAnimation())

        service.response = .failure(NSError(domain: "test", code: 1))
        store.resummarize(record: record)
        XCTAssertEqual(store.record(id: id)?.aiStatus, "pending")
        assertWriteback("fail", id: id, store: store, repository: repository)
        XCTAssertFalse(store.shouldShowAISuccessAnimation())
        for result in [store.record(id: id), try repository.find(id: id)] {
            XCTAssertEqual(result?.title, response.title)
            XCTAssertEqual(result?.summary, response.summary)
            XCTAssertEqual(result?.summaryConfidence, response.confidence)
            XCTAssertEqual(result?.tags, Array(Set(record.tags + ["swift", "ai"])).sorted())
            XCTAssertEqual(result?.keywords, ["#test", "#swift"])
        }
    }

    func testExistingRecordUpdatesSilentlyAndKeepsOmittedFields() throws {
        let (store, repository, service) = makeFixture()
        // 新增短文本会同步 AI 开关和阈值，但不会发出请求。
        let short = try XCTUnwrap(store.addRecord(content: "短", hash: "short", synchronousSave: true))
        XCTAssertTrue(waitUntil { store.record(id: short.id) != nil })
        service.response = .success(SummaryResult(title: "新标题", summary: "摘要", confidence: 1,
                                                  tags: nil, keywords: nil))
        let record = Record(id: UUID(), content: "这是一条已有记录", createdAt: Date(), hash: "existing",
                            tags: ["manual"], keywords: ["#saved"])
        store.addExistingRecord(record)
        assertWriteback("success", id: record.id, store: store, repository: repository)
        XCTAssertEqual(store.record(id: record.id)?.title, "新标题")
        XCTAssertEqual(store.record(id: record.id)?.tags, ["manual"])
        XCTAssertEqual(try repository.find(id: record.id)?.keywords, ["#saved"])
        XCTAssertNil(store.lastAISuccessAt)
        XCTAssertFalse(store.shouldShowAISuccessAnimation())
    }

    func testSkippedSingleSummaryDoesNotWriteAResult() throws {
        let (store, repository, service) = makeFixture()
        let short = try XCTUnwrap(store.addRecord(content: "短", hash: "skip", synchronousSave: true))
        XCTAssertTrue(waitUntil { store.record(id: short.id) != nil })
        store.resummarize(record: short)
        drainMainQueue()
        XCTAssertTrue(service.textContextIDs.isEmpty)
        XCTAssertNil(try repository.find(id: short.id)?.aiStatus)
        XCTAssertFalse(store.shouldShowAISuccessAnimation())
    }

    func testBatchMarksPendingBeforeSuccessAndSkipsExcludedRecords() throws {
        let (store, repository, service) = makeFixture()
        let record = try XCTUnwrap(store.addRecord(content: "短", hash: "batch", synchronousSave: true))
        let id = record.id
        XCTAssertTrue(waitUntil { store.record(id: id) != nil })
        var states: [String] = []
        let subscription = store.$records.compactMap { $0.first { $0.id == id }?.aiStatus }
            .removeDuplicates().sink { states.append($0) }
        defer { subscription.cancel() }
        store.bulkResummarize()
        assertWriteback("success", id: id, store: store, repository: repository)
        XCTAssertEqual(states, ["pending", "success"])
        XCTAssertEqual(service.textContextIDs, [id.uuidString])
        XCTAssertEqual(store.record(id: id)?.tags, Array(Set(record.tags + ["swift", "ai"])).sorted())
        XCTAssertEqual(try repository.find(id: id)?.keywords, ["#test", "#swift"])
        XCTAssertTrue(store.shouldShowAISuccessAnimation())
    }

    func testLateOCRTriggersSummaryAndPersistsRecognizedText() throws {
        let (store, repository, service) = makeFixture()
        let image = try XCTUnwrap(store.addRecord(content: "", hash: "image", type: .image,
                                                  skipAI: true, synchronousSave: true))
        XCTAssertTrue(waitUntil { store.record(id: image.id) != nil })
        XCTAssertTrue(service.textContextIDs.isEmpty)
        store.updateImageOCRContent(id: image.id, content: "后来识别出的文字")
        XCTAssertEqual(store.record(id: image.id)?.aiStatus, "pending")
        assertWriteback("success", id: image.id, store: store, repository: repository)
        XCTAssertEqual(try repository.find(id: image.id)?.content, "后来识别出的文字")
        XCTAssertEqual(store.record(id: image.id)?.skipAI, false)
        XCTAssertEqual(service.textContextIDs, [image.id.uuidString])
        XCTAssertTrue(store.shouldShowAISuccessAnimation())
    }

    func testEmptyTagsKeepRecordTagsAndKeywordsAreLimitedToTenInOrder() {
        let value = SummaryResult(title: "", summary: "", confidence: 0, tags: [],
                                  keywords: (0...11).map { " #\($0) " })
        let update = RecordAIUpdate(result: .success(value), recordTags: ["b", "a", "b"])
        guard case .success(_, _, _, let tags, let keywords) = update else { return XCTFail() }
        XCTAssertEqual(tags, ["a", "b"])
        XCTAssertEqual(keywords, (0..<10).map { "#\($0)" })
    }
}
