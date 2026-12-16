import XCTest
@testable import QuiteNote

/// 剪贴板详情里的来源链接（#252）：哪些地址算「能打开」
final class ClipboardLinkLabelTests: XCTestCase {

    func testWebAddressesAreOpenable() {
        XCTAssertEqual(ClipboardLinkLabel.openableURL(from: "https://example.com/a?b=1#c")?.absoluteString, "https://example.com/a?b=1#c")
        XCTAssertEqual(ClipboardLinkLabel.openableURL(from: "HTTP://Example.com")?.host, "Example.com", "scheme 大小写不敏感")
        XCTAssertEqual(ClipboardLinkLabel.openableURL(from: "  https://example.com/x\n")?.path, "/x", "两端的空白去掉")
    }

    func testOtherSchemesAndNonAddressesAreNotHandedToTheSystem() {
        for text in ["file:///Users/x/secret.txt", "javascript:alert(1)", "x-apple.systempreferences:com.apple", "ftp://example.com/a",
                     "example.com/no-scheme", "not a url", "", "https://"] {
            XCTAssertNil(ClipboardLinkLabel.openableURL(from: text), "「\(text)」不能当链接打开")
        }
    }

    func testChineseAndSpacesInTheAddressSurvive() {
        let url = ClipboardLinkLabel.openableURL(from: "https://example.com/搜索?q=一 二")
        XCTAssertEqual(url?.host, "example.com")
        XCTAssertEqual(url?.path, "/搜索")
    }
}
