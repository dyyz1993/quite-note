import XCTest
import AppKit
import SwiftUI
@testable import QuiteNote

/// 编辑器首次聚焦的时机（issue #236：新建文字框后编辑框在、却一直不聚焦，直接打字打不进去）。
/// 根因是首次聚焦只在「下一个消息循环」做一次，那一下可能赶在视图进窗口之前；兜底又依赖 SwiftUI 再刷新一次。
/// 这里在真窗口上验：编辑框是什么时候进窗口的，就得在那个时候之后自己拿到焦点
@MainActor
final class AnnotationTextFirstFocusTests: XCTestCase {

    private var manager: V2PrimaryScreenStateManager {
        V2PrimaryScreenStateManager.shared
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }

    private func makeEditor(text: String = "字") -> AnnotationTextView {
        AnnotationTextEditorView.makeTextView(initialText: text, fontSize: 20, color: .red, containerWidth: 200)
    }

    private func makeCoordinator() -> AnnotationTextEditorView.Coordinator {
        AnnotationTextEditorView.Coordinator(
            AnnotationTextEditorView(initialText: "字", fontSize: 20, color: .red, containerWidth: 200,
                                     elementID: UUID(), boxSize: .constant(CGSize(width: 100, height: 35)),
                                     stateManager: manager, onFinish: { _, _ in }))
    }

    /// 等主队列上已经排着的活干完（聚焦是排到主队列上做的）
    private func drainMainQueue() {
        let drained = expectation(description: "主队列排空")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 2)
    }

    /// 出事的那种顺序：建出来的时候不在窗口里，之后才被放进去
    func testEditorFocusesAfterMovingIntoWindowEvenIfItWasCreatedOutsideOne() {
        let view = makeEditor()
        let coordinator = makeCoordinator()
        AnnotationTextEditorView.attachFirstFocus(view, coordinator: coordinator)
        drainMainQueue()
        XCTAssertFalse(coordinator.hasFocusedOnce, "还没进窗口：聚焦不该算完成")

        let window = makeWindow()
        window.contentView?.addSubview(view)      // 编辑框这时才被放进窗口
        drainMainQueue()

        XCTAssertTrue(coordinator.hasFocusedOnce, "进了窗口就要聚焦完成，不等 SwiftUI 再刷新一次")
        XCTAssertTrue(window.firstResponder === view, "编辑框要自己成为第一响应者")
        XCTAssertEqual(view.selectedRange(), NSRange(location: 1, length: 0), "聚焦后插入点在末尾")
    }

    /// 顺利的那种顺序：接上聚焦时视图已经在窗口里，下一个消息循环聚焦
    func testEditorAlreadyInWindowFocusesOnNextLoop() {
        let window = makeWindow()
        let view = makeEditor()
        window.contentView?.addSubview(view)
        let coordinator = makeCoordinator()
        AnnotationTextEditorView.attachFirstFocus(view, coordinator: coordinator)
        drainMainQueue()

        XCTAssertTrue(coordinator.hasFocusedOnce)
        XCTAssertTrue(window.firstResponder === view)
    }

    /// 已经聚焦过的不再抢（同一个视图后来又被挪进别的窗口也不抢）
    func testFocusedEditorIsNotRefocused() {
        let view = makeEditor()
        let coordinator = makeCoordinator()
        coordinator.hasFocusedOnce = true
        AnnotationTextEditorView.attachFirstFocus(view, coordinator: coordinator)
        makeWindow().contentView?.addSubview(view)
        drainMainQueue()

        XCTAssertTrue(coordinator.hasFocusedOnce)
        XCTAssertFalse(view.window?.firstResponder === view, "已经聚焦过的编辑框不该再抢第一响应者")
    }

    /// 窗口不肯（没有窗口）时不算聚焦完成，后面还有机会
    func testFocusWithoutWindowIsNotCounted() {
        let view = makeEditor()
        let selectionBefore = view.selectedRange()
        XCTAssertFalse(AnnotationTextFirstFocus.focus(view, in: nil))
        XCTAssertEqual(view.selectedRange(), selectionBefore, "没聚焦成功就不动插入点（建出来时插入点在哪就还在哪）")
    }
}
