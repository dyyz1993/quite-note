import XCTest
@testable import QuiteNote

/// 左侧类型图标的悬停说明：每个类型都要有一句互不相同的「这类记录从哪来」，
/// 筛选的两种状态各有文案；两份字符串表都要带全这些键
/// （测试进程里 L() 取不到 lproj、会退回英文 fallback，所以文案本身从字符串表文件里读）
final class SidebarHoverLabelTests: XCTestCase {

    private let hoverKeysByType: [(RecordType, String)] = [
        (.text, "filter.text.hint"),
        (.url, "filter.link.hint"),
        (.image, "filter.image.hint"),
        (.screenshot, "filter.screenshot.hint"),
        (.file, "filter.file.hint"),
        (.folder, "filter.folder.hint"),
        (.note, "filter.sticky.hint"),
        (.video, "recordType.video.hint"),
    ]

    func testEveryTypeExplainsWhereItsRecordsComeFrom() {
        XCTAssertEqual(Set(hoverKeysByType.map(\.0)), Set(RecordType.allCases), "新增类型时要一起补悬停说明")
        for type in RecordType.allCases {
            XCTAssertFalse(type.localizedHoverDescription.isEmpty, "\(type) 缺少悬停说明")
        }
        let descriptions = RecordType.allCases.map(\.localizedHoverDescription)
        XCTAssertEqual(Set(descriptions).count, descriptions.count,
                       "两个类型的说明撞车了：\(zip(RecordType.allCases, descriptions))")
    }

    func testHoverDescriptionIsNotJustTheTypeNameRepeated() {
        for (type, _) in hoverKeysByType {
            XCTAssertNotEqual(type.localizedHoverDescription, type.localizedName,
                              "\(type) 的说明只是把名称又写了一遍，没讲清图标含义")
        }
    }

    func testStateHintDiffersBetweenFilteredAndUnfiltered() {
        let unfiltered = SidebarHoverLabel.stateHint(isSelected: false)
        let filtered = SidebarHoverLabel.stateHint(isSelected: true)
        XCTAssertFalse(unfiltered.isEmpty)
        XCTAssertFalse(filtered.isEmpty)
        XCTAssertNotEqual(unfiltered, filtered, "筛选中与未筛选的状态提示必须不一样")
    }

    func testAccessibilityTitleKeepsTheFormerTooltipWording() {
        XCTAssertEqual(SidebarFilterButton.accessibilityTitle(typeName: "截图", isSelected: false), "筛选截图")
        XCTAssertEqual(SidebarFilterButton.accessibilityTitle(typeName: "截图", isSelected: true), "取消筛选截图")
    }

    func testHoverStringsExistInBothLocalizationTables() throws {
        let tables = try LocalizationTables.read()
        let required = hoverKeysByType.map(\.1) + ["sidebar.hover.filter", "sidebar.hover.filtered"]
        for (language, table) in tables {
            for key in required {
                XCTAssertFalse(table[key]?.isEmpty ?? true, "\(language) 缺少 \(key)")
            }
        }
        // 相机图标是「截图」而不是拍照：说明里必须点明是截图工具
        XCTAssertEqual(tables["zh-Hans"]?["filter.screenshot.hint"], "用截图工具截的图")
    }
}

/// 从源码目录读两份 Localizable.strings（测试进程的 Bundle.main 不是 App，L() 读不到 lproj）
enum LocalizationTables {
    static func read(languages: [String] = ["zh-Hans", "en"]) throws -> [String: [String: String]] {
        let packageRoot = URL(fileURLWithPath: #filePath)          // …/Tests/QuiteNoteTests/X.swift
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let regex = try NSRegularExpression(pattern: #"^"([^"]+)"\s*=\s*"(.*)";$"#)
        var result: [String: [String: String]] = [:]
        for language in languages {
            let url = packageRoot.appendingPathComponent("Sources/QuiteNote/Resources/Localization/\(language).lproj/Localizable.strings")
            var table: [String: String] = [:]
            for rawLine in try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n") {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                guard let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                      let keyRange = Range(match.range(at: 1), in: line),
                      let valueRange = Range(match.range(at: 2), in: line) else { continue }
                table[String(line[keyRange])] = String(line[valueRange])
            }
            result[language] = table
        }
        return result
    }
}
