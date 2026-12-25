//
//  UpdateStaleDownloadTests.swift
//  QuiteNoteTests
//
//  #269：「检查更新」不该被一份早就下载好的旧版本挡住。
//  这里测不依赖 Sparkle 的那部分（商店版风味里也编进来）；和 Sparkle 接线的那一段
//  （UpdateProgressUserDriver 的「发现新版本先过目」）在 UpdateProgressTests 里。
//
//  来历：v1.17.0 发出后，用户在 1.14.0 上点「检查更新…」，装上的是 12-23 就下载好的 1.16.0。
//  被测的纯逻辑先拿已知坏样本证明会红（故意改坏比较方向、把不兼容的条目也算进来），再修回来。
//

import XCTest
@testable import QuiteNote

/// 线上清单的形状（元素名带 sparkle: 前缀、description 里是 CDATA 包着的 HTML），只留四条
private let appcastXML = """
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Quite Note</title>
    <item>
      <title>Version 1.15.0</title>
      <sparkle:version>1.15.0</sparkle:version>
      <sparkle:shortVersionString>1.15.0</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>13.0</sparkle:minimumSystemVersion>
      <enclosure url="https://example.invalid/QuiteNote-1.15.0.dmg" length="12877287" type="application/x-bzip2" sparkle:edSignature="aaa=" />
      <description><![CDATA[<p>快剪 <b>转场</b>吸附 &amp; 一键调响</p>]]></description>
    </item>
    <item>
      <title>Version 1.16.0</title>
      <sparkle:version>1.16.0</sparkle:version>
      <sparkle:shortVersionString>1.16.0</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>13.0</sparkle:minimumSystemVersion>
      <enclosure url="https://example.invalid/QuiteNote-1.16.0.dmg" length="12984269" type="application/x-bzip2" sparkle:edSignature="bbb=" />
      <description><![CDATA[<p>便利贴可以加标题</p>]]></description>
    </item>
    <item>
      <title>Version 1.17.0</title>
      <sparkle:version>1.17.0</sparkle:version>
      <sparkle:shortVersionString>1.17.0</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>13.0</sparkle:minimumSystemVersion>
      <enclosure url="https://example.invalid/QuiteNote-1.17.0.dmg" length="13139398" type="application/x-bzip2" sparkle:edSignature="ccc=" />
      <description><![CDATA[<p>滚动截图</p>]]></description>
    </item>
    <item>
      <title>Version 2.0.0</title>
      <sparkle:version>2.0.0</sparkle:version>
      <sparkle:shortVersionString>2.0.0</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>99.0</sparkle:minimumSystemVersion>
      <enclosure url="https://example.invalid/QuiteNote-2.0.0.dmg" length="1" type="application/x-bzip2" sparkle:edSignature="ddd=" />
    </item>
    <item>
      <title>没有版本号的一条，不算</title>
    </item>
  </channel>
</rss>

"""

private func osVersion(_ major: Int, _ minor: Int = 0) -> OperatingSystemVersion {
    OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0)
}

final class UpdateVersionTests: XCTestCase {
    func testNumericSegmentsCompareAsNumbers() {
        XCTAssertTrue(UpdateVersion.isNewer("1.17.0", than: "1.16.0"), "发版后的那一下：清单里的 1.17.0 比等装的 1.16.0 新")
        XCTAssertFalse(UpdateVersion.isNewer("1.16.0", than: "1.17.0"))
        XCTAssertTrue(UpdateVersion.isNewer("1.10.0", than: "1.9.0"), "10 比 9 大，不是按字符串比")
        XCTAssertTrue(UpdateVersion.isNewer("2.0", than: "1.99.99"))
        XCTAssertFalse(UpdateVersion.isNewer("1.16.0", than: "1.16.0"), "一样 = 不更新")
    }

    func testMissingSegmentsCountAsZero() {
        XCTAssertTrue(UpdateVersion.isSame("1.16", "1.16.0"))
        XCTAssertTrue(UpdateVersion.isSame("1.16.0", "1.16.0.0"))
        XCTAssertTrue(UpdateVersion.isNewer("1.16.1", than: "1.16"))
        XCTAssertFalse(UpdateVersion.isNewer("1.16.0.1", than: "1.16.1"))
    }

    func testNonNumericSegmentsCompareAsText() {
        // 我们的清单里没有这种版本号；只保证不崩、结果确定
        XCTAssertTrue(UpdateVersion.isNewer("1.17.0-beta.2", than: "1.17.0-beta.1"))
        XCTAssertFalse(UpdateVersion.isNewer("", than: "1.0"), "空版本号不算新")
    }
}

final class UpdateAppcastParserTests: XCTestCase {
    private func parse(_ xml: String) -> [UpdateFeedItem] {
        UpdateAppcastParser.parse(Data(xml.utf8))
    }

    func testReadsTheFieldsThatMatterFromARealShapedFeed() {
        let items = parse(appcastXML)
        XCTAssertEqual(items.map(\.version), ["1.15.0", "1.16.0", "1.17.0", "2.0.0"],
                       "四条有版本号的；没有 sparkle:version 的那条不算。CDATA 里的 HTML 不碍事")
        XCTAssertEqual(items[2], UpdateFeedItem(version: "1.17.0", displayVersion: "1.17.0", minimumSystemVersion: "13.0"))
    }

    func testMissingOptionalFieldsFallBack() {
        let xml = "<rss><channel><item><sparkle:version> 9.9 </sparkle:version></item></channel></rss>"
        XCTAssertEqual(parse(xml), [UpdateFeedItem(version: "9.9", displayVersion: "9.9", minimumSystemVersion: nil)],
                       "没写给人看的版本号就用构建号；两头的空白去掉")
    }

    func testGarbageIsNotAnUpdate() {
        XCTAssertEqual(parse(""), [])
        XCTAssertEqual(parse("not xml at all"), [])
        XCTAssertEqual(parse("<html><body>截到的不是清单</body>"), [], "标签没闭合 = 解析失败，不能半截当真")
        XCTAssertEqual(parse("<rss><channel></channel></rss>"), [], "一条 item 都没有")
    }
}

final class UpdateFeedReducerTests: XCTestCase {
    private var items: [UpdateFeedItem] { UpdateAppcastParser.parse(Data(appcastXML.utf8)) }

    func testNewestItemThisMachineCanInstall() {
        let newest = UpdateFeedReducer.newestItem(in: items, osVersion: osVersion(27, 3))
        XCTAssertEqual(newest?.version, "1.17.0", "2.0.0 要 macOS 99，装不了；能装的里最新的是 1.17.0")
    }

    func testMinimumSystemVersionIsComparedSegmentBySegment() {
        XCTAssertEqual(UpdateFeedReducer.newestItem(in: items, osVersion: osVersion(13))?.version, "1.17.0",
                       "13 对 13.0 算满足")
        XCTAssertEqual(UpdateFeedReducer.newestItem(in: items, osVersion: osVersion(99))?.version, "2.0.0")
        XCTAssertEqual(UpdateFeedReducer.newestItem(in: items, osVersion: osVersion(12)), nil,
                       "12 装不了任何一条")
        XCTAssertTrue(UpdateFeedReducer.isCompatible(UpdateFeedItem(version: "1", minimumSystemVersion: "十三"), with: osVersion(13)),
                      "要求写得不像版本号：按能装处理，真正的判定留给 Sparkle")
        XCTAssertTrue(UpdateFeedReducer.isCompatible(UpdateFeedItem(version: "1", minimumSystemVersion: "99.abc.5"), with: osVersion(13)),
                      "有一段不是数字：整条按能装处理，不能悄悄把 99 丢掉")
        XCTAssertTrue(UpdateFeedReducer.isCompatible(UpdateFeedItem(version: "1"), with: osVersion(10)), "没写要求就是能装")
    }
}

/// Sparkle 报「发现新版本」时，哪一种要先过目
final class UpdateFoundReviewTests: XCTestCase {
    func testOnlyUserInitiatedResumesAreReviewed() {
        // 实报的那种状态：自动下载后安装器在后台等着装，用户点「检查更新」时 Sparkle 拿出来的阶段是 installing
        XCTAssertTrue(UpdateStaleDownloadPolicy.shouldReview(stage: .installing, userInitiated: true, critical: false))
        XCTAssertTrue(UpdateStaleDownloadPolicy.shouldReview(stage: .downloaded, userInitiated: true, critical: false))
    }

    func testFreshlyFoundUpdateIsNeverReviewed() {
        // 真去取了清单新发现的：它就是 Sparkle 认为最好的，没什么可比
        XCTAssertFalse(UpdateStaleDownloadPolicy.shouldReview(stage: .notDownloaded, userInitiated: true, critical: false))
    }

    func testBackgroundResumesAreNotTouched() {
        // Sparkle 自己的周期检查也会把等着装的那一份拿出来，但没有用户在等，不插手
        XCTAssertFalse(UpdateStaleDownloadPolicy.shouldReview(stage: .installing, userInitiated: false, critical: false))
        XCTAssertFalse(UpdateStaleDownloadPolicy.shouldReview(stage: .downloaded, userInitiated: false, critical: false))
    }

    func testCriticalUpdatesAreNeverDropped() {
        XCTAssertFalse(UpdateStaleDownloadPolicy.shouldReview(stage: .installing, userInitiated: true, critical: true),
                       "强制性的关键更新：哪怕清单里有更新的，也先让用户装它")
    }

    func testTheSameStaleUpdateIsDroppedOnlyOncePerManualCheck() {
        // 取消之后安装器收尾要一会儿，重新检查时 Sparkle 可能把同一份再拿出来：不能再取消，否则绕圈
        XCTAssertTrue(UpdateStaleDownloadPolicy.mayDrop(version: "1.16.0", alreadyDropped: nil), "第一次：可以取消")
        XCTAssertFalse(UpdateStaleDownloadPolicy.mayDrop(version: "1.16.0", alreadyDropped: "1.16.0"), "同一份第二次：不取消")
        XCTAssertTrue(UpdateStaleDownloadPolicy.mayDrop(version: "1.15.0", alreadyDropped: "1.16.0"), "换了一份：可以取消")
    }
}

final class UpdateStaleDownloadPolicyTests: XCTestCase {
    func testDownloadedUpdateIsDroppedWhenTheFeedHasANewerOne() {
        let newest = UpdateFeedItem(version: "1.17.0", displayVersion: "1.17.0", minimumSystemVersion: "13.0")
        XCTAssertEqual(UpdateStaleDownloadPolicy.decide(downloadedVersion: "1.16.0", newestInFeed: newest), .skipAndRecheck)
    }

    func testDownloadedUpdateIsShownWhenItIsTheNewest() {
        let same = UpdateFeedItem(version: "1.16.0")
        let older = UpdateFeedItem(version: "1.15.9")
        XCTAssertEqual(UpdateStaleDownloadPolicy.decide(downloadedVersion: "1.16.0", newestInFeed: same), .showDownloaded)
        XCTAssertEqual(UpdateStaleDownloadPolicy.decide(downloadedVersion: "1.16.0", newestInFeed: older), .showDownloaded)
    }

    func testFeedUnavailableMeansNoChangeOfPlan() {
        // 清单取不到（断网、超时）：不能替用户把已经下好的那份丢掉
        XCTAssertEqual(UpdateStaleDownloadPolicy.decide(downloadedVersion: "1.16.0", newestInFeed: nil), .showDownloaded)
        // 清单里没有这台机器能装的：同上
        let items = [UpdateFeedItem(version: "2.0.0", minimumSystemVersion: "99.0")]
        let newest = UpdateFeedReducer.newestItem(in: items, osVersion: osVersion(27))
        XCTAssertEqual(UpdateStaleDownloadPolicy.decide(downloadedVersion: "1.16.0", newestInFeed: newest), .showDownloaded)
    }
}

final class UpdateFeedProbeTests: XCTestCase {
    func testProbeReadsAFeedAndAnswersOnTheMainThread() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("qn-appcast-\(UUID().uuidString).xml")
        try Data(appcastXML.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        let probe = UpdateFeedProbe(timeout: 5, osVersion: osVersion(27, 3))
        let done = expectation(description: "清单读回来了")
        probe.newestItem(at: file) { result in
            XCTAssertTrue(Thread.isMainThread, "回调在主线程：调用方要碰的是界面的状态")
            XCTAssertEqual(try? result.get()?.version, "1.17.0")
            done.fulfill()
        }
        wait(for: [done], timeout: 20)
    }

    func testProbeReportsMissingFeedAsFailure() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("qn-appcast-不存在-\(UUID().uuidString).xml")
        let probe = UpdateFeedProbe(timeout: 5, osVersion: osVersion(27, 3))
        let done = expectation(description: "读不到要报失败")
        probe.newestItem(at: missing) { result in
            if case .success = result {
                XCTFail("文件不存在却报成功")
            }
            done.fulfill()
        }
        wait(for: [done], timeout: 20)
    }
}

/// 认出「这一趟是装完更新重启的」。只往临时域里写
final class UpdateRelaunchTrackerTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        try super.setUpWithError()
        suiteName = "test.update-relaunch.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        try super.tearDownWithError()
    }

    func testFirstLaunchNeverTriggersAFollowUpCheck() {
        // 装上带这个功能的那个版本、第一次运行：没有「上一次的版本」可比
        XCTAssertNil(UpdateRelaunchTracker(defaults: defaults).recordLaunch(version: "1.17.0"))
    }

    func testPlainRelaunchDoesNotTrigger() {
        let tracker = UpdateRelaunchTracker(defaults: defaults)
        XCTAssertNil(tracker.recordLaunch(version: "1.17.0"))
        XCTAssertNil(tracker.recordLaunch(version: "1.17.0"), "版本没变只是普通重启，不去打扰清单")
    }

    func testRelaunchAfterInstallingAnUpdateReturnsThePreviousVersion() {
        let tracker = UpdateRelaunchTracker(defaults: defaults)
        XCTAssertNil(tracker.recordLaunch(version: "1.16.0"))
        XCTAssertEqual(tracker.recordLaunch(version: "1.17.0"), "1.16.0", "装完 1.17.0 重启：上一次运行的是 1.16.0")
        XCTAssertNil(tracker.recordLaunch(version: "1.17.0"), "只补查这一次，下次重启不再补")
    }

    func testReinstallingAnOlderVersionAlsoCounts() {
        // 手动装回旧版再启动，同样值得马上看一眼清单（把它升回去）
        let tracker = UpdateRelaunchTracker(defaults: defaults)
        XCTAssertNil(tracker.recordLaunch(version: "1.17.0"))
        XCTAssertEqual(tracker.recordLaunch(version: "1.16.0"), "1.17.0")
    }
}
