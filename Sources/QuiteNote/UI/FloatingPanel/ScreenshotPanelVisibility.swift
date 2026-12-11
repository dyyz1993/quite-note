import Foundation

/// 截图会话期间悬浮窗（主面板 / 浮球）的可见性与前台归属决策，纯值类型，可单测。
///
/// 截图开始前要把窗口收起来（否则会被截进画面），会话结束后原样放回。
/// 这里的"原样"由两件事保证：只放回截图前就可见的窗口；会话期间用户自己把窗口
/// 收起来了（`userHidden`）就不放回。
struct ScreenshotPanelVisibility: Equatable {
    /// 会话结束后前台怎么还
    enum FocusHandoff: Equatable {
        /// 什么都不做：本来就不在前台，或者本 App 已有窗口是 key（OCR / 反馈面板接了手）
        case none
        /// 截图前主面板就是 key（用户正在里面输入）：让它重新成为 key
        case makePanelKey
        /// 把前台还给截图前的应用
        case activatePreviousApp
        /// 不知道该还给谁：本 App 退出前台，由系统挑下一个
        case deactivate
    }

    /// 正处于"因截图而收起"的状态（会话开始记下、会话结束清掉）
    private(set) var suspendedForScreenshot = false
    /// 截图开始那一刻窗口是否可见
    private(set) var wasVisible = false
    /// 截图开始那一刻主面板是不是 key 窗口
    private(set) var wasKey = false

    /// 截图会话开始：返回"是否需要收起窗口"。
    /// 会话已经在进行时（截图热键连按）再调一次返回 false，且不覆盖最初记下的状态——
    /// 否则第二次调用看到的是"已被收起"，会话结束时窗口就回不来了。
    mutating func sessionWillStart(panelVisible: Bool, panelKey: Bool = false) -> Bool {
        guard !suspendedForScreenshot else { return false }
        suspendedForScreenshot = true
        wasVisible = panelVisible
        wasKey = panelVisible && panelKey
        return panelVisible
    }

    /// 截图会话结束：返回"是否需要放回窗口"。没有进行中的会话时返回 false。
    mutating func sessionDidEnd(userHidden: Bool) -> Bool {
        guard suspendedForScreenshot else { return false }
        suspendedForScreenshot = false
        return wasVisible && !userHidden
    }

    /// 会话结束后前台怎么还。截图会话期间本 App 一直是前台（截图面板要收键盘）；
    /// 面板收起、浮球放回之后前台要是还留在本 App，键盘输入会落进一个没有 key 窗口的应用。
    /// 浮球不做"重新成为 key"：浮球平时就不持有 key（悬停才借、移开即还），截图结束时鼠标
    /// 多半已经不在球上，让它重新 key 没有东西来还。
    func focusHandoff(ourWindowIsKey: Bool, appIsActive: Bool, hasPreviousApp: Bool,
                      panelIsBall: Bool = false) -> FocusHandoff {
        guard appIsActive, !ourWindowIsKey else { return .none }
        if wasKey && !panelIsBall { return .makePanelKey }
        return hasPreviousApp ? .activatePreviousApp : .deactivate
    }

    /// 录屏收尾后前台怎么还（#195）：快剪窗口关掉，或者取消 / 太短 / 起流失败——录屏界面
    /// （红框、控制条、快剪）收掉之后。录屏期间本 App 一直是前台（截图会话带过来的），界面全是
    /// 不可激活的面板，收掉后本 App 没有任何 key 窗口——"录完打字没反应"，和截图会话结束是同一个坑。
    /// 本 App 已有别的窗口是 key（快剪还开着、设置页、主面板），或前台已经是别的应用时不抢。
    static func recordingFocusHandoff(ourWindowIsKey: Bool, appIsActive: Bool, hasPreviousApp: Bool) -> FocusHandoff {
        guard appIsActive, !ourWindowIsKey else { return .none }
        return hasPreviousApp ? .activatePreviousApp : .deactivate
    }

    /// 录屏界面收起后，本 App 名下的键盘焦点算不算「用户正在用」。
    /// 只有主面板是焦点、而会话开始前它并不是——那是快剪 / 控制条一关系统顺手给的，不算；
    /// 会话前就在主面板里输入（或焦点在别的窗口上）才算。
    static func recordingKeyWindowIsReal(keyWindowExists: Bool, keyIsMainPanel: Bool,
                                         mainPanelWasKeyBeforeSession: Bool) -> Bool {
        keyWindowExists && !(keyIsMainPanel && !mainPanelWasKeyBeforeSession)
    }
}
