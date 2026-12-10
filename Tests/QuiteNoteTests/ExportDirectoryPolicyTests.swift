import XCTest
@testable import QuiteNote

/// 自动导出的目录来源（#198）：录完 / 截完就落盘，不再被「选目录」面板打断。
/// 纯逻辑，不碰磁盘和偏好。
final class ExportDirectoryPolicyTests: XCTestCase {
    private typealias Source = ExportDirectoryPolicy.Source

    /// 选过目录且授权有效：用选的
    func testSelectedDirectoryIsUsed() {
        XCTAssertEqual(
            ExportDirectoryPolicy.automaticSource(hasSelectedDirectory: true, authorizationValid: true, isSandboxed: false),
            Source.configured)
        XCTAssertEqual(
            ExportDirectoryPolicy.automaticSource(hasSelectedDirectory: true, authorizationValid: true, isSandboxed: true),
            Source.configured)
    }

    /// 选过但授权失效：必须重新问，不能悄悄写到别处
    func testStaleAuthorizationAsksAgain() {
        XCTAssertEqual(
            ExportDirectoryPolicy.automaticSource(hasSelectedDirectory: true, authorizationValid: false, isSandboxed: false),
            Source.askUser)
    }

    /// 非沙盒、没选过：默认「下载」——这就是首录不再被面板打断的那条
    func testNonSandboxedWithoutSelectionDefaultsToDownloads() {
        XCTAssertEqual(
            ExportDirectoryPolicy.automaticSource(hasSelectedDirectory: false, authorizationValid: false, isSandboxed: false),
            Source.defaultDownloads)
    }

    /// 沙盒里「下载」会解析到容器目录：没选过照旧问，绝不猜路径
    func testSandboxedWithoutSelectionStillAsks() {
        XCTAssertEqual(
            ExportDirectoryPolicy.automaticSource(hasSelectedDirectory: false, authorizationValid: false, isSandboxed: true),
            Source.askUser)
    }
}
