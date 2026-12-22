// secretctl — 钥匙串读写 CLI（Security.framework，UTF-8 Data 直存）
// 2026-12-13 全审修复版（1.3.0）：基线＝r1prime 1.2.2，按《secretcli 全量审查总裁决》C 批逐条修复。
// 1.3.3（2026-12-13 P1-6）：pairs 逐条容错——单条读取失败（含 ACL 拒读 -128）只跳过并记账，其余照常输出，rc=11 报「部分跳过」。
// 目的：替代 /usr/bin/security 命令行，解决三件事：
//   1) 非 ASCII 值被 security -w 输出成十六进制；
//   2) 值出现在进程参数（ps 可见）；
//   3) 并发写 -U 竞争失败。
// 用法：secretctl [--service S] [--keychain P] [-q|--quiet] [--require-acl] <子命令>
//   list | get KEY | exists KEY | delete KEY | set KEY [--stdin-file P]
//   | pairs [--exclude-master]
//   | migrate-from-login [--dry-run] [--overwrite] [--names-only] [--expect N] [--verbose]
//   | --help | -h | --version
// 退出码：
//   0 成功 / 1 未找到 / 2 用法或变量名非法 / 3 值含 NUL / 4 输入文件不存在
//   5 值为空 / 6 钥匙串错误（含删除失败、ACL 建立失败且给了 --require-acl）/ 7 条目不存在或 migrate 失败
//   11 pairs 专用：部分条目被跳过（读取失败/空值/非 UTF-8/含 NUL/键名非法），其余条目已正常输出（P1-6）
//
// 2026-12-13 修复要点（对应裁决编号）：
//   C-12 --names-only 独立于 --dry-run 生效，只读键名、绝不读值/写库；
//   C-13 keysIn 列举故障不再伪装成空集；
//   C-14 duplicate 分支尊重 --overwrite；
//   C-23 set 拒绝 NUL（TAB/CR 允许，见文档）；
//   C-27 --stdin-file 缺值报用法，不再静默回落读 stdin；
//   C-29 dry-run 读值失败计入 readfail 并以 rc=7 结束；
//   C-31 锁文件 open/flock 失败即中止，锁文件权限收紧 600；
//   C-32 valueIn 保留 OSStatus，排障能区分「不存在」与「读取错误」；
//   C-33 重试耗尽输出最后一次真实 OSStatus；
//   C-34 pairs 跳过项向 stderr 汇总；
//   C-36 migrate 跳过非法键名并计数；
//   C-52 --expect 默认不校验（生产键数变化不再误拒）；
//   C-55 sha8 只在 --verbose 输出；
//   C-61 缺参统一报用法。
import Foundation
import Security
import CryptoKit

let STDERR = FileHandle.standardError
func errLine(_ s: String) { STDERR.write((s + "\n").data(using: .utf8)!) }
func die(_ s: String, _ code: Int32) -> Never { errLine(s); exit(code) }

/// pairs 线协议是否需要 b64 包装：含 LF/CR，或原文本身以 `b64:` 开头。
/// 后者也必须包装，否则消费方会把普通值的 `b64:` 前缀误解成编码标记（CR 2026-12-23）。
func pairNeedsB64(_ d: Data) -> Bool {
    d.contains(0x0A) || d.contains(0x0D) || d.starts(with: Data("b64:".utf8))
}

/// 纯逻辑自检（--selftest，不碰钥匙串）
func secretctlSelfTest() -> Int32 {
    var fail = 0
    func check(_ name: String, _ cond: Bool) {
        print("\(cond ? "PASS" : "FAIL") \(name)")
        if !cond { fail += 1 }
    }
    check("pairs 普通值不编码", !pairNeedsB64(Data("plain".utf8)))
    check("pairs LF 编码", pairNeedsB64(Data("a\nb".utf8)))
    check("pairs CR 编码", pairNeedsB64(Data("a\rb".utf8)))
    check("pairs 普通 b64: 前缀也编码", pairNeedsB64(Data("b64:SGVsbG8=".utf8)))
    check("pairs 仅 b64: 也编码", pairNeedsB64(Data("b64:".utf8)))
    check("pairs 空格后 b64: 不编码", !pairNeedsB64(Data(" b64:x".utf8)))
    print(fail == 0 ? "SECRETCTL SELFTEST PASS" : "SECRETCTL SELFTEST FAIL \(fail)")
    return fail == 0 ? 0 : 1
}

let USAGE = """
用法：secretctl [--service S] [--keychain P] [-q|--quiet] [--require-acl] <子命令>
  list                                  列出全部键名（不含值）
  get KEY                               输出值（协议：值后恰好追加 1 个 LF）
  exists KEY                            存在 rc=0；不存在 rc=1；故障 rc=6
  set KEY [--stdin-file P]              从 stdin 或 600 临时件写入（LF/CR 合法；NUL 拒收；协议剥 1 个尾 LF）
  delete KEY                            删除条目
  pairs [--exclude-master]              内部接口：KEY<TAB>VALUE；含 LF/CR 或值以 b64: 开头时发 KEY<TAB>b64:<base64>
                                        （跳过空值/非 UTF-8/含 NUL，汇总写 stderr；--exclude-master 另跳过 *_MASTER，跳过不计入 rc）
  migrate-from-login [--dry-run] [--overwrite] [--names-only] [--expect N] [--verbose]
                                        从登录钥匙串搬到 --keychain 指定库
  --require-acl                         建 ACL 失败即中止写入（rc=6），不静默降级为默认访问控制
  --help | -h                           本帮助
  --version                             版本
退出码：0 成功 / 1 未找到 / 2 用法或名非法 / 3 值含 NUL / 4 输入文件不存在
        5 值为空 / 6 钥匙串错误（含删除失败、--require-acl 下 ACL 建立失败）/ 7 条目不存在或 migrate 失败
        11 pairs 部分跳过（其余条目已输出，跳过项明细见 stderr）
"""
func printUsage() { print(USAGE) }

var service = "aisandbox-secrets"
var quiet = false
var requireACL = false
var keychainPath: String? = nil
var args = Array(CommandLine.arguments.dropFirst())
// 解析全局开关（允许出现在子命令前后任意位置）
var i = 0
while i < args.count {
    switch args[i] {
    case "--service":
        guard i + 1 < args.count else { die("--service 缺少参数", 2) }
        service = args[i + 1]; args.removeSubrange(i...i + 1)
    case "--keychain":
        guard i + 1 < args.count else { die("--keychain 缺少参数", 2) }
        keychainPath = args[i + 1]; args.removeSubrange(i...i + 1)
    case "--quiet", "-q":
        quiet = true; args.remove(at: i)
    case "--require-acl":
        requireACL = true; args.remove(at: i)
    default:
        i += 1
    }
}
guard let cmd = args.first else {
    printUsage()
    exit(2)
}
if cmd == "--help" || cmd == "-h" || cmd == "help" {
    printUsage()
    exit(0)
}
if cmd == "--version" || cmd == "version" {
    print("secretctl 1.3.3")
    exit(0)
}
if cmd == "--selftest" { exit(secretctlSelfTest()) }
let rest = Array(args.dropFirst())

func isValidKey(_ k: String) -> Bool {
    if k.isEmpty || k.utf8.count > 64 { return false }
    for u in k.unicodeScalars {
        let ok = (u.value >= 48 && u.value <= 57) || (u.value >= 65 && u.value <= 90) || (u.value >= 97 && u.value <= 122) || u.value == 95
        if !ok { return false }
    }
    return true
}

// 仅当显式传入 --keychain 时才限定查询范围；绝不调用改写全局搜索列表的旧 API
var explicitKC: SecKeychain?
var explicitKCTried = false

/// 惰性装载显式钥匙串：只有真正需要访问时才触碰文件系统，
/// 从而保证「选项校验」先于「文件存在性校验」。
@discardableResult
func loadExplicitKC() -> SecKeychain? {
    if explicitKCTried { return explicitKC }
    explicitKCTried = true
    guard let kp = keychainPath else { return nil }
    guard FileManager.default.fileExists(atPath: kp) else {
        die("钥匙串文件不存在：\(kp)", 6)
    }
    var kc: SecKeychain?
    let st = SecKeychainOpen(kp, &kc)
    guard st == errSecSuccess, let k = kc else {
        die("无法打开钥匙串：\(kp)（OSStatus \(st)）", 6)
    }
    explicitKC = k
    return k
}

/// 值摘要（只用于比对；默认不输出，--verbose 才打印，C-55）
func sha8(_ d: Data) -> String {
    let hex = SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
    return String(hex.prefix(8))
}

// 串行化：同一把文件锁，避免并发 -U 竞争。
// C-31：目录/锁文件失败不再静默降级为无锁执行。
let lockDir = (NSHomeDirectory() as NSString).appendingPathComponent(".config/aisandbox")
do {
    // F12b：状态目录按 0700 建（此前受进程 umask 影响，可能落到 0755）
    try FileManager.default.createDirectory(atPath: lockDir, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
} catch {
    die("无法创建状态目录：\(lockDir)（\(error.localizedDescription)）", 6)
}
let lockPath = (lockDir as NSString).appendingPathComponent(".secretctl.lock")
// P3-4：锁分读写＋25 秒上限。读操作用共享锁，不会再被一次卡在授权弹窗上的取值拖死；
// 拿不到锁时明确报错，不再无限阻塞到调用方超时。
func withFileLock<T>(_ mode: Int32, _ body: () -> T) -> T {
    let fd = open(lockPath, O_CREAT | O_RDWR, 0o600)
    guard fd >= 0 else { die("无法打开锁文件：\(lockPath)（errno \(errno)）", 6) }
    var waited = 0
    while flock(fd, mode | LOCK_NB) != 0 {
        if errno != EWOULDBLOCK {
            let e = errno
            close(fd)
            die("无法获取文件锁：\(lockPath)（errno \(e)）", 6)
        }
        waited += 1
        if waited > 250 {
            close(fd)
            die("等待文件锁超时（25 秒）：\(lockPath)", 6)
        }
        usleep(100_000)
    }
    _ = fchmod(fd, 0o600)
    defer { flock(fd, LOCK_UN); close(fd) }
    return body()
}
func withLock<T>(_ body: () -> T) -> T { withFileLock(LOCK_EX, body) }
func withReadLock<T>(_ body: () -> T) -> T { withFileLock(LOCK_SH, body) }

func baseQuery(_ key: String) -> [String: Any] {
    var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                            kSecAttrService as String: service,
                            kSecAttrAccount as String: key]
    if let kc = loadExplicitKC() { q[kSecMatchSearchList as String] = [kc] }
    return q
}

func readData(_ key: String) -> Data? {
    var q = baseQuery(key)
    q[kSecReturnData as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    var out: CFTypeRef?
    let st = withReadLock { SecItemCopyMatching(q as CFDictionary, &out) }
    if st == errSecSuccess { return out as? Data }
    if st == errSecItemNotFound { return nil }
    die("钥匙串读取失败：OSStatus \(st)", 6)
}

/// 与 readData 同源，但不以 die 终止：把真实 OSStatus 交回调用方，
/// 供 pairs 逐条容错记账（ACL 拒读 -128 只影响该条，不再中止整轮）。
func readDataStatus(_ key: String) -> (Data?, OSStatus) {
    var q = baseQuery(key)
    q[kSecReturnData as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    var out: CFTypeRef?
    let st = withReadLock { SecItemCopyMatching(q as CFDictionary, &out) }
    if st == errSecSuccess { return (out as? Data, st) }
    return (nil, st)
}

func itemExists(_ key: String) -> Bool {
    var q = baseQuery(key)
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    let st = withReadLock { SecItemCopyMatching(q as CFDictionary, nil) }
    if st == errSecSuccess { return true }
    if st == errSecItemNotFound { return false }
    die("钥匙串查询失败：OSStatus \(st)", 6)
}

/// 稳定信任锚（2026-12-13 免弹修复）：
/// 旧行为＝SecItemAdd 不传 kSecAttrAccess，钥匙串落「绑定创建者 cdhash」的默认 ACL；
/// 每次重编 cdhash 变，逐条重新弹「输入 login 钥匙串密码」。
/// 新行为＝创建时显式传入 SecAccess，信任的是「本程序安装路径」这一稳定锚点，
/// 同一路径下的重新编译版本继续被信任；前提是本二进制已用固定自签身份签名
/// （见 tools/secrets-editor/build_secretctl.sh），签名身份变化会让路径锚点失效。
/// 明文查看的认证门不在钥匙串层，而在 GUI（SecretManager.swift 的 withValueAuth，
/// LAContext.deviceOwnerAuthentication，可 Apple Watch／Touch ID／登录密码，会话内缓存一次）。
func selfTrustPath() -> String? {
    // F9：AISANDBOX_TRUSTED_APP_PATH 仅供排障（可把信任锚指到别处），常规环境不要设置；
    // 未设时按 argv0 推导，调用方无法借此放宽信任范围。
    if let p = ProcessInfo.processInfo.environment["AISANDBOX_TRUSTED_APP_PATH"], !p.isEmpty {
        return p
    }
    guard let argv0 = CommandLine.arguments.first, !argv0.isEmpty else { return nil }
    let url = URL(fileURLWithPath: argv0).resolvingSymlinksInPath()
    guard FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
    return url.path
}

/// R-8：失败原因必须能说出来。旧版返回 nil 后静默不带 ACL 写入，
/// 结果是条目退回「逐条弹 login 钥匙串密码」，用户以为是随机故障。
func makeTrustedAccess(_ label: String) -> (SecAccess?, String) {
    guard let path = selfTrustPath() else { return (nil, "无法确定可信程序路径") }
    var trusted: SecTrustedApplication?
    let s1 = SecTrustedApplicationCreateFromPath(path, &trusted)
    guard s1 == errSecSuccess, let t = trusted else {
        return (nil, "SecTrustedApplicationCreateFromPath(\(path)) OSStatus \(s1)")
    }
    var access: SecAccess?
    let s2 = SecAccessCreate(label as CFString, [t] as CFArray, &access)
    guard s2 == errSecSuccess, let a = access else { return (nil, "SecAccessCreate OSStatus \(s2)") }
    return (a, "")
}

/// ACL 建立失败时的统一出口：默认告警并继续（保持向后兼容），给了 --require-acl 则中止写入。
func aclFailure(_ key: String, _ why: String) {
    errLine("ACL 建立失败：\(why)，\(service)/\(key) 将使用默认访问控制（可能逐条弹框）")
    if requireACL { die("--require-acl：ACL 建立失败，已中止写入（\(why)）", 6) }
}

func writeData(_ key: String, _ data: Data) {
    let (st, stage) = withLock { () -> (OSStatus, String) in
        var retry = 0
        var lastStatus: OSStatus = errSecInternalError
        while true {
            let q = baseQuery(key)
            let attrs: [String: Any] = [kSecValueData as String: data]
            let s1 = SecItemUpdate(q as CFDictionary, attrs as CFDictionary)
            if s1 == errSecSuccess { return (errSecSuccess, "update") }
            lastStatus = s1
            if s1 == errSecItemNotFound {
                var add = q
                add.removeValue(forKey: kSecMatchSearchList as String)
                if let kc = loadExplicitKC() { add[kSecUseKeychain as String] = kc }
                // 免弹锚点：显式 ACL 绑定安装路径，而不是隐式绑定本次构建的 cdhash
                let (acc, aclWhy) = makeTrustedAccess("\(service)/\(key)")
                if let acc = acc {
                    add[kSecAttrAccess as String] = acc
                } else {
                    aclFailure(key, aclWhy)   // R-8：不再静默降级
                }
                add[kSecValueData as String] = data
                let s2 = SecItemAdd(add as CFDictionary, nil)
                if s2 == errSecSuccess { return (errSecSuccess, "add") }
                lastStatus = s2
                if s2 != errSecDuplicateItem { return (s2, "add") }
            } else if s1 != errSecDuplicateItem {
                return (s1, "update")
            }
            retry += 1
            // C-33：耗尽后返回最后一次真实状态，不再固定报 internalError
            if retry >= 6 { return (lastStatus, "retry") }
            usleep(60_000)
        }
    }
    if st != errSecSuccess { die("钥匙串写入失败：OSStatus \(st)（阶段 \(stage)）", 6) }
}

func deleteItem(_ key: String) {
    let st = withLock { SecItemDelete(baseQuery(key) as CFDictionary) }
    if st == errSecItemNotFound { die("钥匙串条目不存在：\(key)", 7) }
    // P1-2：真失败（钥匙串错误）必须与「本就不存在」区分——曾同用 7，界面把失败显示成已删除
    if st != errSecSuccess { die("删除失败：OSStatus \(st)", 6) }
}

func listKeys() -> [String] {
    var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                            kSecAttrService as String: service,
                            kSecReturnAttributes as String: true,
                            kSecMatchLimit as String: kSecMatchLimitAll]
    if let kc = loadExplicitKC() { q[kSecMatchSearchList as String] = [kc] }
    var out: CFTypeRef?
    let st = withReadLock { SecItemCopyMatching(q as CFDictionary, &out) }
    if st == errSecItemNotFound { return [] }
    guard st == errSecSuccess, let arr = out as? [[String: Any]] else { die("钥匙串列举失败：OSStatus \(st)", 6) }
    return arr.compactMap { $0[kSecAttrAccount as String] as? String }.sorted()
}

/// 在指定钥匙串内枚举键名（只读属性，不读值、不弹窗）
func keysIn(_ kc: SecKeychain) -> [String] {
    let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                            kSecAttrService as String: service,
                            kSecReturnAttributes as String: true,
                            kSecMatchLimit as String: kSecMatchLimitAll,
                            kSecMatchSearchList as String: [kc]]
    var out2: CFTypeRef?
    let st = withReadLock { SecItemCopyMatching(q as CFDictionary, &out2) }
    if st == errSecItemNotFound { return [] }
    // C-13：列举故障必须报错，不能伪装成「空库」
    guard st == errSecSuccess, let arr = out2 as? [[String: Any]] else {
        die("目标钥匙串列举失败：OSStatus \(st)", 6)
    }
    return arr.compactMap { $0[kSecAttrAccount as String] as? String }.sorted()
}

/// 在指定钥匙串内取某键的值（值只在内存里流转）。
/// C-32：返回 OSStatus，调用方能区分「不存在」与「读取错误」。
func valueIn(_ kc: SecKeychain, _ key: String) -> (Data?, OSStatus) {
    let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                            kSecAttrService as String: service,
                            kSecAttrAccount as String: key,
                            kSecReturnData as String: true,
                            kSecMatchLimit as String: kSecMatchLimitOne,
                            kSecMatchSearchList as String: [kc]]
    var out2: CFTypeRef?
    let st = withReadLock { SecItemCopyMatching(q as CFDictionary, &out2) }
    if st == errSecSuccess { return (out2 as? Data, st) }
    return (nil, st)
}

func out(_ s: String) { FileHandle.standardOutput.write((s + "\n").data(using: .utf8)!) }

switch cmd {
case "list":
    let keys = listKeys()
    if !keys.isEmpty { FileHandle.standardOutput.write((keys.joined(separator: "\n") + "\n").data(using: .utf8)!) }

case "exists":
    guard let k = rest.first else { die("用法：secretctl exists KEY", 2) }
    guard isValidKey(k) else { die("变量名不合法：只允许字母、数字、下划线，1-64 位", 2) }
    exit(itemExists(k) ? 0 : 1)

case "get":
    guard let k = rest.first else { die("用法：secretctl get KEY", 2) }
    guard isValidKey(k) else { die("变量名不合法：只允许字母、数字、下划线，1-64 位", 2) }
    guard let d = readData(k) else { exit(1) }
    FileHandle.standardOutput.write(d)
    FileHandle.standardOutput.write(Data([0x0A]))

case "pairs":
    // 供注入器使用：KEY<TAB>VALUE，跳过空值/非 UTF-8；跳过条数汇总到 stderr（C-34）
    // P1-6（2026-12-13）：逐条容错——单条读取失败（含钥匙串 ACL 拒读，OSStatus -128）
    // 不再整轮 die(6)，只跳过该条并记账；其余条目正常输出，最终以 rc=11 报「部分跳过」。
    // 2026-12-20 多行值：含 LF/CR 的值发 KEY<TAB>b64:<base64>；含 NUL 的值拒发（SKIPNUL）。
    // CR 2026-12-23：原文以 b64: 开头时也走同一包装，消除「普通值前缀」与编码标记的歧义。
    var emptySkip = 0, utf8Skip = 0, readFail = 0, nulSkip = 0, invalidSkip = 0
    // F13：--exclude-master 让「默认不输出主密码类」落在后端这一层；跳过不计入 rc，
    // 以免改变注入器现有的 rc=11 语义（注入器自己也过滤，两者互不依赖）。
    let excludeMaster = rest.contains("--exclude-master")
    var masterSkip = 0
    for k in listKeys() {
        if excludeMaster && k.contains("_MASTER") { masterSkip += 1; continue }
        // B-6（增量复审）：键名不合法（含 TAB/空格/外来 account）会破坏「KEY<TAB>VALUE」行协议，
        // 这里按跳过记账，绝不把未校验的键名写进协议流。
        guard isValidKey(k) else {
            invalidSkip += 1
            errLine("SKIPINVALID\t\(k)")
            continue
        }
        let (dOpt, st) = readDataStatus(k)
        guard let d = dOpt else {
            readFail += 1
            errLine("SKIPREAD\t\(k)\tstatus=\(st)")
            continue
        }
        guard !d.isEmpty else { emptySkip += 1; errLine("SKIPEMPTY\t\(k)"); continue }
        // 行协议保护（X-04 2026-12-13；2026-12-20 与在役协议对齐）：NUL 无法还原进环境变量，
        // 源头拒发（SKIPNUL，只记键名，值不出现在 stdout/stderr）；含 LF/CR 或原文以 b64: 开头的值改发
        // KEY<TAB>b64:<base64>（PEM 类凭据与普通 b64: 字符串都照常注入，消费方 inject_env.sh 负责解码还原）。
        if d.contains(0x00) {
            nulSkip += 1
            errLine("SKIPNUL\t\(k)")
            continue
        }
        if pairNeedsB64(d) {
            out("\(k)\tb64:\(d.base64EncodedString())")
            continue
        }
        guard let s = String(data: d, encoding: .utf8) else { utf8Skip += 1; errLine("SKIPUTF8\t\(k)"); continue }
        out("\(k)\t\(s)")
    }
    let skipped = emptySkip + utf8Skip + readFail + nulSkip + invalidSkip
    if masterSkip > 0 { errLine("已按 --exclude-master 跳过主密码类键 \(masterSkip) 条") }
    if skipped > 0 {
        errLine("pairs 跳过 \(skipped) 条（读取失败 \(readFail)／空值 \(emptySkip)／非 UTF-8 \(utf8Skip)／含 NUL \(nulSkip)／键名非法 \(invalidSkip)），其余条目已输出")
        exit(11)
    }

case "set":
    guard let k = rest.first else { die("用法：secretctl set KEY [--stdin-file P]", 2) }
    guard isValidKey(k) else { die("变量名不合法：只允许字母、数字、下划线，1-64 位", 2) }
    var data: Data
    if let idx = rest.firstIndex(of: "--stdin-file") {
        // C-27：缺值报用法，不再静默回落读 stdin
        guard idx + 1 < rest.count else { die("--stdin-file 缺少参数", 2) }
        let p = rest[idx + 1]
        guard let d = FileManager.default.contents(atPath: p) else { die("输入文件不存在：\(p)", 4) }
        data = d
    } else {
        data = FileHandle.standardInput.readDataToEndOfFile()
    }
    // 只剥一个协议尾 LF（协议信封），不吞值的真实尾换行
    if data.last == 0x0A { data.removeLast() }
    // 2026-12-20 多行值：LF/CR 属合法内容（PEM 类凭据），pairs 以 b64 包装注入，不再拒收；
    // C-23：NUL 经 pairs SKIPNUL 拒发，注入链路传不了——写入侧仍直接拒绝
    if data.contains(0x00) { die("值不能包含 NUL 字节", 3) }
    if data.isEmpty { die("值不能为空", 5) }
    writeData(k, data)
    if !quiet {
        // C-30：二进制自身不注入环境，文案不再宣称「并注入当前环境」
        out("已写入钥匙串 \(service)/\(k)（长度 \(data.count)）")
    }
    exit(0)

case "migrate-from-login":
    var dryRun = false
    var overwrite = false
    var namesOnly = false
    var verbose = false
    var expect: Int? = nil   // C-52：默认不校验条目数
    var j = 0
    while j < rest.count {
        switch rest[j] {
        case "--dry-run": dryRun = true; j += 1
        case "--overwrite": overwrite = true; j += 1
        case "--names-only": namesOnly = true; j += 1
        case "--verbose": verbose = true; j += 1
        case "--expect":
            guard j + 1 < rest.count, let n = Int(rest[j + 1]) else { die("--expect 需要整数", 2) }
            expect = n; j += 2
        default: die("未知选项：\(rest[j])", 2)
        }
    }
    if !dryRun && !namesOnly, keychainPath == nil {
        die("migrate-from-login 需要 --keychain <目标库>（--dry-run / --names-only 时可缺省）", 2)
    }
    let target = loadExplicitKC()
    var loginKCraw: SecKeychain?
    guard SecKeychainCopyDefault(&loginKCraw) == errSecSuccess, let loginKC = loginKCraw else {
        die("无法取得默认（登录）钥匙串", 6)
    }
    // C-51：只有指定了目标库时才比较路径；用 SecKeychainGetPath 取真实路径，不硬编码
    if let kp = keychainPath {
        var loginPathLen: UInt32 = 1024
        var loginPathBuf = [CChar](repeating: 0, count: 1024)
        let loginPathStatus = SecKeychainGetPath(loginKC, &loginPathLen, &loginPathBuf)
        let loginStd: String
        if loginPathStatus == errSecSuccess {
            loginStd = (String(cString: loginPathBuf) as NSString).standardizingPath
        } else {
            loginStd = ((NSHomeDirectory() as NSString).appendingPathComponent("Library/Keychains/login.keychain-db") as NSString).standardizingPath
        }
        let tp = ((kp as NSString).expandingTildeInPath as NSString).standardizingPath
        if tp == loginStd { die("目标库不能是登录钥匙串本身", 2) }
    }
    let srcKeys = keysIn(loginKC)
    if let e = expect, srcKeys.count != e {
        die("源条目数不符：实测 \(srcKeys.count) ≠ 期望 \(e)", 6)
    }
    // C-12：--names-only 独立分支——只读键名，绝不读值、不写库
    if namesOnly {
        var invalid = 0
        for k in srcKeys {
            if isValidKey(k) { out(k) } else { invalid += 1; errLine("SKIP_INVALID\t\(k)") }
        }
        if invalid > 0 { errLine("跳过非法键名 \(invalid) 条") }
        exit(0)
    }
    let dstKeys = Set(target.map { keysIn($0) } ?? [])
    if dryRun {
        var planned = 0
        var willSkip = 0
        var readfail = 0
        var invalid = 0
        for k in srcKeys {
            guard isValidKey(k) else { invalid += 1; out("SKIP_INVALID\t\(k)"); continue }
            if dstKeys.contains(k) && !overwrite { willSkip += 1; out("SKIP\t\(k)"); continue }
            let (d, st) = valueIn(loginKC, k)
            guard let d else { readfail += 1; out("READFAIL\t\(k)\tstatus=\(st)"); continue }
            planned += 1
            if verbose { out("PLAN\t\(k)\t\(sha8(d))") } else { out("PLAN\t\(k)") }
        }
        out("dry-run 汇总：sourceTotal=\(srcKeys.count) planned=\(planned) skip=\(willSkip) readfail=\(readfail) invalid=\(invalid) target=\(keychainPath ?? "（未指定，仅演练）")")
        // C-29：读值失败不再报成功
        exit(readfail == 0 ? 0 : 7)
    }
    var migrated = 0
    var skipped = 0
    var failed = 0
    var invalid = 0
    for k in srcKeys {
        guard isValidKey(k) else { invalid += 1; out("SKIP_INVALID\t\(k)"); continue }
        if dstKeys.contains(k) && !overwrite { skipped += 1; out("SKIP\t\(k)"); continue }
        let (dOpt, readStatus) = valueIn(loginKC, k)
        guard let d = dOpt else { failed += 1; out("READFAIL\t\(k)\tstatus=\(readStatus)"); continue }
        let s = sha8(d)
        guard let tgt = target else { die("内部错误：缺目标库", 6) }
        var add: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                  kSecAttrService as String: service,
                                  kSecAttrAccount as String: k,
                                  kSecValueData as String: d,
                                  kSecUseKeychain as String: tgt]
        // 免弹锚点：迁移进目标库的条目同样绑定安装路径，而不是本次构建的 cdhash
        let (tacc, taclWhy) = makeTrustedAccess("\(service)/\(k)")
        if let tacc = tacc {
            add[kSecAttrAccess as String] = tacc
        } else {
            aclFailure(k, taclWhy)   // R-8：迁移链同样不得静默降级
        }
        var st = withLock { SecItemAdd(add as CFDictionary, nil) }
        if st == errSecDuplicateItem {
            // C-14：快照之后出现的真实冲突也必须尊重 --overwrite
            if !overwrite {
                skipped += 1
                out("SKIP\t\(k)")
                continue
            }
            let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: k,
                                    kSecMatchSearchList as String: [tgt]]
            st = withLock { SecItemUpdate(q as CFDictionary, [kSecValueData as String: d] as CFDictionary) }
        }
        if st != errSecSuccess { failed += 1; out("WRITEFAIL\t\(k)\tstatus=\(st)"); continue }
        // 立即回读比对；不一致即中止（不继续、不自动回滚）
        let (backOpt, backStatus) = valueIn(tgt, k)
        guard let back = backOpt, sha8(back) == s else {
            out("MISMATCH\t\(k)\tstatus=\(backStatus)")
            failed += 1
            out("已中止：回读不一致，停止后续搬运（源条目未删）")
            exit(7)
        }
        migrated += 1
        if verbose { out("OK\t\(k)\t\(s)") } else { out("OK\t\(k)") }
    }
    out("汇总：migrated=\(migrated) skipped=\(skipped) failed=\(failed) invalid=\(invalid) sourceTotal=\(srcKeys.count)")
    exit(failed == 0 ? 0 : 7)

case "delete":
    guard let k = rest.first else { die("用法：secretctl delete KEY", 2) }
    guard isValidKey(k) else { die("变量名不合法：只允许字母、数字、下划线，1-64 位", 2) }
    deleteItem(k)
    if !quiet {
        // C-30：二进制自身不清理环境，文案不再宣称「并清除当前环境」
        out("已从钥匙串删除 \(service)/\(k)")
    }

default:
    die("未知子命令：\(cmd)（用 --help 查看用法）", 2)
}
