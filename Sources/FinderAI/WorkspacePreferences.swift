import FinderAICore
import Foundation

enum WorkspaceViewMode: String, CaseIterable {
    case list
    case column
    case gallery
    /// グループを平面に散らす表示。一覧では二行に割れる「複数のグループに属するもの」が、
    /// ここではグループの間に立つ一点になる。
    case map
}

/// Durable UI state. Everything here is a convenience the user re-establishes by
/// hand otherwise, so a missing or corrupt value must fall back to the shipped
/// default rather than surface an error.
@MainActor
struct WorkspacePreferences {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private enum Key {
        static let sidebarWidth = "workspace.sidebarWidth"
        static let sortColumn = "workspace.sortColumn"
        static let sortAscending = "workspace.sortAscending"
        static let showHiddenFiles = "workspace.showHiddenFiles"
        static let listGrouping = "workspace.listGrouping"
        static let showsGroupColumn = "workspace.showsGroupColumn"
        static let mapShowsOthersOnly = "workspace.mapShowsOthersOnly"
        static let listUngroupedOnly = "workspace.listUngroupedOnly"
        static let listGroupedOnly = "workspace.listGroupedOnly"
        static let mapOthersWidth = "workspace.mapOthersWidth"
        static let terminalHeight = "workspace.terminalHeight"
        static let terminalWidth = "workspace.terminalWidth"
        static let terminalEdge = "workspace.terminalEdge"
        static let terminalExpanded = "workspace.terminalExpanded"
        static let lastDirectory = "workspace.lastDirectory"
        static let pins = "workspace.pins"
        static let networkPlaces = "workspace.networkPlaces"
        static let hiddenCloudPaths = "workspace.hiddenCloudPaths"
        static let visits = "workspace.visits"
        static let columnView = "workspace.columnView"
        static let viewMode = "workspace.viewMode"
        static let splitEnabled = "workspace.splitEnabled"
        static let splitRatio = "workspace.splitRatio"
        static let secondDirectory = "workspace.secondDirectory"
        static let persistentSessions = "workspace.persistentSessions"
        static let sessionLogging = "workspace.sessionLogging"
        static let publishesLiveState = "workspace.publishesLiveState"
        static let allowsSessionControl = "workspace.allowsSessionControl"
        static let edgeTabs = "workspace.edgeTabs"
        static let edgeTabsEnabled = "workspace.edgeTabsEnabled"
        static let edgeTabsEdge = "workspace.edgeTabsEdge"
        static let edgeTabsAutoHide = "workspace.edgeTabsAutoHide"
        static let edgeTabsOpensOnHover = "workspace.edgeTabsOpensOnHover"
        static let edgeTabsIconView = "workspace.edgeTabsIconView"
        static let edgeTabsSortColumn = "workspace.edgeTabsSortColumn"
        static let edgeTabsSortAscending = "workspace.edgeTabsSortAscending"
        static let edgeTabsPreview = "workspace.edgeTabsPreview"
        static let edgeTabsUsesFinderWindows = "workspace.edgeTabsUsesFinderWindows"
        static let restoresWindows = "workspace.restoresWindows"
        static let edgeTabsFollowsPointer = "workspace.edgeTabsFollowsPointer"
        static let edgeTabsAccordion = "workspace.edgeTabsAccordion"
        static let windowPeek = "workspace.windowPeek"
        static let browserAppearance = "workspace.browserAppearance"
        static let terminalAppearance = "workspace.terminalAppearance"
        static let terminalFontSize = "workspace.terminalFontSize"
        static let newWindowDirectory = "workspace.newWindowDirectory"
        static let windowTintStrength = "workspace.windowTintStrength"
    }

    /// 窓の色を地にどれだけ混ぜるか。
    ///
    /// 未設定（キーが無い）ときは既定値。`double(forKey:)`は無いキーに0を返すので、
    /// 「0を選んだ」と「まだ選んでいない」を`object(forKey:)`で分ける——分けないと
    /// 初回起動が必ず0（色なしと同じ見た目）になる。
    var windowTintStrength: Double {
        get {
            guard defaults.object(forKey: Key.windowTintStrength) != nil else {
                return WorkspaceWindowTint.defaultStrength
            }
            return WorkspaceWindowTint.clampedStrength(
                defaults.double(forKey: Key.windowTintStrength)
            )
        }
        nonmutating set {
            defaults.set(
                WorkspaceWindowTint.clampedStrength(newValue),
                forKey: Key.windowTintStrength
            )
        }
    }

    /// 新しいウインドウ（⌘Nと起動時の最初の1枚）で開くフォルダ。
    /// 未設定なら従来どおり：⌘Nは手前のウインドウと同じフォルダ、
    /// 起動時は最後に見ていたフォルダ。
    var newWindowDirectory: URL? {
        get {
            guard let path = defaults.string(forKey: Key.newWindowDirectory),
                  !path.isEmpty else { return nil }
            return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        }
        nonmutating set {
            guard let newValue else {
                defaults.removeObject(forKey: Key.newWindowDirectory)
                return
            }
            defaults.set(newValue.standardizedFileURL.path, forKey: Key.newWindowDirectory)
        }
    }

    /// ファイル一覧の明るさ。既定は macOS 本体に追従する「システム」。
    var browserAppearance: WorkspaceAppearance {
        get { Self.appearance(defaults.string(forKey: Key.browserAppearance), fallback: .system) }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Key.browserAppearance) }
    }

    /// ターミナルの明るさ。一覧とは別に持つ——一覧は明るく、ターミナルは暗く、
    /// という組み合わせが要る。tmux / AI セッションの色崩れを防ぐため既定はダーク。
    var terminalAppearance: WorkspaceAppearance {
        get { Self.appearance(defaults.string(forKey: Key.terminalAppearance), fallback: .dark) }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Key.terminalAppearance) }
    }

    /// ターミナルの文字サイズ（pt）。既定は 13pt、9〜24pt の範囲で調整可能。
    static let defaultTerminalFontSize: Double = 13
    static let terminalFontSizeRange: ClosedRange<Double> = 9...24

    var terminalFontSize: Double {
        get {
            guard defaults.object(forKey: Key.terminalFontSize) != nil else {
                return Self.defaultTerminalFontSize
            }
            let raw = defaults.double(forKey: Key.terminalFontSize)
            guard raw.isFinite else { return Self.defaultTerminalFontSize }
            return min(max(raw.rounded(), Self.terminalFontSizeRange.lowerBound), Self.terminalFontSizeRange.upperBound)
        }
        nonmutating set {
            let clamped = newValue.isFinite
                ? min(max(newValue.rounded(), Self.terminalFontSizeRange.lowerBound), Self.terminalFontSizeRange.upperBound)
                : Self.defaultTerminalFontSize
            defaults.set(clamped, forKey: Key.terminalFontSize)
        }
    }

    private static func appearance(
        _ raw: String?,
        fallback: WorkspaceAppearance
    ) -> WorkspaceAppearance {
        guard let raw, let value = WorkspaceAppearance(rawValue: raw) else { return fallback }
        return value
    }

    /// ウインドウの一覧で、行に触れたときの見せ方。
    ///
    /// 既定は前面へ出して枠で囲む。前に出すだけだと、覗いた1枚と元から手前に
    /// いた1枚の区別が付かない。他のアプリを覆いたくないときは、枠だけにできる。
    var windowPeek: WorkspaceWindowPeek {
        get {
            guard let raw = defaults.string(forKey: Key.windowPeek),
                  let mode = WorkspaceWindowPeek(rawValue: raw) else { return .lift }
            return mode
        }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Key.windowPeek) }
    }

    /// 袖を開いたとき、入れてある全フォルダを縦積みで見せるか。
    /// 既定はオン——フォルダをまたいで見比べたり、あいだで物を動かしたりできる。
    var edgeTabsUsesAccordion: Bool {
        get {
            guard defaults.object(forKey: Key.edgeTabsAccordion) != nil else { return true }
            return defaults.bool(forKey: Key.edgeTabsAccordion)
        }
        nonmutating set { defaults.set(newValue, forKey: Key.edgeTabsAccordion) }
    }

    /// 帯を、その画面でカーソルがいる側（右半分なら右端、左半分なら左端）へ
    /// 移すか。既定はオン——手のある側に出ているほうが近い。
    var edgeTabsFollowsPointer: Bool {
        get {
            guard defaults.object(forKey: Key.edgeTabsFollowsPointer) != nil else { return true }
            return defaults.bool(forKey: Key.edgeTabsFollowsPointer)
        }
        nonmutating set { defaults.set(newValue, forKey: Key.edgeTabsFollowsPointer) }
    }

    /// 前回開いていたウインドウを、起動時にそのまま開き直すか。既定はオン。
    ///
    /// 何十枚も開いて使う道具なので、終了のたびに1枚へ戻るのは「閉じた覚えの
    /// ないものが消える」に等しい。
    var restoresWindows: Bool {
        get {
            guard defaults.object(forKey: Key.restoresWindows) != nil else { return true }
            return defaults.bool(forKey: Key.restoresWindows)
        }
        nonmutating set { defaults.set(newValue, forKey: Key.restoresWindows) }
    }

    /// 選んだものの中身を一覧の下に見せるか。既定はオン——開くかどうかを、開く前に
    /// 決められるのがこの画面の値打ちなので。
    var edgeTabsShowsPreview: Bool {
        get {
            guard defaults.object(forKey: Key.edgeTabsPreview) != nil else { return true }
            return defaults.bool(forKey: Key.edgeTabsPreview)
        }
        nonmutating set { defaults.set(newValue, forKey: Key.edgeTabsPreview) }
    }

    /// 「開く」で、macOS標準のFinderがすでに開いているウインドウも探すか。
    /// 既定はオン。Finderを何枚も開いて使う人にとっては、そちらが本命の窓。
    var edgeTabsUsesFinderWindows: Bool {
        get {
            guard defaults.object(forKey: Key.edgeTabsUsesFinderWindows) != nil else { return true }
            return defaults.bool(forKey: Key.edgeTabsUsesFinderWindows)
        }
        nonmutating set { defaults.set(newValue, forKey: Key.edgeTabsUsesFinderWindows) }
    }

    /// タブに触れただけで開くか。既定はオン。
    ///
    /// 袖は「手を伸ばしてすぐ中を見る」ための場所で、そこで一拍クリックを挟むと
    /// 覗くのに手間がかかる。通りすがりに開かないための間（`openDelay`）は別に
    /// 設けてあるので、触れただけで開いても邪魔になりにくい。
    var edgeTabsOpensOnHover: Bool {
        get {
            guard defaults.object(forKey: Key.edgeTabsOpensOnHover) != nil else { return true }
            return defaults.bool(forKey: Key.edgeTabsOpensOnHover)
        }
        nonmutating set { defaults.set(newValue, forKey: Key.edgeTabsOpensOnHover) }
    }

    /// 一覧をアイコンで並べるか、行で並べるか。
    var edgeTabsUsesIconView: Bool {
        get { defaults.bool(forKey: Key.edgeTabsIconView) }
        nonmutating set { defaults.set(newValue, forKey: Key.edgeTabsIconView) }
    }

    var edgeTabsSort: WorkspaceEdgeTabSort {
        get {
            guard let raw = defaults.string(forKey: Key.edgeTabsSortColumn),
                  let sort = WorkspaceEdgeTabSort(rawValue: raw) else { return .name }
            return sort
        }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Key.edgeTabsSortColumn) }
    }

    var edgeTabsSortAscending: Bool {
        get {
            guard defaults.object(forKey: Key.edgeTabsSortAscending) != nil else { return true }
            return defaults.bool(forKey: Key.edgeTabsSortAscending)
        }
        nonmutating set { defaults.set(newValue, forKey: Key.edgeTabsSortAscending) }
    }

    // MARK: - Edge tabs

    /// 画面端に出しっぱなしにするフォルダ。ピンと同じくパス文字列で持つ
    /// （`lastDirectory`の経緯を参照——bookmarkの解決は起動経路で高くつく）。
    var edgeTabs: WorkspaceEdgeTabs {
        get { WorkspaceEdgeTabs(paths: defaults.stringArray(forKey: Key.edgeTabs) ?? []) }
        nonmutating set { defaults.set(newValue.storedPaths, forKey: Key.edgeTabs) }
    }

    /// 袖を出すか。既定はオン。
    ///
    /// フォルダを入れていなくても、開いているウインドウの俯瞰が先頭に出る。
    /// 「常に縁にある」ことが前提の機能なので、既定で在るほうが筋が通る。
    var edgeTabsEnabled: Bool {
        get {
            guard defaults.object(forKey: Key.edgeTabsEnabled) != nil else { return true }
            return defaults.bool(forKey: Key.edgeTabsEnabled)
        }
        nonmutating set { defaults.set(newValue, forKey: Key.edgeTabsEnabled) }
    }

    /// 既定はオフ（常に見えている）。隠れているものは思い出せないので、
    /// 「そこにある」から始めて、邪魔だと思った人が隠す。
    var edgeTabsAutoHide: Bool {
        get { defaults.bool(forKey: Key.edgeTabsAutoHide) }
        nonmutating set { defaults.set(newValue, forKey: Key.edgeTabsAutoHide) }
    }

    var edgeTabsEdge: WorkspaceScreenEdge {
        get {
            guard let raw = defaults.string(forKey: Key.edgeTabsEdge),
                  let edge = WorkspaceScreenEdge(rawValue: raw) else { return .right }
            return edge
        }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Key.edgeTabsEdge) }
    }

    // MARK: - Crash resilience

    /// tmuxでセッションを生存させるか。既定はオフ：tmuxという外部依存を、
    /// ユーザーが選んでいないのに背負わせない。
    var persistentSessions: Bool {
        get { defaults.bool(forKey: Key.persistentSessions) }
        nonmutating set { defaults.set(newValue, forKey: Key.persistentSessions) }
    }

    /// Terminal出力をディスクへ残すか。既定はオフ：「Terminal内容を保存しない」が
    /// このアプリのプライバシー方針で、クラッシュ検死ログはそれを破る側の機能。
    /// ユーザーが明示的に選んだときだけ有効になる。
    var sessionLogging: Bool {
        get { defaults.bool(forKey: Key.sessionLogging) }
        nonmutating set { defaults.set(newValue, forKey: Key.sessionLogging) }
    }

    /// 開いている窓と選択中の項目を、AIが読める写しに書き出すか。既定はオン。
    /// 中身はフォルダとファイルの名前だけで、このMacの本人にしか読めない。
    var publishesLiveState: Bool {
        get { defaults.object(forKey: Key.publishesLiveState) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Key.publishesLiveState) }
    }

    /// AIがセッションの画面を読み、指示を送ってよいか。既定はオフ：画面の中身は
    /// 読んだAIの提供元へ渡り、シェルへ送れば実行される。
    var allowsSessionControl: Bool {
        get { defaults.bool(forKey: Key.allowsSessionControl) }
        nonmutating set { defaults.set(newValue, forKey: Key.allowsSessionControl) }
    }

    // MARK: - View mode

    var viewMode: WorkspaceViewMode {
        get {
            if let raw = defaults.string(forKey: Key.viewMode),
               let mode = WorkspaceViewMode(rawValue: raw) {
                return mode
            }
            // v1.6以前のbooleanを一度だけ読み替える。
            return defaults.bool(forKey: Key.columnView) ? .column : .list
        }
        nonmutating set {
            defaults.set(newValue.rawValue, forKey: Key.viewMode)
            defaults.set(newValue == .column, forKey: Key.columnView)
        }
    }

    var usesColumnView: Bool {
        get { viewMode == .column }
        nonmutating set { viewMode = newValue ? .column : .list }
    }

    // MARK: - Split view

    var splitEnabled: Bool {
        get { defaults.bool(forKey: Key.splitEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Key.splitEnabled) }
    }

    /// Left pane's share of the width. Clamped so a restored value can never hide
    /// a pane outright.
    var splitRatio: CGFloat {
        get {
            let stored = defaults.double(forKey: Key.splitRatio)
            guard stored > 0 else { return 0.5 }
            return min(max(CGFloat(stored), 0.2), 0.8)
        }
        nonmutating set { defaults.set(Double(newValue), forKey: Key.splitRatio) }
    }

    /// Plain path, for the same reason as `lastDirectory`.
    var secondDirectory: URL? {
        get {
            guard let path = defaults.string(forKey: Key.secondDirectory),
                  !path.isEmpty else { return nil }
            return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        }
        nonmutating set {
            guard let newValue else {
                defaults.removeObject(forKey: Key.secondDirectory)
                return
            }
            defaults.set(newValue.standardizedFileURL.path, forKey: Key.secondDirectory)
        }
    }

    // MARK: - Sidebar

    /// Paths, not bookmarks — see `lastDirectory` for why.
    var pins: WorkspacePins {
        get { WorkspacePins(paths: defaults.stringArray(forKey: Key.pins) ?? []) }
        nonmutating set { defaults.set(newValue.storedPaths, forKey: Key.pins) }
    }

    /// 登録したネットワークの場所。読めなければ空から——壊れた値のために
    /// サイドバーが出なくなるより、登録し直すほうが軽い。
    var networkPlaces: NetworkPlaces {
        get {
            guard let data = defaults.data(forKey: Key.networkPlaces),
                  let places = try? JSONDecoder().decode([NetworkPlace].self, from: data)
            else { return NetworkPlaces() }
            return NetworkPlaces(places)
        }
        nonmutating set {
            guard let data = try? JSONEncoder().encode(newValue.all) else { return }
            defaults.set(data, forKey: Key.networkPlaces)
        }
    }

    /// 「クラウド」節から隠したもの。クラウドは見つけた分を全部出すので、使わない
    /// アカウントを消す手段はこれだけ。パスで持つ。
    var hiddenCloudPaths: [String] {
        get { defaults.stringArray(forKey: Key.hiddenCloudPaths) ?? [] }
        nonmutating set { defaults.set(newValue, forKey: Key.hiddenCloudPaths) }
    }

    /// A corrupt log costs the user nothing to rebuild, so a decode failure starts
    /// over instead of surfacing.
    var visitLog: WorkspaceVisitLog {
        get {
            guard let data = defaults.data(forKey: Key.visits),
                  let visits = try? JSONDecoder().decode(
                      [WorkspaceVisitLog.Visit].self,
                      from: data
                  ) else { return WorkspaceVisitLog() }
            return WorkspaceVisitLog(visits: visits)
        }
        nonmutating set {
            guard let data = try? JSONEncoder().encode(newValue.all) else { return }
            defaults.set(data, forKey: Key.visits)
        }
    }

    // MARK: - Sidebar

    var sidebarWidth: CGFloat {
        get {
            let stored = defaults.double(forKey: Key.sidebarWidth)
            guard stored > 0 else { return 210 }
            return min(max(CGFloat(stored), 160), 360)
        }
        nonmutating set { defaults.set(Double(newValue), forKey: Key.sidebarWidth) }
    }

    // MARK: - Sorting

    var sortColumn: String {
        get { defaults.string(forKey: Key.sortColumn) ?? "name" }
        nonmutating set { defaults.set(newValue, forKey: Key.sortColumn) }
    }

    var sortAscending: Bool {
        get {
            guard defaults.object(forKey: Key.sortAscending) != nil else { return true }
            return defaults.bool(forKey: Key.sortAscending)
        }
        nonmutating set { defaults.set(newValue, forKey: Key.sortAscending) }
    }

    // MARK: - Listing

    var showHiddenFiles: Bool {
        get { defaults.bool(forKey: Key.showHiddenFiles) }
        nonmutating set { defaults.set(newValue, forKey: Key.showHiddenFiles) }
    }

    /// 一覧をグループごとの見出しで区切るか。
    ///
    /// 既定は入り。ただし切れるようにしてあるのが肝心で、見出しで区切ると
    /// 並べ替えがグループの中だけに効く — 名前順に通して眺めたいときに邪魔になる。
    /// 切ってあっても「グループ」の列で所属は読めるし、その列で並べればグループごとに寄る。
    var listGrouping: Bool {
        get { defaults.object(forKey: Key.listGrouping) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Key.listGrouping) }
    }

    /// 一覧に「グループ」の列を出すか。既定は切り。
    ///
    /// 常に出すと名前の幅が150pt削られ、狭い窓では横スクロールが出た。所属は
    /// 見出しでも読めるので、列は要る人だけが出す。見出しを切って名前順に通して
    /// 眺めたいときに、この列で並べればグループごとに寄る。
    var showsGroupColumn: Bool {
        get { defaults.bool(forKey: Key.showsGroupColumn) }
        nonmutating set { defaults.set(newValue, forKey: Key.showsGroupColumn) }
    }

    /// 地図で、未分類の欄を広げているか。既定は切り。
    ///
    /// 島を畳んで一覧を全幅にしていた。落とし先の島が消えるので、この欄でやりたいこと
    /// （未分類を片端からグループへ入れていく）が、広げた瞬間にできなくなっていた。
    /// いまは地図を出したまま欄の幅だけ増やす。
    var mapShowsOthersOnly: Bool {
        get { defaults.bool(forKey: Key.mapShowsOthersOnly) }
        nonmutating set { defaults.set(newValue, forKey: Key.mapShowsOthersOnly) }
    }

    /// 一覧で、グループに属さないものだけを出すか。既定は切り。
    ///
    /// 「まだどこにも入れていないものを片付ける」ための眺め方。地図の「これだけ」と
    /// 同じ考えで、こちらは一覧に効く。
    var listUngroupedOnly: Bool {
        get { defaults.bool(forKey: Key.listUngroupedOnly) }
        nonmutating set { defaults.set(newValue, forKey: Key.listUngroupedOnly) }
    }

    /// 一覧で、どれかのグループに属するものだけを出すか。既定は切り。
    ///
    /// 「未分類だけ」の裏返し。146個が平らに並ぶ場所では、まとめたものが未分類の海に
    /// 埋もれる — 見出しがあっても、間に何十行も未分類が挟まれば束として読めない。
    /// これを入れると、まとめた29個だけが残る。
    ///
    /// 「未分類だけ」と同時に入れると何も残らないので、片方を入れたらもう片方は落ちる。
    var listGroupedOnly: Bool {
        get { defaults.bool(forKey: Key.listGroupedOnly) }
        nonmutating set { defaults.set(newValue, forKey: Key.listGroupedOnly) }
    }

    /// 地図の右の一覧の幅。0なら決めていない（窓の幅から出す）。
    ///
    /// どちらを厚く見たいかはそのときの用事で変わる。列を出して読むなら広く、
    /// 島の重なりを見るなら狭く。決めた幅は次に開いたときも同じにする。
    var mapOthersWidth: Double {
        get { defaults.double(forKey: Key.mapOthersWidth) }
        nonmutating set { defaults.set(newValue, forKey: Key.mapOthersWidth) }
    }

    // MARK: - Terminal

    var terminalHeight: CGFloat {
        get { thickness(forKey: Key.terminalHeight, edge: .bottom) }
        nonmutating set { defaults.set(Double(newValue), forKey: Key.terminalHeight) }
    }

    /// 右辺に置いたときの幅。高さとは別のキーに持つ——下と右を行き来しても、
    /// それぞれで決めた大きさがそのまま戻ってくるほうが「置き場所を変えた」だけの
    /// 操作として素直だから。
    var terminalWidth: CGFloat {
        get { thickness(forKey: Key.terminalWidth, edge: .right) }
        nonmutating set { defaults.set(Double(newValue), forKey: Key.terminalWidth) }
    }

    var terminalEdge: TerminalPanelEdge {
        get {
            guard let raw = defaults.string(forKey: Key.terminalEdge),
                  let edge = TerminalPanelEdge(rawValue: raw) else { return .bottom }
            return edge
        }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Key.terminalEdge) }
    }

    /// 辺を意識せず読み書きするための入口。ウインドウ側はこちらだけを使う。
    func terminalThickness(for edge: TerminalPanelEdge) -> CGFloat {
        edge == .bottom ? terminalHeight : terminalWidth
    }

    func setTerminalThickness(_ value: CGFloat, for edge: TerminalPanelEdge) {
        switch edge {
        case .bottom: terminalHeight = value
        case .right: terminalWidth = value
        }
    }

    private func thickness(forKey key: String, edge: TerminalPanelEdge) -> CGFloat {
        let stored = defaults.double(forKey: key)
        guard stored > 0 else { return TerminalPanelLayout.defaultThickness(for: edge) }
        return min(
            max(CGFloat(stored), TerminalPanelLayout.minimumThickness(for: edge)),
            TerminalPanelLayout.maximumThickness(for: edge)
        )
    }

    var terminalExpanded: Bool {
        get { defaults.bool(forKey: Key.terminalExpanded) }
        nonmutating set { defaults.set(newValue, forKey: Key.terminalExpanded) }
    }

    // MARK: - Last directory

    /// A plain path, and deliberately not a bookmark: resolving a bookmark to a
    /// protected folder took ~15s before the first window could appear, because
    /// it reaches the filesystem and TCC. This getter touches nothing but
    /// `UserDefaults`, so it is safe on the launch path — whether the folder
    /// still exists is the caller's problem, checked off the main thread.
    ///
    /// The trade-off is that a folder moved between launches is not followed;
    /// that is worth 15 seconds.
    var lastDirectory: URL? {
        get {
            guard let path = defaults.string(forKey: Key.lastDirectory),
                  !path.isEmpty else { return nil }
            return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        }
        nonmutating set {
            guard let newValue else {
                defaults.removeObject(forKey: Key.lastDirectory)
                return
            }
            defaults.set(newValue.standardizedFileURL.path, forKey: Key.lastDirectory)
        }
    }
}
