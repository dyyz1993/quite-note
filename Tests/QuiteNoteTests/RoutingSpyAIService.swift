import Foundation
@testable import QuiteNote

/// 记录文本和图片请求。回写测试可指定结果，路由测试默认模拟失败。
final class RoutingSpyAIService: AIServiceProtocol {
    typealias Completion = (Result<SummaryResult, Error>) -> Void
    var response: Result<SummaryResult, Error>?
    private(set) var imageContextIDs: [String] = []
    private(set) var textContextIDs: [String] = []

    private func respondToText(_ id: String?, completion: Completion) {
        textContextIDs.append(id ?? "")
        completion(response ?? .failure(NSError(domain: "test", code: 1)))
    }

    func summarize(contextId: String?, titleLimit: Int, summaryLimit: Int, content: String,
                   existingTags: [String], completion: @escaping Completion) {
        respondToText(contextId, completion: completion)
    }

    func summarize(contextId: String?, titleLimit: Int, summaryLimit: Int, content: String,
                   existingTags: [String], systemPrompt: String?, userPrompt: String?,
                   completion: @escaping Completion) {
        respondToText(contextId, completion: completion)
    }

    func summarizeSingle(contextId: String?, _ content: String, existingTags: [String],
                         completion: @escaping Completion) {
        respondToText(contextId, completion: completion)
    }

    func summarizeImage(contextId: String?, titleLimit: Int, summaryLimit: Int, content: String,
                        imagePath: String, existingTags: [String], completion: @escaping Completion) {
        imageContextIDs.append(contextId ?? "")
        completion(response ?? .failure(NSError(domain: "test", code: 2)))
    }
}
