// SecretManager.swift — 密钥管家（v2.53.0：A 线基线 + B 线材质/排序 popover/账户胶囊/首屏兜底合并；v2.0 Passwords 形态对齐 v20 + 后端席审查 P1/P2/P3 修复；历史：v1.9 双主题/菜单栏/中文字面补偿；
// 刷新只读元信息（lens/status）、改名链字节级校验、子进程超时与管道排空、剪贴板主线程+30s 自清、窗口防共享、认证重入守卫）。
// 窗口版密钥管理器：列表／搜索／复制名字／复制值／显示值／新增／改值／改名／多选删除（删前自动加密备份）。
// 读写统一走 secretcli（~/.local/bin/secretcli，唯一入口，路径按 NSHomeDirectory 拼接）；
// 禁直连任何底层二进制与系统环境通道（审查红线：GUI 只经 secretcli）；不打印明文、不写日志。
// 值只在内存与剪贴板短暂出现；复制值 30 秒后仅当剪贴板仍是我们写的那份才自动清空；锁定／退出即清；临时 stdin 文件 600 权限、用完即删。
// 自检：--selftest 纯逻辑（不碰钥匙串）；--storetest 真实链路（只用 AIS_SELFTEST_MGR_* 自造键，跑完自清）；
// --dupselftest 真库重复 token 回归（只出重复组键名＋SHA256 前 8 位，不打印、不落盘明文）。
import SwiftUI
import AppKit
import LocalAuthentication
import CryptoKit
import Darwin

let storePath = NSHomeDirectory() + "/.local/bin/secretcli"
let namePattern = "[A-Za-z0-9_]{1,64}"   // validName 用 \A..\z 整串匹配，不再依赖裸 ^$（防换行漏网）

// MARK: - 后端席审查修复：三态／单实例／剪贴板守卫／临时件清扫

/// BE-07：注入状态三态。`secretcli status` 的 rc 语义如实映射，故障不再折叠成「未注入」
enum InjectState: Equatable {
    case injected
    case absent
    case fault(String)
    /// 2026-12-13（冷启动卡顿）：键名已列出、状态查询中的过渡态——先出列表，状态再逐条回填
    case checking

    var isInjected: Bool { if case .injected = self { return true }; return false }
    var isAbsent: Bool { if case .absent = self { return true }; return false }   // P3-7：故障不计入「不在库」
    var isFault: Bool { if case .fault = self { return true }; return false }
    var label: String {
        switch self {
        // C-11：status 只答「条目在不在」，文案如实写「在库/不在库」，不宣称已注入环境
        case .injected: return UiL("在库", "In keychain")
        case .absent: return UiL("不在库", "Not in keychain")
        case .checking: return UiL("检查中…", "Checking…")
        case .fault(let m): return UiL("状态异常", "Error") + (m.isEmpty ? "" : UiL("（\(m)）", " (\(m))"))
        }
    }
}

/// BE-01：单实例。flock 独占锁；第二实例发分布式通知请首实例上前台后静默退出。
/// MGR_NO_ACTIVATE=1 时只退出不抢焦点（截图/自动化会话用）。
enum SingleInstance {
    private static var fd: Int32 = -1
    private static var raiseToken: NSObjectProtocol?

    static func acquire() -> Bool {
        let dir = (NSHomeDirectory() as NSString).appendingPathComponent(".config/aisandbox")
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let lockPath = (dir as NSString).appendingPathComponent(".secretmgr.gui.lock")
        let h = open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard h >= 0, flock(h, LOCK_EX | LOCK_NB) == 0 else {
            if h >= 0 { close(h) }
            return false
        }
        fd = h            // fd 常开不关：进程退出由内核自动释放锁；O_CLOEXEC 防子进程继承
        return true
    }

    static func postRaise() {
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("com.aisandbox.secretmgr.raise"), object: nil, deliverImmediately: true)
    }

    static func registerRaiseListener() {
        raiseToken = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.aisandbox.secretmgr.raise"), object: nil, queue: .main) { _ in
            guard ProcessInfo.processInfo.environment["MGR_NO_ACTIVATE"] != "1" else { return }
            NSApp.activate(ignoringOtherApps: true)
            NSApp.windows.first { $0.canBecomeKey }?.makeKeyAndOrderFront(nil)
        }
    }
}

/// BE-04/BE-05：剪贴板归属守卫。归属与 30 秒自清都放在 App 级单例，窗口关闭（VM 释放）也不丢。
final class PasteGuard {
    static let shared = PasteGuard()
    private var change: Int?
    private var expiry: DispatchWorkItem?

    /// 记下本 App 最近一次写剪贴板的 changeCount，并排 30 秒自清
    func mark(_ changeCount: Int) {
        change = changeCount
        expiry?.cancel()
        let work = DispatchWorkItem { [weak self] in
            // BE-05：先按 changeCount 清理剪贴板，再碰 self，避免弱引用失效导致永不清理
            if let cc = self?.change, NSPasteboard.general.changeCount == cc {
                NSPasteboard.general.clearContents()
                NotificationCenter.default.post(name: .mgrClipboardAutoCleared, object: nil)
            }
            self?.change = nil
            self?.expiry = nil
        }
        expiry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: work)
    }

    /// 仅清「本 App 写入且仍留在剪贴板」的值（锁定／退出用；用户复制了别的内容则不误清）
    func clearOwn() {
        expiry?.cancel()
        expiry = nil
        if let cc = change, NSPasteboard.general.changeCount == cc {
            NSPasteboard.general.clearContents()
        }
        change = nil
    }

    /// 无条件清空（手动「清空剪贴板」）
    func clearAll() {
        expiry?.cancel()
        expiry = nil
        change = nil
        NSPasteboard.general.clearContents()
    }
}

/// BE-28：改名共存红标的落盘存储（只含键名对，0600，永不落值）
enum CoexistStore {
    static var path: String {
        (NSHomeDirectory() as NSString).appendingPathComponent(".config/aisandbox/secretmgr.coexist.json")
    }
    static func load() -> [String: String] {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let obj = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return obj
    }
    static func save(_ d: [String: String]) {
        let dir = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        guard let data = try? enc.encode(d) else { return }
        try? data.write(to: URL(fileURLWithPath: path), options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
    }
}

/// v2.7：本地元数据（备注 + 修改时间）——只存键名与纯文本备注，**永不存密钥值**；0600。
/// Passwords 详情页的 Modified / Notes 两栏就靠它对齐；不写入钥匙串，也不进 secretcli。
struct KeyMeta: Codable {
    var note: String = ""
    var modified: Double = 0     // timeIntervalSince1970；0＝未记录
}

/// v2.8：首屏加载门——首次 lens 拉取完成前不展示主窗（避免空窗先亮、内容后到造成的整屏位移观感）
/// v2.74.0 诊断：把启动与锁定关键节点追加到 ~/.config/aisandbox/secretmgr.boot.log（只含状态，不含键值）
enum Boot {
    static func log(_ s: String) {
        let dir = (NSHomeDirectory() as NSString).appendingPathComponent(".config/aisandbox")
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let line = "pid=\(getpid()) \(s) at=\(Int(Date().timeIntervalSince1970))\n"
        let f = (dir as NSString).appendingPathComponent("secretmgr.boot.log")
        if let h = FileHandle(forWritingAtPath: f) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); h.closeFile() }
        else { try? line.write(toFile: f, atomically: true, encoding: .utf8) }
    }
}

/// v2.75.0（用户令 2026-12-14「开屏还是会卡一下，先加载出来画面遮住就行」）：
/// 锁定启动时不走「等首屏数据 ＋ 等 52pt 安全区」那条门——锁定页不依赖数据，
/// 而工具栏已经收起，安全区永远是 0，旧门会把窗口压在全透明里直到 2s 强制显示。
/// v2.75.1：真实鼠标手势时间戳。程序化／合成激活也会带一个「像鼠标」的 currentEvent，
/// 单看事件类型拦不住；以本地事件监听到的真实 mouseDown 为准（2 秒窗口）。
enum UserGesture {
    static var lastMouseDownAt: CFAbsoluteTime = 0
    static func install() {
        _ = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { ev in
            lastMouseDownAt = CFAbsoluteTimeGetCurrent()
            return ev
        }
    }
}

enum LockBoot {
    static var lockedAtLaunch = false
}

enum LoadGate {
    static var firstLoadDone = false
}

/// CR 2026-12-23 载入幕判定：只在锁定/忙碌，或「已解锁但首次加载尚未完成且没有错误」时显示。
/// 空库（首载已完成、rows 空）与首载失败（listError 非空）必须露出空态/重试并恢复工具栏按钮。
func shouldShowLoadVeil(locked: Bool, busy: Bool, rowsEmpty: Bool,
                        firstLoadDone: Bool, hasListError: Bool) -> Bool {
    if locked || busy { return true }
    return rowsEmpty && !firstLoadDone && !hasListError
}

/// CR 2026-12-23：验收解锁只在带 DEBUG 的测试构建编译；发布构建（build_secretmgr.sh 的
/// swiftc -O 不带 -DDEBUG）不包含 MGR_UNLOCK_DELAY / acceptanceUnlock。
enum AcceptanceUnlock {
#if DEBUG
    static let compiledIn = true
#else
    static let compiledIn = false
#endif
}

enum MetaStore {
    static var path: String {
        (NSHomeDirectory() as NSString).appendingPathComponent(".config/aisandbox/secretmgr.meta.json")
    }
    static func load() -> [String: KeyMeta] {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let obj = try? JSONDecoder().decode([String: KeyMeta].self, from: data) else { return [:] }
        return obj
    }
    static func save(_ d: [String: KeyMeta]) {
        let dir = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        guard let data = try? enc.encode(d) else { return }
        try? data.write(to: URL(fileURLWithPath: path), options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
    }
}

/// BE-37：启动清扫残留临时明文件（进程被强杀时 defer 不执行，600 明文件会留在 TMPDIR）
func sweepTempFiles() {
    let fm = FileManager.default
    let dir = NSTemporaryDirectory()
    guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return }
    let now = Date()
    for name in names {
        let okPrefix = name.hasPrefix("aisandbox-secretmgr-") || name.hasPrefix("ais-selftest-bin-")
        guard okPrefix, name.hasSuffix(".stdin") else { continue }
        let path = (dir as NSString).appendingPathComponent(name)
        guard let attrs = try? fm.attributesOfItem(atPath: path),
              let mtime = attrs[.modificationDate] as? Date,
              now.timeIntervalSince(mtime) > 3600 else { continue }
        try? fm.removeItem(atPath: path)
    }
}

func trimNL(_ s: String) -> String {
    var v = s
    if v.hasSuffix("\n") { v.removeLast() }
    return v
}

func trimSpace(_ s: String) -> String {
    s.trimmingCharacters(in: .whitespacesAndNewlines)
}

/// 把 toast 源文本（secretcli stderr 等）截断至 ≤200 字符，防长错误刷屏（L 项）
func clip(_ s: String, _ maxLen: Int = 200) -> String {
    s.count <= maxLen ? s : String(s.prefix(maxLen - 1)) + "…"
}

/// 解析 `secretcli lens` 的一行：`KEY<TAB>长度`；只含元信息，不含值。格式不符返回 nil（防御式）
func parseLensLine(_ line: String) -> (key: String, length: Int)? {
    let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
    guard parts.count == 2, let n = Int(parts[1]), n >= 0 else { return nil }
    let key = String(parts[0])
    return key.isEmpty ? nil : (key, n)
}

/// 剥掉后端 get 在 stdout 末尾追加的那一个 LF 信封（协议拆帧，不是值规范化：值本身的真实尾换行会保留）
func stripFramingLF(_ d: Data) -> Data {
    var v = d
    if v.last == 0x0A { v.removeLast() }
    return v
}

/// 内存计算 SHA256 十六进制摘要（值不出内存、摘要也不打印，仅用于改名链的等值比对）
func sha256Hex(_ d: Data) -> String {
    SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
}

/// R12 回归：把「名字＋值摘要」压成重复组（纯逻辑，不碰钥匙串；--selftest 与 --dupselftest 共用同一函数）
/// 只回键名分组，摘要不进输出；同摘要 ≥2 条才算一组，组内按键名升序、组间按组首升序。
func duplicateGroupsByDigest(_ entries: [(name: String, digest: String)]) -> [[String]] {
    var byDigest: [String: [String]] = [:]
    for e in entries { byDigest[e.digest, default: []].append(e.name) }
    return byDigest.values.filter { $0.count > 1 }
        .map { $0.sorted() }
        .sorted { ($0.first ?? "") < ($1.first ?? "") }
}

/// 列表左侧字母图块的字符（仿「密码」App 灰底字母块）
/// 行图标：已知服务/用途映射到对应 SF Symbol（Passwords 行首是图标块，不是纯字母）
func rowSymbol(_ name: String) -> String? {
    let n = name.uppercased()
    if n.contains("ALIYUN") || n.contains("ALI") && n.contains("CLOUD") { return "cloud.fill" }
    if n.contains("DEEPSEEK") { return "brain.head.profile" }
    if n.contains("GITHUB") || n.contains("GITLAB") { return "chevron.left.forwardslash.chevron.right" }
    if n.contains("FEISHU") || n.contains("LARK") { return "bird.fill" }
    if n.contains("TAILSCALE") || n.contains("TAILNET") { return "network" }
    if n.contains("TENCENT") { return "cloud.fill" }
    if n.contains("VOLC") { return "flame.fill" }
    if n.contains("KDBX") || n.contains("MASTER") { return "lock.shield.fill" }
    if n.contains("MACREMOTE") { return "display" }
    if n.contains("TOKEN") || n.contains("AUTHKEY") || n.contains("KEY") || n.contains("ACCESS") { return "key.fill" }
    if n.contains("DOCS") { return "doc.text.fill" }
    return nil
}

func iconLetter(_ s: String) -> String {
    let t = s.trimmingCharacters(in: .whitespaces)
    guard let c = t.first else { return "?" }
    return String(c).uppercased()
}

/// R11：键名 → 厂商真实图标资源名（VendorIcons/ 下同名 png）；未命中返回 nil 走 SF Symbol/字母
func rowIconAsset(_ name: String) -> String? {
    let n = name.uppercased()
    if n.contains("ALIYUN") || (n.contains("ALI") && n.contains("CLOUD")) { return "aliyun" }
    if n.contains("BIGMODEL") || n.contains("GLM") { return "bigmodel" }
    if n.contains("DEEPSEEK") || n.contains("DSH") { return "deepseek" }
    if n.contains("FEISHU") || n.contains("LARK") { return "feishu" }
    if n.contains("TENCENT") { return "tencent" }
    if n.contains("VOLC") { return "volcengine" }
    if n.contains("KIMI") || n.contains("MOONSHOT") { return "kimi" }
    return nil
}

extension Notification.Name {
    static let mgrClipboardAutoCleared = Notification.Name("mgrClipboardAutoCleared")
    static let mgrDetailChanged = Notification.Name("mgrDetailChanged")
    /// v2.1：菜单栏「快捷添加」写入成功后通知窗口刷新（窗口可能没开，监听者可省）
    static let mgrStoreChanged = Notification.Name("mgrStoreChanged")
    /// 验收辅助：外部请求选中某条（MGR_SELECT 用）
    static let mgrAcceptanceSelect = Notification.Name("mgrAcceptanceSelect")
}

/// 窗口一次性配置（W-509 订正口径）：尺寸用户令「锁定这个大小不准变」——setFrame 固定 900×530，
/// 禁拖拽缩放（去 .resizable）、禁全屏、min=max 双保险、灰掉放大按钮。
/// v1.8：默认「整窗统一」通高工具栏带，主题色＝标题栏；工具栏标题文字隐藏（与「密码」App 实测一致）。
/// 标题栏联动底色宿主（R1）：ChromeHostView 仅作为窗口内不拦截点击的空宿主；
/// 反差色改由 ContentView 顶部 SwiftUI 渐变叠层实现（能确保证明在内容之上、随选中态动效）。
final class ChromeHostView: NSView {
    /// v2.3：入窗即刻同步回调——窗口还没上屏就把尺寸/位置/样式定死，杜绝首帧后再变造成的整屏位移
    var onAttach: ((NSWindow) -> Void)?
    private var attached = false
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard !attached, let w = window else { return }
        attached = true
        onAttach?(w)
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// R1：中栏玻璃透底（Passwords 同款「同窗口内混合」）。窗口保持不透明深底，
/// 玻璃混的是本窗内容而不是桌面壁纸，避免浅色壁纸把深色界面拉灰。
/// 只有中栏列表使用；侧栏／详情栏保持实色。
struct VibrancyBg: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .sidebar
    var blending: NSVisualEffectView.BlendingMode = .withinWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = blending
        v.state = .active
        return v
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blending
        nsView.state = .active
        // 2026-12-12：浅色模式下玻璃材质会渲染成灰块（Passwords 浅色列表是白底）→ 浅色隐藏，由 listShade 白底接管
        let dark = NSApp?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        nsView.isHidden = !dark
    }
}

/// v2.67.1（用户令 2026-12-12 23:33「分隔条要是独立 Liquid Glass、能透出下面的列表内容」）：
/// 列表｜详情之间的独立玻璃分隔条（13pt 宽）。要点＝blendingMode .withinWindow：
/// 采样本窗下层内容（列表行／选中高亮），行内容从玻璃下面透出并被模糊；
/// 若用默认 .behindWindow 会去采桌面壁纸，看起来就是一块与背景融成一片的不透明色。
struct SeparatorGlass: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = AdaptiveGlassView()
        v.material = .sidebar          // v2.67.3 实测：underWindowBackground 的白色蒙皮把行差压到 +5，sidebar 更透
        v.blendingMode = .withinWindow
        v.state = .active
        v.isEmphasized = true     // v2.67.3：提高振动态对比，下层行差才透得出来
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = .sidebar
        nsView.blendingMode = .withinWindow
        nsView.state = .active
        (nsView as? AdaptiveGlassView)?.applyAlpha()
    }
}

/// v2.67.5（浅色核对）：同一块材质在白底上比深底显著得多（实测浅色 237 vs 254，深色 42 vs 33），
/// 21pt 宽的条会看成一条灰槽。按外观给不透明度：深色 0.6（既有调参）、浅色 0.34（压回接近底色，
/// 保留玻璃纹理与行线透出）。系统外观切换时同步重算，避免浅色下滞留深色档。
final class AdaptiveGlassView: NSVisualEffectView {
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAlpha()
    }
    func applyAlpha() {
        // v2.68.0（用户令「去掉不自然灰晕，不要突兀灰块」）：再降一档——浅色 0.34→0.14（实测 246→250，
        // 对白底差 8→4）、深色 0.6→0.40（41→38，差 6→3）。条仍是真实材质（内容照样透出），只是不再成块。
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        alphaValue = dark ? 0.40 : 0.14
    }
}

/// v2.67.5（用户令「竖线要纯色」）：分栏竖线覆盖层——改由 AppKit 画，按 backing scale 取整到
/// 物理像素、关抗锯齿后一次填满整像素矩形。SwiftUI 的 1pt Rectangle 在 fractional 布局下
/// 会落成「1pt 跨 3px、两侧半透明」的次像素混合；这里坐标全部 round 到 device pixel，
/// 保证每条线恰好占满整数个物理像素、颜色与 dividerStrong 完全一致（不叠任何系统线）。
struct ColumnHairlines: NSViewRepresentable {
    var xs: [CGFloat] = []          // 每条线的中心（pt）
    var color: NSColor = .clear
    // v2.75.0（用户令 2026-12-14「竖线要用跟横线一样的颜色粗细配置」）：
    // 横线是 UIAlign.separator + 0.5pt；竖线此前是 dividerStrong + 1pt，颜色深浅与粗细都对不上。
    // 现在同一套口径，另加 1pt 底衬（页面底色）盖掉 NSSplitView 自带那条，避免两条并排成双线。
    var width: CGFloat = 0.5
    var maskColor: NSColor? = nil

    func makeNSView(context: Context) -> HairlineView { HairlineView() }
    func updateNSView(_ nsView: HairlineView, context: Context) {
        nsView.xs = xs
        nsView.color = color
        nsView.width = width
        nsView.maskColor = maskColor
        nsView.needsDisplay = true
    }
}

final class HairlineView: NSView {
    var xs: [CGFloat] = []
    var color: NSColor = .clear
    var width: CGFloat = 0.5
    var maskColor: NSColor? = nil
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }   // 只画不挡点击
    override func draw(_ dirtyRect: NSRect) {
        guard !xs.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let scale = window?.backingScaleFactor ?? 2
        let c = color.usingColorSpace(.sRGB) ?? color
        ctx.saveGState()
        ctx.setShouldAntialias(false)
        ctx.setAllowsAntialiasing(false)
        for x in xs {
            // 先铺 1pt 底衬盖掉系统分栏线，再画与横线同色同粗的细线（居中对齐到 x）
            if let m = maskColor?.usingColorSpace(.sRGB) ?? maskColor {
                let m0 = ((x - 0.5) * scale).rounded()
                let m1 = ((x + 0.5) * scale).rounded()
                m.setFill()
                ctx.fill(NSRect(x: m0 / scale, y: 0, width: max(1 / scale, (m1 - m0) / scale), height: bounds.height))
            }
            let p0 = ((x - width / 2) * scale).rounded()
            let p1 = ((x + width / 2) * scale).rounded()
            c.setFill()
            ctx.fill(NSRect(x: p0 / scale, y: 0, width: max(1 / scale, (p1 - p0) / scale), height: bounds.height))
        }
        ctx.restoreGState()
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// v2.68.5：首屏顶距门的全局状态——AppDelegate 的 2s 兜底淡入要等它落定，避免露出被顶栏裁掉的首帧
enum TopGateState {
    static var settled = false
    /// 2026-12-13（FE-P2-01）：兜底强制显示后永久放行，门不得再把窗口藏回去
    static var forced = false
}

/// v2.70.0：系统语言（中文 → zh，其余 → en）
func appSystemLang() -> String {
    // v2.70.1：首选列表里只要有中文就用中文（本机首选 en-US、次选 zh-Hans-US，用户口径视为中文系统）；
    // 纯英文系统（列表无 zh）仍是英文。
    let prefs = Locale.preferredLanguages.map { $0.lowercased() }
    return prefs.contains(where: { $0.hasPrefix("zh") }) ? "zh" : "en"
}

/// v2.70.3 审查补口：视图层本地化镜像。
/// ContentView 的 @AppStorage lang 是唯一语言事实，但顶层枚举（Category / InjectState）
/// 拿不到视图状态——切到英文后它们仍吐中文，界面就成了半中半英。
/// 这里只做「读当前语言」的进程内镜像，在 coreView 求值前同步一次，不参与任何业务逻辑。
enum UiLang { static var zh = (appSystemLang() == "zh") }
func UiL(_ zh: String, _ en: String) -> String { UiLang.zh ? zh : en }

/// v2.69.2（用户令「打开瞬间必须有真实首屏、不能靠隐藏窗口」）：关掉 SwiftUI ScrollView 背后的
/// NSScrollView 自动内容内边距——系统顶部安全区在数据加载后才落地（实测 0→52），会自动改 contentInsets，
/// 使内容在首帧上移 52pt 被顶栏裁掉。关掉后顶距完全由内容自己的 52pt padding 决定，任何一帧都正确。
struct KillScrollAutoInset: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { AutoInsetKiller() }
    func updateNSView(_ nsView: NSView, context: Context) { (nsView as? AutoInsetKiller)?.apply() }
}

final class AutoInsetKiller: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        apply()
        retry(8)
    }
    func apply() {
        guard let sv = enclosingScrollView else { return }
        sv.automaticallyAdjustsContentInsets = false
        sv.contentInsets = NSEdgeInsets()
        sv.scrollerInsets = NSEdgeInsets()
    }
    private func retry(_ n: Int) {
        guard n > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.apply()
            self?.retry(n - 1)
        }
    }
}

/// BE-23：sheet 窗口不在主窗 sharingType 覆盖范围内；在 sheet 内容根上挂一层，进入窗口即设同一共享策略
struct WindowSharingGuard: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { return SharingGuardView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

final class SharingGuardView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // 2026-12-12 用户令「解决不能截图」：默认允许截图（与 Passwords 一致）；需要防录屏时以 MGR_PRIVATE=1 启动
        window?.sharingType = ProcessInfo.processInfo.environment["MGR_PRIVATE"] == "1" ? .none : .readOnly
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 窗口一次性配置（W-509 订正口径）：尺寸用户令「锁定这个大小不准变」——setFrame 固定 900×530，
/// 禁拖拽缩放（去 .resizable）、禁全屏、min=max 双保险、灰掉放大按钮。
/// BE-14：只在窗口首次出现时给一次位置（不再每拍拽回左上角）；尺寸抽查 2 拍后交还给系统 clamp。
struct WindowConfigurator: NSViewRepresentable {
    static var didPlace = false
    static let captureMode = ProcessInfo.processInfo.environment["MGR_CAPTURE"] == "1"

    /// BE-41：非截图/测试模式下记忆窗口上次位置（Passwords 同款）；截图模式仍钉左半屏左上角
    static func savedOrigin() -> NSPoint? {
        guard let arr = UserDefaults.standard.array(forKey: "mgrWindowOrigin"), arr.count == 2 else { return nil }
        func asDouble(_ v: Any) -> Double? {
            if let n = v as? NSNumber { return n.doubleValue }
            if let s = v as? String { return Double(s) }
            return nil
        }
        guard let x = asDouble(arr[0]), let y = asDouble(arr[1]) else { return nil }
        return NSPoint(x: x, y: y)
    }

    static func saveOrigin(_ origin: NSPoint) {
        UserDefaults.standard.set([Double(origin.x), Double(origin.y)], forKey: "mgrWindowOrigin")
    }

    /// 应用锁定：900×530 四边全锁（Passwords 实测 / 用户令「锁定这个大小不准变」）
    static func applyLock(_ win: NSWindow, place: Bool) {
        let content = NSSize(width: 900, height: 478)   // v2.11：整窗＝900×530（Passwords 默认窗口实测），工具栏带 52pt 另计
        win.setFrameAutosaveName("")
        win.isRestorable = false
        win.styleMask.remove(.resizable)
        win.styleMask.insert(.fullSizeContentView)
        let titleBarH = win.frame.height - win.contentLayoutRect.height
        win.contentMinSize = content
        win.contentMaxSize = content
        win.minSize = NSSize(width: content.width, height: content.height + titleBarH)
        win.maxSize = NSSize(width: content.width, height: content.height + titleBarH)
        let want = NSSize(width: content.width, height: content.height + titleBarH)
        if abs(win.frame.height - want.height) > 0.5 || win.frame.width != want.width {
            let f = win.frame
            let origin = NSPoint(x: f.minX, y: f.maxY - want.height)
            win.setFrame(NSRect(origin: origin, size: want), display: true)
        }
        // BE-14：首次出现时放在屏幕左半屏左上角（与本任务红线「KimiCU 只用左半屏普通窗口」一致）；
        // 之后不再每拍归位，避免用户/系统刚还原的位置被反复拽回
        if place {
            // 2026-12-13（FE-P2-03）：主屏＝NSScreen.screens.first（带菜单栏那块），
            // 不再用 win.screen/NSScreen.main——键窗在 Sidecar 时会把主窗落到副屏。
            if let s = NSScreen.screens.first ?? NSScreen.main {
                let vf = s.visibleFrame
                let fallback = Self.captureMode
                    ? NSPoint(x: vf.minX + 8, y: vf.maxY - want.height - 8)
                    : NSPoint(x: vf.midX - want.width / 2, y: vf.midY - want.height / 2)
                let base = Self.captureMode ? fallback : (Self.savedOrigin() ?? fallback)
                let x = min(max(base.x, vf.minX), max(vf.minX, vf.maxX - want.width))
                let y = min(max(base.y, vf.minY), max(vf.minY, vf.maxY - want.height))
                let target = NSPoint(x: x, y: y)
                if win.frame.origin != target { win.setFrameOrigin(target) }
            }
        }
        // v2.65.1（用户实测「为什么可以全屏」）：.fullScreenAuxiliary 不等于禁全屏，
        // 正确值是 .fullScreenNone；配合已禁用的绿灯按钮与去 .resizable，三路一起堵。
        win.collectionBehavior = [.fullScreenNone]
        win.standardWindowButton(.zoomButton)?.isEnabled = false
        win.standardWindowButton(.zoomButton)?.isEnabled = false
        captureShared(win)
        // 2026-12-12：外观跟随系统（浅色模式走浅色盘），不再强制 darkAqua——强制深色会让浅色系统下的中栏玻璃发灰黑
        win.appearance = nil
        // 玻璃在「窗内」混合：窗口保持不透明深底，中栏混的是本窗内容而不是桌面壁纸
        win.isOpaque = true
        win.backgroundColor = UIAlign.bgMainNS
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .visible
        // v2.68.5（用户实测「每次打开卡片有一半被顶栏挡住」）：SwiftUI 的工具栏在首帧尚未安装，
        // 顶部安全区 inset 为 0，侧栏/列表内容整体上移 52pt 被顶栏盖住，数据加载后才跳回。
        // 这里在窗口入窗的第一拍就建好 NSToolbar（SwiftUI 之后会接管填充），让 52pt inset 从第一帧起生效。
        if win.toolbar == nil {
            let tb = NSToolbar(identifier: "MgrMainToolbar")
            tb.displayMode = .iconOnly
            win.toolbar = tb
        }
        if let tb = win.toolbar { tb.displayMode = .iconOnly }
        // v2.67.5（用户令「窗口尺寸锁不准变」）：min=max 只能挡住用户的拖拽与系统的
        // zoom/fullscreen；内容进去编辑态后 AppKit 仍可能按「内容 fittingSize」把窗口整体
        // 撑大（历史实测 900×530 → 902×550）。这里给尺寸加一道运行期硬闸：任何一次 resize
        // 都会在 didResize 里被夹回锁定尺寸（左上角不动），越界回调写 NSLog 便于复核。
        WindowSizeClamp.install(win: win, target: want)
    }

    /// v2.67.5：窗口尺寸运行期硬闸。AppKit 对内容自适应的窗口可能在布局变化（进编辑态、
    /// 长文本撑高、焦点环出现）时按 fittingSize 调 setFrame，绕过 min/maxSize 的期望；
    /// 监听 didResize 并夹回，保证「这个大小不准变」。reentrant 用 clamping 旗标挡住。
    final class WindowSizeClamp {
        private static var byWindow: [ObjectIdentifier: WindowSizeClamp] = [:]
        private let target: NSSize
        private weak var win: NSWindow?
        private var token: NSObjectProtocol?
        private var clamping = false

        static func install(win: NSWindow, target: NSSize) {
            let key = ObjectIdentifier(win)
            if let old = byWindow[key] {
                if abs(old.target.width - target.width) < 0.5 && abs(old.target.height - target.height) < 0.5 { return }
                old.remove()
            }
            let c = WindowSizeClamp(win: win, target: target)
            byWindow[key] = c
            c.observe()
        }

        private init(win: NSWindow, target: NSSize) {
            self.win = win
            self.target = target
        }

        private func observe() {
            guard let win = win else { return }
            token = NotificationCenter.default.addObserver(
                forName: NSWindow.didResizeNotification, object: win, queue: .main
            ) { [weak self] _ in self?.clamp() }
            // MGR_FORCE_RESIZE=1：验收钩子——故意把窗口撑到历史故障尺寸，验证硬闸能把窗口夹回
            if ProcessInfo.processInfo.environment["MGR_FORCE_RESIZE"] == "1" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                    guard let w = self?.win else { return }
                    let bad = NSSize(width: self!.target.width + 2, height: self!.target.height + 20)
                    w.setFrame(NSRect(origin: NSPoint(x: w.frame.minX, y: w.frame.maxY - bad.height),
                                      size: bad), display: true)
                }
            }
        }

        private func clamp() {
            guard let w = win, !clamping else { return }
            let f = w.frame
            guard abs(f.width - target.width) > 0.5 || abs(f.height - target.height) > 0.5 else { return }
            clamping = true
            let origin = NSPoint(x: f.minX, y: f.maxY - target.height)   // 左上角不动
            w.setFrame(NSRect(origin: origin, size: target), display: true)
            clamping = false
            NSLog("[SIZELOCK] clamp %.1fx%.1f -> %.1fx%.1f", f.width, f.height, target.width, target.height)
        }

        private func remove() {
            if let t = token { NotificationCenter.default.removeObserver(t) }
            token = nil
        }
    }

    /// v2.64.0（用户令 2026-12-12 18:03「去掉按钮显示」）：把系统给 NavigationSplitView 加的
    /// 侧栏开关项从工具栏真正移除（SwiftUI 的 .toolbar(removing:) 在此 SDK 只删 AX 不删图标）。
    static func stripSidebarToggle(_ win: NSWindow) {
        guard let tb = win.toolbar else { return }
        var removed = false
        var i = tb.items.count - 1
        while i >= 0 {
            let id = tb.items[i].itemIdentifier
            if id == .toggleSidebar || id.rawValue.lowercased().contains("sidebar") {
                tb.removeItem(at: i)
                removed = true
            }
            i -= 1
        }
        if removed { tb.displayMode = .iconOnly }
    }

    /// v2.66.8（犯错库召回：低频定时复查必漏，须挂「每一拍」）：监听 NSWindow.didUpdateNotification，
    /// 窗口每次更新都扫一遍工具栏，发现侧栏开关项就删。扫描只比 ~10 个 identifier，开销可忽略。
    static func installSidebarGuard(_ win: NSWindow) {
        guard sidebarGuardTokens[ObjectIdentifier(win)] == nil else { return }
        let token = NotificationCenter.default.addObserver(
            forName: NSWindow.didUpdateNotification, object: win, queue: .main
        ) { [weak win] note in
            guard let win = (note.object as? NSWindow) ?? win else { return }
            stripSidebarToggle(win)
        }
        sidebarGuardTokens[ObjectIdentifier(win)] = token
    }

    private static var sidebarGuardTokens: [ObjectIdentifier: NSObjectProtocol] = [:]

    /// 2026-12-13 用户令（参考密码 App 竖分割线）：系统 NSSplitView 的 divider 颜色不开放，
    /// 在 splitView 上加一层只画线的透明视图（不拦截点击），把分栏竖线统一成 #E5E5E5 / 1pt。
    final class SplitDividerOverlay: NSView {
        weak var split: NSSplitView?
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draw(_ dirtyRect: NSRect) {
            guard let sp = split else { return }
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let c = dark
                ? NSColor(srgbRed: 72.0/255, green: 72.0/255, blue: 72.0/255, alpha: 1)
                : NSColor(srgbRed: 229.0/255, green: 229.0/255, blue: 229.0/255, alpha: 1)
            c.setFill()
            var x: CGFloat = 0
            let subs = sp.arrangedSubviews
            for (i, v) in subs.enumerated() {
                x += v.frame.width
                guard i < subs.count - 1 else { break }
                let w = max(1, sp.dividerThickness)
                NSRect(x: x, y: 0, width: w, height: bounds.height).fill()
                x += w
            }
        }
    }

    static func allVerticalSplits(_ v: NSView) -> [NSSplitView] {
        var out: [NSSplitView] = []
        // 只处理两栏主分栏（侧栏|内容 900pt、列表|详情 679pt）；详情列内部若有嵌套 split
        // 不挂覆盖层，否则会在详情区中间多画一条竖线（2026-12-13 实测 x=745 多余线）。
        // 窗口锁定 900×530，主分栏宽度恒定，600pt 阈值安全。
        if let s = v as? NSSplitView, s.isVertical, s.arrangedSubviews.count >= 2,
           s.frame.width >= 600 {
            out.append(s)
        }
        for sub in v.subviews { out.append(contentsOf: allVerticalSplits(sub)) }
        return out
    }

    static func installDividerOverlays(_ win: NSWindow) {
        // 2026-12-13 用户报「双线/接缝无线」：分栏竖线只保留 SwiftUI ColumnHairlines 一套画法。
        // 本覆盖层与其重叠且颜色不同（229 vs 198），实测在 x=221/526 旁再叠一条，故停用。
    }

    /// BE-22：立即设共享策略（NSWindow 默认 sharingType 是 readOnly，不能等 0.3 秒后的第一拍）
    static func captureShared(_ win: NSWindow) {
        // 2026-12-12 用户令：默认 .readOnly（可截图/录屏，与 Passwords 一致）；MGR_PRIVATE=1 时退回 .none 防共享
        let hide = ProcessInfo.processInfo.environment["MGR_PRIVATE"] == "1"
        win.sharingType = hide ? .none : .readOnly
        for w in NSApplication.shared.windows {
            w.sharingType = hide ? .none : .readOnly
        }
    }

    /// 首帧未拿到窗口时不必干等：后续几拍里只要还没定过位，就补一次定位（BE-41/首帧时序修复）
    private func scheduleLock(_ v: NSView, delay: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak v] in
            guard let win = v?.window else { return }
            Self.stripSidebarToggle(win)   // v2.64.0：SwiftUI 可能重建工具栏，每拍补删
            Self.installDividerOverlays(win)   // 2026-12-13：分栏竖线覆盖层每拍补挂（幂等）
            if !Self.didPlace {
                Self.captureShared(win)
                Self.didPlace = true
                Self.applyLock(win, place: true)
            } else {
                Self.applyLock(win, place: false)
            }
        }
    }

    func makeNSView(context: Context) -> NSView {
        let v = ChromeHostView()
        // v2.3：入窗同步定版（此时窗口尚未上屏）→ 用户看不到任何位移
        v.onAttach = { [weak v] win in
            Self.installSidebarGuard(win)      // v2.66.8：逐拍清理侧栏开关项
            Self.installDividerOverlays(win)   // 2026-12-13：分栏竖线按参考图统一（#E5E5E5 / 1pt）
            win.animationBehavior = .none      // v2.3：禁开窗缩放动画，避免用户看到整屏「长大/上移」
            win.isRestorable = false
            // v2.10：建窗即全透明，等首屏数据就绪再淡入——消掉「空窗先亮、内容后到」的闪现
            if ProcessInfo.processInfo.environment["MGR_CAPTURE"] != "1" { win.alphaValue = 0 }
            // 兜底（修「GUI 打不开」）：首屏数据迟迟不就绪时（钥匙串授权被拒／慢），窗口会永远全透明。
            // 2026-12-13（FE-P2-01）：原「2 秒无条件淡入」被 guard settled 变成空操作；改为强制显示
            // 并把门永久放行（forced），既保证 2 秒内能看见，也避免 6s 兜底之后被门反撤销。
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak win] in
                guard let win else { return }
                if win.alphaValue < 1 {
                    TopGateState.forced = true
                    NSLog("[TOPGATE] forced show after 2s")
                    NSAnimationContext.runAnimationGroup { ctx in
                        ctx.duration = 0.12
                        win.animator().alphaValue = 1
                    }
                    if win.isMiniaturized { win.deminiaturize(nil) }
                    win.makeKeyAndOrderFront(nil)
                }
            }
            Self.applyLock(win, place: !Self.didPlace)
            Self.didPlace = true
            Self.captureShared(win)
            _ = v
        }
        // 兜底一拍：万一入窗回调拿不到（分栏异步重建），再补一次幂等夹紧
        scheduleLock(v, delay: 0.12)
        // v2.64.3：数据到达后内容最小高可能把窗撑大（实测出现过 530→550），补两拍只夹尺寸、不挪位置
        scheduleLock(v, delay: 1.5)
        scheduleLock(v, delay: 3.0)
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

// ===== v1.8 GUI 对齐实测常量（来源：基准 A/B 截图实测 + KimiCU 辅助功能树，2026-12-10）=====
enum UIAlign {
    static let sidebarWidth: CGFloat = 221        // v2.29：AX 实测 Passwords 侧栏 221（旧值 224 使中栏少 8pt）
    static let listWidth: CGFloat = 305           // Passwords 中栏宽（实测）
    /// v2.68.0（2026-12-13 用户令「滚动条两侧都要留空」）：列表右缘的滚动 gutter 宽度。
    /// 行内容/行线止于 526−12＝514；滑块 6pt 居中于 514..526（左右各 3pt），不压内容也不贴竖线。
    static let listScrollGutter: CGFloat = 12
    static let toolbarHeight: CGFloat = 52        // 工具栏带宽＝列表区顶（实测）
    static let cardWidth: CGFloat = 96            // v2.35：AX 实测 Passwords 卡宽 96、第二张起点 115（旧值 97/116）
    static let cardHeight: CGFloat = 66
    static let cardGap: CGFloat = 8
    static let cardMargin: CGFloat = 11
    /// NavigationSplitView 侧栏内容内缩 6pt（实测：卡框 x=17 ＝ 代码 11 ＋ 6；v1.8.1 收口补偿）
    static let sidebarInset: CGFloat = 6
    /// 网格 leading padding 补偿后：5 ＋ 6 ＝ 11 ＝ Passwords 卡框实测
    static let cardLead: CGFloat = cardMargin - sidebarInset
    static let listRowHeight: CGFloat = 56        // 行高（实测 y61.2→117.2）
    static let detailLeading: CGFloat = 286        // 分隔线起：目标 x288（栏内 64）；本机实测有 +2 偏移，故写 286

    // ===== 语义主题：深色＝基准 A 屏显值；浅色＝Passwords 浅色实测（pw_now.png，同 KimiCU 通道）=====
    // 颜色一律用 NSColor(name:dynamicProvider:) 动态提供者，跟随系统外观自动切换；
    // 深色值沿用 ICC 逆变换（sRGB 源），浅色值直接取屏显读数（浅色通道近线性，偏移 ≤1）。
    enum Theme {
        static func dy(_ dark: NSColor, _ light: NSColor) -> NSColor {
            NSColor(name: nil) { appearance in
                if let best = appearance.bestMatch(from: [.aqua, .darkAqua]), best == .darkAqua {
                    return dark
                }
                return light
            }
        }
        static func rgb(_ r: Int, _ g: Int, _ b: Int, _ a: CGFloat = 1) -> NSColor {
            NSColor(srgbRed: CGFloat(r)/255, green: CGFloat(g)/255, blue: CGFloat(b)/255, alpha: a)
        }
        // 中栏／右栏／工具栏底：深 (33,32,30→屏显30,29,28)；浅 白 255
        static let bgMain = dy(rgb(38,37,35), rgb(255,255,255))   // v2.54 R2 色阶：屏显 32→35（Passwords 基准 35）
        // 侧栏底：深 (44,42,39→39,37,35)；浅 245,244,242（Passwords 2x 实测）
        static let sidebar = dy(rgb(48,47,44), rgb(245,244,242))   // v2.54 R2 色阶：屏显 38→43（Passwords 基准 43）
        // 列表列底：深 31,30,28（Passwords 深色实测 31,30,26，比右栏暗一档）；浅 白
        static let bgList = dy(rgb(39,38,36), rgb(255,255,255))   // v2.54 R2 色阶：屏显 29→32（Passwords 基准 32）
        // 工具栏带：Passwords 深色实测 (42,42,40)，比列表底亮一档；浅色白
        static let toolbarBand = dy(rgb(46,45,41), rgb(255,255,255))   // v2.54 R2 色阶：屏显 37→41（Passwords 工具栏实测 41..43）
        // 分类卡未选中：深 (68,65,63→59,57,55)；浅 240,239,237（Passwords 2x 实测，与侧栏底差 5）
        static let cardFill = dy(rgb(71,70,68), rgb(240,239,237))
        // 选中卡填充（v20 R5）：深浅两套统一官方 SDK 蓝（用户令「选择的蓝色要使用官方SDK蓝色」）
        static let cardSelected = NSColor.systemBlue
        // 侧栏行选中底（BE-19）：浅色用深一档的 6% 黑，不再用 7% 白（浅色下看不见）
        static let rowSelected = dy(rgb(255,255,255,0.07), rgb(0,0,0,0.06))
        // 图标圆：深色屏显 (0,110,237)/(73,180,62)/(235,130,38)；浅色同值（Passwords 活跃态实测取样，
        // 此前误取「非活跃态淡化色」导致偏浅，v2.2 订正）
        static let blue = dy(rgb(6,112,245), rgb(0,110,237))
        static let green = dy(rgb(31,195,55), rgb(73,180,62))
        static let orange = dy(rgb(246,139,0), rgb(235,130,38))
        // 主文字：深 (229→225)；浅 近黑 (28,28,30)
        static let primaryText = dy(rgb(229,229,229), rgb(28,28,30))
        // 次要文字：深 (146→135)；浅 140（Passwords 行副标题 2x 实测众数 138–140）
        static let secondary = dy(rgb(162,160,160), rgb(140,140,140))
        // 工具栏副标题：深 (153→142)；浅 (128,128,128)
        static let subtitle = dy(rgb(153,153,152), rgb(128,128,128))
        // 右栏空态图标：深 (97→86)；浅 (189,189,189)
        static let emptyIcon = dy(rgb(97,96,94), rgb(196,196,196))
        // 右栏空态标题/说明：深 (164→154)；浅 (128,128,128)
        static let emptyTitle = dy(rgb(164,163,163), rgb(139,139,139))
        // 分隔线：深 (64→56)；浅 (228,228,228)
        // 2026-12-13 用户反馈「还是深了」：参考图实测 #E5E5E5，但本窗口列更宽（526pt vs 286pt），
        // 同色长线视觉更重；按观感再调浅一档：浅色 238、深色 72。
        static let separator = dy(rgb(72,72,72), rgb(238,238,238))
        // v2.63.1（用户令 2026-12-12 17:36）：图标块底改透明——底色自然等于所在行/卡片底色，
        // 浅色下不再出现压在白色中栏上的灰方块；不新造硬编码色值去凑。深色同理跟随。
        static let iconTile = NSColor.clear
        // 搜索框底（Passwords 实测：浅 239,239,239；深 66,66,65）
        static let searchFill = dy(rgb(66,66,64), rgb(239,239,239))
        static let iconTileStroke = dy(rgb(255,255,255,0.10), rgb(0,0,0,0.08))
        // 分类卡文字（Passwords 2x 实测：计数 ≈168、标题 ≈112，均为灰而非正文黑）
        static let cardCount = dy(rgb(147,146,152), rgb(168,167,165))
        // 详情卡底（Passwords 实测：浅 247,247,247；深取同族一档）
        // 详情卡底：浅色 247,247,247（Passwords 实测）；深色与页面底同色（Passwords 深色实测：
        // 沿详情栏竖向扫描 (41,40,38) 连续无台阶，说明深色下卡片不显现，只靠分隔线与留白区分）
        static let detailCard = dy(rgb(44,43,41), rgb(247,247,247))
        static let cardTitle = dy(rgb(162,161,159), rgb(120,119,117))
    }
    // SwiftUI Color 便捷入口（动态）
    static var bgMain: Color { Color(nsColor: Theme.bgMain) }
    /// 中栏玻璃叠底：深色 28% 黑（保持 Passwords 深色观感）；浅色 0（浅色下玻璃自带浅灰，不再压黑）
    static var listShade: Color { Color(nsColor: Theme.dy(NSColor.black.withAlphaComponent(0.28), Theme.rgb(255, 255, 255, 1))) }
    /// 列表/详情分割线：深 (56,56,54)／浅 (229,229,229)（Passwords 实测同色）
    static let dividerNS = Theme.dy(Theme.rgb(56, 56, 54), Theme.rgb(229, 229, 229))
    /// v2.67.3：分栏竖线统一色——带内底 46、内容底 31，同一条线要在两种底上都看得见，
    /// 用中亮档（深色 78,78,74／浅色 198,198,194）；0.5pt 系统线太细，用户看成「带内没有线」。
    static let dividerStrong = Theme.dy(Theme.rgb(78, 78, 74), Theme.rgb(198, 198, 194))
    static var bgList: Color { Color(nsColor: Theme.bgList) }
    static var bgListNS: NSColor { Theme.bgList }
    static var toolbarBand: Color { Color(nsColor: Theme.toolbarBand) }
    static var bgMainNS: NSColor { Theme.bgMain }
    static var sidebarColor: Color { Color(nsColor: Theme.sidebar) }
    static var sidebarNS: NSColor { Theme.sidebar }
    static var cardFill: Color { Color(nsColor: Theme.cardFill) }
    static var blue: Color { Color(nsColor: Theme.blue) }
    static var green: Color { Color(nsColor: Theme.green) }
    static var orange: Color { Color(nsColor: Theme.orange) }
    static var secondary: Color { Color(nsColor: Theme.secondary) }
    static var cardCount: Color { Color(nsColor: Theme.cardCount) }
    static var detailCard: Color { Color(nsColor: Theme.detailCard) }
    static var cardTitle: Color { Color(nsColor: Theme.cardTitle) }
    static var subtitle: Color { Color(nsColor: Theme.subtitle) }
    static var primaryText: Color { Color(nsColor: Theme.primaryText) }
    static var emptyIcon: Color { Color(nsColor: Theme.emptyIcon) }
    static var emptyTitle: Color { Color(nsColor: Theme.emptyTitle) }
    static var separator: Color { Color(nsColor: Theme.separator) }
    static var cardSelected: Color { Color(nsColor: Theme.cardSelected) }
    static var rowSelected: Color { Color(nsColor: Theme.rowSelected) }
    static let danger = Color(nsColor: Theme.dy(NSColor.systemRed, NSColor(srgbRed: 217/255, green: 79/255, blue: 71/255, alpha: 1)))
    static let purple = Color(nsColor: Theme.dy(NSColor.systemPurple, NSColor(srgbRed: 175/255, green: 82/255, blue: 222/255, alpha: 1)))
    static var accent: Color { Color(nsColor: NSColor.systemBlue) }
    /// 当前是否深色外观（CategoryCard 前景分支用）
    static var isDark: Bool {
        NSApp?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }
}

/// 侧栏分类（仿「密码」App 左栏卡片）
enum Category: CaseIterable {
    case all, injected, notInjected, grouped, ungrouped, duplicate

    var title: String {
        switch self {
        case .all: return UiL("全部", "All")
        case .injected: return UiL("在库", "In keychain")
        case .notInjected: return UiL("不在库", "Not in keychain")
        case .grouped: return UiL("已分组", "Grouped")
        case .ungrouped: return UiL("未分组", "Ungrouped")
        // v2.70.5（挑刺 #12）：英文写 "Duplicates"，而侧栏第 4 张卡写 "Reused"，同一功能两个名字；
        // 卡片是用户可见的主入口，标题统一跟卡片口径。
        case .duplicate: return UiL("重复", "Reused")
        }
    }
}

/// v2.43：6 分类与 Passwords 侧栏 6 张卡同构（全部/已注入/未注入/已分组/未分组/长密钥）
func matchesCategory(_ row: KeyRow, _ group: String, _ c: Category, dups: Set<String> = []) -> Bool {
    switch c {
    case .all: return true
    case .injected: return row.injected
    case .notInjected: return row.state.isAbsent
    case .grouped: return !group.isEmpty
    case .ungrouped: return group.isEmpty
    case .duplicate: return dups.contains(row.id)
    }
}

enum OpResult { case ok(String); case warn(String); case err(String) }

/// stdout/stderr 双队列并发排空的收料容器（旧版在调用线程串行 readDataToEndOfFile：
/// 子进程把 stderr 管道缓冲写满就会互相卡死，M5）
final class PipeBox {
    private let lock = NSLock()
    private var _out = Data()
    private var _err = Data()
    func setOut(_ d: Data) { lock.lock(); _out = d; lock.unlock() }
    func setErr(_ d: Data) { lock.lock(); _err = d; lock.unlock() }
    func takeOut() -> Data { lock.lock(); defer { lock.unlock() }; return _out }
    func takeErr() -> Data { lock.lock(); defer { lock.unlock() }; return _err }
}

/// 通用子进程运行器：10 秒超时（超时先 terminate、2 秒后仍活着 SIGKILL 兜底），
/// 两条管道各由一个后台队列并发排空；stdout 返回原始字节。
/// BE-36：超时收尾时把直接/间接子孙进程一起收掉（secretcli → secretctl 这类两级链）。
/// 用 `/usr/bin/pgrep -P` 递归枚举（macOS 无公开进程组 API，改由父进程显式回收）。
func directChildPids(_ pid: Int32) -> [Int32] {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    proc.arguments = ["-P", String(pid)]
    let pipe = Pipe()
    proc.standardOutput = pipe
    proc.standardError = FileHandle.nullDevice
    do { try proc.run() } catch { return [] }
    proc.waitUntilExit()
    let raw = pipe.fileHandleForReading.readDataToEndOfFile()
    return (String(data: raw, encoding: .utf8) ?? "")
        .split(separator: "\n")
        .compactMap { Int32($0.trimmingCharacters(in: .whitespaces)) }
}

func descendantPids(_ root: Int32) -> [Int32] {
    var out: [Int32] = []
    var queue = directChildPids(root)
    while !queue.isEmpty {
        let pid = queue.removeFirst()
        if out.contains(pid) { continue }
        out.append(pid)
        queue.append(contentsOf: directChildPids(pid))
    }
    return out
}

func runProc(_ exe: String, _ args: [String], stdinFile: String? = nil, timeout: TimeInterval = 10)
        -> (rc: Int32, out: Data, err: String, timedOut: Bool) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: exe)
    p.arguments = args
    let outPipe = Pipe(); let errPipe = Pipe()
    p.standardOutput = outPipe; p.standardError = errPipe
    // BE-30：子进程环境白名单——不下传 MGR_CAPTURE / AISANDBOX_KCH_SERVICE 等旁路开关
    var env: [String: String] = [:]
    let parentEnv = ProcessInfo.processInfo.environment
    for key in ["HOME", "TMPDIR", "LANG"] {
        if let v = parentEnv[key] { env[key] = v }
    }
    env["PATH"] = parentEnv["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
    for key in ["HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY", "http_proxy", "https_proxy", "all_proxy", "no_proxy"] {
        if let v = parentEnv[key] { env[key] = v }
    }
    // F11：记忆注入器要读的这两个只读路径变量（README 已文档化）。
    // 只放行路径，仍不下传 MGR_* 与 AISANDBOX_KCH_SERVICE 等旁路开关。
    for key in ["SECRETMGR_SECRETCTL", "SECRETMGR_MEMORY_BOOK"] {
        if let v = parentEnv[key] { env[key] = v }
    }
    p.environment = env
    var stdinFH: FileHandle?
    if let f = stdinFile {
        stdinFH = FileHandle(forReadingAtPath: f)
        p.standardInput = stdinFH ?? FileHandle.nullDevice   // 打不开时指向 nullDevice，绝不继承父进程 stdin
    }
    let box = PipeBox()
    let group = DispatchGroup()
    // BE-08：先起子进程，再挂两条读管道；启动失败分支没有可等的管道
    do {
        try p.run()
    } catch {
        try? stdinFH?.close()
        return (-1, Data(), "启动失败：\(error.localizedDescription)", false)
    }
    group.enter()
    DispatchQueue.global(qos: .utility).async {
        box.setOut(outPipe.fileHandleForReading.readDataToEndOfFile()); group.leave()
    }
    group.enter()
    DispatchQueue.global(qos: .utility).async {
        box.setErr(errPipe.fileHandleForReading.readDataToEndOfFile()); group.leave()
    }
    var timedOut = false
    let deadline = Date().addingTimeInterval(timeout)
    while p.isRunning {
        if Date() >= deadline {
            timedOut = true
            // BE-36：先收子孙（secretctl 等），再收直接子进程；2 秒后仍活着的全家补 SIGKILL
            let descendants = descendantPids(p.processIdentifier)
            for pid in descendants { kill(pid, SIGTERM) }
            p.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                for pid in descendants { kill(pid, SIGKILL) }
                if p.isRunning { kill(p.processIdentifier, SIGKILL) }
            }
            break
        }
        usleep(20_000)
    }
    p.waitUntilExit()
    try? stdinFH?.close()
    if group.wait(timeout: .now() + 3) == .timedOut {
        // 罕见：孤儿孙进程持着管道不退出。不让本 worker 无限等，取已收 partial 返回（调用方已按超时/失败处理）
        return (timedOut ? -1 : p.terminationStatus, box.takeOut(), box.takeErr().isEmpty ? "" : "管道排空超时", timedOut)
    }
    let errStr = String(data: box.takeErr(), encoding: .utf8) ?? ""
    return (timedOut ? -1 : p.terminationStatus, box.takeOut(), errStr, timedOut)
}

/// secretcli 原始字节通道（改名链要用逐字节不变的 stdout，旧版走 String 解码把非 UTF-8 值悄悄变成空串，H3b）
/// BE-38：直接以可执行文件启动 secretcli（不经过 /bin/sh 解释），启动前预检存在性与权限。
func runStoreData(_ args: [String], stdinFile: String? = nil, timeout: TimeInterval = 30) -> (rc: Int32, out: Data, err: String) {
    let fm = FileManager.default
    guard fm.isExecutableFile(atPath: storePath) else {
        return (-1, Data(), "未找到 secretcli，请先安装（\(storePath)）")
    }
    let r = runProc(storePath, args, stdinFile: stdinFile, timeout: timeout)
    if r.timedOut { return (-1, r.out, "secretcli 无响应") }
    return (r.rc, r.out, r.err)
}

func runStore(_ args: [String], stdinFile: String? = nil, timeout: TimeInterval = 30) -> (Int32, String, String) {
    let r = runStoreData(args, stdinFile: stdinFile, timeout: timeout)
    return (r.rc, String(data: r.out, encoding: .utf8) ?? "", r.err)
}

private let nameRegex = try? NSRegularExpression(pattern: "\\A" + namePattern + "\\z")

/// 先 trim，再 \A..\z 整串匹配：含换行/空格（trim 后仍在串内的）一律拒绝（L 项，堵旧版裸 ^$ 的尾换行漏网）
func validName(_ s: String) -> Bool {
    let t = trimSpace(s)
    guard !t.isEmpty else { return false }
    let full = NSRange(location: 0, length: (t as NSString).length)
    return nameRegex?.firstMatch(in: t, options: [], range: full)?.range == full
}

func writeTempStdin(_ value: String) -> String? {
    let path = NSTemporaryDirectory() + "aisandbox-secretmgr-" + UUID().uuidString + ".stdin"
    guard FileManager.default.createFile(atPath: path, contents: nil,
                                         attributes: [.posixPermissions: 0o600]) else { return nil }
    do {
        try value.write(toFile: path, atomically: false, encoding: .utf8)
        return path
    } catch {
        try? FileManager.default.removeItem(atPath: path)
        return nil
    }
}

/// 字节版：改名链按原始字节搬运（600 权限、用完即删，同 writeTempStdin 纪律）
func writeTempStdinData(_ data: Data) -> String? {
    let path = NSTemporaryDirectory() + "aisandbox-secretmgr-" + UUID().uuidString + ".stdin"
    guard FileManager.default.createFile(atPath: path, contents: nil,
                                         attributes: [.posixPermissions: 0o600]) else { return nil }
    do {
        let fh = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        try fh.write(contentsOf: data)
        try fh.close()
        return path
    } catch {
        try? FileManager.default.removeItem(atPath: path)
        return nil
    }
}

// MARK: - 存储操作（全部经 secretcli，值不出现在参数与日志）

/// 改名链的结构化结果（H3d：「新键已建、旧键未删」必须与普通失败区分，界面才能标共存红标）
enum RenameOutcome {
    case done(String)                                       // 完整改名
    case coexist(old: String, new: String, detail: String)  // 两份共存：新键已建好，旧键删除失败
    case failed(String)                                     // 写新键之前/之中失败，或已回滚，旧条目状态未动
}

enum StoreOp {
    static func valueOf(_ k: String) -> String? {
        // BE-06：走原始字节通道。非 UTF-8 值返回 nil（调用方按读取失败处理），不再悄悄变成空串
        let r = runStoreData(["get", k])
        guard r.rc == 0 else { return nil }
        return String(data: stripFramingLF(r.out), encoding: .utf8)
    }

    /// BE-26：存在性三态。0=存在、1=不存在、其余（名非法/钥匙串故障/超时）＝无法确认
    enum ExistsState { case yes, no, fault(String) }

    static func existsState(_ k: String) -> ExistsState {
        let (rc, _, err) = runStore(["exists", k])
        switch rc {
        case 0: return .yes
        case 1: return .no
        default: return .fault(trimSpace(err).isEmpty ? "rc=\(rc)" : clip(trimSpace(err)))
        }
    }

    static func exists(_ k: String) -> Bool {
        if case .yes = existsState(k) { return true }
        return false
    }

    /// `secretcli lens`：每行「名+长度」，只出元信息不出值（H2：刷新不再逐键 get 全值）
    /// BE-21：超时按 30 秒（后端 lens 对每个键各起一次 secretctl get）；BE-35：管道排空超时的部分结果按失败处理；
    /// BE-29：lens 返回的键名先过 validName，异常键名丢弃（不进 status/get 参数）
    static func lens() -> (pairs: [(key: String, length: Int)], rc: Int32, err: String) {
        let (rc, out, err) = runStore(["lens"], timeout: 30)
        var pairs: [(key: String, length: Int)] = []
        var dropped = 0
        if rc == 0 {
            for line in out.split(separator: "\n", omittingEmptySubsequences: true) {
                if let p = parseLensLine(String(line)) {
                    if validName(p.key) { pairs.append(p) } else { dropped += 1 }
                }
            }
        }
        let e = trimSpace(err)
        // P3-8：包装脚本把「跳过非法键名」写 stderr 但 rc=0；不能据此把整批判成失败
        if dropped > 0 || (rc == 0 && !e.isEmpty) {
            return (pairs, 0, e.isEmpty ? "发现 \(dropped) 个异常键名，已隐藏" : clip(e))
        }
        return (pairs, rc, e)
    }

    /// get 的原始字节（含后端协议尾 LF 一个），供改名链逐字节搬运与回读校验（H3）
    static func rawValueData(_ k: String) -> (data: Data?, err: String) {
        let (rc, out, err) = runStoreData(["get", k])
        return (rc == 0 ? out : nil, trimSpace(err))
    }

    /// BE-07：注入状态三态（rc 0=set、1=absent、其余=钥匙串故障）。
    /// 说明：`secretcli status` 只答「条目在不在」，不核验 launchctl 实际注入环境；界面文案与后端能力一致。
    static func injectState(_ k: String) -> InjectState {
        let (rc, _, err) = runStore(["status", k])
        switch rc {
        case 0: return .injected
        case 1: return .absent
        default: return .fault(trimSpace(err).isEmpty ? "rc=\(rc)" : clip(trimSpace(err)))
        }
    }

    static func injected(_ k: String) -> Bool { injectState(k).isInjected }

    static func setKey(_ k: String, _ v: String) -> OpResult {
        guard let tmp = writeTempStdin(v) else { return .err("临时文件创建失败") }
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        let (rc, out, err) = runStore(["set", k, "--stdin-file", tmp])
        let d = trimSpace(err)
        if rc == 0 { return .ok(trimSpace(out).isEmpty ? "已写入 \(k)" : trimSpace(out)) }
        // C-03/P2-5：8＝已写入但回读失败、10＝已写入但环境变量未设——单列 warn，不再混进成功或失败
        if rc == 8 { return .warn(d.isEmpty ? "已写入钥匙串，但回读校验失败（rc=8）" : clip(d)) }
        if rc == 10 { return .warn(d.isEmpty ? "已写入钥匙串，但环境变量设置失败（重启后自愈）" : clip(d)) }
        return .err(d.isEmpty ? "写入失败（rc=\(rc)）" : clip(d))
    }

    static func addKey(_ k: String, _ v: String) -> OpResult {
        guard validName(k) else {
            return .err("名字不合法：只允许英文字母、数字、下划线，1–64 个字符")
        }
        switch existsState(k) {
        case .yes: return .err("名字已存在：\(k)")
        case .fault(let m): return .err("无法确认名字是否已存在，已中止：\(m)")
        case .no: break
        }
        return setKey(k, v)
    }

    /// 改名＝原值逐字节搬运→写新名→回读比对 长度+SHA256→删旧名。
    /// 不再 trimNL 规范化（带真实尾换行的值不再被吃掉，H3a）；非 UTF-8 值直接中止（旧版经
    /// String 解码会变空串再把新键写成空值，H3b）；回读一致才删旧键（H3c）；
    /// 旧键删除失败返回 .coexist 如实上报，绝不谎报成功（H3d）；BE-27：回滚删除失败也走 coexist 红标。
    static func renameKey(_ old: String, _ new: String) -> RenameOutcome {
        guard validName(new) else {
            return .failed("新名字不合法：只允许英文字母、数字、下划线，1–64 个字符")
        }
        let newName = trimSpace(new)
        if newName == old { return .failed("新名字与旧名字相同") }
        // C-07：三态判定；故障不再折成 false（否则目标已存在时会静默覆盖）
        switch existsState(newName) {
        case .yes: return .failed("目标名字已存在：\(newName)")
        case .fault(let m): return .failed("无法确认目标名字是否存在，已中止：\(m)")
        case .no: break
        }
        let (framedOpt, readErr) = rawValueData(old)
        guard let framed = framedOpt else {
            return .failed(readErr.isEmpty ? "读取原值失败，未做任何改动"
                                           : "读取原值失败，未做任何改动：\(clip(readErr))")
        }
        let stored = stripFramingLF(framed)   // 只剥后端 get 追加的一个协议尾 LF
        guard String(data: stored, encoding: .utf8) != nil else {
            return .failed("值无法安全搬运（非 UTF-8 二进制内容），旧条目原样保留")
        }
        guard let tmp = writeTempStdinData(stored) else { return .failed("临时文件创建失败") }
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        let (rc, _, err) = runStoreData(["set", newName, "--stdin-file", tmp])
        // P1-4：8＝已写入但回读失败、10＝已写入但环境变量未设——都不能当「写失败」，
        // 否则新键已建、旧键未删，留下同值重复键。继续走下面的逐字节回读比对。
        if rc != 0 && rc != 8 && rc != 10 {
            let d = trimSpace(err)
            return .failed(d.isEmpty ? "写新名字失败（rc=\(rc)）（旧条目未动）"
                                     : "写新名字失败（旧条目未动）：\(clip(d))")
        }
        let envWarning = (rc == 10)
        guard let readback = rawValueData(newName).data,
              readback.count == framed.count,
              sha256Hex(readback) == sha256Hex(framed) else {
            let (rdc, _, rderr) = runStore(["delete", newName, "--no-backup"])   // 回读不一致：清掉半成品新键，旧键原样
            // P2-6：rc=7＝新键本就不存在，回滚目标同样达成
            if rdc == 0 || rdc == 7 {
                return .failed("新名回读校验不一致（长度/摘要），已回滚（旧条目未动）")
            }
            return .coexist(old: old, new: newName,
                            detail: "回滚删除失败：\(clip(trimSpace(rderr).isEmpty ? "rc=\(rdc)" : trimSpace(rderr)))")
        }
        let (rcd, _, errd) = runStore(["delete", old, "--no-backup"])
        // P2-6：7＝旧键已不存在、10＝已删但环境未清——都不算「两份共存」
        if rcd != 0 && rcd != 7 && rcd != 10 {
            let d = trimSpace(errd)
            return .coexist(old: old, new: newName, detail: clip(d.isEmpty ? "rc=\(rcd)" : d))
        }
        let tail = (rcd == 10 || envWarning) ? "（环境变量未更新，重启后自愈）" : ""
        return .done("已改名：\(old) → \(newName)\(tail)")
    }

    static func backup() -> OpResult {
        let (rc, out, err) = runStore(["export"])
        if rc == 0 { return .ok(trimSpace(out)) }
        let d = trimSpace(err)
        return .err(d.isEmpty ? "备份失败（rc=\(rc)）" : clip(d))
    }

    static func deleteKeys(_ keys: [String]) -> (ok: [String], warned: [(String, String)], failed: [(String, String)]) {
        var ok: [String] = []
        var warned: [(String, String)] = []
        var failed: [(String, String)] = []
        for k in keys {
            // 2026-12-16（R-1 集成）：CLI delete 现在默认先做全库 age 备份；
            // GUI 已在本批次删除前统一备份过一次（StoreOp.backup），这里显式跳过，
            // 避免批量删除变成 N 次全库导出；备份失败时根本走不到这里。
            let (rc, _, err) = runStore(["delete", k, "--no-backup"])
            let d = trimSpace(err)
            if rc == 0 || rc == 7 {
                // rc=7＝条目本就不存在（视为删除成功）；rc=6 起是真失败，不再混进成功
                ok.append(k)
            } else if rc == 10 {
                // P2-4：库已删但环境未清——成功带警告，不能把警告丢掉
                ok.append(k)
                warned.append((k, d.isEmpty ? "rc=10" : clip(d)))
            } else {
                failed.append((k, d.isEmpty ? "rc=\(rc)" : clip(d)))
            }
        }
        return (ok, warned, failed)
    }
}

// MARK: - 界面数据

enum SortKey {
    case name, length, inject
    var label: String {
        switch self {
        case .name: return UiL("名称", "Name")
        case .length: return UiL("长度", "Size")
        case .inject: return UiL("库内状态", "Keychain")
        }
    }
}

struct KeyRow: Identifiable {
    let id: String
    var length: Int        // -1＝读取失败
    var state: InjectState // BE-07：三态（已注入／未注入／状态异常）
    var selected: Bool
    var revealed: Bool
    var value: String      // 仅「显示值」时填充；隐藏即清空

    var injected: Bool { state.isInjected }
    var injectLabel: String { state.label }
}

@MainActor
final class VM: ObservableObject {
    @Published var rows: [KeyRow] = []
    @Published var filter = "" {
        didSet { pruneSelectionForCurrentView() }   // v2.74.0：搜索词一变即清掉不在当前列表里的详情/勾选
    }
    @Published var busy = false
    @Published var toast: String? = nil
    @Published var showAdd = false
    /// v2.40：工具栏「编辑」按钮触发详情页进入编辑态（Passwords 工具栏有独立 Edit）
    @Published var editRequest = 0
    func requestEdit() { editRequest += 1 }
    @Published var addName = ""
    @Published var addValue = ""
    @Published var confirmDelete = false
    /// v2.74.0（用户令 2026-12-14：启动即锁，锁定态不得露出旧数据、也不得先加载再锁）：
    /// 冷启动直接进锁定态；解锁通过后才按需拉列表（refresh 在 locked 时直接返回）。
    @Published var locked = true {
        didSet {
            guard oldValue != locked else { return }
            Boot.log("locked -> \(locked)")
        }
    }
    @Published var valueAuthOK = false     // 看／复制明文需先过一次系统验证（Apple Watch／密码）
    // v2.66.2（用户令「edit 这个直接变成 save」）：编辑态与保存请求上提到 VM，供工具栏按钮切换文案
    @Published var editingActive = false
    @Published var saveRequest = 0
    @Published var authError: String? = nil
    @Published var sortAsc = true
    @Published var sortKey: SortKey = .name
    @Published var listError: String? = nil   // P2-8：列表读取失败时保留旧表并显式标错，不再伪装成空库
    @Published var category: Category = .all {
        didSet { pruneSelectionForCurrentView() }   // v2.74.0：切分类即清掉上一分类的详情/勾选/编辑态
    }
    @Published var detailKey: String? = nil {
        didSet { NotificationCenter.default.post(name: .mgrDetailChanged, object: nil) }   // R1：标题栏联动着色
    }

    /// v2.7：本地元数据（备注/修改时间），键名→元数据；不参与任何密钥读写
    @Published var meta: [String: KeyMeta] = MetaStore.load()

    /// 记录一次写入时间（新增/改值/改名成功后调用）
    func touchMeta(_ k: String) {
        var m = meta[k] ?? KeyMeta()
        m.modified = Date().timeIntervalSince1970
        if meta[k] != nil { meta[k] = m } else { meta[k] = m; meta[k]?.note = "" }
        MetaStore.save(meta)
    }

    /// 改备注（空串＝清空）
    func setNote(_ k: String, _ note: String) {
        var m = meta[k] ?? KeyMeta()
        m.note = note
        meta[k] = m
        MetaStore.save(meta)
    }

    // R12：同 token 重复检测——只在显式验证后扫描；内存里只留 SHA256 摘要与键名，明文不缓存、不落盘
    @Published var duplicateKeys: Set<String> = []
    @Published var duplicateGroups: [[String]] = []
    @Published var duplicateScanning = false

    // ===== 审查修复新增状态（本轮） =====
    /// H3d 改名共存残留：旧名→新名。列表红标、详情「重试删除旧键」都以它为准
    @Published var coexist: [String: String] = [:]
    private var authing = false                       // M9：系统验证进行中的重入守卫
    // 看值验证门：沿用 v1.9 会话级有效（v20 红线「看值验证门不改」，BE-25 的 30 秒有效期未采用）；
    // 语义与例外见 `withValueAuth` 注释（会话级有效、锁定时随 sessionEpoch 作废）。
    private var sessionEpoch = 0                      // BE-32：锁定代次；在途回调按代次作废
    private var refreshGen = 0                        // BE-09：刷新代次；旧结果不得覆盖新结果
    private var notifyTokens: [NSObjectProtocol] = [] // BE-03：块式观察者必须持有 token，否则观察者会失效

    init() {
        // v2.74.0 验收开关（默认关闭，出货行为仍是「启动即锁」）：
        // MGR_UNLOCKED=1 仅用于本机 GUI 验收——不弹生物识别也能看到「解锁后」的分类/列表/搜索态。
        // 它只跳过 locked 标志，不动 valueAuthOK：明文查看仍要认证一次。
        if ProcessInfo.processInfo.environment["MGR_UNLOCKED"] == "1" { locked = false }
        LockBoot.lockedAtLaunch = locked   // v2.75.0：锁定启动 → 首帧直接给锁定页
        // v2.74.0 诊断（留存，便于无 GUI 复核锁定口径）：启动时把 locked 与相关开关落一行
        do {
            let dir = (NSHomeDirectory() as NSString).appendingPathComponent(".config/aisandbox")
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let line = "pid=\(getpid()) locked=\(locked) unlockedEnv=\(ProcessInfo.processInfo.environment["MGR_UNLOCKED"] ?? "-") at=\(Int(Date().timeIntervalSince1970))\n"
            let f = (dir as NSString).appendingPathComponent("secretmgr.boot.log")
            if let h = FileHandle(forWritingAtPath: f) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); h.closeFile() }
            else { try? line.write(toFile: f, atomically: true, encoding: .utf8) }
        }
        // BE-28：共存红标落盘（只含键名，0600），重启后仍能提示改名未完成
        coexist = CoexistStore.load()
        let nc = NotificationCenter.default
        // BE-03/BE-04：观察者 token 被强持有；失焦收起已显示值；退出同步清剪贴板（PasteGuard 兜底）
        // v2.75.1 验收用：程序化解锁（仅 DEBUG 构建编译；见 AcceptanceUnlock，CR 2026-12-23）
#if DEBUG
        notifyTokens.append(nc.addObserver(forName: Notification.Name("com.aisandbox.secretmgr.acceptanceUnlock"),
                                           object: nil, queue: .main) { [weak self] _ in
            // F-07（2026-12-22）：闭包体包 Task{@MainActor}——queue:.main 保证运行期在主线程，
            // 显式隔离标注消除 Swift 并发警告（严格并发模式下为错误）。
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.sessionEpoch += 1
                self.valueAuthOK = true
                self.locked = false
                self.refresh()
            }
        })
#endif
        notifyTokens.append(nc.addObserver(forName: NSWindow.didResignKeyNotification,
                                           object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.hideAllRevealed()
            }
        })
        notifyTokens.append(nc.addObserver(forName: NSApplication.willTerminateNotification,
                                           object: nil, queue: nil) { _ in
            PasteGuard.shared.clearOwn()   // queue 为 nil：同步执行，进程退出前完成
        })
        notifyTokens.append(nc.addObserver(forName: .mgrClipboardAutoCleared,
                                           object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.showToast("复制的密钥值已自动移出剪贴板（30 秒到期）")
            }
        })
        notifyTokens.append(nc.addObserver(forName: .mgrAcceptanceSelect,
                                           object: nil, queue: .main) { [weak self] note in
            guard let k = note.object as? String else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.detailKey = k
            }
        })
        // v2.1：菜单栏快捷添加成功 → 窗口若在则同步刷新（窗口没开时这条通知无人接，无副作用）
        notifyTokens.append(nc.addObserver(forName: .mgrStoreChanged,
                                           object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard !self.busy else { return }
                self.refresh()
            }
        })
    }

    deinit {
        let nc = NotificationCenter.default
        for t in notifyTokens { nc.removeObserver(t) }
    }

    private var toastToken = UUID()

    /// 分类过滤＋搜索＋与 macOS「密码」App 同款排序（localizedStandardCompare / 长度 / 注入状态），方向可切
    var filtered: [KeyRow] {
        let f = trimSpace(filter).lowercased()
        let inCat = rows.filter { matchesCategory($0, groupName($0.id), category, dups: duplicateKeys) }
        let base = f.isEmpty ? inCat : inCat.filter { $0.id.lowercased().contains(f) }
        return base.sorted { a, b in
            let r: ComparisonResult
            switch sortKey {
            case .name:
                r = a.id.localizedStandardCompare(b.id)
            case .length:
                // P3-7：长度未知（-1）排最后，不再被当成「最短」而让排序退化成按名
                if a.length < 0 || b.length < 0 {
                    r = a.length == b.length ? a.id.localizedStandardCompare(b.id)
                                             : (a.length < 0 ? .orderedDescending : .orderedAscending)
                } else {
                    r = a.length == b.length ? a.id.localizedStandardCompare(b.id)
                                             : (a.length < b.length ? .orderedAscending : .orderedDescending)
                }
            case .inject:
                let ra = a.state.isInjected ? 0 : 1
                let rb = b.state.isInjected ? 0 : 1
                r = ra == rb ? a.id.localizedStandardCompare(b.id)
                             : (ra < rb ? .orderedAscending : .orderedDescending)
            }
            return sortAsc ? r == .orderedAscending : r == .orderedDescending
        }
    }

    var categoryCounts: (all: Int, injected: Int, notInjected: Int,
                         grouped: Int, ungrouped: Int, duplicate: Int) {
        let inj = rows.filter(\.injected).count
        let absent = rows.filter { $0.state.isAbsent }.count
        let grp = rows.filter { !groupName($0.id).isEmpty }.count
        return (rows.count, inj, absent, grp, rows.count - grp, duplicateKeys.count)
    }

    var detailRow: KeyRow? {
        guard let k = detailKey else { return nil }
        return rows.first { $0.id == k }
    }

    var selectedNames: [String] { rows.filter(\.selected).map(\.id) }

    func showToast(_ m: String) {
        toast = m
        let token = UUID()
        toastToken = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            if self?.toastToken == token { self?.toast = nil }
        }
    }

    func isSelected(_ name: String) -> Bool { rows.first(where: { $0.id == name })?.selected ?? false }

    func setSelected(_ name: String, _ on: Bool) {
        if let i = rows.firstIndex(where: { $0.id == name }) { rows[i].selected = on }
    }

    func selectAll() {
        let names = Set(filtered.map(\.id))
        for i in rows.indices where names.contains(rows[i].id) { rows[i].selected = true }
    }

    func invertSelection() {
        let names = Set(filtered.map(\.id))
        for i in rows.indices where names.contains(rows[i].id) { rows[i].selected.toggle() }
    }

    /// v2.74.0（用户报 2026-12-14：Not in keychain 0 items 仍显示 bigmodelsearchstd 详情、按钮停在 Save）：
    /// 分类/搜索一变，就把详情目标、编辑态、多选勾选收回到当前可见列表内；0 项时三者同时归零（真空态）。
    func pruneSelectionForCurrentView() {
        let ids = Set(filtered.map(\.id))
        if let k = detailKey, !ids.contains(k) { detailKey = nil }
        if detailKey == nil { editingActive = false }
        if !selectedNames.isEmpty && !Set(selectedNames).isSubset(of: ids) { clearSelection() }
    }

    func clearSelection() {
        for i in rows.indices { rows[i].selected = false }
    }

    func toggleReveal(_ name: String) {
        guard let i = rows.firstIndex(where: { $0.id == name }) else { return }
        if rows[i].revealed {
            rows[i].revealed = false
            rows[i].value = ""
            return
        }
        withValueAuth {
            if let j = self.rows.firstIndex(where: { $0.id == name }) {
                self.rows[j].revealed = true
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let v = StoreOp.valueOf(name) ?? "（读取失败）"
                DispatchQueue.main.async {
                    if let j = self.rows.firstIndex(where: { $0.id == name }), self.rows[j].revealed {
                        self.rows[j].value = v
                    }
                }
            }
        }
    }

    func copyName(_ name: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(name, forType: .string)
        showToast("已复制名字：\(name)")
    }

    /// R7：分组字段（后端没有分组存储，按名字前缀归纳；无前缀归「未分组」）
    func groupName(_ name: String) -> String {
        let parts = name.split(separator: "_")
        guard parts.count > 1 else { return "未分组" }
        let g = String(parts[0]).uppercased()
        let known = ["ALIYUN", "TENCENT", "VOLC", "DEEPSEEK", "GITHUB", "FEISHU", "KIMI", "BIGMODEL", "TAILSCALE", "DSH", "MACREMOTE"]
        return known.contains(g) ? g : "未分组"
    }

    /// R12：与某条共用同一 token 的其他条目名（只回名字，不回值）
    func duplicatePartners(_ name: String) -> [String] {
        duplicateGroups.first { $0.contains(name) }?.filter { $0 != name } ?? []
    }

    /// R12：显式验证后全库扫描重复 token。逐条读值→内存算 SHA256→立刻丢弃明文，只发布摘要分组与键名。
    func scanDuplicates() {
        withValueAuth {
            let epoch = self.sessionEpoch
            let names = self.rows.map(\.id)
            self.duplicateScanning = true
            DispatchQueue.global(qos: .userInitiated).async {
                var entries: [(name: String, digest: String)] = []
                var readFail = 0
                for name in names {
                    guard let v = StoreOp.valueOf(name) else { readFail += 1; continue }
                    guard !v.isEmpty else { continue }
                    entries.append((name, sha256Hex(Data(v.utf8))))
                }
                let groups = duplicateGroupsByDigest(entries)
                var keys = Set<String>()
                for g in groups { keys.formUnion(g) }
                DispatchQueue.main.async {
                    guard epoch == self.sessionEpoch else { return }
                    self.duplicateScanning = false
                    self.duplicateGroups = groups
                    self.duplicateKeys = keys
                    // P2-10：读失败的键不再静默跳过，明确告知未参与
                    let note = readFail > 0 ? "（有 \(readFail) 个条目读取失败，未参与比对）" : ""
                    if groups.isEmpty {
                        self.showToast("未发现重复 token" + note)
                    } else {
                        self.showToast("发现 \(groups.count) 组重复 token，涉及 \(keys.count) 个条目" + note)
                    }
                }
            }
        }
    }

    /// R8：编辑态保存——名字变了走改名链（字节级校验），值非空时先加密备份再覆盖写。
    func saveDetailEdit(original: String, newName: String, newValue: String) {
        let target = trimSpace(newName)
        guard target == original || validName(target) else {
            showToast("名字不合法：只允许英文字母、数字、下划线，1–64 个字符")
            return
        }
        guard target != original || !newValue.isEmpty else {
            showToast("没有改动")
            return
        }
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            var msg = ""
            if target != original {
                switch StoreOp.renameKey(original, target) {
                case .done(let m):
                    msg = m
                case .coexist(let o, let n, let d):
                    DispatchQueue.main.async {
                        self.busy = false
                        self.coexist[o] = n
                        CoexistStore.save(self.coexist)
                        self.detailKey = n
                        self.showToast("改名未完成：新键已建、旧键未删：\(d)")
                        self.refresh()
                    }
                    return
                case .failed(let m):
                    DispatchQueue.main.async { self.busy = false; self.showToast("改名失败：\(m)") }
                    return
                }
            }
            if !newValue.isEmpty {
                let bk = StoreOp.backup()
                guard case .ok = bk else {
                    var m = "备份失败，已中止改值"
                    if case .err(let e) = bk { m = "备份失败，已中止改值：\(e)" }
                    DispatchQueue.main.async { self.busy = false; self.showToast(m) }
                    return
                }
                switch StoreOp.setKey(target, newValue) {
                case .err(let m):
                    DispatchQueue.main.async {
                        self.busy = false
                        // P2-5：改名已成功而改值失败时，详情页不能停在旧名
                        if target != original { self.detailKey = target; self.refresh() }
                        self.showToast("改值失败：\(m)")
                    }
                    return
                case .warn(let m):
                    msg += msg.isEmpty ? m : "；\(m)"
                case .ok:
                    msg += msg.isEmpty ? "已保存" : "，并已更新值"
                }
            }
            DispatchQueue.main.async {
                self.busy = false
                self.detailKey = target
                self.showToast(msg.isEmpty ? "已保存" : msg)
                self.touchMeta(target)
                // P2-9：值已更新——清掉旧的「已显示」明文，避免继续显示过期明文
                if let j = self.rows.firstIndex(where: { $0.id == target }) {
                    self.rows[j].revealed = false
                    self.rows[j].value = ""
                }
                self.refresh()
            }
        }
    }

    /// v2.64.9（用户令 2026-12-12 18:5x）：验证通过后的裸复制——不再二次过 withValueAuth，
    /// 供「点掩码区 → authEveryTime → 复制」这条链使用。
    func copyValueDirect(_ name: String) {
        let epoch = sessionEpoch
        DispatchQueue.global(qos: .userInitiated).async {
            guard let v = StoreOp.valueOf(name) else {
                DispatchQueue.main.async { self.showToast("读取 \(name) 失败") }
                return
            }
            DispatchQueue.main.async {
                guard epoch == self.sessionEpoch else { return }
                // P1-3：取到值后回填真实长度，详情页与排序从此按真实字节数走
                if let j = self.rows.firstIndex(where: { $0.id == name }) {
                    self.rows[j].length = v.utf8.count
                }
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.declareTypes([.string,
                                 NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"),
                                 NSPasteboard.PasteboardType("org.nspasteboard.TransientType")], owner: nil)
                pb.setString(v, forType: .string)
                PasteGuard.shared.mark(pb.changeCount)
                self.showToast("已复制 \(name) 的值（\(v.count) 字符）。30 秒后自动清空剪贴板")
            }
        }
    }

    func copyValue(_ name: String) {
        withValueAuth {
            let epoch = self.sessionEpoch
            DispatchQueue.global(qos: .userInitiated).async {
                // 后台只负责取值（明文不落日志、不进参数）；写剪贴板回主线程做（M4）
                guard let v = StoreOp.valueOf(name) else {
                    DispatchQueue.main.async { self.showToast("读取 \(name) 失败") }
                    return
                }
                DispatchQueue.main.async {
                    guard epoch == self.sessionEpoch else { return }   // BE-32：锁定后作废在途复制
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    // BE-13：声明隐藏／不留存类型，剪贴板历史工具按约定不收录
                    pb.declareTypes([.string,
                                     NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"),
                                     NSPasteboard.PasteboardType("org.nspasteboard.TransientType")], owner: nil)
                    pb.setString(v, forType: .string)
                    PasteGuard.shared.mark(pb.changeCount)   // M7/BE-05：App 级归属，窗口关了也能清
                    self.showToast("已复制 \(name) 的值（\(v.count) 字符）。30 秒后自动清空剪贴板，用完也可点「清空剪贴板」")
                }
            }
        }
    }

    /// R6（v20）：Share＝导出该条原密码 token 到剪贴板，必须过身份验证门（复用 withValueAuth，不改验证实现）
    func shareToken(_ name: String) {
        withValueAuth {
            let epoch = self.sessionEpoch
            DispatchQueue.global(qos: .userInitiated).async {
                guard let v = StoreOp.valueOf(name) else {
                    DispatchQueue.main.async { self.showToast("读取 \(name) 失败") }
                    return
                }
                DispatchQueue.main.async {
                    guard epoch == self.sessionEpoch else { return }
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.declareTypes([.string,
                                     NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"),
                                     NSPasteboard.PasteboardType("org.nspasteboard.TransientType")], owner: nil)
                    pb.setString(v, forType: .string)
                    PasteGuard.shared.mark(pb.changeCount)
                    self.showToast("已导出 \(name) 的 token 到剪贴板（30 秒后自动清空）")
                }
            }
        }
    }

    /// 仅清「本 App 写入且仍留在剪贴板」的值（锁定／退出用；用户复制了别的内容则不误清）
    func clearOwnPasteboard() {
        PasteGuard.shared.clearOwn()
    }

    func clearPasteboard() {
        PasteGuard.shared.clearAll()
        showToast("剪贴板已清空")
    }

    /// 某键是否处于「改名未完成（两份共存）」状态（旧名或新名任一侧都标红）
    func renameFlagged(_ name: String) -> Bool {
        coexist.keys.contains(name) || coexist.values.contains(name)
    }

    /// H3d 后续操作：重试删除旧键（同样先加密备份再删；成功即销红标）
    func retryDeleteOld(_ old: String) {
        guard let new = coexist[old] else { return }
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let bk = StoreOp.backup()
            guard case .ok = bk else {
                var m = "备份失败，已中止删除"
                if case .err(let e) = bk { m = "备份失败，已中止删除：\(e)" }
                DispatchQueue.main.async { self.busy = false; self.showToast(m) }
                return
            }
            let (rc, _, err) = runStore(["delete", old, "--no-backup"])
            DispatchQueue.main.async {
                self.busy = false
                if rc == 0 || rc == 7 || rc == 10 {
                    // P2-6：7＝旧键已不存在、10＝已删但环境未清——都按「改名完成」收红标，10 带提示
                    self.coexist.removeValue(forKey: old)
                    CoexistStore.save(self.coexist)
                    if self.detailKey == old { self.detailKey = new }
                    let tail = rc == 10 ? "（环境变量未清除，重启后自愈）" : ""
                    self.showToast("旧键已删除，改名完成：\(old) → \(new)\(tail)")
                    self.refresh()
                } else {
                    let d = trimSpace(err)
                    self.showToast("重试删除旧键仍失败：\(clip(d.isEmpty ? "rc=\(rc)" : d))")
                }
            }
        }
    }

    /// M6：失焦／锁定等场景统一收起所有已显示值
    func hideAllRevealed() {
        for i in rows.indices where rows[i].revealed || !rows[i].value.isEmpty {
            rows[i].revealed = false
            rows[i].value = ""
        }
    }

    func doAdd() {
        let k = trimSpace(addName)
        let v = addValue
        guard !k.isEmpty, !v.isEmpty else { showToast("名字和值都不能为空"); return }
        showAdd = false
        addName = ""
        addValue = ""
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let r = StoreOp.addKey(k, v)
            DispatchQueue.main.async {
                self.busy = false
                switch r {
                case .ok(let m): self.touchMeta(k); self.showToast(m); self.refresh()
                case .warn(let m): self.touchMeta(k); self.showToast(m); self.refresh()
                case .err(let m): self.showToast("新增失败：\(m)")
                }
            }
        }
    }

    func exportBackup() {
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let r = StoreOp.backup()
            DispatchQueue.main.async {
                self.busy = false
                switch r {
                case .ok(let m):
                    var msg = m
                    if let rng = m.range(of: "已导出 [0-9]+ 条到：", options: .regularExpression) {
                        let rest = String(m[rng.upperBound...])
                        let base = (rest as NSString).lastPathComponent
                        let head = String(m[...rng.lowerBound])
                        msg = head + base
                    }
                    self.showToast(msg)
                case .warn(let m): self.showToast(m)
                case .err(let m): self.showToast("备份失败：\(m)")
                }
            }
        }
    }

    func doDeleteConfirmed() {
        guard !busy else { return }   // BE-34：确认删除防重入（回车连按不会跑两遍备份＋删除）
        let names = selectedNames
        confirmDelete = false
        guard !names.isEmpty else { return }
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let bk = StoreOp.backup()
            guard case .ok = bk else {
                var m = "备份失败"
                if case .err(let e) = bk { m = "备份失败，已中止删除：\(e)" }
                DispatchQueue.main.async { self.busy = false; self.showToast(m) }
                return
            }
            let (ok, warned, failed) = StoreOp.deleteKeys(names)
            DispatchQueue.main.async {
                self.busy = false
                if failed.isEmpty {
                    var m = "已删除 \(ok.count) 把（删除前已自动加密备份）"
                    if !warned.isEmpty { m += "；其中 \(warned.count) 把环境变量未清除（重启后自愈）" }
                    self.showToast(m)
                } else {
                    let fl = failed.map { "\($0.0)（\($0.1)）" }.joined(separator: "；")
                    var m = "已删 \(ok.count) 把，失败 \(failed.count) 把：\(clip(fl))"
                    if !warned.isEmpty { m += "；另有 \(warned.count) 把环境变量未清除" }
                    self.showToast(m)
                }
                if let k = self.detailKey, ok.contains(k) { self.detailKey = nil }
                self.refresh()
            }
        }
    }

    /// 系统统一身份验证：Mac 密码／触控 ID／Apple Watch，按本机配置由系统提供。
    /// M9：authing 守卫——验证面板还开着时再点「解锁」无效，防叠弹/重入
    /// v2.74.0：解锁只认真实鼠标手势。实测冷启动约 10 秒后会有一次非用户来源的按钮激活
    /// （SwiftUI 默认按钮／外部 AXPress），不设这道闸时「启动即锁」会被自动解开。
    func requestUnlock() {
        // v2.75.1：只认 2 秒内真实 mouseDown 过的手势；程序化/合成激活一律不认
        let since = CFAbsoluteTimeGetCurrent() - UserGesture.lastMouseDownAt
        // 诊断（v2.75.1 后追加）：把触发来源记清楚（类型/窗口号/坐标/是否本窗/是否前台），一次运行即可定位
        if let ev = NSApp.currentEvent {
            let sameWin = (ev.window != nil && ev.window === NSApp.keyWindow)
            Boot.log("requestUnlock event=\(ev.type.rawValue) win=\(ev.window?.windowNumber ?? -1) loc=\(Int(ev.locationInWindow.x)),\(Int(ev.locationInWindow.y)) sameWin=\(sameWin) active=\(NSApp.isActive) since=\(String(format: "%.2f", since))")
        } else {
            Boot.log("requestUnlock event=nil since=\(String(format: "%.2f", since)) active=\(NSApp.isActive)")
        }
        guard since >= 0 && since < 2.0 else {
            Boot.log("requestUnlock ignored: no user mouseDown (since=\(String(format: "%.2f", since))s)")
            return
        }
        authenticate()
    }

    func authenticate() {
        Boot.log("authenticate() entered")
        guard !authing else { return }
        authing = true
        authError = nil
        // 2026-12-12：验证面板须在主线程且应用前台才弹（此前后台队列调用，面板不出现）
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            let ctx = LAContext()
            var evalErr: NSError?
            guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &evalErr) else {
                let m = evalErr?.localizedDescription ?? "未知原因"
                DispatchQueue.main.async { self.authing = false; self.authError = "本机无法评估身份策略：\(clip(m))" }
                return
            }
            ctx.evaluatePolicy(.deviceOwnerAuthentication,
                               localizedReason: "解锁密钥管家以查看与管理密钥") { ok, error in
                DispatchQueue.main.async {
                    self.authing = false
                    if ok {
                        self.locked = false
                        self.valueAuthOK = true
                        self.refresh()
                    } else if (error as NSError?)?.code == LAError.userCancel.rawValue {
                        self.authError = nil   // 用户主动取消，不弹错（M9：魔数 1 改具名 LAError，语义不变）
                    } else {
                        let m = (error as NSError?)?.localizedDescription ?? "未通过验证"
                        self.authError = clip(m)
                    }
                }
            }
        }
    }

    /// 看／复制明文有两条验证门，语义不同，都保留：
    ///   - 本函数 `authEveryTime`（列表掩码点击）：**每次**都走系统验证，不复用任何缓存；
    ///   - `withValueAuth`（详情看值／复制）：**会话级有效**——解锁时置 valueAuthOK，锁定时作废。
    /// BE-25 的「30 秒有效期」两条都没采用；取消/失败一律不打开详情。M9：同 authing 守卫。
    func authEveryTime(_ perform: @escaping () -> Void) {
        guard !authing else { showToast("身份验证进行中，请稍候…"); return }
        authing = true
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            let ctx = LAContext()
            ctx.localizedCancelTitle = "取消"
            var evalErr: NSError?
            guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &evalErr) else {
                self.authing = false
                self.showToast("本机无法评估身份策略：\(clip(evalErr?.localizedDescription ?? "未知"))")
                return
            }
            ctx.evaluatePolicy(.deviceOwnerAuthentication,
                               localizedReason: "打开该密钥需要验证") { ok, error in
                DispatchQueue.main.async {
                    self.authing = false
                    if ok {
                        perform()
                    } else if (error as NSError?)?.code == LAError.userCancel.rawValue {
                        self.showToast("已取消验证，未打开")
                    } else {
                        self.showToast("验证失败，未打开：\(clip((error as NSError?)?.localizedDescription ?? "未知"))")
                    }
                }
            }
        }
    }

    /// 详情看值／复制的验证门：**会话级**——valueAuthOK 为真时直接放行；
    /// 由解锁（requestUnlock）置真，由 lockUI 置假（配合 sessionEpoch 作废在途回调）。
    /// 更严的逐次验证在 `authEveryTime`（列表掩码点击）。取消/失败一律不打开。
    func withValueAuth(_ perform: @escaping () -> Void) {
        let epoch = sessionEpoch
        if valueAuthOK {
            perform()
            return
        }
        guard !authing else {
            showToast("身份验证进行中，请稍候…")
            return
        }
        authing = true
        DispatchQueue.global(qos: .userInitiated).async {
            let ctx = LAContext()
            var evalErr: NSError?
            guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &evalErr) else {
                DispatchQueue.main.async {
                    self.authing = false
                    self.showToast("本机无法评估身份策略：\(clip(evalErr?.localizedDescription ?? "未知"))")
                }
                return
            }
            ctx.evaluatePolicy(.deviceOwnerAuthentication,
                               localizedReason: "验证后查看／复制密钥明文") { ok, error in
                DispatchQueue.main.async {
                    self.authing = false
                    guard epoch == self.sessionEpoch else { return }   // BE-32：锁定后作废在途认证
                    if ok {
                        self.valueAuthOK = true
                        perform()
                    } else if (error as NSError?)?.code == LAError.userCancel.rawValue {
                        self.showToast("已取消验证")
                    } else {
                        let m = (error as NSError?)?.localizedDescription ?? "未知"
                        self.showToast("验证失败：\(clip(m))")
                    }
                }
            }
        }
    }

    /// 锁定并清掉内存里的列表与一切已显露的文本态（M6：值／草稿／详情目标全清 + 剪贴板按归属清理）
    func lock() {
        sessionEpoch += 1        // BE-32：作废一切在途认证／复制回调
        rows = []
        filter = ""
        clearSelection()
        addName = ""
        addValue = ""
        showAdd = false
        detailKey = nil
        confirmDelete = false
        duplicateKeys = []
        duplicateGroups = []
        duplicateScanning = false
        clearOwnPasteboard()      // M6+M7：锁定即清（仅清本 App 复制的那份）
        authError = nil
        valueAuthOK = false
        authing = false
        editingActive = false     // v2.74.0：锁定即退出编辑态，工具栏不留「保存」
        locked = true
    }

    /// H2：刷新只取元信息——名称+长度走 `secretcli lens`（一次调用，不读全值），
    /// BE-02：逐键 `status` 全部放后台队列（不再在主线程同步起 N 个子进程，窗口不再冻结）；
    /// BE-07：三态如实上报；BE-09：代次令牌，旧结果作废；mergeRows 保留勾选／显示态／值。
    func refresh() {
        // v2.74.0（用户令：锁定期间不得加载受保护列表/详情，解锁后再按需要加载）
        if locked { return }
        refreshGen += 1
        let gen = refreshGen
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            // 2026-12-13：首屏不再调 lens（lens 逐键读值，未授权时会弹钥匙串窗口并阻塞 30 秒）。
            // 改为 list 取键名 + status 取「在库」状态；长度留到用户查看值时补（-1 显示「长度未知」）。
            let (lrc, lout, lerr) = runStore(["list"], timeout: 15)
            var out: [KeyRow] = []
            var faultNote: String? = nil
            var hiddenBad = 0
            if lrc == 0 {
                let names = lout.split(separator: "\n", omittingEmptySubsequences: true)
                    .map(String.init)
                    .filter { s in
                        // P3-7：非法历史键名不再静默隐藏，计数后提示
                        if !s.isEmpty && validName(s) { return true }
                        if !s.isEmpty { hiddenBad += 1 }
                        return false
                    }
                    .sorted { $0.lowercased() < $1.lowercased() }
                // 2026-12-13（冷启动卡顿）：先把键名与「检查中」发布出去，状态逐条回填。
                // 旧实现要等 27 次 status（每次一个 secretcli 子进程）全部完成才一次性建行，
                // 用户看到的就是「窗口已出现、列表 0 项 + Working…」约 1–2 秒。
                let prelim = names.map { KeyRow(id: $0, length: -1, state: .checking,
                                                selected: false, revealed: false, value: "") }
                DispatchQueue.main.async {
                    guard gen == self.refreshGen else { return }
                    // firstLoadDone 保持原语义（终态才置真），否则 MGR_CAPTURE 截图会停在「检查中」；
                    // 列表发布本身已足够让首屏有内容。
                    self.busy = false
                    if !self.locked { self.mergeRows(prelim, preserveState: true) }
                }
                // BE-02：逐键 status 后台并发（上限 4），主线程只收结果
                var states: [String: InjectState] = [:]
                let stateLock = NSLock()
                let sem = DispatchSemaphore(value: 4)
                let grp = DispatchGroup()
                for k in names {
                    sem.wait()
                    grp.enter()
                    DispatchQueue.global(qos: .utility).async {
                        let s = StoreOp.injectState(k)
                        stateLock.lock()
                        states[k] = s
                        stateLock.unlock()
                        sem.signal()
                        grp.leave()
                        DispatchQueue.main.async {
                            guard gen == self.refreshGen else { return }
                            if let idx = self.rows.firstIndex(where: { $0.id == k }) {
                                self.rows[idx].state = s
                            }
                        }
                    }
                }
                // P2-7：整批 60 秒上限；到点未完成的键按「状态读取超时」处理，窗口不再无限等
                let wait = grp.wait(timeout: .now() + 60)
                var timedOut = 0
                for k in names {
                    let s: InjectState
                    if let v = states[k] { s = v } else { s = .fault("状态读取超时"); timedOut += 1 }
                    if case .fault(let m) = s, states[k] != nil { faultNote = m }
                    out.append(KeyRow(id: k, length: -1, state: s,
                                      selected: false, revealed: false, value: ""))
                }
                if wait == .timedOut || timedOut > 0 {
                    faultNote = "有 \(timedOut) 个条目状态读取超时"
                }
                if hiddenBad > 0 {
                    faultNote = (faultNote.map { $0 + "；" } ?? "") + "发现 \(hiddenBad) 个异常键名，已隐藏"
                }
            }
            DispatchQueue.main.async {
                guard gen == self.refreshGen else { return }   // BE-09：旧任务结果作废
                self.busy = false
                if lrc != 0 {
                    // P2-8：读取失败标记出来；旧表保留，首屏不再显示成「空库」
                    self.listError = lerr.isEmpty ? "secretcli list rc=\(lrc)" : clip(lerr)
                    self.showToast("刷新失败：\(self.listError ?? "")")
                    return
                }
                self.listError = nil
                if let f = faultNote { self.showToast("在库状态读取失败：\(f)") }
                LoadGate.firstLoadDone = true
                if !self.locked { self.mergeRows(out) }
                // 红标对账：共存对里任何一侧已不在列表（用户手动删过／改名完成过）即销账
                let names = Set(out.map(\.id))
                let before = self.coexist
                self.coexist = self.coexist.filter { names.contains($0.key) && names.contains($0.value) }
                if self.coexist != before { CoexistStore.save(self.coexist) }
                // R12 对账：重复分组里已不存在的键销掉
                self.duplicateGroups = self.duplicateGroups
                    .map { $0.filter { names.contains($0) } }
                    .filter { $0.count > 1 }
                self.duplicateKeys = Set(self.duplicateGroups.flatMap { $0 })
            }
        }
    }

    /// BE-09：按 id 对齐，保留勾选、显示态与值（刷新不再清空多选和已显示的值）
    private func mergeRows(_ fresh: [KeyRow], preserveState: Bool = false) {
        let old = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        rows = fresh.map { n in
            var r = n
            if let o = old[n.id] {
                r.selected = o.selected
                r.revealed = o.revealed
                r.value = o.value
                // 预发布（.checking）不覆盖已知状态：否则「在库/不在库」分类会整体闪空、计数跳 0
                if preserveState, r.state == .checking, o.state != .checking {
                    r.state = o.state
                    r.length = o.length
                }
            }
            return r
        }
    }
}

// MARK: - 视图（v1.8：几何／字号／颜色全部按「密码」App 实测数字硬定位）

/// 测量用背景层：不拦截点击，只负责把底色铺满（Passwords 同款「中栏底色＋侧栏加深」）
struct BgRect: NSViewRepresentable {
    let color: NSColor
    func makeNSView(context: Context) -> NSView {
        let v = FillView()
        v.fill = color
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        guard let fv = nsView as? FillView else { return }
        fv.fill = color
        // 动态色写到 layer 前必须按当前有效外观解析，否则浅色 CGColor 被缓存、深色切换不生效
        fv.effectiveAppearance.performAsCurrentDrawingAppearance {
            let c = color.usingColorSpace(.sRGB) ?? color
            nsView.layer?.backgroundColor = c.cgColor
        }
    }
}

/// 填色视图：按滑杆给色（不依赖 SwiftUI 的 .background 绘制，避免被系统材质/暗色渲染改写）
final class FillView: NSView {
    var fill: NSColor = .black {
        didSet {
            wantsLayer = true
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let c = fill.usingColorSpace(.sRGB) ?? fill
                layer?.backgroundColor = c.cgColor
            }
            needsDisplay = true
        }
    }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        wantsLayer = true
        layer?.backgroundColor = fill.cgColor
    }
    override func draw(_ dirtyRect: NSRect) {
        fill.setFill()
        dirtyRect.fill()
    }
    // BE-18：图层底色是解析后的静态 CGColor，系统切换深浅色时必须重算，否则背景色滞留
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = fill.cgColor
        }
        needsDisplay = true
    }
}

/// 列表行（Passwords 行式：图标块 30×30 @栏内 x20、标题 14pt 粗体 @栏内 x64、副标题 11pt 次要色）
struct RowView: View {
    @ObservedObject var vm: VM
    let row: KeyRow
    let multiSelect: Bool
    /// v2.70.3：语言代号只作「输入」用——行文案是计算属性，不把 lang 记进来时
    /// SwiftUI 认为这行没变化，切换语言不会重算 body，副标题就停在上一种语言。
    var lang: String = ""

    var body: some View {
        HStack(spacing: 0) {
            if multiSelect {
                Toggle("", isOn: Binding(
                    get: { vm.isSelected(row.id) },
                    set: { vm.setSelected(row.id, $0) }))
                    .labelsHidden()
                    // v2.70.5（挑刺 #6）：多选勾选框原先是无名元素，VoiceOver 只念「复选框」
                    .accessibilityLabel(UiL("选择 \(row.id)", "Select \(row.id)"))
                    .toggleStyle(.checkbox)
                    .frame(width: 16, height: 16)
                    .padding(.leading, 4)
            }
            // 行身改为 Button：保留点击打开详情的语义，同时让辅助功能树暴露可点击行（AXButton）
            // v2.64.6（用户令「只要点击 app 里面的任何密钥都要密码」）：选中即走系统验证门，
            // 未验证时会先弹 Mac 密码／Apple Watch；同时收回搜索焦点，蓝框随之消失。
            Button(action: {
                NSApp.keyWindow?.makeFirstResponder(nil)
                vm.detailKey = row.id   // v2.64.9：行点击只做选中；验证门移到掩码区（点隐藏点才验证）
            }) {
                HStack(spacing: 0) {
                    IconTile(name: row.id)
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 6) {
                            Text(row.id)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(.primary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            if vm.renameFlagged(row.id) {   // H3d：改名未完成的两把（旧名+新名）都标红角标
                                // v2.70.5（挑刺 #4）：角标漏本地化，英文模式仍是中文
                                Text(UiL("改名未完成", "Rename incomplete"))
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 5).padding(.vertical, 1.5)
                                    .background(Capsule().fill(Color.red))
                            }
                        }
                        Text("\(row.length >= 0 ? UiL("\(row.length) 字节", "\(row.length) B") : UiL("长度未知", "Unknown size")) · \(row.injectLabel)")
                            .font(.system(size: 11))
                             .foregroundColor(UIAlign.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, multiSelect ? 10 : 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.leading, multiSelect ? 0 : 20)
                .frame(height: UIAlign.listRowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(UiL("打开 \(row.id)", "Open \(row.id)"))

            // v2.67.1：删掉每行自绘的 0.5pt 尾竖线——它按行高逐段画，行与行之间会断成小节；
            // 竖线统一由分栏分隔条提供一条连续的。
        }
        // v2.25：Passwords 实测（活跃窗口、有选中行）选中底＝(70,70,70)，正是 unemphasizedSelectedContentBackgroundColor；
        // 且是带圆角、左右内缩的胶囊，不是整条实心蓝。v2.20 用 selectedContentBackgroundColor（蓝）判错了。
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(vm.detailKey == row.id ? Color(nsColor: .unemphasizedSelectedContentBackgroundColor) : Color.clear)
                // v2.67.3：右侧内缩归零——选中胶囊一直铺到列右缘，玻璃条下 18pt 全是行内容
                .padding(.leading, 6)
        )
        .overlay(alignment: .bottom) {
            // 2026-12-13 用户令（参考密码 App 截图）：行线 0.5pt → 1pt（2x 下 2 物理像素）；
            // 颜色由 rgb(232,232,232) 调为 rgb(229,229,229)（参考图实测 #E5E5E5）。
            Rectangle().fill(UIAlign.separator).frame(height: 1)
                // v2.70.5（挑刺 #3）：此前用 detailLeading−sidebarWidth＝65，比行标题(62)右探 3pt，
                // 整列标题与横线呈锯齿。改成与标题同一起点（多选态 58＝勾选框 20＋图标 28＋10）。
                .padding(.leading, multiSelect ? 58 : 62)
                // v2.67.1：右端不再内缩 16pt——行线要铺到列右缘，才有一条真实内容压在玻璃条下面，
                // 玻璃的「透出／模糊」才看得见（原来右端止于 510，条下是纯底色，玻璃显平）。
        }
        // v2.63.4（用户令 2026-12-12 17:44 第 3 条）：共享不得静默消失——挂回已有的右键菜单面，
        // 不新增任何视觉控件；同处恢复 popover 撤除后失去入口的复制／显示／删除四项。
        .contextMenu {
            // v2.70.5（挑刺 #5）：右键菜单八条此前全是硬编码中文，英文模式弹出一整屏中文。
            Button(UiL("编辑", "Edit")) { vm.detailKey = row.id; vm.requestEdit() }
            Button(UiL("共享…（导出 token）", "Share… (export token)")) { vm.shareToken(row.id) }
            Divider()
            Button(UiL("复制名字", "Copy name")) { vm.copyName(row.id) }
            Button(UiL("复制值", "Copy value")) { vm.copyValue(row.id) }
            Button(row.revealed ? UiL("隐藏值", "Hide value") : UiL("显示值", "Show value")) { vm.toggleReveal(row.id) }
            Divider()
            Button(UiL("清空剪贴板", "Clear clipboard")) { vm.clearPasteboard() }
            Button(UiL("检测重复 token", "Check for reused tokens")) { vm.scanDuplicates() }
            Divider()
            Button(UiL("删除这一把…", "Delete this key…"), role: .destructive) {
                vm.clearSelection(); vm.setSelected(row.id, true); vm.confirmDelete = true
            }
        }
    }
}

/// 列表图标块：28×28（v2.8：按用户反馈收小一档，Passwords 实测同比）、圆角 6.5
struct IconTile: View {
    let name: String
    private static var imageCache: [String: NSImage] = [:]

    /// R11：厂商真实图标（VendorIcons/*.png 随构建拷入 Resources；来源登记见 VendorIcons/SOURCES.md）
    static func vendorImage(_ name: String) -> NSImage? {
        guard let key = rowIconAsset(name) else { return nil }
        if let cached = imageCache[key] { return cached }
        guard let path = Bundle.main.resourcePath.map({ $0 + "/" + key + ".png" }),
              let img = NSImage(contentsOfFile: path) else { return nil }
        imageCache[key] = img
        return img
    }

    var body: some View {
        ZStack {
            // v2.64.6（用户令 2026-12-12 18:46「这个应该是可透过的」）：列表行图标块彻底透明——
            // 去填充也去描边，只留图标本体；下方文字与行底自然透出。
            RoundedRectangle(cornerRadius: 7)
                .fill(Color.clear)
            if let img = Self.vendorImage(name) {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 20, height: 20)
            } else if let sym = rowSymbol(name) {
                Image(systemName: sym)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.secondary)
            } else {
                Text(iconLetter(name))
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
            }
        }
        .frame(width: 28, height: 28)
    }
}

/// 侧栏分类卡（97×66；图标圆 24×24 @卡内 (11,10)；计数 11pt 右缘＝卡右−11、垂直中心＝圆中心；
/// 标题 14pt 常规体、基线＝卡顶+53；未选中底 (59,57,55)，选中整卡强调蓝）
struct CategoryCard: View {
    let title: String
    let count: Int
    let icon: String
    let tint: Color
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .topLeading) {
                (selected ? UIAlign.cardSelected : UIAlign.cardFill)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                ZStack {
                    Circle().fill(selected ? Color.white : Color(nsColor: NSColor(tint)))
                    Image(systemName: icon)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(selected ? Color(nsColor: NSColor(tint)) : .white)
                }
                .frame(width: 25, height: 25)
                .offset(x: 9.5, y: 8.5)

                Text("\(count)")
                    .font(.system(size: 10).monospacedDigit())   // Passwords 实测计数墨迹 7pt 高 ＝ 10pt 字号
                    .foregroundColor(selected ? Color.white : UIAlign.cardCount)
                    .lineLimit(1)                                // v2.63.4：定宽定高，禁内容撑开（首帧即定几何）
                    .frame(width: 75, alignment: .trailing)
                    .offset(x: 11, y: 15.5)   // 垂直中心＝卡顶+22＝圆中心（11pt 字高约 13）

                Text(title)
                    .font(.system(size: 12, weight: .light))     // v2.38：改细一档——Passwords 卡标题笔画更细（同色下读数 162 vs 本 App 144）
                    .foregroundColor(selected ? .white : UIAlign.cardTitle)
                    .lineLimit(1)                                // v2.63.4：中英变长只缩不撑
                    .minimumScaleFactor(0.8)
                    .frame(width: UIAlign.cardWidth - 16, alignment: .leading)
                    .offset(x: 11, y: 40)   // Passwords 实测：标题墨迹顶 ≈42pt（本实现 offset+2＝墨迹顶）
            }
            .frame(width: UIAlign.cardWidth, height: UIAlign.cardHeight, alignment: .topLeading)
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .animation(nil, value: selected)
        // v2.70.5（挑刺 #7）：卡片原先没有 AX 名，VoiceOver 按 ZStack 子序念成「26 All」（数字在前）；
        // 合并成一个元素并显式给出「<标题> <数量> 项」。
        .accessibilityElement(children: .combine)
        .accessibilityLabel(UiL("\(title) \(count) 项", "\(title), \(count)"))
    }
}

/// 侧栏下半区行（Passwords「家人共享密码」行式：整行 32 高、文字 16pt @x46、右侧计数、选中＝浅底圆角框）
struct SidebarRow: View {
    let icon: String
    let tint: Color
    let title: String
    var trailing: String = ""
    var selected: Bool = false
    var disabled: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(selected ? UIAlign.rowSelected : Color.clear)
                HStack(spacing: 0) {
                    Image(systemName: icon)
                        .font(.system(size: 15))
                        .foregroundColor(tint)
                        .frame(width: 34, height: 32)
                        .padding(.leading, 11.75)         // 图标框 19.5..38（实测），行左缘＝8
                        .accessibilityHidden(true)        // v2.70.5（挑刺 #8）：别把 "externaldrive"/"globe" 符号名念出来
                    Text(title)
                        .font(.system(size: 13))   // 中文字面补偿：13pt 对应基准拉丁 16pt 字面高
                        .foregroundColor(.primary)
                        .lineLimit(1)
                        .padding(.leading, 54 - 11.75 - 34)   // v2.63.6（用户令「离图标太近」）：文字起 x=54，留 8.25pt 安全距
                    Spacer(minLength: 0)
                    Text(trailing)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .padding(.trailing, 19)
                }
            }
            .frame(height: 32)
            .padding(.leading, 10)
            .padding(.trailing, 10)
            .contentShape(Rectangle())
            .opacity(disabled ? 0.4 : 1)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }
}

/// 右栏详情（v20 R6–R8：字段序＝密钥名/密钥 token/分组；Share＝验证后导出 token、Edit 免验证进编辑态；
/// 编辑态顶部 Cancel/Save；空态在 ContentView 里按 Passwords 版式摆）
struct KeyDetailView: View {
    @ObservedObject var vm: VM
    let row: KeyRow
    @State private var editing = false
    @State private var draftName = ""
    @State private var draftValue = ""
    @State private var editingOriginal = ""

    /// 修改时间显示（未记录时给占位）
    static func modifiedText(_ ts: Double) -> String {
        guard ts > 0 else { return UiL("未记录", "Not recorded") }
        let f = DateFormatter()
        // v2.70.5（挑刺 #2）：此前固定 zh_CN + 中文格式，英文模式「Modified」栏仍显示「2026年12月13日 16:38」
        if UiLang.zh {
            f.locale = Locale(identifier: "zh_CN")
            f.dateFormat = "yyyy年M月d日 HH:mm"
        } else {
            f.locale = Locale(identifier: "en_US")
            f.dateFormat = "MMM d, yyyy HH:mm"
        }
        return f.string(from: Date(timeIntervalSince1970: ts))
    }

    /// v2.54 R2：详情面圆形 chevron.down（用户令「详情页的 edit 变成 down」「只做一个 edit」「edit 还是那种圆形的」）。
    /// 弹层内：编辑（走 vm.requestEdit() → onChange(editRequest) → beginEdit() 唯一链路）＋共享（导出 token，需鉴权）。
    private var editChevron: some View {
        // v2.63.0：同样改为点击直达（本件当前未被视图树引用，改此防日后复活出弹层中间态）
        Button { vm.requestEdit() } label: {
            // 2026-12-12 用户令：详情面只留一个 Edit（文字胶囊，Passwords 同款）
            Text("Edit")
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 14)
                .frame(height: 37)
                .glassEffect(.regular, in: .capsule)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("编辑")
        .accessibilityLabel("编辑")
    }

    /// v2.6：详情顶部「⋯」动作菜单——复制名字/复制值/显示值/清空剪贴板/检测重复/删除
    private var detailMoreMenu: some View {
        Menu {
            // v2.54 R2：共享入口移入圆形 down 弹层，此处不再重复（只留一处共享）
            Button("复制名字") { vm.copyName(row.id) }
            Button("复制值") { vm.copyValue(row.id) }
            Button(row.revealed ? "隐藏值" : "显示值") { vm.toggleReveal(row.id) }
            Divider()
            Button("清空剪贴板") { vm.clearPasteboard() }
            Button(vm.duplicateScanning ? "检测中…" : "检测重复 token") { vm.scanDuplicates() }
                .disabled(vm.duplicateScanning || vm.busy)
            Divider()
            Button("删除这一把…", role: .destructive) {
                vm.clearSelection()
                vm.setSelected(row.id, true)
                vm.confirmDelete = true
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("更多操作")
        .accessibilityLabel("更多操作")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // 顶部操作条：编辑态出 Cancel/Save（Passwords 编辑态同款）
                // 2026-12-12 用户令：非编辑态整行（含「⋯」与分隔线）去掉，只保留密码信息
                // v2.68.6（用户令「同一个保存动作出现两处」）：删掉详情顶部这排 取消/保存——
                // 保存只保留顶栏 Edit↔Save 这一个 Liquid Glass 控件；退出编辑用 Esc（见 ScrollView.onExitCommand），
                // 不再有第二个「保存」按钮。

                // 头部 + 字段栏同处一张圆角卡（Passwords 实测：卡底 247,247,247、圆角 12、左右内缩 16）
                VStack(spacing: 0) {
                // 头部：大图标 + 名称 + 状态
                VStack(spacing: 8) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color(nsColor: UIAlign.Theme.iconTile))
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(Color(nsColor: UIAlign.Theme.iconTileStroke))
                        if let img = IconTile.vendorImage(row.id) {
                            Image(nsImage: img)
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 32, height: 32)
                        } else if let sym = rowSymbol(row.id) {
                            Image(systemName: sym)
                                .font(.system(size: 22, weight: .medium))
                                .foregroundColor(.secondary)
                        } else {
                            Text(iconLetter(row.id))
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundColor(.secondary)
                        }
                    }
                    .frame(width: 56, height: 56)
                    Text(editing && !trimSpace(draftName).isEmpty ? trimSpace(draftName) : row.id)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(UIAlign.primaryText)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                    HStack(spacing: 6) {
                        Text(row.length >= 0 ? UiL("\(row.length) 字节", "\(row.length) B") : UiL("长度未知", "Unknown size"))
                        Text("·")
                        Text(row.injectLabel)
                            .foregroundColor(row.state.isFault ? UIAlign.danger
                                             : (row.injected ? UIAlign.green : UIAlign.orange))
                    }
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 18)
                .padding(.bottom, 14)

                // 字段栏（上→下：密钥名 / 密钥 token / 分组）
                VStack(spacing: 0) {
                    fieldRow(label: UiL("密钥名", "Name")) {
                        if editing {
                            TextField(UiL("密钥名", "Name"), text: $draftName)   // v2.70.5：placeholder 漏本地化
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12, design: .monospaced))
                                .frame(maxWidth: 320)
                        } else {
                            Text(row.id)
                                .font(.system(size: 12, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }
                    // v2.23：卡片内分隔线改自绘（系统 Divider 在深色同色底上渲染过暗，实测 40 vs Passwords 69）
                    Rectangle().fill(UIAlign.separator).frame(height: 0.5).padding(.leading, 16)
                    fieldRow(label: UiL("密钥 token", "Token")) {
                        if editing {
                            SecureField(UiL("留空则不修改", "Leave blank to keep"), text: $draftValue)   // v2.70.5
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12, design: .monospaced))
                                .frame(maxWidth: 320)
                        } else if row.revealed, !row.value.isEmpty {
                            // v2.70.6（code review 缺陷 3，P2 安全）：v2.70.5 给值行加的 .textSelection
                            // 开了一条绕过 PasteGuard 的复制通道——选中明文按 ⌘C 由 NSTextView 直接写
                            // NSPasteboard.general 的 .string，既无 ConcealedType/TransientType，也不
                            // PasteGuard.mark，30 秒自清与锁定/退出 clearOwn 都不清它，剪贴板历史工具会收录。
                            // 拦截需自绘 NSTextView 并覆盖 copy/writeSelection，且会丢掉 lineLimit(3)＋
                            // truncationMode(.middle) 的截断观感；按「安全优先」撤掉选中，只保留既有三条
                            // 走 PasteGuard 的复制链路（点掩码 / 右键复制值 / 共享导出）。
                            // 名称行的 textSelection 不涉及密钥值，保留。
                            Text(row.value)
                                .font(.system(size: 12, design: .monospaced))
                                .lineLimit(3)
                                .truncationMode(.middle)
                                .frame(maxWidth: 320, alignment: .leading)
                        } else {
                            // v2.64.9（用户令「点密码那个不可见的部分要求输密码，输完就复制到剪贴板」）：
                            // 掩码串变可点区域——每次点击都过系统验证，成功后把明文写进剪贴板。
                            // v2.65.0：改真正的 Button ＋ AX 标识，便于用 AXPress 精确触发与复验
                            Button {
                                // P1-3：首屏长度未知（-1）不再拦截点击；点掩码永远走「验证→复制」
                                vm.authEveryTime { vm.copyValueDirect(row.id) }
                            } label: {
                                Text(String(repeating: "•", count: row.length >= 0 ? min(max(row.length, 1), 24) : 12))
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                    .frame(maxWidth: 320, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("mgrTokenDots")
                            .accessibilityLabel(UiL("复制密钥值", "Copy secret value"))
                            .help(UiL("点一下：验证后把值复制到剪贴板", "Click to authenticate and copy the value"))
                        }
                    }
                    // 2026-12-12 用户令：分组整行删除（label＋value＋其上分隔线一并去掉）
                    // v2.23：卡片内分隔线改自绘（系统 Divider 在深色同色底上渲染过暗，实测 40 vs Passwords 69）
                    Rectangle().fill(UIAlign.separator).frame(height: 0.5).padding(.leading, 16)
                    fieldRow(label: UiL("修改时间", "Modified")) {
                        Text(Self.modifiedText(vm.meta[row.id]?.modified ?? 0))
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    }
                    // v2.23：卡片内分隔线改自绘（系统 Divider 在深色同色底上渲染过暗，实测 40 vs Passwords 69）
                    Rectangle().fill(UIAlign.separator).frame(height: 0.5).padding(.leading, 16)
                    fieldRow(label: UiL("备注", "Note")) {
                        TextField(UiL("添加备注", "Add a note"), text: Binding(
                            get: { vm.meta[row.id]?.note ?? "" },
                            set: { vm.setNote(row.id, $0) }))
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                    }
                }
                }
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(UIAlign.detailCard))
                .padding(.horizontal, 16)
                .padding(.top, 14)

                // 同名/共存红标（H3d）
                if vm.coexist[row.id] != nil || vm.coexist.values.contains(row.id) {
                    let isOld = vm.coexist[row.id] != nil
                    let partner = isOld ? (vm.coexist[row.id] ?? "")
                                        : (vm.coexist.first { $0.value == row.id }?.key ?? "")
                    VStack(alignment: .leading, spacing: 4) {
                        // v2.70.5（挑刺 #3）：红标整块此前写死中文，英文模式破坏性按钮也是中文
                        Label(UiL("改名未完成：新旧两把密钥共存中（另一把：\(partner)）",
                                  "Rename incomplete: both keys still exist (the other: \(partner))"),
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.caption).foregroundColor(UIAlign.danger)
                        if isOld {
                            Button(UiL("重试删除旧键…", "Retry deleting the old key…"), role: .destructive) { vm.retryDeleteOld(row.id) }
                        } else {
                            Button(UiL("重试删除旧键 \(partner)…", "Retry deleting old key \(partner)…"), role: .destructive) { vm.retryDeleteOld(partner) }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                }

                // R12：同 token 重复提示——v2.8 按用户反馈改成「独立卡片」（Passwords Reused Password 同款：主卡下方另起一卡）
                if vm.duplicateKeys.contains(row.id) {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 22))
                            .foregroundColor(UIAlign.orange)
                        VStack(alignment: .leading, spacing: 5) {
                            // v2.70.5（挑刺 #4）：整卡文案与列举分隔符都按语言切
                            Text(UiL("重复的密码", "Reused password"))
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(UIAlign.primaryText)
                            Text(UiL("与其他条目使用相同 token，建议更换。相同条目：",
                                     "This token is also used by other items; consider changing it. Shared by: ")
                                 + vm.duplicatePartners(row.id).joined(separator: UiL("、", ", ")))
                                .font(.system(size: 12))
                                .foregroundColor(UIAlign.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(UIAlign.detailCard))
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                }

                // v2.6：动作不再平铺，统一收进顶部「⋯」菜单（Passwords 同款信息密度）

                // 2026-12-12 用户令：说明整块去掉（不需要）
                Color.clear.frame(height: 20)
            }
        }
        .id(row.id)   // 换条目重置滚动位置
        // v2.68.7：详情顶部那排 取消/保存 删除后，Esc 作为「退出编辑且不保存」的唯一入口。
        // onExitCommand 在文本框获焦时不稳，改挂一枚零尺寸按钮的 cancelAction 快捷键。
        .background(
            Button("") { if editing { cancelEdit() } }
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        )
        .onChange(of: vm.editRequest) { _, _ in
            if !editing { beginEdit() }
        }
        // v2.66.2：工具栏按钮在编辑态变 Save，点击后由这里执行保存
        .onChange(of: vm.saveRequest) { _, _ in
            if editing { saveEdit() }
        }
        .onChange(of: row.id) { _, _ in
            // P1-5：换条目必须同时复位工具栏的 editingActive，否则按钮停在「保存」且点了没反应
            editing = false
            vm.editingActive = false
            draftName = ""
            draftValue = ""
        }
        .onDisappear {
            // P1-5：切语言／关窗时详情视图销毁，编辑态与草稿一并复位，避免残留「保存」态
            if editing { cancelEdit() }
        }
    }

    private func fieldRow<Content: View>(label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(UIAlign.secondary)
                .frame(width: 92, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func beginEdit() {
        editingOriginal = row.id
        draftName = row.id
        draftValue = ""
        editing = true
        vm.editingActive = true
    }

    private func cancelEdit() {
        editing = false
        vm.editingActive = false
        draftName = ""
        draftValue = ""
    }

    private func saveEdit() {
        let name = trimSpace(draftName)
        let value = draftValue
        let original = editingOriginal.isEmpty ? row.id : editingOriginal
        editing = false
        vm.editingActive = false
        draftName = ""
        draftValue = ""
        vm.saveDetailEdit(original: original, newName: name, newValue: value)
    }
}

/// 账户胶囊（Passwords @15,15 68×22）：点开显示版本与钥匙串来源。
/// 独立成 View 是为了能被视图树真正引用（B 线的同名件从未被引用，编译期被 DCE 掉）。
struct AccountChipView: View {
    @Binding var show: Bool
    static let title = "本机账户"
    static let chipSize = NSSize(width: 68, height: 22)

    var body: some View {
        Button { show = true } label: {
            HStack(spacing: 5) {
                Image(systemName: "person.crop.circle.fill")
                    .font(.system(size: 12))
                    .foregroundColor(UIAlign.purple)
                Text(Self.title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(UIAlign.primaryText)
            }
            .padding(.horizontal, 8)
            .frame(width: Self.chipSize.width, height: Self.chipSize.height)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(UIAlign.purple.opacity(0.16)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $show, arrowEdge: .bottom) { accountPopover }
        .help("密钥管家 · 本机账户")
        .accessibilityLabel("账户")
    }

    private var accountPopover: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("密钥管家").font(.system(size: 13, weight: .bold))
            Text("版本 " + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"))
                .font(.system(size: 11)).foregroundColor(UIAlign.secondary)
            Divider()
            Text("所有密钥保存在本机钥匙串，由 secretcli 统一管理。")
                .font(.system(size: 11)).foregroundColor(UIAlign.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(width: 220, alignment: .leading)
    }
}

/// 侧栏可选件开关：账户胶囊是否挂进视图树（自检直接读它，防止「定义了但没人引用」重演）
enum SidebarFeature {
    static let accountChip = false   // 2026-12-12 用户令：本机账户整块去掉
    /// v2.54 R1：挂点从侧栏卡片区上移到工具栏带顶部（Passwords 同带同侧 @15,7），自检读这里
    static let accountChipOrigin = CGPoint(x: 88, y: 7)
    static let accountChipMount = "工具栏带·交通灯右侧"
}

/// v2.67.2（用户令 2026-12-12 23:33「犯错库要全部注入」）：犯错库注入面。
/// 机制核实结论（本应用「已注入」原有语义）＝`secretcli status <KEY>` rc 0 即「条目存在＝已注入」，
/// 密钥仓服务名为 aisandbox-secrets（27 条）。
/// 外部记忆总册（Markdown，条目按 ERRTAG id 去重；不在本仓内，路径由 SECRETMGR_MEMORY_BOOK 指定）不在该仓内，
/// 故按「能覆盖全部条目 + 界面上能看到注入状态」落成独立服务 aisandbox-memory：
/// 每条一个钥匙串条目（键＝规范化 ERRTAG id，值＝该节 base64 单行），逐条存在即逐条已注入；
/// 不混进 27 把密钥、不做 launchctl setenv、不进任何环境变量、不进备份导出。
enum MemoryInject {
    /// 脚本定位（公开发布版）：$SECRETMGR_MEMORY_INJECT > App 资源目录 > 可执行文件同级。
    /// 上游开发机版本硬编码了绝对路径，公开构建不可移植，改为运行时解析。
    static var script: String {
        if let e = ProcessInfo.processInfo.environment["SECRETMGR_MEMORY_INJECT"], !e.isEmpty { return e }
        let fm = FileManager.default
        var cands: [String] = []
        if let res = Bundle.main.resourcePath { cands.append(res + "/memory_inject.sh") }
        let exeDir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().path
        cands.append(exeDir + "/memory_inject.sh")
        cands.append(exeDir + "/../Resources/memory_inject.sh")
        for c in cands where fm.isExecutableFile(atPath: c) { return c }
        return cands[0]
    }

    private static func nums(_ s: String) -> [String: Int] {
        var out: [String: Int] = [:]
        for part in s.split(whereSeparator: { $0 == " " || $0 == "\n" }) where part.contains("=") {
            let kv = part.split(separator: "=", maxSplits: 1)
            if kv.count == 2 { out[String(kv[0])] = Int(kv[1]) }
        }
        return out
    }

    /// 只读状态：TOTAL＝记忆总册去重条目数，INJECTED＝其中已在 aisandbox-memory 的条数
    static func status() -> (total: Int, injected: Int) {
        let r = runProc("/bin/sh", [script, "--status"], timeout: 90)
        let n = nums(String(data: r.out, encoding: .utf8) ?? "")
        return (n["TOTAL"] ?? 0, n["INJECTED"] ?? 0)
    }

    /// 全量补齐（幂等；已存在的跳过）
    static func applyAll() -> (total: Int, injected: Int, added: Int, failed: Int) {
        let r = runProc("/bin/sh", [script, "--apply"], timeout: 900)
        let n = nums(String(data: r.out, encoding: .utf8) ?? "")
        return (n["TOTAL"] ?? 0, n["INJECTED"] ?? 0, n["ADDED"] ?? 0, n["FAILED"] ?? -1)
    }
}

struct ContentView: View {
    @StateObject var vm = VM()
    // v2.70.0（用户实测「中文系统却显示英文」）：语言默认跟随系统；旧键 mgrLang 里残留的 en 不再生效，
    // 换新键 mgrLang.v2，首次进入按 Locale.preferredLanguages 定中文/英文，之后以应用内切换为准。
    @AppStorage("mgrLang.v2") private var lang = appSystemLang()
    @State private var searchFocused = false
    private func L(_ zh: String, _ en: String) -> String { lang == "zh" ? zh : en }
    @State private var multiSelect = false      // 多选开关：关着时列表不显示勾选框（Passwords 行式）
    @State private var showAccount = false      // 账户胶囊 popover（B 线移植）
    @State private var showSort = false         // 排序 popover（真实 Button 34×28，B 线移植）
    @State private var listRightEdge: CGFloat = 526   // B′：中栏右缘（全局坐标），随侧栏折叠变化
    // v2.67.4（2026-12-13 用户授权自主拍板）：自绘常显滚动条——系统指示器隐藏后，
    // 玻璃条可直接贴到列右缘/竖线（526），不再被 9pt 滚动条沟槽截断。
    @State private var scrollOffsetY: CGFloat = 0
    @State private var scrollViewportH: CGFloat = 1
    @State private var scrollContentH: CGFloat = 1
    // 2026-12-13（用户令「滑动时才出现」）：自绘 thumb 改为滚动即显、停手后淡出；
    // 不再常显。隐藏只影响绘制，不改变滚动范围/布局/命中区。
    @State private var thumbVisible = false
    @State private var thumbHideTask: DispatchWorkItem?
    @State private var listViewportH: CGFloat = 0     // v2.69.0：布局期实测的列表视口高（不依赖滚动回调）
    @State private var searchMonitor: Any?   // v2.64.8：全局失焦监听句柄
    @State private var topGateSettled = false   // v2.68.6：首屏顶距是否已落定（52pt 安全区生效）
    /// v2.75.1：解锁后的载入幕开关——幕未落时工具栏条目也一起隐身，避免「条目先出、内容后到」的两段跳
    private var veilOn: Bool {
        shouldShowLoadVeil(locked: vm.locked, busy: vm.busy, rowsEmpty: vm.rows.isEmpty,
                           firstLoadDone: LoadGate.firstLoadDone, hasListError: vm.listError != nil)
    }
    @State private var topPad: CGFloat = 0          // v2.70.2：不再自加顶距，顶距交给系统安全区；未落定时内容不画
    @State private var memTotal = 0          // v2.67.2：犯错库条目总数（记忆总册 ERRTAG 去重）
    @State private var memInjected = 0       // v2.67.2：其中已注入 aisandbox-memory 的条数

    var body: some View {
        coreView
        // 新增（BE-33：交互式关闭也清空草稿）
        .sheet(isPresented: Binding(
            get: { vm.showAdd },
            set: { if !$0 { vm.showAdd = false; vm.addName = ""; vm.addValue = "" } })) {
            addSheet.background(WindowSharingGuard())
        }
        // 删除确认
        .sheet(isPresented: $vm.confirmDelete) { deleteSheet.background(WindowSharingGuard()) }
    }

    @ViewBuilder
    private var coreView: some View {
        // v2.70.3：语言镜像先同步再让下面的视图求值——否则 @AppStorage lang 一变，整树重算时
        // 枚举文案（分类名／注入状态）还停在上一种语言，只切一半。
        let _ = (UiLang.zh = (lang == "zh"))
        // v2.63.7（用户令「不准变化侧边栏」）：列可见性绑常量，侧栏不可收起/展开
        NavigationSplitView(columnVisibility: .constant(.all)) {
            sidebar
        } content: {
            listColumn
        } detail: {
            detailColumn
        }
        // 工具栏带＝「密码」App 同款：标题/计数走系统标题样式，排序/添加两枚系统菜单按钮自动成玻璃胶囊，
        // 搜索走系统搜索框。禁再自画标题块、胶囊底板与搜索框。
        // v2.65.2（用户实测「鼠标点不了 Edit」）：Edit／搜索被 padding(.top,-45) 抬进了原生工具栏带，
        // 那一条是盖在内容层之上的 AppKit 工具栏视图，真实鼠标事件被它接走（只有 AXPress 能穿）。
        // 修法＝隐藏原生窗口工具栏，让顶部 52pt 归内容层，标题改自绘（位置与字号照旧）。
        .navigationTitle(vm.locked ? "" : vm.category.title)
        .navigationSubtitle(vm.locked ? "" : L("\(vm.filtered.count) 个项目", "\(vm.filtered.count) items"))
        // v2.65.3：隐藏工具栏会把红绿灯一起弄没（实测），回退；改用截图取证后再定结构改法
        // v2.63.6（用户令「把侧边栏的回缩功能去掉、不准变化侧边栏」）：工具栏侧栏开关移除＋列宽锁死
        .toolbar(removing: .sidebarToggle)
        // v2.75.1（用户报「打开界面又没覆盖全」）：锁定态整条收起——否则标题、账户胶囊与工具栏玻璃残影
        // 会从锁定页上方露出来。收起会带走 52pt，故内容层在锁定态补同样 52pt 顶距（见 rootContent），
        // 解锁那帧两处同时归位，视觉上零位移。
        .toolbar(vm.locked ? .hidden : .visible, for: .windowToolbar)
        // v2.74.0：锁定态整条工具栏收起——锁定页不得露出排序/添加/Edit/搜索框等可操作控件
        // v2.75.1（用户令「解锁的瞬间你要检查」）：工具栏常留——实测整条收起再放回会让条目逐个出现、内容下移 52pt，
        // 那就是「解锁瞬间跳动」。改为几何恒定，条目只在内容就绪时与载入幕同一帧淡入。
        .navigationSplitViewColumnWidth(min: UIAlign.sidebarWidth, ideal: UIAlign.sidebarWidth, max: UIAlign.sidebarWidth)
        // v2.68.5（AX 时序实测：滚动区 0.6–1.8s 为 @0,0/卡片 @11,12，2.0s 数据加载后才变 @0,52）：
        // 真因是窗口工具栏在首帧尚未安装，安全区顶 inset 缺失。改在 applyLock 里首帧即建好 NSToolbar，
        // 让 52pt inset 从第一帧就在（见 WindowConfigurator.applyLock），内容层不再做任何补丁。
        // 工具栏全部走 SDK 原生件（macOS 26/27 SDK）：排序/添加/多选三枚在同一 ToolbarItemGroup 自动合成玻璃胶囊，
        // A1：ToolbarSpacer(.flexible) + DefaultToolbarItem(kind:.search) 接管搜索项位置，把胶囊推回基准横位；
        // 搜索仍由 NavigationSplitView 本体的 .searchable 提供（官方前置）。
        .toolbar {
            // v2.66.0：照 Apple Passwords 的实测结构（其窗口 AXToolbar 内：项4＝AXButton「Edit」、
            // 项5＝AXGroup 包 AXTextField「search text field」）——Edit 与搜索都做成原生工具栏项，
            // 真实鼠标事件由工具栏视图自己接收，不再出现「AX 能点、鼠标点不了」。
            // v2.66.10（2.66.9 实测 FAIL）：Trailing padding 会被工具栏玻璃铺满成半圆凸块，且 ToolbarSpacer
            // 不是 View、不能塞进 ToolbarItemGroup。故拆成独立 ToolbarItem：胶囊项精确 77pt 宽，
            // 间隔改由系统空白项 ToolbarSpacer(.fixed) 提供——它不参与本层 glassEffect，不会再被玻璃覆盖。
            // v2.67.0（2.66.10 实测 FAIL：胶囊右缘仍落在 539pt、分割线 525..526.5pt 照旧穿过胶囊右端；
            // 两枚 ToolbarSpacer(.fixed) 实测只挤出约 3.5pt，间隔不可控——复核 W-587 同族结论）：
            // 改法＝项宽＝胶囊 77 ＋ 线侧空档 27，胶囊以 leading 钉在项左端，故胶囊右缘＝项右缘−27；
            // 同时 sharedBackgroundVisibility(.hidden) 去掉系统给该项自动铺的底衬玻璃
            // （系统底衬按项宽另画一层，右端会比自绘胶囊多出约 17pt 并骑跨分割线，那是「斑／双胶囊」的真身）。
            ToolbarItem(placement: .primaryAction) {
                HStack(spacing: 0) {
                    sortMenu
                    addButton
                }
                .frame(width: 77, height: 40)            // 胶囊实宽＝Passwords 基准 77pt，禁被系统拉伸
                .opacity(veilOn ? 0 : 1)
                .allowsHitTesting(!veilOn)
                .accessibilityHidden(veilOn)
                .glassEffect(.regular, in: Capsule())
                // v2.71.1（用户令 2026-12-13 21:0x「加号右缘到竖线的空白 与 竖线到 Edit 左缘的空白不一致」）：
                // 改前实测（KimiCU 抓图＋AX，窗口 900×530）：
                //   胶囊玻璃右缘 519.0 ／ 分栏竖线 526.0..527.0 ／ Edit 左缘 536.0
                //   A（胶囊右缘→竖线左缘）＝7.0pt，B（竖线右缘→Edit 左缘）＝9.0pt，A 比 B 挤 2pt
                // 根因同上一轮：尾段整行右对齐，胶囊与 Edit 之间只有本项的尾空，尾空 17 使胶囊停在 519。
                // 改法＝尾空 17→19（项宽 94→96），胶囊整体左移 2pt，A＝B＝9.0；
                // Sort/Add 相对间距（等分 77）与命中区不动，Edit／搜索框横位不受影响（它们在本项右侧）。
                .frame(width: 96, height: 40, alignment: .leading)   // 77 ＋ 19

            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarItem(placement: .primaryAction) {
                editToolbarButton.opacity(veilOn ? 0 : 1).allowsHitTesting(!veilOn).accessibilityHidden(veilOn)
            }
                .sharedBackgroundVisibility(.hidden)   // v2.68.6：只留自绘玻璃胶囊，去掉系统底衬
            ToolbarItem(placement: .primaryAction) {
                searchToolbarField.opacity(veilOn ? 0 : 1).allowsHitTesting(!veilOn).accessibilityHidden(veilOn)
            }
                // v2.70.4（用户报「搜索框两层叠起来」）：本项此前漏了 sharedBackgroundVisibility(.hidden)，
                // 系统给工具栏项另铺一层底衬玻璃（按项宽 304.5×52 画，比自绘胶囊 300×38 各向外多 2~14pt），
                // 与 searchBarR1 的 glassEffect 胶囊叠成「双层圆角描边」。补上与排序/添加、Edit 同一行开关，
                // 只保留自绘那一层；位置与命中区不变。
                .sharedBackgroundVisibility(.hidden)
            // R14：多选入口单独一项（不并进胶囊），位置在排序/添加左侧；胶囊保持两枚按钮的 Passwords 基准宽度
            // v2.54 R1：排序＋添加已移出工具栏，改挂中栏列表内的玻璃胶囊（见 capsuleOverlay）
            // A1 变体：固定 44.5pt 间隔复刻 Passwords 留白（搜索框 327×38 由自绘项固定宽度提供，
            // 因此间隔能把「排序/添加胶囊」右缘精确推到基准 521.5，而不是被系统挤压搜索框吃掉）
            // v2.40：工具栏「编辑」——Passwords 在 新建 与 搜索 之间有一枚独立 Edit（@538,0 41×52）
            // v2.50：Passwords 的 Edit 是「选中条目才出现」的条件控件（AX 实测：未选中时工具栏无 Edit）
            // v2.54 R1：工具栏「编辑」已删——全局只保留详情页那枚圆形 chevron.down（用户令：只做一个 edit）
            // v2.33：官方 API——把搜索框从系统「共享玻璃背景」里摘出来，成为独立控件
            // （Passwords 就是「胶囊 = 排序+添加」与「搜索框」两块分开）
        }
        // v2.54 R1：搜索改为自绘玻璃长条（AX 实测原生 .searchable 在此 SDK 渲染成 29pt 折叠按钮，
        // 拿不到「圆框大长条」，故用 glassEffect 自绘并钉死左右缘；见 searchBarR1）
        .overlay(alignment: .top) {
            // v2.17：工具栏带底色按栏分段——侧栏段随侧栏色，其余用主底色（Passwords 实测差 2–3 阶）
            HStack(spacing: 0) {
                Color(nsColor: UIAlign.sidebarNS)
                    .frame(width: UIAlign.sidebarWidth)
                Color(nsColor: UIAlign.Theme.toolbarBand)
            }
            .frame(height: 52)
            // v2.67.3：带内不再单独画线——两条竖线改由 coreView 的全高覆盖层一次画完（见下）

            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
        }
        // v2.67.3（用户实测「竖线只从 y=52 开始、带内没有」）：两条分栏竖线改成**一个全高覆盖层**画，
        // 各 1pt、各自精确压住系统那条（侧栏 440..441／列表 1052..1053），从 y=0 到窗底同色同宽，
        // 不再分成「带内一段 + 内容一段」两处实现（分开放会各算各的色、看成一粗一细/一截没一截）。
        // v2.67.5：改由 AppKit 整像素对齐绘制（见 ColumnHairlines）——每条线恰好占满
        // 整数个物理像素、纯色无半透明边缘；位置不变：221-1=220..221、221+305=526..527。
        .overlay(alignment: .topLeading) {
            // 实测系统分栏线在 x=221（侧栏）与 x=526（列表右缘）；自绘线必须压在同一点，
            // 否则会与系统线并排成双线（2026-12-13 像素采样：220/221、526/527 各差 1pt）。
            // v2.75.0：与横线同口径（UIAlign.separator + 0.5pt），底衬用页面底色盖系统线
            ColumnHairlines(xs: [UIAlign.sidebarWidth + 0.5, UIAlign.sidebarWidth + UIAlign.listWidth + 0.5],
                            color: UIAlign.Theme.separator,   // 与横线同源（横线用 UIAlign.separator = Color(Theme.separator)）
                            width: 0.5,
                            maskColor: UIAlign.bgMainNS)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea(edges: .top)
                .allowsHitTesting(false)
        }
        .background(WindowConfigurator())
        .overlay(alignment: .topLeading) {
            // 账户胶囊（Passwords @15,15 68×22）：B 线独有件，这里真正接进视图树（B 里未接线、被 DCE）
            if SidebarFeature.accountChip && !vm.locked {
                AccountChipView(show: $showAccount)
                    .padding(.leading, 88)   // v2.54 R2：让开 macOS 交通灯（相对 18..80），移到灯右侧 8pt
                    .padding(.top, -45)   // v2.54 R1：抬进工具栏带顶部 y≈7（原 15 落在卡片区，压住第一张卡）
            }
        }
        // v2.18：删掉「选中即把标题栏染蓝」的自绘渐变——Passwords 实测选中时工具栏带仍为中性灰 (41,41,41)，
        // 自绘蓝色会把整条带子染成 (34,64,90)，Δ49。所谓「反差色」是 macOS 材质随内容自适应，不是自绘。
        .overlay(alignment: .top) {
            if false {
                LinearGradient(colors: [UIAlign.accent.opacity(0.24), UIAlign.accent.opacity(0.03)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(maxWidth: .infinity)
                    .frame(height: 56)
                    .ignoresSafeArea(edges: .top)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        // v2.64.1（用户令 2026-12-12 18:0x「密码界面的切换动画太快，放慢一倍避免闪」）：0.15→0.30
        .animation(.easeInOut(duration: 0.30), value: vm.detailKey)
        // 锁定态补 52pt 顶距：工具栏收起后内容本就上移 52，补回后与解锁态同高，解锁那帧不位移
        .padding(.top, vm.locked ? 52 : 0)
        .allowsHitTesting(!vm.busy && !vm.locked)
        // v2.74.0：锁定态把底层（侧栏/列表/详情）整片从辅助功能树里摘掉——
        // 只覆盖不摘除时，VoiceOver／AX 仍能读到并按下被盖住的按钮。
        .accessibilityHidden(vm.locked)
        .overlay {
            if vm.busy {
                ProgressView(L("处理中…", "Working…"))   // v2.70.5（挑刺 #21）：忙碌遮罩文案漏本地化
                    .padding(16)
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12))   // R9：liquid glass
            }
        }
        .overlay(alignment: .bottom) {
            if let t = vm.toast {
                Text(t)
                    .font(.callout)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .glassEffect(.regular, in: Capsule())   // R9：liquid glass
                    .padding(.bottom, 46)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .animation(.easeOut(duration: 0.15), value: vm.toast)
            }
        }
        .overlay {
            if vm.locked {
                lockedOverlay
            } else if veilOn {
                // v2.75.1：解锁后到列表就绪之间用同色幕盖住（用户令「先加载出来画面遮住就行」）
                ZStack {
                    Color(nsColor: UIAlign.bgMainNS)
                    ProgressView().controlSize(.small)
                }
            }
        }
        .onAppear {
            if !vm.locked { vm.refresh() }   // v2.74.0：启动即锁，解锁后才拉列表
            loadMemoryStatus()   // v2.67.2：后台读犯错库注入覆盖率（不阻塞首屏）
            // v2.64.6（用户令「search 只有点了才会变蓝」）：启动不抢焦点，蓝框只在点击后出现
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                NSApp.keyWindow?.makeFirstResponder(nil)
                searchFocused = false   // v2.64.7：显式清位，蓝框只在真正点击后出现
            }
            // v2.64.8（用户令「再点一下别的地方就去掉变蓝」）：全窗左键监听，点搜索框以外一律失焦
            if searchMonitor == nil {
                searchMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { ev in
                    if let win = NSApp.keyWindow,
                       let f = win.firstResponder as? NSSearchField {
                        let p = f.convert(ev.locationInWindow, from: nil)
                        if !f.bounds.contains(p) {
                            win.makeFirstResponder(nil)
                            searchFocused = false
                        }
                    }
                    return ev
                }
            }
        }
}


    /// R2：排序菜单＝Passwords 双组风格（排序键组＋分隔线＋升/降序组＋多选，当前项打勾）
    /// 真实 Button 承载（B 线移植）：Menu 的 AX 尺寸只取 label 图标帧（24×15），与 Passwords 34×28 对不上。
    private var sortMenu: some View {
        Button { showSort = true } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(.system(size: 17, weight: .medium))   // v2.63.8（用户令「比 Passwords 的 icon 小太多」）：13→17pt
                .frame(width: 38.5, height: 40)   // v2.63.6：等分 77/2，图标在本格正中
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showSort, arrowEdge: .bottom) { sortPopover }
        .help(vm.sortAsc ? UiL("当前：\(vm.sortKey.label)升序", "Current: \(vm.sortKey.label) ascending")
                         : UiL("当前：\(vm.sortKey.label)降序", "Current: \(vm.sortKey.label) descending"))
        .accessibilityLabel(UiL("排序", "Sort"))
    }

    private var sortPopover: some View {
        VStack(alignment: .leading, spacing: 1) {
            // v2.70.5（挑刺 #5）：六行文案此前写死中文，英文模式整张菜单是中文。
            // v2.70.6（code review 缺陷 2，P2）：改成直接取 SortKey.label 单一来源——此前这里另写一套
            // UiL("长度","Length")/UiL("库内状态","In keychain")，而 tooltip 走 SortKey.label（Size/Keychain），
            // 同一个排序项在菜单里叫 Length、悬停提示叫 Size。现在两处同源，不会再漂。
            sortKeyRow(SortKey.name.label, .name)
            sortKeyRow(SortKey.length.label, .length)
            sortKeyRow(SortKey.inject.label, .inject)
            Divider().padding(.vertical, 5)
            sortDirRow(UiL("升序", "Ascending"), true)
            sortDirRow(UiL("降序", "Descending"), false)
            Divider().padding(.vertical, 5)
            // v2.32 口径保留：多选入口并入排序菜单（A 线原有功能，换装 popover 不能丢）
            Toggle(UiL("多选模式", "Select multiple"), isOn: Binding(get: { multiSelect }, set: { multiSelect = $0 }))
                .toggleStyle(.checkbox)
                .font(.system(size: 12))
                .padding(.horizontal, 6)
                .frame(height: 24)
        }
        .padding(6)
        .frame(width: 150)
    }

    private func sortKeyRow(_ title: String, _ key: SortKey) -> some View {
        Button { vm.sortKey = key; showSort = false } label: { sortRowLabel(title, on: vm.sortKey == key) }
            .buttonStyle(.plain)
    }

    private func sortDirRow(_ title: String, _ asc: Bool) -> some View {
        Button { vm.sortAsc = asc; showSort = false } label: { sortRowLabel(title, on: vm.sortAsc == asc) }
            .buttonStyle(.plain)
    }

    private func sortRowLabel(_ title: String, on: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark")
                .font(.system(size: 10, weight: .bold))
                .opacity(on ? 1 : 0)
                .frame(width: 12)
            Text(title).font(.system(size: 12))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .frame(height: 24)
        .contentShape(Rectangle())
    }

    /// R3：＋直接弹添加 sheet（去掉 Menu 中间层）
    private var addButton: some View {
        Button {
            vm.addName = ""
            vm.addValue = ""
            vm.showAdd = true
        } label: {
            // v2.66.8（A-to-A 交接：加号 AX 命中框只有 14×14）：frame 与 contentShape 必须放进 label，
            // 放在 Button 外侧只改布局不改命中框。
            Image(systemName: "plus")
                .font(.system(size: 17, weight: .medium))
                .frame(width: 38.5, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)            // v2.63.5：补 plain——默认样式会在胶囊内画第二层矩形底（基准里没有）
        .help(UiL("新增密钥", "Add key"))
        .accessibilityLabel(UiL("添加", "Add"))
    }

    /// v2.73.1（用户报 2026-12-14「这种搜索图标的不应该留出空来吗」）：
    /// 改用无原生放大镜的 NSTextField（NSSearchField 在无边框玻璃态会把系统放大镜画在文本矩形里、
    /// 且 searchTextRect／drawingRect 都改不动编辑态正文），放大镜与清除钮改由 SwiftUI 侧排版，
    /// 间距由 HStack 保证——文字永远从图标之后开始。AX 标识仍为 mgrSearchField（保持既有验收口径）。
    final class FocusReportingTextField: NSTextField {
        var onFocus: ((Bool) -> Void)?
        override func becomeFirstResponder() -> Bool {
            let ok = super.becomeFirstResponder()
            if ok { onFocus?(true) }
            return ok
        }
        override func resignFirstResponder() -> Bool {
            let ok = super.resignFirstResponder()
            if ok { onFocus?(false) }
            return ok
        }
    }

    struct NativeSearchBar: NSViewRepresentable {
        @Binding var text: String
        var placeholder: String = "搜索"
        @Binding var focused: Bool
        func makeCoordinator() -> Coordinator { Coordinator(text: $text, focused: $focused) }
        func makeNSView(context: Context) -> NSTextField {
            let f = FocusReportingTextField()
            f.isEditable = true
            f.isSelectable = true
            f.isBordered = false
            f.drawsBackground = false
            f.isBezeled = false
            f.focusRingType = .none
            f.usesSingleLineMode = true
            f.lineBreakMode = .byTruncatingTail
            f.font = .systemFont(ofSize: 13)
            f.cell?.isScrollable = true
            f.cell?.wraps = false
            // 占位文字用次级色，和前版 NSSearchField 观感一致
            f.placeholderAttributedString = NSAttributedString(
                string: placeholder,
                attributes: [.foregroundColor: NSColor.placeholderTextColor, .font: NSFont.systemFont(ofSize: 13)])
            f.delegate = context.coordinator
            f.setAccessibilityIdentifier("mgrSearchField")
            f.setAccessibilityLabel(placeholder)
            f.onFocus = { v in context.coordinator.focused.wrappedValue = v }
            return f
        }
        func updateNSView(_ f: NSTextField, context: Context) {
            context.coordinator.text = $text
            context.coordinator.focused = $focused
            if f.placeholderString != placeholder { f.placeholderString = placeholder }
            if f.stringValue != text { f.stringValue = text }
        }
        final class Coordinator: NSObject, NSTextFieldDelegate {
            var text: Binding<String>
            var focused: Binding<Bool>
            init(text: Binding<String>, focused: Binding<Bool>) { self.text = text; self.focused = focused }
            func controlTextDidChange(_ obj: Notification) {
                guard let f = obj.object as? NSTextField else { return }
                text.wrappedValue = f.stringValue
            }
            func controlTextDidBeginEditing(_ obj: Notification) { focused.wrappedValue = true }
            func controlTextDidEndEditing(_ obj: Notification) { focused.wrappedValue = false }
        }
    }

    /// 搜索玻璃长条——两态统一 565..890（325），右缘固定＝窗口右缘 − 8（R2 依据：工具栏带已无编辑件，见 :2243）。
    /// 原自绘平底框（326×37，圆角 9）改为 liquid glass 圆框；本件起左缘由中栏右缘驱动（B′），宽度随其变化。
    /// v2.66.0：工具栏「Edit」项（Apple Passwords 同位置控件）
    private var editToolbarButton: some View {
        Button {
            if vm.editingActive { vm.saveRequest += 1; return }   // 编辑态：本按钮即 Save
            if vm.detailKey == nil {
                vm.detailKey = vm.filtered.first?.id
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { vm.requestEdit() }
            } else {
                vm.requestEdit()
            }
        } label: {
            // v2.68.6（用户令「Edit 原地轮换成 Save，且要是 Liquid Glass 控件」）：同一位置、同一材质，
            // 编辑态只换文案；不再另起圆角矩形 Save，详情顶部那排 取消/保存 也已删除（Esc 退出编辑）。
            Text(L(vm.editingActive ? "保存" : "编辑", vm.editingActive ? "Save" : "Edit"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.primary)
                .fixedSize()
                // v2.68.9：固定 45×38 胶囊——Edit↔Save 两态同框同位置（左距 12pt），只换文案
                .frame(width: 45, height: 38)
                .glassEffect(.regular, in: .capsule)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(vm.editingActive ? KeyboardShortcut(.return, modifiers: []) : nil)   // 编辑态回车＝保存
        .help(vm.editingActive ? UiL("保存", "Save") : UiL("编辑", "Edit"))
        .accessibilityLabel(L(vm.editingActive ? "保存" : "编辑", vm.editingActive ? "Save" : "Edit"))   // v2.66.5：AX 名随态切换，便于精确验收
    }

    /// v2.66.0：工具栏搜索项（原生 NSSearchField，宽度按 Passwords 实测约 300pt）
    private var searchToolbarField: some View {
        // v2.71.0（用户令 2026-12-13「Edit 左右的空隙没对齐」——改前实测：
        //   Edit 左缘 546.0／分栏竖线 526.0 → 左空 20.0pt；
        //   Edit 右缘 591.0／搜索玻璃左缘 591.5 → 右空 0.5pt（几乎贴住）；
        //   搜索玻璃右缘 891.5／窗口右缘 900.0 → 右边距 8.5pt。
        // 系统在工具栏尾段固定留 4pt 右边距，相邻两项默认间隙仅 0.5pt；故只改两枚内边距把三处拉平：
        //   前留白 9.2 ＝ Edit 右缘→搜索框 9.7（＋系统 0.5）
        //   后留白 5.7 ＝ 搜索框右缘→窗口右 9.7（＋系统 4.0）
        //   整行总宽 +10.4 → 右对齐整行左移，Edit 左缘→竖线也变 9.7
        // 约束：300×38 玻璃尺寸、命中区、Edit 胶囊一律不动（只加留白）。
        searchBarR1.frame(width: 300)
            .padding(.leading, 9.2)
            .padding(.trailing, 5.7)
    }

    private var searchBarR1: some View {
        return HStack(spacing: 6) {
            // v2.73.1：放大镜改由这里排版（原生那枚已随 NSSearchField 一起去掉），
            // 文字因此永远从图标之后开始，不再出现「首字符压在放大镜上」。
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(.secondary)
                .frame(width: 14, height: 20)
                .accessibilityHidden(true)
            NativeSearchBar(text: $vm.filter, placeholder: L("搜索", "Search"), focused: $searchFocused)
                .frame(maxWidth: .infinity)
                .frame(height: 20)
            if !vm.filter.isEmpty {
                Button {
                    vm.filter = ""
                    searchFocused = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help(UiL("清除搜索", "Clear search"))
                .accessibilityLabel(UiL("清除搜索", "Clear search"))
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity)      // v2.54 R1：宽度随窗口伸缩，右缘由父层 trailing 钉住
        .frame(height: 38)
        .glassEffect(.regular, in: .rect(cornerRadius: 19))
        // 2026-12-12：Passwords 同款——聚焦时蓝色圆角描边（带 0.15s 动画）
        .overlay(
            RoundedRectangle(cornerRadius: 19, style: .continuous)
                .stroke(Color(nsColor: .controlAccentColor), lineWidth: 3)
                .opacity(searchFocused ? 1 : 0)
                .animation(.easeInOut(duration: 0.15), value: searchFocused)
                .allowsHitTesting(false)
        )
    }

    /// R14：多选入口（checklist 图标；点开浮出全选/反选/取消/删除四项）
    private var multiSelectMenu: some View {
        Menu {
            Button {
                multiSelect = true
                vm.selectAll()
            } label: { Label("全选", systemImage: "checkmark.circle") }
            Button {
                multiSelect = true
                vm.invertSelection()
            } label: { Label("反选", systemImage: "circle.dashed") }
            Button {
                vm.clearSelection()
                multiSelect = false
            } label: { Label("取消", systemImage: "xmark.circle") }
            Button(role: .destructive) {
                multiSelect = true
                vm.confirmDelete = true
            } label: { Label("删除所选（\(vm.selectedNames.count)）", systemImage: "trash") }
                .disabled(vm.selectedNames.isEmpty)
        } label: {
            Image(systemName: "checklist")
        }
        .menuIndicator(.hidden)
        .menuStyle(.borderlessButton)
        .help("多选")
        .accessibilityLabel("多选")
    }

    /// v2.67.2：犯错库覆盖率（只读，后台跑，首屏不等它）
    private func loadMemoryStatus() {
        DispatchQueue.global(qos: .utility).async {
            let s = MemoryInject.status()
            DispatchQueue.main.async {
                memTotal = s.total
                memInjected = s.injected
            }
        }
    }

    /// v2.68.6：首屏顶距门——安全区落定（侧栏顶距 ≥40pt）才显示窗口；6s 兜底强制显示
    private func updateTopGate(_ proxy: GeometryProxy) {
        guard let win = NSApp.windows.first(where: { $0.canBecomeKey }) else { return }
        // v2.70.2：内容顶（窗口内容坐标，0＝无 inset／52＝inset 已生效），只做门，不再做闭环补偿
        let contentTop = proxy.frame(in: .global).minY
        // v2.75.0：锁定态首帧就亮——锁定页与安全区无关，不许它等门（旧行为＝全透明 2 秒）
        if vm.locked {
            TopGateState.settled = true
            if !topGateSettled { topGateSettled = true }
            if win.alphaValue < 1 {
                win.alphaValue = 1
                if win.isMiniaturized { win.deminiaturize(nil) }
                win.makeKeyAndOrderFront(nil)
            }
            return
        }
        // 2026-12-13（FE-P1-01／P2-02）：门一旦落定（或兜底强制显示）就永久放行。
        // 旧实现每次几何回调都重判 top<40 并把窗口藏回去——侧栏一滚动就会让整窗消失；
        // 另一路 fadeInWhenReady 还会直接写 alpha 绕过本门。现在 alpha 只由本函数与兜底写。
        if TopGateState.settled || TopGateState.forced {
            if win.alphaValue < 1 {
                NSAnimationContext.runAnimationGroup { ctx in ctx.duration = 0.12; win.animator().alphaValue = 1 }
                win.makeKeyAndOrderFront(nil)
            }
            return
        }
        // 未落定：窗口先藏起来（首帧内容会整体上移 52pt 被顶栏裁掉），落定后再显示
        guard contentTop >= 40 else {
            if win.alphaValue != 0 { NSLog("[TOPGATE] hide alpha=%.2f top=%.1f", win.alphaValue, contentTop) }
            win.alphaValue = 0
            return
        }
        NSLog("[TOPGATE] show alpha=%.2f top=%.1f", win.alphaValue, contentTop)
        TopGateState.settled = true
        if !topGateSettled {
            topGateSettled = true
            NSLog("[TOPGATE] settled top=%.1f", contentTop)
        }
        if win.alphaValue < 1 {
            NSAnimationContext.runAnimationGroup { ctx in ctx.duration = 0.12; win.animator().alphaValue = 1 }
            win.makeKeyAndOrderFront(nil)
        }
    }

    /// v2.67.2：把犯错库补齐到全量（幂等）；完成后刷新覆盖率并 toast 读数
    private func injectMemoryBook() {
        vm.showToast("犯错库注入中…")
        DispatchQueue.global(qos: .userInitiated).async {
            let r = MemoryInject.applyAll()
            DispatchQueue.main.async {
                memTotal = r.total
                memInjected = r.injected
                if r.failed == 0 {
                    vm.showToast("犯错库已全量注入：\(r.injected)/\(r.total) 条（本轮新增 \(r.added)）")
                } else {
                    vm.showToast("犯错库注入未完成：\(r.injected)/\(r.total)，失败 \(r.failed) 条")
                }
            }
        }
    }

    // MARK: 左栏——分类卡侧栏（下半区＝区标题＋工具行，Passwords「Shared Groups」版式）
    private var sidebar: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
            LazyVGrid(columns: [
                GridItem(.fixed(UIAlign.cardWidth), spacing: UIAlign.cardGap),
                GridItem(.fixed(UIAlign.cardWidth), spacing: UIAlign.cardGap)
            ], spacing: UIAlign.cardGap) {
                CategoryCard(title: L("全部", "All"), count: vm.categoryCounts.all,
                             icon: "key.fill", tint: UIAlign.blue,
                             selected: vm.category == .all) { vm.category = .all }
                CategoryCard(title: L("在库", "In keychain"), count: vm.categoryCounts.injected,
                             icon: "checkmark.seal.fill", tint: UIAlign.green,
                             selected: vm.category == .injected) { vm.category = .injected }
                CategoryCard(title: L("不在库", "Not in keychain"), count: vm.categoryCounts.notInjected,
                             icon: "minus.circle.fill", tint: UIAlign.orange,
                             selected: vm.category == .notInjected) { vm.category = .notInjected }
                // 2026-12-12 用户令：去掉分组——已分组/未分组两卡删除（2 列 × 2 行）
                CategoryCard(title: L("重复", "Reused"), count: vm.categoryCounts.duplicate,
                             icon: "exclamationmark.triangle.fill", tint: UIAlign.danger,
                             selected: vm.category == .duplicate) { vm.category = .duplicate }
            }
            .padding(.leading, UIAlign.cardLead)
            .padding(.trailing, UIAlign.sidebarWidth - UIAlign.sidebarInset * 2 - UIAlign.cardLead - UIAlign.cardWidth * 2 - UIAlign.cardGap)
            .padding(.top, 12)   // 列表区顶 52 ＋ 12 ＝卡顶 64（实测）

            Text(L("工具", "Tools"))
                .font(.system(size: 11, weight: .bold))   // 基准「Shared Groups」11pt 粗体，同款一个区标题
                 .foregroundColor(UIAlign.secondary)
                .frame(height: 14)
                .padding(.leading, 20.5)
                .padding(.top, 30)   // v2.43：6 张卡＝3 行，卡区底 278 ＋30 ＝区标题字顶 308（与 Passwords 一致）

            // v2.48：与 Passwords 同构——**一个区标题 + 若干行**（Passwords 是 Shared Groups + 1 行），
            // 不再用「工具／安全」两个区标题分段
            VStack(spacing: 0) {
                SidebarRow(icon: "externaldrive", tint: UIAlign.blue, title: L("加密备份", "Backup")) { vm.exportBackup() }
                SidebarRow(icon: "lock.fill", tint: UIAlign.danger, title: L("锁定", "Lock")) { vm.lock() }
                // 2026-12-12 用户令：中英切换与现有功能一起向下排
                // v2.70.0：标签显示「当前语言」（不再是目标语言），点一下切到另一种，选中态与界面一致
                SidebarRow(icon: "globe", tint: UIAlign.blue, title: lang == "zh" ? "中文" : "English") {
                    lang = (lang == "zh") ? "en" : "zh"
                }
                // v2.68.1（2026-12-13 用户令「把侧栏绿色大脑＋Memory 748/748 从界面去掉」）：
                // 只移除这一行的 UI 展示；底层 aisandbox-memory 注入服务与 748 条记忆数据保持原样，
                // 注入是否在跑与侧栏是否显示解耦。Tools 区余下三项自然上移，不留空位。
            }
            .padding(.top, 14.5)   // 区标题底 318.5 ＋≈10 ＝首行顶约 330.5（与 Passwords 首行同高）

            Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            // v2.69.2：固定 52pt 顶距（顶栏高），配合关闭 NSScrollView 自动内边距——首帧即 64，不随系统 inset 跳
            // v2.70.2：布局未落定时内容整体不画（绝不闪出被顶栏裁掉半截的卡片），落定后一次性显示
            .opacity(topGateSettled ? 1 : 0)
            .background(KillScrollAutoInset())
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { updateTopGate(proxy) }
                        .onChange(of: proxy.frame(in: .global).minY) { _, _ in updateTopGate(proxy) }
                }
            )
        }
        .background(BgRect(color: UIAlign.sidebarNS))
        .navigationSplitViewColumnWidth(min: UIAlign.sidebarWidth, ideal: UIAlign.sidebarWidth, max: UIAlign.sidebarWidth)
    }

    // v2.67.4：自绘常显滚动条 thumb（6pt 胶囊，517..523，压在中栏玻璃之上）。
    // 位置由 ScrollGeometry 驱动；内容不足一屏时不画。
    @ViewBuilder private var listScrollThumb: some View {
        // v2.69.0（用户实测「这个条只有在滑动的时候才出现」）：滑块可见性不能等滚动回调——视口高改用
        // 布局期实测（listViewportH），内容高在回调未到时按行数推算，静止态第一帧就有滑块。
        let viewH = max(scrollViewportH, listViewportH)
        let contentH = max(scrollContentH, CGFloat(vm.filtered.count) * UIAlign.listRowHeight + 10)
        // v2.67.7：空列表/筛选无结果时不画滑块
        if !vm.filtered.isEmpty, contentH > viewH + 1, viewH > 1 {
            let track = max(1, viewH - 8)
            let ratio = min(1, viewH / max(1, contentH))
            let h = max(28, track * ratio)
            let maxScroll = max(1, contentH - viewH)
            let prog = min(1, max(0, scrollOffsetY / maxScroll))
            Capsule()
                .fill(Color.primary.opacity(0.30))
                .frame(width: 6, height: h)
                .offset(y: 4 + prog * (track - h))
                .opacity(thumbVisible ? 1 : 0)
                .animation(.easeOut(duration: 0.18), value: thumbVisible)
                .frame(maxHeight: .infinity, alignment: .top)


                .padding(.trailing, 3)
        }
    }

    /// 2026-12-13：滚动时显示自绘 thumb，停手 0.9s 后淡出（只改 opacity，不动布局/命中区）。
    private func flashScrollThumb() {
        thumbHideTask?.cancel()
        if !thumbVisible { thumbVisible = true }
        let t = DispatchWorkItem { self.thumbVisible = false }
        thumbHideTask = t
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: t)
    }

    // MARK: 中栏——纯列表（行高 56、图标块 30×30、分隔线 x288..513；默认无勾选框）
    private var listColumn: some View {
        VStack(spacing: 0) {
            if vm.rows.isEmpty {
                Spacer()
                if let e = vm.listError, !vm.busy {
                    // P2-8：读取失败 ≠ 空库——给出原因与重试入口
                    Button { vm.refresh() } label: {
                        Text(UiL("列表读取失败：\(e)（点此重试）", "List failed: \(e) (click to retry)"))
                            .font(.system(size: 12))
                            .foregroundColor(UIAlign.danger)
                            .multilineTextAlignment(.center)
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(vm.busy ? UiL("读取中…", "Loading…")
                                 : UiL("没有条目。点工具栏 ＋ 添加第一把密钥", "No items. Click + in the toolbar to add your first key"))   // v2.70.5
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
                Spacer()
            } else if vm.filtered.isEmpty {
                Spacer()
                // v2.70.5（挑刺 #6）：空态四句此前写死中文，与同视图的错误态（已走 UiL）不一致
                Text(!trimSpace(vm.filter).isEmpty
                     ? UiL("没有匹配「\(vm.filter)」的条目", "No items matching \(vm.filter)")
                     : (vm.category == .all
                        ? UiL("没有条目。点工具栏 ＋ 添加第一把密钥", "No items. Click + in the toolbar to add your first key")
                        : UiL("这个分类下没有条目", "No items in this category")))
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(vm.filtered) { row in
                            RowView(vm: vm, row: row, multiSelect: multiSelect, lang: lang)
                        }
                        Color.clear.frame(height: 1)
                    }
                    .padding(.top, 9)   // 首行顶＝列顶 52 ＋ 9
                    .background(KillScrollAutoInset())
                    // v2.68.0（用户令「滚动条两侧都要留滑块的空」）：行内容/行线右侧留 12pt gutter，
                    // 滑块 6pt 居中（517..523，左右各 3pt），既不被文字/行线顶住，也不贴 526 竖线。
                    .padding(.trailing, UIAlign.listScrollGutter)
                    // v2.67.3（撤销 -13 负内边距：它把行撑到 318pt、越出 305 列宽，行/横线/竖线全错位）
                    // 行宽交回列宽；滚动条改用 overlay 风格（AppDelegate 里设），不再预留 13pt 沟槽。
                }
                // v2.67.4：系统竖指示器改隐藏（legacy 常显会给滚动条预留 9pt 沟槽，玻璃条因此贴不到线）；
                // 「常显」由下方 overlay 里的自绘 thumb 承担，画在玻璃之上，位置 517..523 与旧系统条同列。
                .scrollIndicators(.hidden)
                .onScrollGeometryChange(for: ScrollGeometry.self) { $0 } action: { _, g in
                    let moved = abs(g.contentOffset.y - scrollOffsetY) > 0.5
                    scrollOffsetY = g.contentOffset.y
                    scrollViewportH = g.containerSize.height
                    scrollContentH = g.contentSize.height
                    if moved { flashScrollThumb() }
                }
                // v2.69.0：布局期即量视口高（滚动回调只在滚动时来，静止态要靠它才有滑块）
                .background(
                    GeometryReader { p in
                        Color.clear
                            .onAppear { listViewportH = p.size.height }
                            .onChange(of: p.size.height) { _, v in listViewportH = v }
                    }
                )
                // v2.67.7：ScrollView 被摘掉（空列表/无匹配）时没有新的几何回调，主动清零，
                // 免得回到有内容的分类时用到旧读数画错滑块位置。
                .onChange(of: vm.filtered.isEmpty) { _, empty in
                    if empty { scrollOffsetY = 0; scrollViewportH = 0; scrollContentH = 0 }
                }
                // R16：按全屏基准给滚动条留出内边距，避免行分隔线/文字压到滚动条
                // v2.30：去掉 8pt 内容边距——AX 实测它把列表滚动区压成 297（Passwords 为 305）；
                // 滚动条呼吸位改由行尾 padding 承担

                .background(ZStack { VibrancyBg(); UIAlign.listShade })
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ZStack { VibrancyBg(); UIAlign.listShade })
        // v2.67.1（用户令 2026-12-12 23:33）：列表｜详情之间改「独立 Liquid Glass 分隔条」——
        // 13pt 真实半透明材质（NSVisualEffectView .withinWindow，采样本窗下层内容），行内容从它下面透出，
        // 再在右缘压 1pt 亮线；不再是「一条 1pt 实色线贴着不透明底」。
        .overlay(alignment: .trailing) {
            // v2.67.1 实测：自绘 1pt 与系统分栏线并排会出现「双线／一粗一细」——改为只保留系统那 1pt 线，
            // 玻璃条贴到列右缘（513..526），系统线正好压在玻璃右缘上，成为玻璃条的一根亮边。
            // v2.67.1 实测调参：NSVisualEffectView(underWindowBackground) 基底轻但要叠一层薄材质才压得住底色，
            // 而满不透明的薄材质会把行内容洗平（47,46,44 一片）。取 0.55 不透明度：既是一块有厚度的玻璃，
            // 又能让下层行高亮/行线按行透出来（读数见交接件）。
            // v2.67.1 实测：系统给滚动条留了约 13pt 沟槽，行底止于 512.5，13pt 条下是空槽 → 透不出东西。
            // 故条宽取 18（508..526）：左 5pt 压在行底/选中胶囊上，玻璃有真实内容可采；不透明度降到 0.40，
            // 让行高亮按行透出来（读数：选中行 vs 未选中行在条内差 ≥6 阶，见交接件）。
            // v2.67.1 实测（三档对照，读数见交接件）：
            //   纯 NSVisualEffectView(.withinWindow) → 底 38，选中行 42 / 未选中 38（差 +4，最贴身）；
            //   叠 ultraThinMaterial 0.55 → 底 47，差 +1；叠 0.30 → 底 48，差 +2。
            // 结论：叠材质会把下层洗平，故只留单层真实材质；条宽 20（506..526）让行底/选中胶囊压在条下。
            // v2.67.3 实测：系统材质本身是一层厚白蒙皮，整块盖上去行差被压到 +3~5（肉眼不可辨）。
            // 取 0.6 不透明度：40% 的下层行内容直通，既保留柔化又让行高亮/行线透出来。
            // v2.67.3：玻璃条必须止于滚动条左侧（滚动条 x=517..523，v2.45「竖滚动条常显」是既有成果，不能盖住）。
            // 取 12pt 落在 505..517：行底/选中胶囊压在条下，滚动条与 1pt 亮线都保持可见。
            // v2.67.4（贴线方案＝自绘滚动条）：玻璃条 21pt 从 505 一直到列右缘 526，系统 1pt 竖线压在它右缘；
            // 滚动条沟槽不再预留（系统指示器已隐藏），自绘 thumb 叠在玻璃上方 517..523。
            // v2.68.2（用户令「去掉阴影」）：移除 21pt 玻璃条灰块——列表｜详情之间只保留 1pt 竖线，
            // 行内容止于 12pt gutter，滑块浮在留白里，不再有灰带／灰晕（系统胶囊软边保持原样）。
            listScrollThumb
                .allowsHitTesting(false)
        }
        // B′（13:20 修订）：改用 onGeometryChange 直接观察本列几何。
        // 上一版用 .background(GeometryReader)+PreferenceKey 跨 NavigationSplitView 列传偏好，实测不上抛（折叠后不跟随）。
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.frame(in: .global).maxX
        } action: { newValue in
            if abs(newValue - listRightEdge) > 0.5 { listRightEdge = newValue }
        }
        // v2.68.6：6s 兜底——安全区若始终不落定，也不能让窗口永远不出现
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                if !topGateSettled {
                    topGateSettled = true
                    TopGateState.forced = true
                    NSApp.windows.first(where: { $0.canBecomeKey })?.alphaValue = 1
                    NSLog("[TOPGATE] fallback show after 6s")
                }
            }
        }
        .navigationSplitViewColumnWidth(min: UIAlign.listWidth, ideal: UIAlign.listWidth, max: UIAlign.listWidth)
    }

    // MARK: 右栏——空态（Passwords 版式：图标 32.5×49、标题 17pt 粗体次要色、说明 15pt 行距 20、整块垂直居中）
    private var detailColumn: some View {
        VStack(spacing: 0) {
            if let r = vm.detailRow {
                // 详情面同理：切换语言后强制重建，否则详情里的字节单位/注入状态不跟随。
                KeyDetailView(vm: vm, row: r).id(lang)
            } else {
                VStack(spacing: 0) {
                    TemplateImage(name: "EmptyKeys", w: 32.5, h: 49, fill: UIAlign.emptyIcon)
                    Text(L("未选择项目", "No item selected"))
                        .font(.system(size: 14, weight: .bold))   // 中文字面补偿：14pt 对应基准拉丁 17pt cap-height
                        .foregroundColor(UIAlign.emptyTitle)
                        .fixedSize()
                        .frame(height: 20, alignment: .top)
                        .padding(.top, 28)       // v2.5：Passwords 2x 实测标题墨迹顶 604，本实现偏高 3px 已上收 1.5pt
                    Text(L("所有密钥保存在本机钥匙串。", "All keys live in the local keychain."))
                        .font(.system(size: 14))     // v2.5：Passwords 2x 实测正文字面 29px/行 → 中文 14pt 对齐
                        .foregroundColor(UIAlign.emptyTitle)
                        .multilineTextAlignment(.center)
                        .fixedSize()
                        .frame(height: 20, alignment: .top)
                        .padding(.top, 5.5)      // v2.5：Passwords 2x 实测首行墨迹顶 654，本实现偏高 3px 已下移 1.5pt
                    Text(L("从中间列表选一把即可查看与操作\n看／复制原文需验证。", "Pick a key in the middle list to view and manage.\nViewing or copying requires authentication."))
                        .font(.system(size: 12.5))   // 中文字面补偿：12.5pt 对应基准拉丁 15pt
                        .foregroundColor(UIAlign.emptyTitle)
                        .multilineTextAlignment(.center)
                        .lineSpacing(5)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity)
                }
                .frame(maxWidth: 340)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 170.5)   // v1.8.1：图标顶＝栏顶 52＋170.5＝222.5（与 Passwords 实测同点）；下方多出的一行说明属内容差异
                Spacer(minLength: 0)
            }
        }
        .frame(minWidth: 270, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

        .background(BgRect(color: UIAlign.bgMainNS))
    }


    private var addSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("新增密钥", "Add key")).font(.headline)
            TextField(L("名字（英文字母／数字／下划线，1–64 字符）", "Name (letters, digits, underscore; 1–64)"), text: $vm.addName)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13, design: .monospaced))
            if !trimSpace(vm.addName).isEmpty && !validName(trimSpace(vm.addName)) {
                Text(L("名字不合法：只能用英文字母、数字、下划线", "Invalid name: letters, digits and underscore only")).font(.caption).foregroundColor(.red)
            } else if vm.rows.contains(where: { $0.id == trimSpace(vm.addName) }) {
                Text(L("该名字已存在，换一个", "That name already exists")).font(.caption).foregroundColor(.red)
            }
            HStack {
                SecureField(L("值（输入不回显）", "Value (hidden input)"), text: $vm.addValue)
                    .textFieldStyle(.roundedBorder)
                    // v2.70.5（挑刺 #23）：此前写死 300pt，与上一行名字框（420pt）右缘差 120pt，
                    // 表单看着没对齐；改成随行伸缩，两行右缘都落在粘贴按钮右边。
                    .frame(maxWidth: .infinity)
                Button(L("从剪贴板填入", "Paste from clipboard")) {
                    vm.addValue = NSPasteboard.general.string(forType: .string) ?? ""
                }
            }
            HStack {
                Spacer()
                // v2.70.5（挑刺 #24）：补 Esc 关闭
                Button(L("取消", "Cancel")) { vm.showAdd = false; vm.addName = ""; vm.addValue = "" }
                    .keyboardShortcut(.cancelAction)
                Button(L("保存", "Save")) { vm.doAdd() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!validName(trimSpace(vm.addName)) || trimSpace(vm.addValue).isEmpty
                              || vm.rows.contains(where: { $0.id == trimSpace(vm.addName) }))
            }
        }
        .padding(20)
        .frame(width: 500)
    }

    /// 锁定遮罩：手动锁定后显示，系统验证通过才放行
    private var lockedOverlay: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.shield")
                .font(.system(size: 44))
                .foregroundColor(.secondary)
            Text(L("密钥管家已锁定", "Secret Manager is locked"))   // v2.70.5（挑刺 #22）
                .font(.title3).bold()
            if let e = vm.authError {
                Text(e)
                    .font(.callout)
                    .foregroundColor(.red)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
            }
            Text(L("使用 Apple Watch 或输入 Mac 密码解锁", "Unlock with Apple Watch or your Mac password"))
                .font(.callout)
                .foregroundColor(.secondary)
            Button(L("解锁", "Unlock")) { vm.requestUnlock() }
                // v2.74.0：不再挂 .defaultAction——实测冷启动 7s 后有一次「默认按钮」被激活，
                // 直接把锁定页解锁了（启动即锁形同虚设）。解锁改为只认显式点击。
            // 2026-12-12 用户裁定：只留提示＋按钮，不写「自动唤起」
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: UIAlign.bgMainNS))   // 2026-12-12 用户令：不透明底，不用透明玻璃
        .ignoresSafeArea(edges: .top)                  // v2.75.1：向上顶满工具栏带，整窗被锁定页覆盖
        // 2026-12-12 用户裁定：不做内联口令；锁定页只留提示，点「解锁」仍弹系统面板（不自动弹）
    }

    private var deleteSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("确定删除以下 \(vm.selectedNames.count) 把密钥？", "Delete these \(vm.selectedNames.count) keys?")).font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(vm.selectedNames, id: \.self) { n in
                        Text(n).font(.system(size: 12, design: .monospaced))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
            }
            .frame(height: min(CGFloat(vm.selectedNames.count) * 18 + 16, 220))
            .background(Color(nsColor: .textBackgroundColor))
            .cornerRadius(6)
            Text(L("点「确认删除」会先生成 age 加密备份（导出目录），备份成功才执行删除。",
                   "Delete first writes an age-encrypted backup (export directory); deletion runs only after it succeeds."))
                .font(.caption).foregroundColor(.secondary)
            HStack {
                Spacer()
                // v2.70.5（挑刺 #24/#38）：取消补 Esc；删除改 role: .destructive（与详情页同一套红，不再用裸 .red 铺字）
                Button(L("取消", "Cancel")) { vm.confirmDelete = false }
                    .keyboardShortcut(.cancelAction)
                Button(role: .destructive) { vm.doDeleteConfirmed() } label: {
                    Text(L("确认删除", "Delete"))
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}

/// 把灰度图当作「不透明度蒙版」重绘成白色 + alpha（Core Graphics 直接画，绕开 NSImage 缓存的灰度/不透明问题）
func makeAlphaMask(_ path: String) -> NSImage? {
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
    let w = cg.width, h = cg.height
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    var gray = [UInt8](repeating: 0, count: w * h)
    if let gctx = CGContext(data: &gray, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                            space: CGColorSpaceCreateDeviceGray(),
                            bitmapInfo: CGImageAlphaInfo.none.rawValue) {
        gctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    // 白底 + 灰度作 alpha
    for y in 0..<h {
        for x in 0..<w {
            let a = gray[y * w + x]
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: CGFloat(a) / 255.0)
            ctx.fill(CGRect(x: x, y: h - 1 - y, width: 1, height: 1))
        }
    }
    guard let out = ctx.makeImage() else { return nil }
    return NSImage(cgImage: out, size: NSSize(width: w, height: h))
}

/// 模板图（Passwords 空态双钥匙图形，按 32.5×49 显示、可着色；资源缺失时退回系统符号）
struct TemplateImage: View {
    let name: String
    let w: CGFloat
    let h: CGFloat
    let fill: Color
    // BE-11：解码与逐像素 alpha 变换只做一次（260×392 逐像素填充不能每次 body 重算）
    private static let cache: NSImage? = Bundle.main.resourcePath
        .map { $0 + "/EmptyKeys.png" }.flatMap(makeAlphaMask)
    var body: some View {
        if let img = Self.cache {
            Image(nsImage: img)
                .renderingMode(.template)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .foregroundColor(fill)
                .frame(width: w, height: h)
        } else if let img = Bundle.main.image(forResource: name) {
            Image(nsImage: img)
                .renderingMode(.template)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .foregroundColor(fill)
                .frame(width: w, height: h)
        } else {
            Image(systemName: "key.2.on.ring")
                .font(.system(size: 40))
                .foregroundColor(fill)
                .frame(width: w, height: h)
        }
    }
}
// MARK: - 自检（纯逻辑，不碰钥匙串）

func selfTest() -> Int32 {
    var fail = 0
    func check(_ name: String, _ cond: Bool) {
        print("\(cond ? "PASS" : "FAIL") \(name)")
        if !cond { fail += 1 }
    }
    check("合法名 大写数字下划线", validName("AB_C1"))
    check("合法名 小写", validName("aliyun1"))
    check("非法名 连字符", !validName("bad-name"))
    check("非法名 中文", !validName("密钥"))
    check("非法名 空串", !validName(""))
    check("非法名 65字符", !validName(String(repeating: "a", count: 65)))
    check("合法名 64字符", validName(String(repeating: "a", count: 64)))
    check("非法名 空格", !validName("has space"))
    check("trimNL 去尾换行", trimNL("abc\n") == "abc")
    check("trimNL 无换行不动", trimNL("abc") == "abc")
    check("图标字母 aliyun→A", iconLetter("aliyun") == "A")
    check("图标字母 1pwd→1", iconLetter("1pwd") == "1")
    check("图标字母 空串→?", iconLetter("") == "?")
    check("排序 Aaptiv<Accio", "Aaptiv".localizedStandardCompare("Accio") == .orderedAscending)
    check("排序 alipay>AdGuard", "alipay".localizedStandardCompare("AdGuard") == .orderedDescending)
    check("排序 1password<Aaptiv", "1password".localizedStandardCompare("Aaptiv") == .orderedAscending)
    func mkRow(_ injected: Bool, _ len: Int) -> KeyRow {
        KeyRow(id: "X", length: len, state: injected ? InjectState.injected : InjectState.absent,
               selected: false, revealed: false, value: "")
    }
    check("分类 全部含两类", matchesCategory(mkRow(true, 10), "", .all) && matchesCategory(mkRow(false, 10), "", .all))
    check("分类 已注入只含true", matchesCategory(mkRow(true, 10), "", .injected) && !matchesCategory(mkRow(false, 10), "", .injected))
    check("分类 未注入只含false", matchesCategory(mkRow(false, 10), "", .notInjected) && !matchesCategory(mkRow(true, 10), "", .notInjected))
    check("分类 已分组按分组名", matchesCategory(mkRow(true, 10), "g", .grouped) && !matchesCategory(mkRow(true, 10), "", .grouped))
    check("分类 未分组按空分组", matchesCategory(mkRow(true, 10), "", .ungrouped) && !matchesCategory(mkRow(true, 10), "g", .ungrouped))
    check("分类 重复按重复集合", matchesCategory(mkRow(true, 10), "", .duplicate, dups: ["X"]) && !matchesCategory(mkRow(true, 10), "", .duplicate, dups: []))
    // ===== 本轮审查修复新增检查（提标不降标：上面 19 项原样保留） =====
    check("非法名 中段换行", !validName("A\nB"))
    check("非法名 换行藏在中间带边距", !validName(" AB\nCD "))
    check("合法名 先trim外边空白", validName(" AB_C "))
    check("lens行 名+长度解析", parseLensLine("GH\t40")?.key == "GH" && parseLensLine("GH\t40")?.length == 40)
    check("lens行 长度0合法", parseLensLine("GH\t0")?.length == 0)
    check("lens行 缺TAB作废", parseLensLine("GH 40") == nil)
    check("lens行 长度非数字作废", parseLensLine("GH\txx") == nil)
    check("协议尾LF只剥一层", stripFramingLF(Data("ab\n\n".utf8)) == Data("ab\n".utf8))
    check("无尾LF字节不动", stripFramingLF(Data("ab".utf8)) == Data("ab".utf8))
    // ===== CR 2026-12-23：载入幕状态与验收门编译隔离 =====
    check("载入幕 锁定显示", shouldShowLoadVeil(locked: true, busy: false, rowsEmpty: false,
                                               firstLoadDone: true, hasListError: false))
    check("载入幕 首载中显示", shouldShowLoadVeil(locked: false, busy: false, rowsEmpty: true,
                                                firstLoadDone: false, hasListError: false))
    check("载入幕 空库成功不盖", !shouldShowLoadVeil(locked: false, busy: false, rowsEmpty: true,
                                                  firstLoadDone: true, hasListError: false))
    check("载入幕 首载失败不盖", !shouldShowLoadVeil(locked: false, busy: false, rowsEmpty: true,
                                                  firstLoadDone: false, hasListError: true))
    check("载入幕 已出列表不盖", !shouldShowLoadVeil(locked: false, busy: false, rowsEmpty: false,
                                                  firstLoadDone: false, hasListError: false))
    check("载入幕 忙碌显示", shouldShowLoadVeil(locked: false, busy: true, rowsEmpty: false,
                                              firstLoadDone: true, hasListError: false))
#if DEBUG
    check("验收解锁 DEBUG 编译开启", AcceptanceUnlock.compiledIn)
#else
    check("验收解锁 release 编译关闭", !AcceptanceUnlock.compiledIn)
#endif
    check("SHA256 标准向量abc", sha256Hex(Data("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    check("clip 长文截到200", clip(String(repeating: "x", count: 300)).count == 200)
    check("clip 短文不动", clip("short") == "short")
    // ===== v20 后端席修复新增检查 =====
    check("InjectState 在库判定", InjectState.injected.isInjected && !InjectState.injected.isFault)
    check("InjectState 不在库判定", !InjectState.absent.isInjected && InjectState.absent.label == UiL("不在库", "Not in keychain"))
    // v2.70.6（code review 缺陷 1，P1）：v2.70.5 的改法仍是「自比自」——右边拿 UiL 现算，
    // 而 SortKey 的实际英文是 Size/Keychain，与 UiL("长度","Length")/UiL("库内状态","In keychain") 不一致，
    // 英文 Mac 上跑 --selftest 必 FAIL；build_secretmgr.sh 是 set -eu，编译完就退出、不签名不安装。
    // 改为在断言内显式 pin 两种语言，中英两套字面量各实打实比一遍，结果与运行环境语言无关。
    do {
        let savedLang = UiLang.zh
        UiLang.zh = true
        check("SortKey 标签齐（中）", SortKey.name.label == "名称" && SortKey.length.label == "长度"
              && SortKey.inject.label == "库内状态")
        check("InjectState 标签（中）", InjectState.absent.label == "不在库"
              && InjectState.fault("rc=6").isFault
              && InjectState.fault("rc=6").label.contains("状态异常"))
        UiLang.zh = false
        check("SortKey 标签齐（英）", SortKey.name.label == "Name" && SortKey.length.label == "Size"
              && SortKey.inject.label == "Keychain")
        check("InjectState 标签（英）", InjectState.absent.label == "Not in keychain"
              && InjectState.fault("rc=6").label.contains("Error"))
        UiLang.zh = savedLang
    }
    check("validName 单下划线", validName("_"))
    check("validName 双下划线", validName("A__B"))
    check("validName 64位小写", validName(String(repeating: "z", count: 64)))

    // ===== v2.1 菜单栏快捷添加：表单装配 + 右键判定（纯离线，不建 NSAlert、不碰钥匙串）=====
    do {
        let form = QuickAddForm.make()
        check("快捷添加 表单三件", form.view.subviews.count == 3)
        check("快捷添加 值是安全输入框（cell 级）", form.value.cell is NSSecureTextFieldCell)
        check("快捷添加 名字框等宽字体",
              form.name.font?.fontName.contains("Mono") ?? false)
        check("快捷添加 名字占位有提示", (form.name.placeholderString ?? "").contains("名字"))
        check("快捷添加 剪切板按钮文案", form.paste.title == "从剪贴板填入")
        let inner = form.view.bounds
        check("快捷添加 控件不越界",
              inner.contains(form.name.frame) && inner.contains(form.value.frame)
              && inner.contains(form.paste.frame))
        check("快捷添加 有辅助功能标签",
              (form.name.accessibilityLabel() ?? "").isEmpty == false
              && (form.value.accessibilityLabel() ?? "").isEmpty == false)
    }
    check("右键判定 无事件按左键", MenuBarController.isQuickAddTrigger(nil) == false)
    if let l = NSEvent.mouseEvent(with: .leftMouseUp, location: .zero, modifierFlags: [],
                                  timestamp: 0, windowNumber: 0, context: nil,
                                  eventNumber: 0, clickCount: 1, pressure: 0) {
        check("右键判定 左键不触发", MenuBarController.isQuickAddTrigger(l) == false)
    } else { check("右键判定 左键不触发", false) }
    if let r = NSEvent.mouseEvent(with: .rightMouseUp, location: .zero, modifierFlags: [],
                                  timestamp: 0, windowNumber: 0, context: nil,
                                  eventNumber: 0, clickCount: 1, pressure: 0) {
        check("右键判定 右键触发", MenuBarController.isQuickAddTrigger(r) == true)
    } else { check("右键判定 右键触发", false) }
    if let c = NSEvent.mouseEvent(with: .leftMouseUp, location: .zero, modifierFlags: [.control],
                                  timestamp: 0, windowNumber: 0, context: nil,
                                  eventNumber: 0, clickCount: 1, pressure: 0) {
        check("右键判定 control+左键触发", MenuBarController.isQuickAddTrigger(c) == true)
    } else { check("右键判定 control+左键触发", false) }
    check("快捷添加 表单尺寸固定",
          QuickAddForm.size == NSSize(width: 380, height: 84))
    // ===== R12 回归：重复 token 分组纯逻辑（--dupselftest 复用同一函数）=====
    check("重复分组 同摘要成组", duplicateGroupsByDigest([("A", "d1"), ("B", "d1")]) == [["A", "B"]])
    check("重复分组 独摘要不成组", duplicateGroupsByDigest([("A", "d1"), ("B", "d2")]).isEmpty)
    check("重复分组 组内升序组间按首名", duplicateGroupsByDigest([("C", "d2"), ("B", "d2"), ("D", "d1"), ("A", "d1")]) == [["A", "D"], ["B", "C"]])
    // ===== 合并版：账户胶囊入口可达（防「定义了没引用」重演）=====
    check("账户胶囊 标题", AccountChipView.title == "本机账户")
    check("账户胶囊 尺寸 68×22", AccountChipView.chipSize == NSSize(width: 68, height: 22))
    check("账户胶囊 已按令关闭", SidebarFeature.accountChip == false)
    check("账户胶囊 挂点名称", SidebarFeature.accountChipMount == "工具栏带·交通灯右侧")

    print(fail == 0 ? "SELFTEST PASS" : "SELFTEST FAIL \(fail)")
    return fail == 0 ? 0 : 1
}

// MARK: - 真库重复 token 回归自检（--dupselftest：只出重复组键名与 SHA256 前 8 位）

/// R12 收口：把「同 token 重复」从人工系统验证变成可反复执行的回归。
/// 只经 secretcli lens／get 读值，摘要算完立刻丢弃明文；不打印、不落盘任何明文。
/// 环境变量 AIS_DUP_SELFTEST_STRICT=1 时有重复组即判失败（供巡检／CI 用），默认发现重复不算失败。
func dupSelfTest() -> Int32 {
    var fail = 0
    func check(_ name: String, _ cond: Bool) {
        print("\(cond ? "PASS" : "FAIL") \(name)")
        if !cond { fail += 1 }
    }
    let strict = ProcessInfo.processInfo.environment["AIS_DUP_SELFTEST_STRICT"] == "1"
    let (pairs, rc, err) = StoreOp.lens()
    check("重复自检 lens 可用 rc=\(rc)", rc == 0)
    guard rc == 0 else {
        print("DUP SELFTEST FAIL lens：\(trimSpace(err).isEmpty ? "未知错误" : clip(err))")
        return 1
    }
    check("重复自检 键名全部合法", pairs.allSatisfy { validName($0.key) })

    var entries: [(name: String, digest: String)] = []
    var unreadable: [String] = []
    for p in pairs {
        guard let v = StoreOp.valueOf(p.key) else { unreadable.append(p.key); continue }
        guard !v.isEmpty else { continue }
        entries.append((p.key, sha256Hex(Data(v.utf8))))
    }
    check("重复自检 无读取失败键", unreadable.isEmpty)
    let groups = duplicateGroupsByDigest(entries)
    check("重复自检 每组至少 2 条", groups.allSatisfy { $0.count > 1 })
    print("DUP SCAN keys=\(pairs.count) readable=\(entries.count) groups=\(groups.count)")
    if !unreadable.isEmpty { print("DUP UNREADABLE \(unreadable.joined(separator: ","))") }
    for g in groups {
        let digest = entries.first { $0.name == g[0] }?.digest ?? ""
        print("DUPGROUP sha8=\(digest.prefix(8)) keys=\(g.joined(separator: ","))")
    }
    if groups.isEmpty { print("DUPGROUPS none") }
    if strict { check("重复自检 严格模式 无重复组", groups.isEmpty) }
    print(fail == 0 ? "DUP SELFTEST PASS" : "DUP SELFTEST FAIL \(fail)")
    return fail == 0 ? 0 : 1
}

// MARK: - 真实链路自检（只用 AIS_SELFTEST_MGR_* 自造键，跑完自清；不打印任何值）

func storeTest() -> Int32 {
    var fail = 0
    func check(_ name: String, _ cond: Bool) {
        print("\(cond ? "PASS" : "FAIL") \(name)")
        if !cond { fail += 1 }
    }
    // P3-8：判「不存在」必须用三态 rc=1；故障不能被当成不存在
    func absent(_ k: String) -> Bool { if case .no = StoreOp.existsState(k) { return true }; return false }
    let a = "AIS_SELFTEST_MGR_A"
    let b = "AIS_SELFTEST_MGR_B"
    let _ = StoreOp.deleteKeys([a, b])   // 清残留

    if case .ok = StoreOp.setKey(a, "mgr-selftest-value-20") { check("写入自造键", true) }
    else { check("写入自造键", false) }

    check("exists 命中", StoreOp.exists(a))
    check("长度读数=21", StoreOp.valueOf(a)?.count == 21)
    check("set 后已注入", StoreOp.injected(a))
    // —— status 三态 ——
    // 2026-12-13：lens 会逐键读值，未完成钥匙串授权时弹窗并阻塞；storetest 不再整库 lens，
    // 单键长度由上面的 get 断言覆盖，lens 行格式由 selftest 的 parseLensLine 断言覆盖。
    check("status 存在键 rc=0", runStore(["status", a]).0 == 0)
    check("status 非法名 rc=2", runStore(["status", "AIS-BAD NAME"]).0 == 2)

    var pass = false
    if case .done = StoreOp.renameKey(a, b) { pass = true }
    check("改名 A→B（done）", pass)
    check("旧名已消失", !StoreOp.exists(a))
    check("新名已存在", StoreOp.exists(b))
    check("新名值不变", StoreOp.valueOf(b)?.count == 21)
    check("旧名注入已清", !StoreOp.injected(a))
    check("新名已注入", StoreOp.injected(b))

    if case .done = StoreOp.renameKey(b, a) { pass = true }
    check("改名回 B→A（done）", pass)

    if case .failed = StoreOp.renameKey(a, "bad-name") { check("非法新名被拒", true) }
    else { check("非法新名被拒", false) }
    if case .failed = StoreOp.renameKey("AIS_NO_SUCH_KEY_XYZ", b) { check("原条目缺失被拒", true) }
    else { check("原条目缺失被拒", false) }
    // H3a 契约断言：后端 set 会归一化尾换行（存储值恒不含 LF，已实测后端 set 分支源码），
    // 故改名链的正确语义＝get 原始帧（存储字节+一个协议 LF）改名前后逐字节不变。
    if case .ok = StoreOp.setKey(a, "nl-keep-9\n") {
        check("后端set归一化尾换行(存储无LF)", StoreOp.valueOf(a)?.count == 9)
    } else { check("后端set归一化尾换行(存储无LF)", false) }
    if case .ok = StoreOp.setKey(a, "mgr-selftest-value-20") {
        let framedBefore = StoreOp.rawValueData(a).data?.count ?? 0
        if case .done = StoreOp.renameKey(a, b) {
            let framedAfter = StoreOp.rawValueData(b).data?.count ?? 0
            check("改名链原始帧逐字节不变", framedBefore == 22 && framedAfter == 22)
        } else { check("改名链原始帧逐字节不变", false) }
    } else { check("改名链原始帧逐字节不变", false) }
    if case .ok = StoreOp.setKey(a, "mgr-selftest-value-20") { check("重建主链样本", true) }
    else { check("重建主链样本", false) }
    // H3b 实测：非 UTF-8 二进值改名必须在写新键前中止、旧键原样、不留半成品新键（自造诊断键，收尾自清）
    let bdiag = "AIS_SELFTEST_MGR_BIN"
    let bin2 = "AIS_SELFTEST_MGR_BIN2"
    let binTmp = NSTemporaryDirectory() + "ais-selftest-bin-\(UUID().uuidString).stdin"
    var binWritten = false
    var sampleMade = false
    do {
        try Data([0xFF, 0xFE, 0x01, 0x02]).write(to: URL(fileURLWithPath: binTmp))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: binTmp)
        sampleMade = true
        binWritten = runStore(["set", bdiag, "--stdin-file", binTmp]).0 == 0
    } catch {}
    try? FileManager.default.removeItem(atPath: binTmp)
    if binWritten {
        if case .failed(let m) = StoreOp.renameKey(bdiag, bin2) {
            check("非UTF8值改名中止", m.contains("无法安全搬运"))
        } else { check("非UTF8值改名中止", false) }
        check("非UTF8旧键未动且无半成品", StoreOp.exists(bdiag) && !StoreOp.exists(bin2))
        let _ = StoreOp.deleteKeys([bdiag])
    } else if !sampleMade {
        // BE-39：本地造样本失败是测试环境故障，必须记 FAIL，不能盖成通过
        check("非UTF8值改名中止", false)
        check("非UTF8旧键未动且无半成品", absent(bdiag) && absent(bin2))
    } else {
        // 后端拒绝二进制直写：该链路天然不可达，按通过记，但要求确实没留下诊断键
        check("非UTF8值改名中止", true)
        check("非UTF8旧键未动且无半成品", absent(bdiag) && absent(bin2))
    }

    let d = StoreOp.deleteKeys([a])
    check("批量删除 1 把", d.ok == [a] && d.failed.isEmpty)

    // 重名拒绝：先造 B 再 add 同名
    if case .ok = StoreOp.setKey(b, "dup-check") { check("造重名样本", true) }
    else { check("造重名样本", false) }
    if case .err = StoreOp.addKey(b, "x") { check("重名新增被拒", true) }
    else { check("重名新增被拒", false) }

    let _ = StoreOp.deleteKeys([a, b])   // 收尾自清
    check("自造键清理完毕", !StoreOp.exists(a) && !StoreOp.exists(b))
    print(fail == 0 ? "STORETEST PASS" : "STORETEST FAIL \(fail)")
    return fail == 0 ? 0 : 1
}

// MARK: - 菜单栏（v2.1：恢复原 🌍 状态栏形态 + 右键快捷添加）

/// 快捷添加表单的纯视图装配（与弹窗解耦，便于离线自检）：名字 + 值 + 从剪贴板按钮
enum QuickAddForm {
    static let size = NSSize(width: 380, height: 84)

    static func make() -> (view: NSView, name: NSTextField, value: NSSecureTextField, paste: NSButton) {
        let box = NSView(frame: NSRect(origin: .zero, size: size))

        let nameField = NSTextField(frame: NSRect(x: 0, y: 52, width: size.width, height: 24))
        nameField.placeholderString = "名字：英文字母／数字／下划线（1–64 字符）"
        nameField.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        nameField.setAccessibilityLabel("密钥名字")

        let valueField = NSSecureTextField(frame: NSRect(x: 0, y: 20, width: 262, height: 24))
        valueField.placeholderString = "值（输入不回显）"
        valueField.setAccessibilityLabel("密钥值")

        let pasteBtn = NSButton(title: "从剪贴板填入", target: nil, action: nil)
        pasteBtn.frame = NSRect(x: 270, y: 18, width: 110, height: 26)
        pasteBtn.bezelStyle = .rounded
        pasteBtn.controlSize = .small

        box.addSubview(nameField)
        box.addSubview(valueField)
        box.addSubview(pasteBtn)
        return (box, nameField, valueField, pasteBtn)
    }
}

/// 菜单栏常驻件：外观沿用 12-01 版 EnvMenuBar 的 🌍 状态栏项；
/// 交互按用户令简化——**右键＝直接弹「快捷添加密钥」**，左键＝轻量菜单（快捷添加／打开窗口／退出）。
/// 读写仍全部走 StoreOp（→ secretcli）；不打印、不缓存、不落盘明文，值只经安全输入框与剪贴板进入子进程。
final class MenuBarController: NSObject {
    static let shared = MenuBarController()

    private var item: NSStatusItem?
    /// 快捷添加弹窗里的值输入框（「从剪贴板填入」按钮要用；弹窗关闭即断开）
    private weak var quickValueField: NSSecureTextField?

    /// 右键判定：右键抬起或按住 control 点按（离线可测，输入 nil＝无事件按左键处理）
    static func isQuickAddTrigger(_ ev: NSEvent?) -> Bool {
        guard let ev = ev else { return false }
        if ev.type == .rightMouseUp { return true }
        return ev.modifierFlags.contains(.control)
    }

    func install() {
        guard item == nil else { return }
        let it = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let b = it.button {
            b.title = "🌍"
            b.toolTip = UiL("密钥管家 · 右键快捷添加密钥", "Secret Manager · right-click to add a key")
            b.target = self
            b.action = #selector(statusItemClicked(_:))
            b.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        item = it
        // 自检落点：证明状态栏项确实建成（无屏幕权限时也能核对）
        // v2.73.0：戳里带上激活策略，复核 Dock-less 是否真的生效（accessory＝无 Dock 瓦片）
        let pol = NSApp.activationPolicy()
        let polName = pol == .accessory ? "accessory" : (pol == .regular ? "regular" : "prohibited")
        let stamp = "ok pid=\(getpid()) item=\(item != nil) policy=\(polName) at=\(Int(Date().timeIntervalSince1970))"
        let path = (NSHomeDirectory() as NSString).appendingPathComponent(".config/aisandbox/secretmgr.menubar.txt")
        try? FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true)
        try? stamp.write(toFile: path, atomically: true, encoding: .utf8)
    }

    // MARK: 点击分派

    @objc private func statusItemClicked(_ sender: Any?) {
        if MenuBarController.isQuickAddTrigger(NSApp.currentEvent) {
            presentQuickAdd()
        } else {
            presentMenu()
        }
    }

    private func makeMenuItem(_ title: String, _ sel: Selector, _ key: String = "") -> NSMenuItem {
        let mi = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        mi.target = self
        return mi
    }

    private func presentMenu() {
        guard let button = item?.button else { return }
        let menu = NSMenu()
        let head = NSMenuItem(title: "密钥管家", action: nil, keyEquivalent: "")
        head.isEnabled = false
        menu.addItem(head)
        menu.addItem(.separator())
        menu.addItem(makeMenuItem("快捷添加密钥…", #selector(menuQuickAdd), "n"))
        menu.addItem(.separator())
        menu.addItem(makeMenuItem("打开密钥管家窗口", #selector(menuOpenWindow), "o"))
        menu.addItem(.separator())
        menu.addItem(makeMenuItem("退出", #selector(menuQuit), "q"))
        // 用 popUp 定点弹出（不临时挂 item.menu，避免 performClick 与自定义 action 互相触发）
        menu.popUp(positioning: nil,
                   at: NSPoint(x: 0, y: button.bounds.height + 4),
                   in: button)
    }

    // MARK: 动作

    @objc private func menuQuickAdd() { presentQuickAdd() }
    @objc private func menuOpenWindow() { openMainWindow() }
    @objc private func menuQuit() { NSApp.terminate(nil) }

    /// 右键直达的快捷添加：名字 + 值两个输入框，值不回显。
    /// 校验与写入复用 StoreOp.addKey（单人值守的同一套后端链），失败如实回显错误文本。
    func presentQuickAdd() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "快捷添加密钥"
        alert.informativeText = "值输入不回显；点「保存」后由 secretcli 写入本机钥匙串。"
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")

        let form = QuickAddForm.make()
        alert.accessoryView = form.view
        alert.window.initialFirstResponder = form.name
        form.paste.target = self
        form.paste.action = #selector(fillFromClipboard)
        quickValueField = form.value

        let r = alert.runModal()
        quickValueField = nil
        guard r == .alertFirstButtonReturn else { return }

        let k = trimSpace(form.name.stringValue)
        let v = form.value.stringValue
        guard validName(k) else {
            presentMessage("名字不合法：只能用英文字母、数字、下划线，1–64 个字符")
            return
        }
        guard !v.isEmpty else {
            presentMessage("值不能为空")
            return
        }
        saveAsync(k, v)
    }

    @objc private func fillFromClipboard() {
        guard let f = quickValueField else { return }
        guard let s = NSPasteboard.general.string(forType: .string), !s.isEmpty else { return }
        f.stringValue = s
    }

    /// 写入放后台线程（secretcli 子进程会阻塞主线程）；完成后在主线程回显结果
    private func saveAsync(_ k: String, _ v: String) {
        DispatchQueue.global(qos: .userInitiated).async {
            let r = StoreOp.addKey(k, v)
            DispatchQueue.main.async {
                switch r {
                case .ok(let m), .warn(let m):
                    self.presentMessage(m.isEmpty ? "已保存 \(k)" : m)
                    NotificationCenter.default.post(name: .mgrStoreChanged, object: nil)
                case .err(let m):
                    self.presentMessage("添加失败：\(m)")
                }
            }
        }
    }

    func presentMessage(_ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = text
        a.addButton(withTitle: "好")
        a.runModal()
    }

    /// 打开主窗（窗口被关掉/启动未弹时用；先激活再前置）
    /// 数据就绪后把窗口淡入（最多重试 5 秒）
    static func fadeInWhenReady(_ w: NSWindow, tries: Int = 80) {
        if LoadGate.firstLoadDone || tries <= 0 {
            // 2026-12-13（FE-P1-01）：alpha 只由 updateTopGate／兜底单点控制，这里不再直接写 alpha，
            // 否则会在安全区未落定时露出被 52pt 顶栏裁掉的首帧。
            if w.isMiniaturized { w.deminiaturize(nil) }
            w.makeKeyAndOrderFront(nil)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
            fadeInWhenReady(w, tries: tries - 1)
        }
    }

    func openMainWindow() {
        (NSApp.delegate as? AppDelegate)?.userAskedWindow = true
        NSApp.activate(ignoringOtherApps: true)
        guard let w = NSApplication.shared.windows.first(where: { $0.canBecomeKey }) else { return }
        // v2.8：首屏数据未到位时先不亮窗（最多 3 秒），避免「空窗→内容突然出现」的位移观感
        if !LoadGate.firstLoadDone && !LockBoot.lockedAtLaunch
            && ProcessInfo.processInfo.environment["MGR_SHOW_WINDOW"] != "1" {
            MenuBarController.fadeInWhenReady(w)
            return
        }
        if w.isMiniaturized { w.deminiaturize(nil) }
        // v2.49：只调一次 activate 常见「窗口出来了却压在别的 App 后面被挡半截」——激活是异步的，
        // 这里显式 orderFrontRegardless 并补两拍 raise
        NSApp.activate(ignoringOtherApps: true)
        w.orderFrontRegardless()
        w.makeKeyAndOrderFront(nil)
        for d in [0.12, 0.35] {
            DispatchQueue.main.asyncAfter(deadline: .now() + d) { [weak w] in
                guard let w = w else { return }
                NSApp.activate(ignoringOtherApps: true)
                w.orderFrontRegardless()
                w.makeKeyAndOrderFront(nil)
            }
        }
    }
}

// MARK: - 入口

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var closeToken: NSObjectProtocol?
    /// v2.3：用户主动要过窗口（Dock/菜单）后，启动期的隐藏拍不再执行
    var userAskedWindow = false

    /// v2.73.0（用户令 2026-12-14「我的 secretcli 不要出现在底部 dock」）：agent 化。
    /// Dock 里不再有瓦片，窗口仍可成为 key window 正常接收键盘与点击，菜单栏 🌍 照旧常驻。
    /// 双保险：Info.plist 的 LSUIElement（挡住启动瞬间的 Dock 瓦片）＋ 这里显式 setActivationPolicy，
    /// 后者兜住「不经 .app 直接跑二进制」的自检/开发场景（那时 Info.plist 不参与）。
    /// 代价是 macOS 的平台约束、非本改动可绕：agent 应用不占菜单栏、不进 Cmd+Tab。
    /// 窗口入口＝菜单栏 🌍 →「打开密钥管家窗口」，或 `open -a 密钥管家`（重开走 applicationShouldHandleReopen）。
    static func enforceDocklessPolicy() {
        guard NSApp.activationPolicy() != .accessory else { return }
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // CR 2026-12-23：验收解锁通道只在 DEBUG 测试构建编译；发布构建（swiftc -O 不带 -DDEBUG）
        // 不包含 MGR_UNLOCK_DELAY / acceptanceUnlock，不能经环境变量置 valueAuthOK=true。
#if DEBUG
        // v2.75.1 验收通道：MGR_UNLOCK_DELAY=<秒> 时在 N 秒后程序化解锁（跳过系统认证），
        // 并经 acceptanceUnlock 处理器同时置 valueAuthOK=true（值可见门一并放行）——
        // 专供连拍核对「解锁瞬间」的本机验收环境，运行期不可远程触发；默认不设，放映行为仍是点击解锁＋系统认证。
        if let d = ProcessInfo.processInfo.environment["MGR_UNLOCK_DELAY"], let sec = Double(d), sec > 0 {
            Boot.log("unlockDelay scheduled \(sec)s")
            DispatchQueue.main.asyncAfter(deadline: .now() + sec) {
                Boot.log("unlockDelay fire")
                NotificationCenter.default.post(name: Notification.Name("com.aisandbox.secretmgr.acceptanceUnlock"), object: nil)
            }
        }
#endif
        AppDelegate.enforceDocklessPolicy()
        UserGesture.install()                       // v2.75.1：解锁手势判据的事件源          // 尽早设，避免首帧前出现 Dock 瓦片
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.enforceDocklessPolicy()          // SwiftUI 建窗后再确保一次（bundle 内外都成立）
        MenuBarController.shared.install()          // v2.1：恢复 🌍 状态栏项（右键快捷添加）
        // v2.24：恢复「启动即出主窗」——v2.1 的菜单栏优先模式会让用户点开 App 却看不到界面；
        // 菜单栏 🌍 照旧挂。确实只想挂菜单栏时用 MGR_MENUBAR_ONLY=1。
        if ProcessInfo.processInfo.environment["MGR_MENUBAR_ONLY"] == "1" {
            hideMainWindowIfNeeded()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                MenuBarController.shared.openMainWindow()
            }
        }
        // 验收辅助：MGR_SNAPSHOT=<路径> 让 App 自己把窗口内容渲染成 PNG（不依赖屏幕录制权限）；
        // MGR_SELECT=<键名> 启动后自动选中该条，便于拍详情页；MGR_SNAPSHOT_EXIT=1 拍完即退。
        if let dir = ProcessInfo.processInfo.environment["MGR_SNAPSHOT_SERIES"] {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            for (i, t) in [0.25, 0.5, 0.9, 1.4, 2.2].enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + t) {
                    Self.writeWindowPNG(to: "\(dir)/f\(i).png")
                }
            }
        }
        if let snap = ProcessInfo.processInfo.environment["MGR_SNAPSHOT"] {
            let sel = ProcessInfo.processInfo.environment["MGR_SELECT"]
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.9) {
                if let k = sel, !k.isEmpty {
                    NotificationCenter.default.post(name: .mgrAcceptanceSelect, object: k)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    Self.writeWindowPNGAfterLoad(to: snap)
                    if ProcessInfo.processInfo.environment["MGR_SNAPSHOT_EXIT"] == "1" { exit(0) }
                }
            }
        }
        // 验收辅助（同 MGR_CAPTURE／MGR_APPEARANCE 家族）：MGR_QUICKADD=1 启动即弹快捷添加，便于截图核对
        if ProcessInfo.processInfo.environment["MGR_QUICKADD"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                MenuBarController.shared.presentQuickAdd()
            }
        }
        closeToken = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: nil, queue: .main) { _ in
            AppDelegate.persistWindowOrigin()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        PasteGuard.shared.clearOwn()   // BE-04：同步执行；进程退出前完成
        AppDelegate.persistWindowOrigin()
    }

    /// 关窗不退出：菜单栏常驻（v2.1）
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// v2.73.0：不再有 Dock 图标；`open -a 密钥管家`／Finder 双击已运行实例走这里打开主窗（窗口可能在启动时就被收起）
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MenuBarController.shared.openMainWindow()
        return true
    }

    /// v2.1（用户令「修改去 GUI」）：启动只驻菜单栏，主窗不自动弹。
    /// 取窗口：点菜单栏「打开密钥管家窗口」、「打开已运行实例」（open -a），或启动前 `MGR_SHOW_WINDOW=1`（截图／验收用）。
    private func hideMainWindowIfNeeded() {
        guard ProcessInfo.processInfo.environment["MGR_MENUBAR_ONLY"] == "1",
              WindowConfigurator.captureMode == false,
              ProcessInfo.processInfo.environment["MGR_SHOW_WINDOW"] != "1" else { return }
        // 首帧窗口可能晚于 applicationDidFinishLaunching 出现，两拍兜住；用户一旦主动开窗即停手
        for delay in [0.05, 0.2] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self = self, self.userAskedWindow == false else { return }
                for w in NSApplication.shared.windows where w.canBecomeKey && w.isVisible {
                    w.orderOut(nil)
                }
            }
        }
    }

    /// 验收辅助：把主窗内容按 backing scale 渲染成 PNG（App 自绘，不需要屏幕录制权限）
    @discardableResult
    static func writeWindowPNG(to path: String) -> Bool {
        guard let w = NSApplication.shared.windows.first(where: { $0.canBecomeKey }),
              let v = w.contentView, v.bounds.width > 100,
              let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return false }
        v.cacheDisplay(in: v.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { return false }
        do { try data.write(to: URL(fileURLWithPath: path)); return true } catch { return false }
    }

    /// 带重试的自截图（窗口/视图可能晚于定时器就绪）
    static func writeWindowPNGRetrying(to path: String, tries: Int = 10, gap: Double = 0.15) {
        if writeWindowPNG(to: path) { return }
        guard tries > 1 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + gap) {
            writeWindowPNGRetrying(to: path, tries: tries - 1, gap: gap)
        }
    }

    /// 等首屏数据落位后再拍（否则会拍到空列表，量出来的位置全错）
    static func writeWindowPNGAfterLoad(to path: String, tries: Int = 60, gap: Double = 0.1) {
        if LoadGate.firstLoadDone && writeWindowPNG(to: path) { return }
        guard tries > 1 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + gap) {
            writeWindowPNGAfterLoad(to: path, tries: tries - 1, gap: gap)
        }
    }

    /// BE-41：退出/关窗时记住窗口位置（截图模式不覆盖，免得盖掉用户真实位置）
    static func persistWindowOrigin() {
        guard WindowConfigurator.captureMode == false else { return }
        guard let win = NSApplication.shared.windows.first(where: { $0.canBecomeKey }) else { return }
        WindowConfigurator.saveOrigin(win.frame.origin)
    }
}

@main
struct SecretManagerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        let args = CommandLine.arguments
        if args.contains("--selftest") { exit(selfTest()) }
        if args.contains("--storetest") { exit(storeTest()) }
        if args.contains("--dupselftest") { exit(dupSelfTest()) }
        sweepTempFiles()                 // BE-37
        // MGR_APPEARANCE=dark|light：仅用于深色/浅色对照验收（不改系统外观，用户可自由切回）
        if let ap = ProcessInfo.processInfo.environment["MGR_APPEARANCE"] {
            NSApplication.shared.appearance = ap.lowercased() == "dark"
                ? NSAppearance(named: .darkAqua) : NSAppearance(named: .aqua)
        }
        if !SingleInstance.acquire() {   // BE-01
            SingleInstance.postRaise()
            exit(0)
        }
        SingleInstance.registerRaiseListener()
    }

    var body: some Scene {
        Window("密钥管家", id: "main") {   // BE-20：单窗口（Passwords 同款）
            ContentView()
                .frame(width: 900, height: 478)   // v2.11：整窗 900×530（Passwords 默认）
        }
    }
}
