//
//  UpdateStaleDownloadPolicy.swift
//  QuiteNote
//
//  「检查更新」不该被一份旧的下载挡住（#269）。这一份是不依赖 Sparkle 的纯逻辑，单测直接测；
//  和 Sparkle 打交道的部分在 UpdateManager / UpdateProgressUserDriver。
//
//  来历（2026-12-25，v1.17.0 发版后用户实报）：12-23 的后台检查发现 1.16.0，开着自动下载，
//  Sparkle 把它下好、交给安装器在后台等 App 退出时再装；App 两天多没退出，这一份就一直等着。
//  v1.17.0 发出后用户点「检查更新…」，Sparkle 看到安装器里有一份没装完的，就直接把那一份
//  拿出来让用户装（日志里 13 毫秒就「发现新版本 1.16.0」，走网络取清单的那次要 1 秒多），
//  装完还是 1.16.0。
//
//  两处补救：
//  1. 补查：装完更新重启后的第一趟，马上在后台查一次。Sparkle 的周期检查从「上一次检查」
//     算起，装之前刚查过，不补这一次就要再等一个周期（2 小时）。
//  2. 旧下载：用户点「检查更新」时，Sparkle 拿出来的如果是早就下好、等着装的那一份，这里自己
//     取一次清单比版本——清单里有更新的，就替用户回答「跳过这一份」（Sparkle 会取消它），然后
//     重新检查。
//

import Foundation

// MARK: - 版本号

/// 按「.」拆开逐段比：全是数字的段按数字比（1.17.0 > 1.16.0 > 1.9.0），否则按字符串比
enum UpdateVersion {
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        compare(candidate, current) == .orderedDescending
    }

    static func isSame(_ lhs: String, _ rhs: String) -> Bool {
        compare(lhs, rhs) == .orderedSame
    }

    static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let left = parts(of: lhs)
        let right = parts(of: rhs)
        let count = max(left.count, right.count)
        for index in 0..<count {
            let a = index < left.count ? left[index] : "0"
            let b = index < right.count ? right[index] : "0"
            if a == b { continue }
            if let numberA = Int(a), let numberB = Int(b) {
                return numberA < numberB ? .orderedAscending : .orderedDescending
            }
            return a < b ? .orderedAscending : .orderedDescending
        }
        return .orderedSame
    }

    private static func parts(of version: String) -> [String] {
        version.split(separator: ".").map(String.init)
    }
}

// MARK: - 更新清单

/// 清单（appcast）里的一条，只留比版本用得上的三个字段
struct UpdateFeedItem: Equatable {
    /// `sparkle:version`：构建号，Sparkle 拿它比新旧
    var version: String
    /// `sparkle:shortVersionString`：给人看的；没写就和 version 一样
    var displayVersion: String
    /// `sparkle:minimumSystemVersion`：没写就是 nil
    var minimumSystemVersion: String?

    init(version: String, displayVersion: String? = nil, minimumSystemVersion: String? = nil) {
        self.version = version
        self.displayVersion = displayVersion ?? version
        self.minimumSystemVersion = minimumSystemVersion
    }
}

enum UpdateFeedReducer {
    /// 这台机器能装的最新一条
    static func newestItem(in items: [UpdateFeedItem], osVersion: OperatingSystemVersion) -> UpdateFeedItem? {
        items
            .filter { isCompatible($0, with: osVersion) }
            .max { UpdateVersion.compare($0.version, $1.version) == .orderedAscending }
    }

    /// 最低系统要求逐段比（13.0 对 27.3 算能装）。要求里有一段不是数字就按能装处理——
    /// 这里只是给「要不要取消旧的那份」拿主意，真正的判定 Sparkle 检查时会自己做
    static func isCompatible(_ item: UpdateFeedItem, with osVersion: OperatingSystemVersion) -> Bool {
        guard let minimum = item.minimumSystemVersion else { return true }
        let segments = minimum.split(separator: ".").map(String.init)
        guard !segments.isEmpty else { return true }
        var required: [Int] = []
        for segment in segments {
            guard let number = Int(segment) else { return true }
            required.append(number)
        }
        let actual = [osVersion.majorVersion, osVersion.minorVersion, osVersion.patchVersion]
        let count = max(required.count, actual.count)
        for index in 0..<count {
            let need = index < required.count ? required[index] : 0
            let have = index < actual.count ? actual[index] : 0
            if need != have { return need < have }
        }
        return true
    }
}

/// 解析清单的 XML。Sparkle 自己的解析类没有公开构造器，这里只认用得到的三个元素；
/// 不是 XML、或者一条 item 都没有，返回空数组
final class UpdateAppcastParser: NSObject, XMLParserDelegate {
    private static let fields: Set<String> = ["sparkle:version", "sparkle:shortVersionString", "sparkle:minimumSystemVersion"]

    private var items: [UpdateFeedItem] = []
    private var current: [String: String]?
    private var field: String?
    private var text = ""

    static func parse(_ data: Data) -> [UpdateFeedItem] {
        let delegate = UpdateAppcastParser()
        let parser = XMLParser(data: data)
        // 不处理命名空间：元素名保持 "sparkle:version" 这种带前缀的样子
        parser.shouldProcessNamespaces = false
        parser.delegate = delegate
        guard parser.parse() else { return [] }
        return delegate.items
    }

    func parser(_ parser: XMLParser,
                didStartElement elementName: String,
                namespaceURI: String?,
                qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        if elementName == "item" {
            current = [:]
        } else if current != nil, Self.fields.contains(elementName) {
            field = elementName
            text = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard field != nil else { return }
        text += string
    }

    func parser(_ parser: XMLParser,
                didEndElement elementName: String,
                namespaceURI: String?,
                qualifiedName qName: String?) {
        if elementName == "item" {
            if let entry = current, let version = entry["sparkle:version"], !version.isEmpty {
                items.append(UpdateFeedItem(version: version,
                                            displayVersion: entry["sparkle:shortVersionString"],
                                            minimumSystemVersion: entry["sparkle:minimumSystemVersion"]))
            }
            current = nil
        } else if field == elementName, current != nil {
            current?[elementName] = text.trimmingCharacters(in: .whitespacesAndNewlines)
            field = nil
        }
    }
}

/// 取一次更新清单，算出这台机器能装的最新版本。绕过缓存：清单随时会变，
/// 系统缓存里那份（GitHub Pages 是 10 分钟）不能拿来下结论。结果在主线程回调
final class UpdateFeedProbe {
    typealias Completion = (Result<UpdateFeedItem?, Error>) -> Void

    private let session: URLSession
    private let timeout: TimeInterval
    private let osVersion: OperatingSystemVersion

    init(timeout: TimeInterval = 4, osVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) {
        self.timeout = timeout
        self.osVersion = osVersion
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        session = URLSession(configuration: configuration)
    }

    func newestItem(at url: URL, completion: @escaping Completion) {
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        let osVersion = self.osVersion
        session.dataTask(with: request) { data, response, error in
            let result = UpdateFeedProbe.outcome(data: data, response: response, error: error, osVersion: osVersion)
            DispatchQueue.main.async {
                completion(result)
            }
        }.resume()
    }

    private static func outcome(data: Data?, response: URLResponse?, error: Error?,
                                osVersion: OperatingSystemVersion) -> Result<UpdateFeedItem?, Error> {
        if let error {
            return .failure(error)
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            return .failure(URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"]))
        }
        guard let data else {
            return .failure(URLError(.zeroByteResource))
        }
        let items = UpdateAppcastParser.parse(data)
        return .success(UpdateFeedReducer.newestItem(in: items, osVersion: osVersion))
    }
}

// MARK: - 决策

/// 认出「这一趟是装完更新重启的」：上一次运行时记下的版本和这次不一样
struct UpdateRelaunchTracker {
    static let key = "QNLastRunVersion"

    let defaults: UserDefaults

    /// 记下这次运行的版本。返回上一次运行时的版本——只有它存在、而且和这次不一样时才返回
    /// （第一次运行、或者只是普通重启，都返回 nil）
    @discardableResult
    func recordLaunch(version: String) -> String? {
        let previous = defaults.string(forKey: Self.key)
        defaults.set(version, forKey: Self.key)
        guard let previous, previous != version else { return nil }
        return previous
    }
}

/// Sparkle 报「发现新版本」时，这一份处在什么阶段（对应 Sparkle 的 SPUUserUpdateStage；
/// 这里用自己的枚举，纯逻辑才测得了）
enum UpdateFoundStage: Equatable {
    /// 还没下载：真正去取了清单、新发现的
    case notDownloaded
    /// 下载好了、还没开始安装
    case downloaded
    /// 安装器已经在后台准备好了，等 App 退出时装（开着自动下载时就是这种）
    case installing
}

enum UpdateStaleDownloadDecision: Equatable {
    /// 照旧：把这一份显示给用户（它就是最新的，或者清单没取到、没法比）
    case showDownloaded
    /// 清单里有更新的：取消这一份，重新检查
    case skipAndRecheck
}

enum UpdateStaleDownloadPolicy {
    /// Sparkle 报「发现新版本」时要不要先过目。只有用户自己点了「检查更新」，而 Sparkle 拿出来的
    /// 是早就下好、等着装的那一份，才有「旧的挡住新的」的问题。强制性的关键更新不拦。
    static func shouldReview(stage: UpdateFoundStage, userInitiated: Bool, critical: Bool) -> Bool {
        guard userInitiated, !critical else { return false }
        return stage != .notDownloaded
    }

    /// 过目的那一份，清单里有没有比它更新的？
    /// - Parameter newestInFeed: 清单取不到就传 nil——拿不到清单时不要替用户做决定
    static func decide(downloadedVersion: String, newestInFeed: UpdateFeedItem?) -> UpdateStaleDownloadDecision {
        guard let newestInFeed, UpdateVersion.isNewer(newestInFeed.version, than: downloadedVersion) else {
            return .showDownloaded
        }
        return .skipAndRecheck
    }

    /// 同一次手动检查里，同一份只取消一次。取消之后安装器收尾需要一点时间，重新检查时它可能
    /// 还在，Sparkle 就会把同一份再拿出来——这时候不能再取消（会绕圈），照旧显示给用户
    static func mayDrop(version: String, alreadyDropped: String?) -> Bool {
        alreadyDropped != version
    }
}
