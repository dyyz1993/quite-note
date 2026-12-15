import SwiftUI
#if canImport(LucideIcons)
import LucideIcons
#elseif canImport(LucideIconsSwift)
import LucideIconsSwift
#endif

/// 图标名称枚举，保持与 note.jsx 中 lucide-react 用法一致
enum IconName: String {
    case activity = "activity"
    case clipboard = "clipboard"
    case info = "info"
    case settings = "settings"
    case arrowLeft = "arrow-left"
    case sparkles = "sparkles"
    case bot = "bot"
    case check = "check"
    case save = "save"
    case fileText = "file-text"
    case upload = "upload"
    case rss = "rss"
    case trash2 = "trash-2"
    case lock = "lock"
    case moon = "moon"
    case power = "power"
    case sun = "sun"
    case star = "star"
    case starOff = "star-off"
    case search = "search"
    case minimize2 = "minimize-2"
    case maximize2 = "maximize-2"
    case database = "database"
    case link = "link"
    case globe = "globe"
    case zap = "zap"
    case clock = "clock"
    case bluetooth = "bluetooth"
    case bluetoothOff = "bluetooth-off"
    case bluetoothConnected = "bluetooth-connected"
    case chevronLeft = "chevron-left"
    case chevronRight = "chevron-right"
    case layout = "layout"
    case box = "box"
    case rotateCcw = "rotate-ccw"
    case copy = "copy"
    case x = "x"
    case cpu = "cpu"
    case appWindowMac = "app-window-mac"
    case hardDrive = "hard-drive"
    case refreshCw = "refresh-cw"
    case eye = "eye"
    case eyeOff = "eye-off"
    case alertTriangle = "alert-triangle"
    case filter = "filter"
    case slidersHorizontal = "sliders-horizontal"
    case funnelPlus = "funnel-plus"
    case eraser = "eraser"
    case circleX = "circle-x"
    case minus = "minus"
    case settings2 = "settings-2"
    case caseSensitive = "case-sensitive"
    case regex = "regex"
    case plus = "plus"
    case folder = "folder"
    case paperclip = "paperclip"
    case image = "image"
    case video = "video"
    case camera = "camera"
    case bug = "bug"
    case keyboard = "keyboard"
    case shield = "shield"
    case square = "square"
    case circle = "circle"
    case type = "type"
    case bold = "bold"
    case strikethrough = "strikethrough"
    case highlighter = "highlighter"
    case crop = "crop"
    case arrowUpRight = "arrow-up-right"
    case grid3x3 = "grid-3x3"
    case layoutGrid = "layout-grid"
    case dither = "dither"
    case hash = "hash"
    case mousePointer2 = "mouse-pointer-2"
    case palette = "palette"
    case penTool = "pen-tool"
    case focus = "focus"
    case trash = "trash"
    case scroll = "scroll"
    case cloudDownload = "cloud-download"
    case zoomIn = "zoom-in"
    case list = "list"
    case listOrdered = "list-ordered"
    // 剪贴板历史
    case pin = "pin"
    case pinOff = "pin-off"
    case history = "history"
    case scanText = "scan-text"
    case pause = "pause"
    case play = "play"
    case clipboardList = "clipboard-list"
    case inbox = "inbox"
    case magnet = "magnet"
    case textCursorInput = "text-cursor-input"
    case folderOpen = "folder-open"
    case shieldCheck = "shield-check"
    case timer = "timer"
    // 便利贴设置
    case stickyNote = "sticky-note"
    // 界面音效设置
    case clipboardPaste = "clipboard-paste"
    case circleDot = "circle-dot"
    case circleStop = "circle-stop"
    // 录制控制条（#201）与快剪轨头（#240）：抓手、音量、静音、麦克风
    case gripVertical = "grip-vertical"
    case volume2 = "volume-2"
    case volumeX = "volume-x"
    case mic = "mic"
}

/// SwiftUI 包装，渲染 Lucide 图标（不使用 SF Symbols 回退）
struct LucideView: View {
    let name: IconName
    let size: CGFloat
    let color: Color

    /// 全局图标缓存，避免重复文件操作
    private static var iconCache = NSCache<NSString, NSImage>()
    /// 已扫描过的 Bundle 缓存
    private static var foundBundles: [Bundle] = []
    /// 是否已经执行过初始扫描
    private static var hasScannedBundles = false
    /// 用于线程同步的锁
    private static let lock = NSLock()

    // P2.2: 缓存清除方法
    static func clearCache() {
        Self.lock.lock()
        defer { Self.lock.unlock() }

        iconCache.removeAllObjects()
        foundBundles.removeAll()
        hasScannedBundles = false
        print("[Icon] Cache cleared - bundles: \(foundBundles.count), scanned: \(hasScannedBundles)")
    }

    /// 给 AppKit 自绘控件用的图标原图（模板图，画的时候自己上色）。和 SwiftUI 那条路
    /// 共用同一份查找和缓存；找不到返回 nil
    static func templateImage(for name: IconName) -> NSImage? {
        LucideView(name: name, size: 12, color: .black).getCachedImage(for: name.rawValue)
    }

    var body: some View {
        Group {
            if let img = getCachedImage(for: name.rawValue) {
                Image(nsImage: img)
                    .renderingMode(.template)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size, height: size)
                    .foregroundColor(color)
            } else if let ph = getCachedImage(for: "x") { // Lucide 内部占位
                Image(nsImage: ph)
                    .renderingMode(.template)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size, height: size)
                    .foregroundColor(color)
            } else {
                Rectangle()
                    .fill(Color.clear)
                    .frame(width: size, height: size)
            }
        }
    }

    /// 获取缓存或加载图标
    private func getCachedImage(for id: String) -> NSImage? {
        Self.lock.lock()
        defer { Self.lock.unlock() }

        if let cached = Self.iconCache.object(forKey: id as NSString) {
            return cached
        }
        
        if let loaded = nsImage(for: id) {
            Self.iconCache.setObject(loaded, forKey: id as NSString)
            return loaded
        }
        
        return nil
    }

    /// 根据 lucideId 加载 NSImage
    private func nsImage(for lucideId: String) -> NSImage? {
        #if canImport(AppKit)
        // Do not call Lucide's NSImage.image(lucideId:) here. That helper
        // resolves Bundle.module internally and can trap when a manually
        // assembled .app does not contain SwiftPM's generated resource
        // bundle. The release packaging script copies the PDFs into the
        // app's Resources directory, so use those resources directly.
        //
        // 1) 尝试从已发现的 bundle 中加载
        for bundle in Self.foundBundles {
            if let img = bundle.image(forResource: NSImage.Name(lucideId)) {
                return img
            }
        }

        // 2) 直接从已知的 LucideIcons bundle/Resources 路径加载图标
        if let img = loadFromKnownBundle(lucideId) { return img }
        
        // 3) 只有在没有扫描过的情况下才执行全盘扫描（非常耗时）
        if !Self.hasScannedBundles {
            Self.hasScannedBundles = true
            return searchLucideImageInBuild(lucideId)
        }
        
        return nil
        #else
        return nil
        #endif
    }
    
    /// 直接从已知的 LucideIcons bundle 路径加载图标
    private func loadFromKnownBundle(_ id: String) -> NSImage? {
        // 首先尝试从 Resources 目录中的 icons.xcassets 加载
        if let imagePath = Bundle.main.path(forResource: id, ofType: "pdf", inDirectory: "icons.xcassets/\(id).imageset") {
            return NSImage(contentsOfFile: imagePath)
        }
        
        // 然后尝试从 Frameworks 目录中的 bundle 加载
        let lucideBundleURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Frameworks/LucideIcons_LucideIcons.bundle")
        if let lucideBundle = Bundle(url: lucideBundleURL) {
            if !Self.foundBundles.contains(where: { $0.bundleURL == lucideBundleURL }) {
                Self.foundBundles.append(lucideBundle)
            }
            return lucideBundle.image(forResource: NSImage.Name(id))
        }
        return nil
    }

    /// 在 swift run 的 .build 目录中寻找 Lucide 资源 bundle 并加载图标
    private func searchLucideImageInBuild(_ id: String) -> NSImage? {
        let fm = FileManager.default
        let candidates: [URL] = [
            URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent(".build"),
            Bundle.main.bundleURL,
            Bundle.main.bundleURL.appendingPathComponent("Contents/Frameworks")
        ]
        
        var foundImage: NSImage? = nil
        
        for root in candidates {
            if !fm.fileExists(atPath: root.path) { continue }
            if let en = fm.enumerator(at: root, includingPropertiesForKeys: nil) {
                for case let url as URL in en {
                    if url.pathExtension == "bundle" && url.lastPathComponent.lowercased().contains("lucide") {
                        if let b = Bundle(url: url) {
                            // 记录发现的 bundle，以便下次直接使用
                            if !Self.foundBundles.contains(where: { $0.bundleURL == url }) {
                                Self.foundBundles.append(b)
                            }
                            if foundImage == nil {
                                foundImage = b.image(forResource: NSImage.Name(id))
                            }
                        }
                    }
                }
            }
        }
        return foundImage
    }
}
