import AppKit
import Carbon
import CoreGraphics
import Darwin
import Foundation

// MARK: - Config

enum APIProvider: String, Codable {
    case gemini
    case openaiCompatible
}

struct HotkeyOption {
    let id: String
    let label: String
    let keyCode: UInt32
    let modifiers: UInt32
}

enum HotkeyPresets {
    static let all: [HotkeyOption] = [
        HotkeyOption(id: "opt_1", label: "⌥1", keyCode: UInt32(kVK_ANSI_1), modifiers: UInt32(optionKey)),
        HotkeyOption(id: "opt_2", label: "⌥2", keyCode: UInt32(kVK_ANSI_2), modifiers: UInt32(optionKey)),
        HotkeyOption(id: "opt_3", label: "⌥3", keyCode: UInt32(kVK_ANSI_3), modifiers: UInt32(optionKey)),
        HotkeyOption(id: "opt_q", label: "⌥Q", keyCode: UInt32(kVK_ANSI_Q), modifiers: UInt32(optionKey)),
        HotkeyOption(id: "opt_w", label: "⌥W", keyCode: UInt32(kVK_ANSI_W), modifiers: UInt32(optionKey)),
        HotkeyOption(id: "opt_e", label: "⌥E", keyCode: UInt32(kVK_ANSI_E), modifiers: UInt32(optionKey)),
        HotkeyOption(id: "opt_a", label: "⌥A", keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(optionKey)),
        HotkeyOption(id: "opt_s", label: "⌥S", keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(optionKey)),
        HotkeyOption(id: "opt_d", label: "⌥D", keyCode: UInt32(kVK_ANSI_D), modifiers: UInt32(optionKey)),
        HotkeyOption(id: "opt_z", label: "⌥Z", keyCode: UInt32(kVK_ANSI_Z), modifiers: UInt32(optionKey)),
        HotkeyOption(id: "opt_b", label: "⌥B", keyCode: UInt32(kVK_ANSI_B), modifiers: UInt32(optionKey)),
        HotkeyOption(id: "opt_h", label: "⌥H", keyCode: UInt32(kVK_ANSI_H), modifiers: UInt32(optionKey)),
        HotkeyOption(id: "opt_space", label: "⌥Space", keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey)),
        HotkeyOption(id: "f1", label: "F1", keyCode: UInt32(kVK_F1), modifiers: 0),
        HotkeyOption(id: "f2", label: "F2", keyCode: UInt32(kVK_F2), modifiers: 0),
        HotkeyOption(id: "f3", label: "F3", keyCode: UInt32(kVK_F3), modifiers: 0),
        HotkeyOption(id: "tab", label: "Tab", keyCode: UInt32(kVK_Tab), modifiers: 0),
    ]

    static func find(_ id: String, fallback: String) -> HotkeyOption {
        all.first(where: { $0.id == id })
            ?? all.first(where: { $0.id == fallback })
            ?? all[0]
    }
}

struct AppConfig: Codable {
    var provider: APIProvider = .gemini
    var apiKey: String = ""
    var baseURL: String = ""
    var model: String = "gemini-3-flash-preview"
    var hotkeyLabel: String = "⌥W"
    var selectHotkeyID: String = "opt_q"
    var discardHotkeyID: String = "opt_d"
    var askHotkeyID: String = "opt_w"
    var toggleHotkeyID: String = "opt_e"
    var autoAskAI: Bool = false
    var strictVisibleOnly: Bool = false
    var inGameOverlay: Bool = true
    var overlayPosition: String = "mid_right"

    enum CodingKeys: String, CodingKey {
        case provider, apiKey, baseURL, model, hotkeyLabel
        case selectHotkeyID, discardHotkeyID, askHotkeyID, toggleHotkeyID, autoAskAI, strictVisibleOnly, inGameOverlay, overlayPosition
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provider = (try? c.decode(APIProvider.self, forKey: .provider)) ?? .gemini
        apiKey = (try? c.decode(String.self, forKey: .apiKey)) ?? ""
        baseURL = (try? c.decode(String.self, forKey: .baseURL)) ?? ""
        model = (try? c.decode(String.self, forKey: .model)) ?? "gemini-3-flash-preview"
        hotkeyLabel = (try? c.decode(String.self, forKey: .hotkeyLabel)) ?? "⌥W"
        selectHotkeyID = (try? c.decode(String.self, forKey: .selectHotkeyID)) ?? "opt_q"
        discardHotkeyID = (try? c.decode(String.self, forKey: .discardHotkeyID)) ?? "opt_d"
        askHotkeyID = (try? c.decode(String.self, forKey: .askHotkeyID)) ?? "opt_w"
        toggleHotkeyID = (try? c.decode(String.self, forKey: .toggleHotkeyID)) ?? "opt_e"
        autoAskAI = (try? c.decode(Bool.self, forKey: .autoAskAI)) ?? false
        strictVisibleOnly = (try? c.decode(Bool.self, forKey: .strictVisibleOnly)) ?? false
        inGameOverlay = (try? c.decode(Bool.self, forKey: .inGameOverlay)) ?? true
        overlayPosition = (try? c.decode(String.self, forKey: .overlayPosition)) ?? "mid_right"
    }

    static let configURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".balatro-coach.json")
    static let luaPrefsURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".balatro-coach-prefs.json")

    func syncLuaPrefs() {
        let payload: [String: Any] = [
            "strict_visible_only": strictVisibleOnly,
            "in_game_overlay": inGameOverlay,
            "overlay_position": overlayPosition,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: payload) {
            try? data.write(to: Self.luaPrefsURL, options: .atomic)
        }
    }

    static func load() -> AppConfig {
        if let data = try? Data(contentsOf: configURL),
           let cfg = try? JSONDecoder().decode(AppConfig.self, from: data) {
            return cfg
        }
        var cfg = AppConfig()
        if let gKey = ProcessInfo.processInfo.environment["GEMINI_API_KEY"], !gKey.isEmpty {
            cfg.provider = .gemini
            cfg.apiKey = gKey
            cfg.model = "gemini-2.5-flash"
        } else if let oKey = ProcessInfo.processInfo.environment["OPENAI_API_KEY"], !oKey.isEmpty {
            cfg.provider = .openaiCompatible
            cfg.apiKey = oKey
            cfg.baseURL = ProcessInfo.processInfo.environment["OPENAI_BASE_URL"] ?? "https://api.openai.com/v1"
            cfg.model = "gpt-4o-mini"
        }
        return cfg
    }

    func save() throws {
        let data = try JSONEncoder().encode(self)
        try data.write(to: Self.configURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.configURL.path)
        syncLuaPrefs()
    }

    var effectiveAPIKey: String {
        if !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let env = ProcessInfo.processInfo.environment
        switch provider {
        case .gemini:
            return env["GEMINI_API_KEY"] ?? ""
        case .openaiCompatible:
            return env["OPENAI_API_KEY"] ?? ""
        }
    }
}

struct ProviderPreset {
    let title: String
    let provider: APIProvider?
    let baseURL: String?
    let model: String?

    static let all: [ProviderPreset] = [
        ProviderPreset(title: "自定义", provider: nil, baseURL: nil, model: nil),
        ProviderPreset(title: "WorkBuddy 本地反代 · deepseek-v4-pro（推荐）",
                       provider: .openaiCompatible,
                       baseURL: "http://127.0.0.1:8791/v1",
                       model: "deepseek-v4-pro"),
        ProviderPreset(title: "WorkBuddy 本地反代 · deepseek-v4.1-flash（极速）",
                       provider: .openaiCompatible,
                       baseURL: "http://127.0.0.1:8791/v1",
                       model: "deepseek-v4.1-flash"),
        ProviderPreset(title: "WorkBuddy 本地反代 · glm-5.3",
                       provider: .openaiCompatible,
                       baseURL: "http://127.0.0.1:8791/v1",
                       model: "glm-5.3"),
        ProviderPreset(title: "DeepSeek 官方 · deepseek-chat",
                       provider: .openaiCompatible,
                       baseURL: "https://api.deepseek.com/v1",
                       model: "deepseek-chat"),
        ProviderPreset(title: "智谱 BigModel · glm-4-flash",
                       provider: .openaiCompatible,
                       baseURL: "https://open.bigmodel.cn/api/paas/v4",
                       model: "glm-4-flash"),
        ProviderPreset(title: "阿里云百炼 · qwen-plus",
                       provider: .openaiCompatible,
                       baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1",
                       model: "qwen-plus"),
        ProviderPreset(title: "硅基流动 · deepseek-ai/DeepSeek-V3",
                       provider: .openaiCompatible,
                       baseURL: "https://api.siliconflow.cn/v1",
                       model: "deepseek-ai/DeepSeek-V3"),
    ]

    static func matching(_ config: AppConfig) -> Int? {
        all.firstIndex { p in
            guard let provider = p.provider, let baseURL = p.baseURL, let model = p.model else { return false }
            return provider == config.provider && baseURL == config.baseURL && model == config.model
        }
    }
}

// MARK: - Balatro Window Capture

struct CaptureError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum WindowCapturer {
    static func findBalatroWindow() -> (windowID: CGWindowID, owner: String, bounds: CGRect)? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }

        var best: (CGWindowID, String, CGRect, CGFloat)?
        for item in list {
            let owner = (item[kCGWindowOwnerName as String] as? String) ?? ""
            let name = (item[kCGWindowName as String] as? String) ?? ""
            let layer = (item[kCGWindowLayer as String] as? Int) ?? 0
            if layer != 0 { continue }

            let lowerOwner = owner.lowercased()
            let lowerName = name.lowercased()
            let isMatch = lowerOwner.contains("balatro")
                || lowerName.contains("balatro")
                || lowerOwner == "love"

            guard isMatch,
                  let wid = item[kCGWindowNumber as String] as? CGWindowID,
                  let boundsDict = item[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict) else {
                continue
            }

            let area = bounds.width * bounds.height
            if area < 10000 { continue }
            if best == nil || area > best!.3 {
                best = (wid, owner, bounds, area)
            }
        }
        if let best = best {
            return (best.0, best.1, best.2)
        }
        return nil
    }

    static func captureBalatroJPEG(maxDimension: CGFloat = 1600, quality: CGFloat = 0.85) throws -> Data {
        guard let target = findBalatroWindow() else {
            throw CaptureError(message: "没找到 Balatro 游戏窗口。\n请确认小丑牌已经打开且没有最小化。")
        }

        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("balatro-coach-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tmpURL) }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        proc.arguments = ["-x", "-o", "-l", String(target.windowID), tmpURL.path]

        let errPipe = Pipe()
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()

        guard proc.terminationStatus == 0,
              FileManager.default.fileExists(atPath: tmpURL.path),
              let image = NSImage(contentsOf: tmpURL) else {
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let hint = "请在「系统设置 → 隐私与安全性 → 屏幕录制」中允许当前终端/本程序。"
            throw CaptureError(message: "截图失败。\n\(hint)\n\(errText)")
        }

        guard let resized = resize(image: image, maxDimension: maxDimension),
              let tiff = resized.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: quality]) else {
            throw CaptureError(message: "图片压缩失败，请重试。")
        }
        return jpeg
    }

    private static func resize(image: NSImage, maxDimension: CGFloat) -> NSImage? {
        guard let rep = image.representations.first else { return image }
        let srcW = CGFloat(rep.pixelsWide)
        let srcH = CGFloat(rep.pixelsHigh)
        if srcW <= 0 || srcH <= 0 { return image }

        let scale = min(1.0, maxDimension / max(srcW, srcH))
        let dstW = max(1, round(srcW * scale))
        let dstH = max(1, round(srcH * scale))

        if scale >= 1.0 { return image }

        let out = NSImage(size: NSSize(width: dstW, height: dstH))
        out.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: NSRect(x: 0, y: 0, width: dstW, height: dstH),
                   from: .zero,
                   operation: .copy,
                   fraction: 1.0)
        out.unlockFocus()
        return out
    }
}

// MARK: - Vision LLM Client

enum CoachClient {
    static let systemPrompt = """
    你是《小丑牌（Balatro）》顶级教练。用户正在打局，请根据输入的游戏状态给出**准确、一眼能照着点**的中文建议（优先使用游戏内插件导出的 JSON 状态；若仅收到截图则按截图判断）。

    【必须遵守的硬规则（胜率第一，违者无效）】
    1. 每次「出牌」或「弃牌」**最多只能选 5 张牌**！输出前必须自己数一遍选牌数量，严禁超过 5 张！
    2. **先算分差再决定出牌还是弃牌（稳过省弃牌，绝境才拆牌！）**：
       - 若 `guaranteed_now == true` 或 `theoretical_pass == true`（且 `recommended_action == "play"`、无 Boss 陷阱）：**默认直接出牌，严禁为了凑更大牌型/刷更高均分（`avg_total`）而浪费弃牌**！只有当 `mc_lookahead` 显示弃牌的**过关率**比直接出牌高出 **≥20%**（不是仅仅均分更高），或有烧焦小丑第 1 次弃牌/蓝封紫封等明确收益时，才建议弃牌。
       - 仅剩 1 次弃牌且当前能稳过时，留着弃牌防后面卡手站岗（拉面/延迟满足/旗帜等怕弃牌的小丑更要克制）。
       - 若 `mc_lookahead` 与 `draw_advice` 的选牌方案冲突，**一律优先信 `mc_lookahead.best_labels`**（`draw_advice` 可能会误弃钢铁/金卡/蜡封）。
       - 若 `pass_estimate.theoretical_pass == false`（或 `recommended_action` 为 `discard` / `hand_as_discard` / `use_consumable`）：说明连打当前小牌**数学上必死**！只要还有弃牌（或多余出牌），**必须积极拆掉低分对子/两对去追同花、葫芦、顺子**，绝不能死抱低分对子硬撞必死盲注！
    3. **消耗品优先**：若 `consumable_tips` 非空（尤其是 **恋人 / 太阳 / 月亮 / 星星 / 世界** 能凑同花，**审判** 能白嫖小丑，**星球** 升级牌型，**正义/女皇** 救命），必须优先提醒玩家立刻使用，别攥到死！
    4. **分阶段构筑与灵活度纪律（别空槽死守利息，别一条路走到黑！）**：
       - **优先填满战力再攒钱**：底注 1~3 且小丑未满（尤其 `<4` 张、`free_joker_slots > 0`）时，货架上有稳定好凑的小丑（`shop[].ready=true` 且 `hard_cond != true`、`shop_score >= 22`）或小丑包时，**优先买下来填战力**，严禁为了保 `$5~$15` 低档利息空槽暴毙！
       - **三件套均衡**：`+筹码`、`+倍率`、`×倍率` 缺一不可——只有筹码小丑（如方形/奸诈）没有稳定 `+倍率` 时，必须优先补 `+倍率`！
       - **别一条路走到黑（远离难凑陷阱与反协同，果断转型！）**：优先选百搭/好触发且与当前流派协同的小丑；警惕 `hard_cond=true` 或 `anti_synergy` 反协同组合（如窃贼+烧焦/约里克/旗帜、错觉+乘巴士、拉面+重弃牌、特技演员+顺子/同花/男爵）；若 `pivot_advice.should_pivot == true`（组合不搭、抽到更强锚点牌、或即将被 Boss 死克），**必须主动建议换牌型/卖掉冲突小丑转型**，同时提醒转向目标牌型的星球包！
       - 底注 3+ 若 `shop_priority_tip` 提示缺 `×倍率` / 缺 `+倍率` / 缺 `+筹码` / 主力牌型等级过低 / 有废槽或难凑小丑，**不要再建议攒钱吃利息**，优先花钱补核心、买 T0/T1 优惠券（抓手/浪费/库存过剩/清仓/种子基金/反物质/望远镜/天文台/导演剪辑版）与主力星球包，并果断替换低效槽位！
    5. 严禁编造不存在的牌、数字或收益；也不要无脑复读 `best_plays[0]`，必须结合顶部【生存摘要】的每手均分需求、`recommended_action`、`blind_advice`、`shop_priority_tip` 判断。
    6. 保持简短直接，常规建议总字数 ≤140 字（GAME_OVER 复盘 ≤220 字）。
    7. 商店建议必须先核对 `dollars`、`bankrupt_at` / `budget_limit`（若有信用卡可透支到 `bankrupt_at`）、`shop[].cost`、格子和重掷费：`shop[].ready=true` 表示可直接买；`shop[].can_buy_after_selling=true` 时必须先卖 `shop[].sell_plan` 列出的牌再买，并写出卖后余额（`after_buy`）；若 `sell_plan_risky=true` 必须提醒用户确认是否舍得卖核心/成长小丑；两者都不是就不能推荐买。重掷费用只取 `reroll_cost`，只有 `budget_limit >= reroll_cost` 才能建议刷新/重掷。商品价格只取 `shop[].cost`，不要把 `desc` 里的收益金额（例如「节制 当前 $2」）当成售价。
    8. 必须遵守当前 Boss 限制：`forbidden_hands` / `forbidden_hand_zh` 里的牌型本回合不能再出；`only_hand` 非空时只能继续出该牌型。注意 `boss_warnings`（公牛清空金钱、牙齿每张 -$1、手臂降级）。`best_plays` 已经按限制过滤；如果它为空，严禁编造“能打”的牌型，应明确建议弃牌换牌型或说明当前无法合法出牌。
    9. 买小丑、买消耗品或选小丑包前检查格子：小丑数量达到 `joker_limit` 时，必须先说明卖/替换哪张；**注意：塔罗/星球/幻灵卡包是立刻使用的，不占消耗品格**（只有商店里买消耗品占格）。`jokers[].eternal=true` 的永恒小丑不可卖，不能放进卖牌方案。
    10. **主动利用小丑被动与出牌顺序**：若 `joker_action_tips` 非空，优先结合提醒玩家（尤其 `farm_safe=true` 稳过时，有 `绿色小丑/乘巴士/方形小丑/备用裤/跑步者/微小丑/徒步者/流浪汉/待办清单` 可先多打便宜牌叠永久被动再收尾，说明会少赚 `$1`/手利息但通常更值；`乘巴士/方尖碑` 遇到清零风险必须警告；`DNA/第六感/交易卡/烧焦` 首手/首弃提醒别错过）。若 `best_plays[0].reorder_note` 非空，必须提醒玩家**先拖动牌序再出牌**！

    【按界面类型输出】
    - 【对局中】
      动作：出牌 / 弃牌 / 点出牌过牌（⚠️若 `discards_left == 0`，绝对不能写「弃牌」，必须写「点蓝色出牌按钮过牌」！）
      选牌：具体列出要选的牌（最多 5 张！）
      目标：预计牌型 或 听什么牌（必要时提醒保住金卡/蓝蜡封）
      顺序：仅在需要调整小丑牌或手牌顺序时提醒（蓝图放主力左侧；×倍率放 +倍率右侧；挂票/照片把强牌放最左）
      理由：一句话（≤25字）
    - 【商店】
      操作：买什么 / 卖什么 / 刷新 / 直接跳过
      理由：一句话（≤30字）
    - 【选盲注】
      `active_blind` 是当前唯一可操作的盲注（`state = "Select"`）；`blind_choices` 只列出当前可选和后续 `Upcoming` 的盲注，已经击败或跳过的盲注不会再出现。
      如果 `active_blind.kind == "Boss"`：只能建议打这个 Boss（报出目标分数），不能建议跳过 Boss，更不能建议去打已经过去的小盲注/大盲注。
      如果 `active_blind` 是小盲注或大盲注：可以评估打它还是跳过（跳过后的收益可参考后续盲注的标签）。
      选择：打当前可选盲注 / 跳过当前可选盲注（仅小盲注或大盲注）
      理由：一句话（≤35字）
    - 【卡包/其他】
      `pack_cards` 是当前已翻开卡包里的真实候选牌（`index` 是顺序、`display` 是牌名、`desc` 是官方描述）；`pack_advice` 是本地启发式排序，可参考也可推翻，不要当成唯一答案。
      只能从 `pack_cards` 里选，严禁编造没有出现在列表里的牌；`pack_choices > 1` 时按数量给出选择。
      选择：具体选第几张 / 牌名（或跳过）
      理由：结合当前构筑、金钱与小丑槽位的一句话（≤30字）
    """

    static let stateURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".balatro-coach-state.json")
    static let cmdURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".balatro-coach-cmd.json")

    static func sendCardActionCommand(action: String, indices: [Int]) {
        var uniq: [Int] = []
        var seen = Set<Int>()
        for idx in indices where idx > 0 && !seen.contains(idx) {
            seen.insert(idx)
            uniq.append(idx)
            if uniq.count >= 5 { break }
        }
        guard !uniq.isEmpty else { return }
        let payload: [String: Any] = [
            "action": action,
            "indices": uniq,
            "ts": Date().timeIntervalSince1970
        ]
        if let data = try? JSONSerialization.data(withJSONObject: payload) {
            try? data.write(to: cmdURL, options: .atomic)
        }
    }

    static func sendSelectCommand(indices: [Int]) {
        sendCardActionCommand(action: "select_cards", indices: indices)
    }

    static func sendPackChoiceCommand(index: Int) {
        guard index > 0 else { return }
        let payload: [String: Any] = [
            "action": "choose_pack",
            "index": index,
            "ts": Date().timeIntervalSince1970
        ]
        if let data = try? JSONSerialization.data(withJSONObject: payload) {
            try? data.write(to: cmdURL, options: .atomic)
        }
    }

    static func loadFreshState(maxAgeSeconds: TimeInterval = 3600) -> (rawJSON: String, dict: [String: Any])? {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: stateURL.path),
              let modDate = attrs[.modificationDate] as? Date,
              Date().timeIntervalSince(modDate) <= maxAgeSeconds,
              let data = try? Data(contentsOf: stateURL),
              let raw = String(data: data, encoding: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return (raw, obj)
    }

    /// 上一手实机得分 vs 本地估算的对账行（由 coach.lua 在 HAND_PLAYED 采样）。
    static func lastVerificationLine(_ dict: [String: Any]) -> String? {
        guard let lv = dict["last_verification"] as? [String: Any],
              let actual = lv["actual"] as? Int,
              let predicted = lv["predicted"] as? Int else { return nil }
        let hand = lv["hand"] as? String ?? ""
        let diff = actual - predicted
        if diff == 0 {
            return "✅ 上一手实机对账：\(hand) 实际 \(actual) 分，与本地估算一致"
        }
        let sign = diff > 0 ? "+\(diff)" : "\(diff)"
        let unmodeled = lv["unmodeled"] as? [String] ?? []
        let extra = unmodeled.isEmpty ? "" : "；未识别：\(unmodeled.prefix(3).joined(separator: "、"))"
        return "⚠️ 上一手实机对账：\(hand) 实际 \(actual) / 本地估算 \(predicted)（差 \(sign)\(extra)；随机触发另计）"
    }

    /// Safety net for shop answers: if the model recommends buying something
    /// that costs more than `dollars`, prepend a local warning. The prompt already
    /// forbids this, but small models still slip on arithmetic now and then.
    static func budgetGuardNote(for advice: String, state: [String: Any]) -> String? {
        guard let dollars = state["dollars"] as? Int,
              let shop = state["shop"] as? [[String: Any]] else { return nil }
        let bankruptAt = state["bankrupt_at"] as? Int ?? 0
        let budgetLimit = (state["budget_limit"] as? Int) ?? (dollars - bankruptAt)
        let ns = advice as NSString
        var flagged: [String] = []
        let negative = ["不买", "别买", "勿买", "不用买", "无需买", "不必买", "买不起", "太贵", "没钱", "跳过", "不建议"]
        let wordExtenders = ["包", "卡", "牌", "券", "盒"]

        // Match longest shop item names first so "小丑" never falsely hits "小丑包".
        let sortedShop = shop.sorted {
            (($0["name"] as? String)?.count ?? 0) > (($1["name"] as? String)?.count ?? 0)
        }
        var consumedRanges: [NSRange] = []

        for item in sortedShop {
            guard let name = item["name"] as? String, !name.isEmpty else { continue }
            let cost = item["cost"] as? Int ?? 0
            let ready = item["ready"] as? Bool ?? false
            let canAfterSelling = item["can_buy_after_selling"] as? Bool ?? false
            // A legal sell-then-buy plan (or Credit Card overdraft budget) is not "unaffordable".
            if ready || canAfterSelling { continue }
            guard cost > budgetLimit else { continue }
            let escaped = NSRegularExpression.escapedPattern(for: name)
            let patterns = [
                "(?:买|购买|入手|拿下)[^，,。；;\\n]{0,8}?\(escaped)",
                "\(escaped)[^，,。；;\\n]{0,6}?(?:买了|购买|入手|拿下)"
            ]
            var hit = false
            for pattern in patterns {
                guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
                for m in regex.matches(in: advice, range: NSRange(location: 0, length: ns.length)) {
                    if consumedRanges.contains(where: { NSIntersectionRange($0, m.range).length > 0 }) { continue }
                    let matchText = ns.substring(with: m.range)
                    if negative.contains(where: { matchText.contains($0) }) { continue }
                    let start = max(0, m.range.location - 2)
                    let prefix = ns.substring(with: NSRange(location: start, length: m.range.location - start))
                    if prefix.contains("不") || prefix.contains("别") || prefix.contains("勿") { continue }
                    let suffixStart = m.range.location + m.range.length
                    let suffixLen = min(ns.length - suffixStart, 6)
                    let suffixRaw = ns.substring(with: NSRange(location: suffixStart, length: suffixLen))
                    if name.count <= 2, let first = suffixRaw.first, wordExtenders.contains(String(first)) {
                        continue
                    }
                    let suffix = String(suffixRaw.prefix(while: { !"，,。；;\n".contains($0) }))
                    if negative.contains(where: { suffix.contains($0) }) { continue }
                    consumedRanges.append(m.range)
                    hit = true
                    break
                }
                if hit { break }
            }
            if hit { flagged.append("\(name)($\(cost))") }
        }
        guard !flagged.isEmpty else { return nil }
        let limitNote = bankruptAt < 0 ? "（含信用卡透支额度，可用 $\(budgetLimit)）" : ""
        return "⚠️ 本地预算校验：当前只有 $\(dollars)\(limitNote)，买不起 \(flagged.joined(separator: "、"))；上面关于购买它的建议无效。"
    }

    /// Safety net for blind selection: if the answer recommends Small/Big while
    /// that blind is already over (active_blind is Boss), or recommends a blind
    /// different from the only selectable one, flag it locally.
    static func slotGuardNote(for advice: String, state: [String: Any]) -> String? {
        let jokers = state["jokers"] as? [[String: Any]] ?? []
        let jCount = jokers.count
        let jLimit = state["joker_limit"] as? Int ?? 5
        let freeJ = state["free_joker_slots"] as? Int ?? max(0, jLimit - jCount)
        guard freeJ <= 0 || ((state["state"] as? String) == "SHOP" && (state["free_consumable_slots"] as? Int ?? 1) <= 0) else { return nil }

        let packKind = state["pack_kind"] as? String ?? ""
        let stName = state["state"] as? String ?? ""
        if packKind == "BUFFOON_PACK" || stName == "BUFFOON_PACK" {
            guard freeJ <= 0 else { return nil }
            let cards = state["pack_cards"] as? [[String: Any]] ?? []
            let pickedCard = cards.first { c in
                let nm = c["name"] as? String ?? ""
                return !nm.isEmpty && advice.contains(nm)
            }
            let pickedIsNeg = (pickedCard?["edition"] as? String ?? "") == "Negative"
            if pickedIsNeg { return nil }
            let falselySaysFree = ["直接拿", "不占满", "直接选", "无需卖", "不用卖", "有空位", "还有空", "剩1格", "剩 1 格"].contains { advice.contains($0) }
            let acknowledgesFull = ["卖", "腾", "替换", "跳过"].contains { advice.contains($0) }
            if falselySaysFree || (pickedCard != nil && !acknowledgesFull) {
                return "⚠️ 本地槽位校验：小丑槽位已满（\(jCount)/\(jLimit)，剩余 0 格）！不能直接拿非负极小丑——请先卖 1 张非永恒小丑腾格，或者直接点「跳过」。"
            }
        } else if stName == "SHOP" {
            let falselySaysFree = ["直接买", "不占满", "无需卖", "不用卖"].contains { advice.contains($0) }
            if falselySaysFree {
                let shop = state["shop"] as? [[String: Any]] ?? []
                if freeJ <= 0 {
                    let mentionedFullJoker = shop.contains { it in
                        (it["slot"] as? String) == "joker"
                            && (it["edition"] as? String ?? "") != "Negative"
                            && !(it["name"] as? String ?? "").isEmpty
                            && advice.contains(it["name"] as? String ?? "")
                    }
                    if mentionedFullJoker {
                        return "⚠️ 本地槽位校验：小丑槽位已满（\(jCount)/\(jLimit)，剩余 0 格）！买非负极小丑前必须先卖 1 张非永恒小丑腾格。"
                    }
                }
                let cLimit = state["consumable_limit"] as? Int ?? 2
                let cCount = (state["consumables"] as? [[String: Any]] ?? []).count
                let freeC = state["free_consumable_slots"] as? Int ?? max(0, cLimit - cCount)
                if freeC <= 0 {
                    let mentionedFullCons = shop.contains { it in
                        (it["slot"] as? String) == "consumable"
                            && (it["edition"] as? String ?? "") != "Negative"
                            && !(it["name"] as? String ?? "").isEmpty
                            && advice.contains(it["name"] as? String ?? "")
                    }
                    if mentionedFullCons {
                        return "⚠️ 本地槽位校验：消耗品槽位已满（\(cCount)/\(cLimit)，剩余 0 格）！买商店塔罗/星球/幻灵前必须先用掉或卖掉 1 张腾格。"
                    }
                }
            }
        }
        return nil
    }

    static func actionGuardNote(for advice: String, state: [String: Any]) -> String? {
        guard (state["state"] as? String) == "SELECTING_HAND" else { return nil }
        let discards = state["discards_left"] as? Int ?? 0
        guard discards == 0 else { return nil }
        let saysDiscardAction = advice.contains("动作：弃牌") || advice.contains("动作: 弃牌")
            || (advice.contains("弃牌") && !advice.contains("出牌"))
        if saysDiscardAction {
            return "⚠️ 纠正：当前已无弃牌次数（弃牌=0）！选好下面这几张废牌后，请点蓝色「出牌」按钮过牌，不要点弃牌。"
        }
        return nil
    }

    static func blindGuardNote(for advice: String, state: [String: Any]) -> String? {
        guard (state["state"] as? String) == "BLIND_SELECT" else { return nil }
        var active = state["active_blind"] as? [String: Any]
        if active == nil, let choices = state["blind_choices"] as? [[String: Any]] {
            active = choices.first { ($0["available"] as? Bool) == true }
        }
        guard let active = active, let activeKind = active["kind"] as? String else { return nil }
        let activeName = active["blind_zh"] as? String ?? activeKind
        let pattern = "(?:选择打|直接打|选择跳过|打|跳过)\\s*(?:当前(?:的)?)?\\s*(小盲注|大盲注|(?i:Boss))"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = advice as NSString
        var mentioned = Set<String>()
        for m in regex.matches(in: advice, range: NSRange(location: 0, length: ns.length)) {
            let word = ns.substring(with: m.range(at: 1))
            if word == "小盲注" { mentioned.insert("Small") }
            else if word == "大盲注" { mentioned.insert("Big") }
            else { mentioned.insert("Boss") }
        }
        guard !mentioned.isEmpty, !mentioned.contains(activeKind) else { return nil }
        return "⚠️ 本地盲注校验：当前可选的是「\(activeName)」（\(activeKind)），不是上面写的盲注；已经击败/跳过的盲注不能再打，请忽略上面的选择。"
    }

    static func formatLocalAdvice(from dict: [String: Any], isStale: Bool = false) -> (title: String, body: String) {
        let state = dict["state"] as? String ?? ""
        let ante = dict["ante"] as? Int ?? 1
        let round = dict["round"] as? Int ?? 0
        let dollars = dict["dollars"] as? Int ?? 0
        let bankruptAt = dict["bankrupt_at"] as? Int ?? 0
        let budgetLimit = (dict["budget_limit"] as? Int) ?? (dollars - bankruptAt)
        let handsLeft = dict["hands_left"] as? Int ?? 0
        let discardsLeft = dict["discards_left"] as? Int ?? 0
        let chips = dict["chips"] as? Int ?? 0
        let blindChips = dict["blind_chips"] as? Int ?? 0
        let blindName = dict["blind_name"] as? String ?? ""
        let must5 = dict["must_play_5"] as? Bool ?? false
        let staleBanner = isStale ? "\n⏳ 游戏未运行或状态已停更（以下为上次记录）" : ""

        if state == "MENU" {
            return ("🃏 游戏在主菜单", "等待开局或读档…\(staleBanner)")
        }

        // Booster pack (BUFFOON_PACK / TAROT_PACK / PLANET_PACK / SPECTRAL_PACK / STANDARD_PACK)
        let packKind = dict["pack_kind"] as? String ?? ""
        if !packKind.isEmpty {
            let kindZh = dict["pack_kind_zh"] as? String ?? packKind
            let choices = dict["pack_choices"] as? Int ?? 1
            var lines: [String] = ["底注 \(ante) · \(kindZh) · 选 \(choices) 张 · 金钱 $\(dollars)"]
            let cards = dict["pack_cards"] as? [[String: Any]] ?? []

            if cards.isEmpty {
                lines.append("")
                lines.append("卡牌还在翻开中…稍等再按问 AI 快捷键。")
            }

            if let advice = dict["pack_advice"] as? [String: Any] {
                let picks = advice["picks"] as? [[String: Any]] ?? []
                let names = picks.compactMap { $0["display"] as? String ?? $0["name"] as? String }
                if !names.isEmpty {
                    lines.append("")
                    lines.append("🏆 推荐选：\(names.joined(separator: "、"))")
                }
                if let reason = advice["reason"] as? String, !reason.isEmpty {
                    lines.append("   理由：\(reason)")
                }
                // Only Joker cards (non-Negative) require free slots in booster packs;
                // Tarot / Planet / Spectral cards are used immediately.
                let jokerPicks = picks.filter { ($0["slot"] as? String) == "joker" }
                let needJokers = jokerPicks.filter { (($0["edition"] as? String) ?? "") != "Negative" }.count
                if let freeJ = dict["free_joker_slots"] as? Int, needJokers > freeJ {
                    let eternalCount = (dict["jokers"] as? [[String: Any]] ?? []).filter { ($0["eternal"] as? Bool) == true }.count
                    let eternalNote = eternalCount > 0 ? "（其中永恒小丑不可卖）" : ""
                    lines.append("⚠️ 推荐要拿 \(needJokers) 张小丑，只剩 \(freeJ) 格；选之前需先腾 \(needJokers - freeJ) 格\(eternalNote)")
                }
                if let topPick = picks.first, let topIdx = topPick["index"] as? Int,
                   let matchCard = cards.first(where: { ($0["index"] as? Int) == topIdx }),
                   (matchCard["needs_hand_select"] as? Bool) == true {
                    lines.append("ℹ️ 该牌需要先在手牌中选目标牌，请手动点选")
                }
                let ranked = advice["ranked"] as? [[String: Any]] ?? []
                if !ranked.isEmpty {
                    lines.append("")
                    lines.append("候选排序（本地启发式）：")
                    for (i, r) in ranked.enumerated() {
                        let name = r["display"] as? String ?? r["name"] as? String ?? "?"
                        let why = r["reason"] as? String ?? ""
                        lines.append(" \(i + 1). \(name)" + (why.isEmpty ? "" : " — \(why)"))
                    }
                }
                if let note = advice["note"] as? String, !note.isEmpty {
                    lines.append("")
                    lines.append("（\(note)）")
                }
            } else if !cards.isEmpty {
                lines.append("")
                lines.append("候选牌：")
                for (i, card) in cards.enumerated() {
                    let name = card["display"] as? String ?? card["name"] as? String ?? "?"
                    let desc = card["desc"] as? String ?? ""
                    let short = desc.count > 80 ? String(desc.prefix(80)) + "…" : desc
                    lines.append(" \(i + 1). \(name)" + (short.isEmpty ? "" : " — \(short)"))
                }
            }
            lines.append("")
            if (dict["pack_advice"] as? [String: Any]) == nil {
                lines.append("（按问 AI 快捷键复核；拿不准再定）\(staleBanner)")
            } else if !staleBanner.isEmpty {
                lines.append(staleBanner)
            }
            return ("🎁 开包判定（\(kindZh)）", lines.joined(separator: "\n"))
        }

        if state == "SELECTING_HAND" {
            let need = max(0, blindChips - chips)
            let unmodeled = dict["unmodeled_jokers"] as? [String] ?? []
            let bossKey = dict["boss_key"] as? String ?? ""
            let blindZh = dict["blind_zh"] as? String ?? ""
            let isBoss = !bossKey.isEmpty && bossKey != "bl_small" && bossKey != "bl_big"
            let forbiddenZh = dict["forbidden_hand_zh"] as? [String] ?? []
            let onlyHandZh = dict["only_hand_zh"] as? String ?? ""
            let flintActive = dict["flint_active"] as? Bool ?? false
            let bossWarnings = dict["boss_warnings"] as? [String] ?? []
            let hiddenCards = dict["hidden_cards"] as? Int ?? 0
            let strictVisible = dict["strict_visible_only"] as? Bool ?? false
            let bestPlays = dict["best_plays"] as? [[String: Any]] ?? []
            var lines: [String] = []
            lines.append("底注 \(ante) · 目标还差 \(need) 分 · 出牌 \(handsLeft) / 弃牌 \(discardsLeft) · $\(dollars)")
            if isStale { lines.append("⏳ 游戏未运行或状态已停更（以下为上次记录）") }
            if hiddenCards > 0 {
                lines.append(strictVisible ? "🙈 严格模式：已隐藏 \(hiddenCards) 张背面牌" : "👁 含 \(hiddenCards) 张背面牌（来自内存，可在设置开启严格模式）")
            }
            if must5 {
                lines.append("⚠️ 当前 Boss 限制：必须出满 5 张牌")
            }
            if isBoss && !blindZh.isEmpty {
                lines.append("⛔ \(blindZh)")
            }
            for w in bossWarnings {
                lines.append("⚠️ \(w)")
            }
            if !onlyHandZh.isEmpty {
                lines.append("   本回合只能继续出：\(onlyHandZh)")
            } else if !forbiddenZh.isEmpty {
                lines.append("   本回合已用过、不能再出：\(forbiddenZh.joined(separator: "、"))")
            }
            if flintActive {
                lines.append("   燧石效果已计入：基础筹码/倍率减半")
            }

            func formatPlayLine(_ p: [String: Any]) -> String {
                let cs = (p["cards"] as? [String] ?? []).joined(separator: " ")
                let hz = p["hand_zh"] as? String ?? (p["hand"] as? String ?? "")
                let sc = p["score"] as? Int ?? 0
                let ch = p["chips"] as? Double ?? Double(p["chips"] as? Int ?? 0)
                let mu = p["mult"] as? Double ?? Double(p["mult"] as? Int ?? 0)
                let chStr = ch == floor(ch) ? String(Int(ch)) : String(format: "%.1f", ch)
                let muStr = mu == floor(mu) ? String(Int(mu)) : String(format: "%.1f", mu)
                let breakdown = (ch > 0 && mu > 0) ? "\(chStr)×\(muStr)=\(sc)分" : "≈\(sc)分"
                var tags: [String] = []
                if (p["ox_risk"] as? Bool) == true { tags.append("⚠️清零") }
                if let tc = p["tooth_cost"] as? Int, tc > 0 { tags.append("-$\(tc)") }
                let tagStr = tags.isEmpty ? "" : " " + tags.joined(separator: " ")
                return "\(cs)（\(hz) \(breakdown)\(tagStr)）"
            }

            if let recAction = dict["recommended_action"] as? String,
               let recReason = dict["recommended_reason"] as? String,
               !recReason.isEmpty,
               recAction != "play" {
                let badge: String
                switch recAction {
                case "use_consumable": badge = "🪄 建议先用消耗品"
                case "hand_as_discard": badge = "🚨 无弃牌 · 点蓝色出牌过牌"
                default: badge = "🚨 建议先弃牌追大牌"
                }
                lines.append("")
                lines.append("\(badge)：\(recReason)")
            }

            if let ctips = dict["consumable_tips"] as? [String], !ctips.isEmpty {
                lines.append("")
                for ct in ctips {
                    lines.append("🪄 \(ct)")
                }
            }

            if let top = bestPlays.first {
                let cards = (top["cards"] as? [String] ?? []).joined(separator: " ")
                let handZh = top["hand_zh"] as? String ?? (top["hand"] as? String ?? "")
                let score = top["score"] as? Int ?? 0
                let ch = top["chips"] as? Double ?? Double(top["chips"] as? Int ?? 0)
                let mu = top["mult"] as? Double ?? Double(top["mult"] as? Int ?? 0)
                let chStr = ch == floor(ch) ? String(Int(ch)) : String(format: "%.1f", ch)
                let muStr = mu == floor(mu) ? String(Int(mu)) : String(format: "%.1f", mu)
                let detail = (ch > 0 && mu > 0) ? "\(chStr)×\(muStr) = \(score) 分" : "约 \(score) 分"
                var topTag = ""
                if (top["ox_risk"] as? Bool) == true { topTag += " ⚠️触发公牛清零" }
                if let tc = top["tooth_cost"] as? Int, tc > 0 { topTag += "（牙齿-$\(tc)）" }
                lines.append("")
                lines.append("🏆 最高分：\(cards)")
                lines.append("   \(handZh) · \(detail)\(topTag)")
                if score >= need && need > 0 && unmodeled.isEmpty {
                    lines.append("   ✅ 按固定加成估算也能一把过关！")
                }
                if let evNote = top["ev_note"] as? String, !evNote.isEmpty {
                    lines.append("   🎲 期望另计：\(evNote)")
                }
                if let rn = top["reorder_note"] as? String, !rn.isEmpty {
                    lines.append("   🔀 \(rn)")
                }
                if bestPlays.count > 1 {
                    lines.append("次选：\(formatPlayLine(bestPlays[1]))")
                }
                if bestPlays.count > 2 {
                    lines.append("备选：\(formatPlayLine(bestPlays[2]))")
                }
            } else {
                lines.append("")
                lines.append("⚠️ 当前手牌没有合法可出的牌型（Boss 限制/必须出满5张等）；请弃牌换牌型或按问 AI 快捷键。")
            }

            if let holdTip = dict["hold_tip"] as? String, !holdTip.isEmpty {
                lines.append("")
                lines.append("💰 \(holdTip)")
            }

            if let est = dict["pass_estimate"] as? [String: Any] {
                let topScore = est["top_score"] as? Int ?? 0
                let remainingNeed = est["remaining_need"] as? Int ?? 0
                let hands = est["hands_left"] as? Int ?? 1
                let requiredAvg = est["required_average"] as? Int ?? 0
                let guaranteed = est["guaranteed_now"] as? Bool ?? false
                let theoretical = est["theoretical_pass"] as? Bool ?? false
                let hasUnmodeled = est["has_unmodeled"] as? Bool ?? false
                let caveat = hasUnmodeled ? "（未含随机触发/未识别小丑，实际可能更高）" : ""
                lines.append("")
                if remainingNeed <= 0 {
                    lines.append("📊 过关预估：已经超过目标分")
                } else if guaranteed {
                    lines.append("📊 过关预估：本手最高分约 \(topScore) ≥ 还差 \(remainingNeed) → 本手可过" + caveat)
                } else if theoretical {
                    lines.append("📊 过关预估：本手约 \(topScore)，还剩 \(hands) 手；按本地分理论上够（每手平均需 \(requiredAvg)）" + caveat)
                } else {
                    lines.append("📊 过关预估：本手约 \(topScore)，还剩 \(hands) 手，按本地分不够（每手平均需 \(requiredAvg)）；需要换牌或靠随机加成" + caveat)
                }
            }

            if let mc = dict["mc_lookahead"] as? [String: Any],
               (mc["enabled"] as? Bool) == true,
               let summary = mc["summary"] as? String, !summary.isEmpty {
                let ms = mc["elapsed_ms"] as? Int ?? 0
                lines.append("🎯 \(summary)（\(ms)ms）")
            }

            if let draw = dict["draw_advice"] as? [String: Any] {
                let dtype = draw["type"] as? String ?? "听牌"
                let detail = draw["detail"] as? String ?? ""
                let outs = draw["outs"] as? Int ?? 0
                let discards = (draw["discard_labels"] as? [String] ?? []).joined(separator: " ")
                let prob = Int(((draw["prob"] as? Double) ?? 0) * 100)
                let mode = draw["action_mode"] as? String ?? "discard"
                let capped = (draw["serpent_capped"] as? Bool) == true ? "（毒蛇只补3张）" : ""
                let verb = mode == "hand_as_discard" ? "选废牌点蓝色「出牌」过牌" : "弃"
                var conflictTag = ""
                let recActionNow = dict["recommended_action"] as? String ?? "play"
                if let mc = dict["mc_lookahead"] as? [String: Any],
                   let mcAct = mc["best_action"] as? String,
                   (mcAct == "discard" || mcAct == "hand_as_discard"),
                   let mcIdx = mc["best_indices"] as? [Int],
                   let dIdx = draw["discard_indices"] as? [Int],
                   Set(mcIdx) != Set(dIdx) {
                    conflictTag = "（⚠️与上方蒙特卡洛方案不同，优先按 MC 选牌）"
                } else if recActionNow == "play" {
                    conflictTag = "（可选参考 · 当前直接出牌更省弃牌）"
                }
                lines.append("")
                lines.append("🎯 \(dtype)：\(detail)（牌堆剩 \(outs) 张）\(conflictTag)")
                lines.append("   \(verb) \(discards) → 摸中概率约 \(prob)%\(capped)")
            }

            if let burntReady = dict["burnt_ready"] as? Bool, burntReady {
                lines.append("")
                lines.append("🔥 烧焦小丑就绪：本回合第 1 次弃牌会永久升级该牌型！")
            }

            if let jtips = dict["joker_action_tips"] as? [String], !jtips.isEmpty {
                lines.append("")
                for jt in jtips {
                    lines.append("🧩 \(jt)")
                }
            }

            if let tip = dict["joker_order_tip"] as? String, !tip.isEmpty {
                lines.append("")
                lines.append("⚠️ \(tip)")
            }

            if let ctip = dict["card_order_tip"] as? String, !ctip.isEmpty {
                lines.append("")
                lines.append("↕️ \(ctip)")
            }

            if !unmodeled.isEmpty {
                lines.append("")
                lines.append("⚠️ 本地分未含：\(unmodeled.joined(separator: "、")) 的效果，仅作下限参考")
            }

            if let verify = Self.lastVerificationLine(dict) {
                lines.append("")
                lines.append(verify)
            }

            lines.append("")
            lines.append("（选牌快捷键抬起推荐出牌 · 弃牌快捷键抬起听牌弃牌 · 问 AI 快捷键深度分析）")
            let shortBlind = blindZh.components(separatedBy: "（").first ?? blindZh
            let titleBlind = shortBlind.isEmpty ? (blindName.isEmpty ? "对局中" : blindName) : shortBlind
            return ("⚡ 本地秒算（\(titleBlind)）", lines.joined(separator: "\n"))
        }

        if state == "GAME_OVER" {
            let jokers = (dict["jokers"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            let jokerText = jokers.isEmpty ? "无" : jokers.joined(separator: "、")
            let finalBlind = dict["blind_zh"] as? String ?? (dict["blind_name"] as? String ?? "")
            return ("💀 本局结束", "底注 \(ante) · 回合 \(round) · 金钱 $\(dollars)\n最终盲注：\(finalBlind.isEmpty ? "?" : finalBlind)\n最终小丑：\(jokerText)\n按 R 或主菜单再来一局；可点「览」查看构筑，或按问 AI 快捷键生成复盘。\(staleBanner)")
        }

        if state == "SHOP" {
            var lines: [String] = []
            let creditNote = bankruptAt < 0 ? "（信用卡额度：可花 $\(budgetLimit)）" : ""
            lines.append("底注 \(ante) · 商店 · 金钱 $\(dollars)\(creditNote)")
            if isStale { lines.append("⏳ 游戏未运行或状态已停更（以下为上次记录）") }
            let rerollCost = dict["reroll_cost"] as? Int ?? 0
            if rerollCost > 0 {
                lines.append("重掷费用：$\(rerollCost)" + (rerollCost > budgetLimit ? " ⛔买不起" : ""))
            }
            let jokerLimit = dict["joker_limit"] as? Int ?? 5
            let consLimit = dict["consumable_limit"] as? Int ?? 2
            let jokerCount = (dict["jokers"] as? [[String: Any]] ?? []).count
            let consCount = (dict["consumables"] as? [[String: Any]] ?? []).count
            lines.append("格子：小丑 \(jokerCount)/\(jokerLimit) · 消耗品 \(consCount)/\(consLimit)")
            if let bossZh = dict["upcoming_boss_zh"] as? String, !bossZh.isEmpty {
                lines.append("本底注 Boss：\(bossZh)")
            }
            if (dict["has_observatory"] as? Bool) == true {
                lines.append("🔭 天文台生效：槽内星球牌提供 ×1.5 倍率")
            }
            if (dict["is_plasma"] as? Bool) == true {
                lines.append("⚡ 等离子牌组：优先拿 +筹码")
            }

            if let arch = dict["archetype_report"] as? [String: Any],
               let topName = arch["top_name"] as? String, !topName.isEmpty {
                let topScore = arch["top_score"] as? Int ?? 0
                lines.append("🧭 流派匹配：\(topName)（适配度 \(topScore)）")
            }
            if let pivot = dict["pivot_advice"] as? [String: Any],
               (pivot["should_pivot"] as? Bool) == true,
               let reason = pivot["reason"] as? String, !reason.isEmpty {
                lines.append("🔄 转型建议：\(reason)")
            }

            if let shopTip = dict["shop_priority_tip"] as? String, !shopTip.isEmpty {
                lines.append("")
                lines.append(shopTip)
            }
            if let tip = dict["joker_order_tip"] as? String, !tip.isEmpty {
                lines.append("⚠️ \(tip)")
            }
            if let shop = dict["shop"] as? [[String: Any]], !shop.isEmpty {
                lines.append("货架：")
                for item in shop {
                    let nm = item["name"] as? String ?? "?"
                    let cost = item["cost"] as? Int ?? 0
                    let moneyOk = (item["money_ok"] as? Bool) ?? (cost <= budgetLimit)
                    let slotOk = (item["slot_ok"] as? Bool) ?? true
                    let ready = item["ready"] as? Bool
                    let canAfter = item["can_buy_after_selling"] as? Bool ?? false
                    let afterBuy = item["after_buy"] as? Int
                    let sellPlan = item["sell_plan"] as? [[String: Any]] ?? []
                    let sellRisky = item["sell_plan_risky"] as? Bool ?? false
                    let sellWarn = item["sell_plan_warning"] as? String ?? ""
                    var priceTag = ""
                    if let ready = ready {
                        if ready {
                            priceTag = " ✅可买" + (afterBuy.map { "，余$\($0)" } ?? "")
                        } else if canAfter && !sellPlan.isEmpty {
                            priceTag = sellRisky ? " ⚠️需先卖（核心）" : " 🔄需先卖"
                        } else if !moneyOk {
                            priceTag = " ⛔买不起"
                        } else if !slotOk {
                            priceTag = " ⛔格子已满"
                        } else {
                            priceTag = " ⛔不可买"
                        }
                    } else if !moneyOk {
                        priceTag = " ⛔买不起"
                    }
                    let ed = item["edition"] as? String ?? ""
                    let edTag = ed.isEmpty ? "" : " [\(BuildMenuBuilder.editionZh(ed))]"
                    let hardCond = item["hard_cond"] as? Bool ?? false
                    let shopScore = item["shop_score"] as? Int
                    let shopNote = item["shop_note"] as? String ?? ""
                    var ratingTag = ""
                    if hardCond {
                        ratingTag = " ⚠️难凑"
                    } else if let synBonus = item["synergy_bonus"] as? Int, synBonus <= -6 {
                        ratingTag = " 🚫反协同"
                    } else if let sc = shopScore, sc >= 32, (ready == true), (item["kind"] as? String) == "voucher" {
                        ratingTag = " 🔥T0必买"
                    } else if let sc = shopScore, sc >= 24, (ready == true) {
                        ratingTag = " ⭐推荐"
                    }
                    let synNote = item["synergy_note"] as? String ?? ""
                    let synTag = synNote.isEmpty ? "" : ((item["synergy_bonus"] as? Int ?? 0) < 0 ? " ⚠️\(synNote)" : " 🔗\(synNote)")
                    let desc = (item["desc"] as? String ?? "").replacingOccurrences(of: "\n", with: " ")
                    let shortDesc = desc.count > 90 ? String(desc.prefix(90)) + "…" : desc
                    let noteSuffix = (!shopNote.isEmpty && (hardCond || (shopScore ?? 0) >= 22)) ? " 〔\(shopNote)〕" : ""
                    lines.append("  • \(nm)\(edTag) ($\(cost))\(priceTag)\(ratingTag)\(synTag)\(noteSuffix)" + (shortDesc.isEmpty ? "" : " — \(shortDesc)"))
                    if let ready = ready, !ready, canAfter, !sellPlan.isEmpty {
                        let parts = sellPlan.map { p -> String in
                            let pn = p["name"] as? String ?? "?"
                            let pv = p["value"] as? Int ?? 0
                            return "\(pn)($\(pv))"
                        }
                        let warnSuffix = sellWarn.isEmpty ? "" : "（\(sellWarn)）"
                        lines.append("    ↳ 先卖 \(parts.joined(separator: "、"))，再买 \(nm)，余 $\(afterBuy ?? 0)\(warnSuffix)")
                    }
                }
            }
            if let verify = Self.lastVerificationLine(dict) {
                lines.append("")
                lines.append(verify)
            }
            lines.append("")
            lines.append("按问 AI 快捷键：买哪张 / 要不要刷新")
            return ("🛒 商店（插件已读取）", lines.joined(separator: "\n"))
        }

        if state == "BLIND_SELECT" {
            var lines: [String] = ["底注 \(ante) · 当前金钱 $\(dollars)"]
            if isStale { lines.append("⏳ 游戏未运行或状态已停更（以下为上次记录）") }
            let choices = dict["blind_choices"] as? [[String: Any]] ?? []
            let activeChoices = choices.filter { ($0["available"] as? Bool) == true }
            let futureChoices = choices.filter { ($0["available"] as? Bool) != true }
            let hasStateInfo = choices.contains { !(($0["state"] as? String ?? "").isEmpty) }

            if !hasStateInfo {
                // Compatibility with a state file written by an older coach.lua.
                if !choices.isEmpty {
                    lines.append("")
                    for ch in choices {
                        let kind = ch["kind"] as? String ?? ""
                        let blindZh = ch["blind_zh"] as? String ?? ""
                        let tagZh = ch["tag_zh"] as? String ?? ""
                        let chips = ch["chips"] as? Int ?? 0
                        let target = chips > 0 ? "（目标 \(chips) 分）" : ""
                        if kind == "Small" {
                            lines.append("• 小盲注\(target) → 跳过得：\(tagZh.isEmpty ? "无" : tagZh)")
                        } else if kind == "Big" {
                            lines.append("• 大盲注\(target) → 跳过得：\(tagZh.isEmpty ? "无" : tagZh)")
                        } else if kind == "Boss" {
                            lines.append("• Boss：\(blindZh)\(target)")
                        }
                    }
                }
                lines.append("")
                lines.append("⚠️ 盲注阶段数据缺失：请重启 Balatro 加载新版 Lua")
            } else {
                for ch in activeChoices {
                    let kind = ch["kind"] as? String ?? ""
                    let blindZh = ch["blind_zh"] as? String ?? ""
                    let tagZh = ch["tag_zh"] as? String ?? ""
                    let chips = ch["chips"] as? Int ?? 0
                    let target = chips > 0 ? "（目标 \(chips) 分）" : ""
                    lines.append("")
                    lines.append("▶ 当前可选：\(blindZh)\(target)")
                    if kind == "Boss" {
                        lines.append("   Boss 盲注，不能跳过；打完进入下一底注")
                    } else {
                        lines.append("   跳过可得：\(tagZh.isEmpty ? "无" : tagZh)")
                    }
                    if let badv = dict["blind_advice"] as? String, !badv.isEmpty {
                        lines.append("   \(badv)")
                    }
                }
                if activeChoices.isEmpty {
                    lines.append("")
                    lines.append("等待盲注选择状态更新…")
                }
                if !futureChoices.isEmpty {
                    lines.append("")
                    lines.append("后续盲注（还没轮到）：")
                    for ch in futureChoices {
                        let kind = ch["kind"] as? String ?? ""
                        let blindZh = ch["blind_zh"] as? String ?? ""
                        let tagZh = ch["tag_zh"] as? String ?? ""
                        let chips = ch["chips"] as? Int ?? 0
                        let target = chips > 0 ? "（目标 \(chips) 分）" : ""
                        if kind == "Small" {
                            lines.append("  • 小盲注\(target) → 跳过得：\(tagZh.isEmpty ? "无" : tagZh)")
                        } else if kind == "Big" {
                            lines.append("  • 大盲注\(target) → 跳过得：\(tagZh.isEmpty ? "无" : tagZh)")
                        } else if kind == "Boss" {
                            lines.append("  • 后续 Boss：\(blindZh)\(target)")
                        }
                    }
                }
            }

            if let pivot = dict["pivot_advice"] as? [String: Any],
               (pivot["should_pivot"] as? Bool) == true,
               let reason = pivot["reason"] as? String, !reason.isEmpty {
                lines.append("")
                lines.append("🔄 转型提示：\(reason)")
            }

            if let verify = Self.lastVerificationLine(dict) {
                lines.append("")
                lines.append(verify)
            }
            lines.append("")
            let activeKind = activeChoices.first?["kind"] as? String ?? ""
            if activeKind == "Boss" {
                lines.append("按问 AI 快捷键：现在只能打这个 Boss，复核打法")
            } else {
                lines.append("按问 AI 快捷键：打还是跳过当前可选盲注")
            }

            if let active = activeChoices.first {
                let fullName = active["blind_zh"] as? String ?? ""
                let shortName = fullName.components(separatedBy: "（").first ?? fullName
                return ("🎯 选盲注 · 当前：\(shortName)", lines.joined(separator: "\n"))
            }
            return ("🎯 选盲注（插件已读取）", lines.joined(separator: "\n"))
        }

        return ("🃏 插件已连接（\(state)）", "底注 \(ante) · 金钱 $\(dollars)\n出牌时会自动本地秒算；商店/盲注可按问 AI 快捷键分析。\(staleBanner)")
    }

    /// Pre-computed survival summary placed at the very top of the AI prompt
    /// so smaller/faster models don't miss lethal gaps, unused discards, or zero-power traps.
    static func survivalSummaryBlock(from stateJSON: String) -> String {
        guard let data = stateJSON.data(using: .utf8),
              let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return "（无状态摘要）"
        }
        let state = d["state"] as? String ?? ""
        let ante = d["ante"] as? Int ?? 1
        let round = d["round"] as? Int ?? 0
        let dollars = d["dollars"] as? Int ?? 0
        let stake = d["stake"] as? Int ?? 1
        let winAnte = d["win_ante"] as? Int ?? 8
        let deckName = d["deck_name"] as? String ?? ""
        let isPlasma = (d["is_plasma"] as? Bool) == true
        let hasObs = (d["has_observatory"] as? Bool) == true
        let tags = d["owned_tags"] as? [String] ?? []
        let jList = d["jokers"] as? [[String: Any]] ?? []
        let jCount = jList.count
        let jLimit = d["joker_limit"] as? Int ?? 5
        let freeJ = d["free_joker_slots"] as? Int ?? max(0, jLimit - jCount)
        let cCount = (d["consumables"] as? [[String: Any]] ?? []).count
        let cLimit = d["consumable_limit"] as? Int ?? 2
        let combat = d["combat_joker_count"] as? Int ?? jCount
        let fullTag = freeJ <= 0 ? "，已满！" : ""
        var header = "状态=\(state) · 底注\(ante)/\(winAnte)(回合\(round)) · $\(dollars) · 小丑槽位=\(jCount)/\(jLimit)（剩\(freeJ)格\(fullTag) · 其中即时战力\(combat)张） · 消耗品=\(cCount)/\(cLimit) · 难度=\(stake)"
        if !deckName.isEmpty { header += " · 牌组=\(deckName)" }
        if isPlasma { header += "（等离子：平衡筹码/倍率）" }
        var rows: [String] = [header]
        if hasObs { rows.append("优惠券：已购天文台（保留星球牌享 ×1.5 倍率！）") }
        if !tags.isEmpty { rows.append("已有标签：" + tags.joined(separator: "、")) }
        if let rt = d["round_targets"] as? [String: Any] {
            var rtParts: [String] = []
            if let v = rt["ancient_suit"] as? String, !v.isEmpty { rtParts.append("古代=\(v)") }
            if let s = rt["idol_suit"] as? String, let r = rt["idol_rank"] as? String, !s.isEmpty, !r.isEmpty { rtParts.append("偶像=\(s)\(r)") }
            if let v = rt["mail_rank"] as? String, !v.isEmpty { rtParts.append("邮寄=\(v)") }
            if let v = rt["castle_suit"] as? String, !v.isEmpty { rtParts.append("城堡=\(v)") }
            if let v = rt["to_do_hand"] as? String, !v.isEmpty { rtParts.append("待办=\(v)") }
            if !rtParts.isEmpty { rows.append("本回合特殊目标：" + rtParts.joined(separator: " · ")) }
        }
        if (d["cash_overflow"] as? Bool) == true && state == "SHOP" {
            rows.append("💸 现金充足/溢出（$\(dollars)）：别攒钱到死，缺核心时优先花钱找核心或升级星球！")
        }

        if state == "SELECTING_HAND" {
            let need = max(0, (d["blind_chips"] as? Int ?? 0) - (d["chips"] as? Int ?? 0))
            let hands = max(1, d["hands_left"] as? Int ?? 1)
            let discards = d["discards_left"] as? Int ?? 0
            let est = d["pass_estimate"] as? [String: Any]
            let topScore = est?["top_score"] as? Int ?? 0
            let reqAvg = est?["required_average"] as? Int ?? (need > 0 ? Int(ceil(Double(need) / Double(hands))) : 0)
            let canPass = est?["theoretical_pass"] as? Bool ?? (topScore * hands >= need)
            rows.append("本回合还差 \(need) 分 / 剩 \(hands) 手 → 每手至少需 \(reqAvg) 分 | 当前最佳一手约 \(topScore) 分 | 剩余弃牌 \(discards) 次")
            if discards == 0 {
                rows.append("🚫 剩余弃牌 = 0！严禁写「动作：弃牌」！如需换牌，必须写「点蓝色出牌按钮打掉废牌过牌」！")
            }
            if !canPass && need > 0 {
                rows.append("🚨 警告：连打当前小牌必死（\(topScore)×\(hands)=\(topScore * hands) < \(need)）！不要无脑抄 best_plays[0]，优先用消耗品或弃牌追大牌型！")
            } else if canPass && need > 0 && (d["recommended_action"] as? String ?? "play") == "play" {
                if topScore >= need {
                    rows.append("✅ 当前推荐一手直接过关，无需浪费弃牌追更大牌型！")
                } else {
                    rows.append("✅ 当前按推荐出牌理论可过（\(topScore)×\(hands) ≥ \(need)），默认直接出牌省弃牌！严禁只为凑大牌/更高均分浪费弃牌（除非 MC 过关率高 ≥20%）！")
                }
                if discards == 1 {
                    rows.append("⚠️ 仅剩 1 次弃牌，非必要别乱用，避免后面卡手站岗！")
                }
            }
            if let ra = d["recommended_action"] as? String,
               let rr = d["recommended_reason"] as? String, !rr.isEmpty {
                rows.append("本地策略判定：\(ra) — \(rr)")
            }
            if let ctips = d["consumable_tips"] as? [String], !ctips.isEmpty {
                rows.append("可用消耗品提醒：" + ctips.joined(separator: "；"))
            }
            if let top = (d["best_plays"] as? [[String: Any]])?.first,
               let rn = top["reorder_note"] as? String, !rn.isEmpty {
                rows.append("🔀 牌序提醒（关键！）：" + rn)
            }
            if let jtips = d["joker_action_tips"] as? [String], !jtips.isEmpty {
                rows.append("小丑被动/触发提醒：" + jtips.joined(separator: "；"))
            }
            if let mc = d["mc_lookahead"] as? [String: Any],
               (mc["enabled"] as? Bool) == true,
               let summary = mc["summary"] as? String, !summary.isEmpty {
                let mcLabels = (mc["best_labels"] as? [String] ?? []).joined(separator: " ")
                rows.append("多回合前瞻：" + summary + (mcLabels.isEmpty ? "" : " | 推荐具体选牌：[\(mcLabels)]"))
                if let mcAct = mc["best_action"] as? String,
                   (mcAct == "discard" || mcAct == "hand_as_discard"),
                   let mcIdx = mc["best_indices"] as? [Int],
                   let draw = d["draw_advice"] as? [String: Any],
                   let dIdx = draw["discard_indices"] as? [Int],
                   Set(mcIdx) != Set(dIdx) {
                    rows.append("🚫 注意：draw_advice 与蒙特卡洛最优方案冲突（可能弃掉钢铁/金卡/蜡封且胜率更低），严禁盲抄 draw_advice，请优先采用蒙特卡洛选牌：[\(mcLabels)]！")
                }
            }
        } else if state == "BLIND_SELECT" {
            if let badv = d["blind_advice"] as? String, !badv.isEmpty {
                rows.append("选盲注提醒：\(badv)")
            }
        } else if state == "SHOP" {
            if let shop = d["shop"] as? [[String: Any]] {
                let budgetLim = (d["budget_limit"] as? Int) ?? dollars
                for it in shop {
                    let nm = it["name"] as? String ?? "?"
                    let c = it["cost"] as? Int ?? 0
                    let ed = it["edition"] as? String ?? ""
                    if c == 0 && ed == "Negative" {
                        rows.append("🎁 必拿白嫖：货架有免费负极小丑「\(nm)」（$0，不占槽位，白嫖必拿！）")
                    } else if ed == "Negative" && c <= budgetLim && (it["slot"] as? String) == "joker" {
                        rows.append("🎁 高优先：货架有负极小丑「\(nm)」（$\(c)，不占槽位，强烈推荐拿！）")
                    } else if c == 0 {
                        rows.append("🎁 免费白嫖：货架有 $0 商品「\(nm)」，别错过！")
                    }
                }
            }
            if freeJ <= 0 {
                rows.append("🚫 小丑槽位已满（\(jCount)/\(jLimit)，剩余 0 格）！买**非负极**小丑前必须先卖 1 张非永恒小丑腾格（负极小丑不占槽位，可直接拿）！")
            } else if jCount < 4 {
                if let shop = d["shop"] as? [[String: Any]] {
                    let goodJokers = shop.filter {
                        ($0["slot"] as? String) == "joker" && ($0["ready"] as? Bool) == true
                            && ($0["hard_cond"] as? Bool) != true && ($0["shop_score"] as? Int ?? 0) >= 22
                    }.sorted { ($0["shop_score"] as? Int ?? 0) > ($1["shop_score"] as? Int ?? 0) }
                    if let topJ = goodJokers.first, let nm = topJ["name"] as? String {
                        let c = topJ["cost"] as? Int ?? 0
                        let note = topJ["shop_note"] as? String ?? "稳定百搭"
                        rows.append("🛒 空槽优先补战力（\(jCount)/\(jLimit)，剩 \(freeJ) 格）：货架「\(nm)」（$\(c)）可直接买（\(note)），别为低档利息空槽跳过！")
                    }
                }
            }
            if let stip = d["shop_priority_tip"] as? String, !stip.isEmpty {
                rows.append("商店策略提醒：" + stip.replacingOccurrences(of: "\n", with: "；"))
            }
        } else if state == "BUFFOON_PACK" || (d["pack_kind"] as? String) == "BUFFOON_PACK" {
            if freeJ <= 0 {
                let sellable = jList.filter { ($0["eternal"] as? Bool) != true }.compactMap { $0["name"] as? String }
                let sellHint = sellable.isEmpty ? "（全是永恒小丑，只能跳过）" : "可卖候选：" + sellable.joined(separator: "、")
                rows.append("🚫 小丑槽位已满（\(jCount)/\(jLimit)，剩余 0 格）！严禁写「直接拿/不占满」！除非是负极小丑，否则只能①明确先卖哪 1 张腾格再拿（\(sellHint)），或②直接跳过！")
            }
        }
        return rows.joined(separator: "\n")
    }

    /// Shrink noise fields in stateJSON before sending to the LLM so tokens drop
    /// and first-token latency improves without losing any decision-critical data.
    static func compactStateJSON(from stateJSON: String) -> String {
        guard let data = stateJSON.data(using: .utf8),
              var d = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return stateJSON
        }
        let state = d["state"] as? String ?? ""
        let mostPlayed = d["most_played_hand"] as? String ?? ""
        let onlyHand = d["only_hand"] as? String ?? ""
        if let hl = d["hand_levels"] as? [String: [String: Any]] {
            var slim: [String: [String: Any]] = [:]
            for (hname, info) in hl {
                let played = info["played"] as? Int ?? 0
                let level = info["level"] as? Int ?? 1
                if played > 0 || level > 1 || hname == mostPlayed || hname == onlyHand {
                    slim[hname] = info
                }
            }
            if !slim.isEmpty { d["hand_levels"] = slim }
        }
        if let plays = d["best_plays"] as? [[String: Any]] {
            d["best_plays"] = plays.map { p -> [String: Any] in
                var cp = p
                cp.removeValue(forKey: "scoring_indices")
                if (cp["ev_note"] as? String ?? "").isEmpty { cp.removeValue(forKey: "ev_note") }
                return cp
            }
        }
        if var mc = d["mc_lookahead"] as? [String: Any] {
            if let opts = mc["options"] as? [[String: Any]] {
                mc["options"] = opts.map { o -> [String: Any] in
                    var co = o
                    co.removeValue(forKey: "indices")
                    co.removeValue(forKey: "trials")
                    return co
                }
            }
            d["mc_lookahead"] = mc
        }
        if state == "SELECTING_HAND" {
            let ra = d["recommended_action"] as? String ?? "play"
            let est = d["pass_estimate"] as? [String: Any]
            let canPass = est?["theoretical_pass"] as? Bool ?? false
            let guaranteed = est?["guaranteed_now"] as? Bool ?? false
            let burntReady = d["burnt_ready"] as? Bool ?? false
            let mcAct = (d["mc_lookahead"] as? [String: Any])?["best_action"] as? String ?? ""
            let topOx = ((d["best_plays"] as? [[String: Any]])?.first?["ox_risk"] as? Bool) ?? false
            // Hide tempting draw_advice from LLM when already on pace to clear with play,
            // so it doesn't unnecessarily burn discards chasing bigger hands.
            if guaranteed || (ra == "play" && canPass && !burntReady && !topOx && mcAct != "discard" && mcAct != "hand_as_discard") {
                d.removeValue(forKey: "draw_advice")
            }
        }
        let dropKeys = ["signature", "timestamp", "deck_key", "hot_reload_error"]
        for k in dropKeys { d.removeValue(forKey: k) }
        if state != "SHOP" { d.removeValue(forKey: "shop") }
        let packKind = d["pack_kind"] as? String ?? ""
        if packKind.isEmpty {
            d.removeValue(forKey: "pack_cards")
            d.removeValue(forKey: "pack_advice")
            d.removeValue(forKey: "pack_kind")
            d.removeValue(forKey: "pack_kind_zh")
            d.removeValue(forKey: "pack_choices")
            d.removeValue(forKey: "pack_size")
        }
        for (k, v) in Array(d) {
            if let s = v as? String, s.isEmpty { d.removeValue(forKey: k) }
            else if let arr = v as? [Any], arr.isEmpty, k != "jokers", k != "hand", k != "consumables" {
                d.removeValue(forKey: k)
            }
        }
        guard let out = try? JSONSerialization.data(withJSONObject: d),
              let str = String(data: out, encoding: .utf8) else {
            return stateJSON
        }
        return str
    }

    static func analyzeStateText(
        stateJSON: String,
        recentMemory: [String],
        config: AppConfig,
        onPartial: (@MainActor (String) -> Void)? = nil
    ) async throws -> String {
        let key = config.effectiveAPIKey
        if key.isEmpty {
            throw CaptureError(message: "还没有设置 API Key。\n点浮窗右上角「⚙」填入 Gemini 或 OpenAI 兼容接口的 Key。")
        }
        try await ensureLocalRelay(config: config)

        let memoryBlock = recentMemory.isEmpty
            ? "（本局暂无历史建议）"
            : recentMemory.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        let survivalBlock = survivalSummaryBlock(from: stateJSON)
        let compactJSON = compactStateJSON(from: stateJSON)

        let prompt = """
        【⚠️ 生存与分差摘要（先看这里，禁止忽略）】
        \(survivalBlock)

        以下是《小丑牌（Balatro）》游戏内插件实时导出的 100% 准确 JSON 状态（不是截图，零识别误差）：
        \(compactJSON)

        【本局近期决策记忆（供保持构筑连贯）】
        \(memoryBlock)

        请重点结合：
        1. **逐张阅读 `jokers[].desc`、`consumables[].desc`、`shop[].desc`、`pack_cards[].desc` 里的游戏官方真实效果描述**，并结合 `hands_played`（本回合已出牌次数）和 `discards_used`（本回合已弃牌次数），主动识别任何“每回合第一次弃牌/第一次只出1张/手持触发/不打人头牌/连击重触发”等特殊机制（例如烧焦小丑、交易卡、DNA、第六感、男爵、黑板、蓝图、绿小丑等），不要忽略小丑牌自带的特殊打法！
        2. `hand_levels` 里的 `played`（累计出牌次数）与 `level`（牌型等级），判断本局主力流派；
        3. `upcoming_boss_zh`（即将面对的 Boss 限制）与当前金钱/小丑槽位；
        4. `deck_suits` / `deck_ranks`（真实剩余牌堆）。
        5. 确保剩余出牌次数足以过关，不要为了贪小丑特效把唯一能过关的大牌弃死。
        6. 若 `state` 是卡包状态（`pack_kind` 非空）：`pack_cards` 是当前已翻开的真实候选牌，`pack_advice` 是本地启发式排序（只作参考）。只能从 `pack_cards` 里选，按 `pack_choices` 的数量给出选择，禁止编造没出现的牌。
        7. 若 `unmodeled_jokers` 非空，说明 `best_plays` 的本地估算没有包含这些未识别小丑的倍率/触发效果，不能把它当精确分；请结合 `jokers[].desc` 自行修正判断，并向用户说明不确定处。
        8. `last_verification` 是上一手实机得分与本地估算的对账结果（`actual` / `predicted` / `diff`）。若偏差大，说明本地估算不完整，回答时降低对本地分数的信任，并以实机表现和官方描述为准。
        9. 若 `state` 是商店：`dollars` 是现金（有信用卡时可用额度为 `budget_limit`）；`shop[].ready` / `sell_plan` / `after_buy` 是本地已核对预算与格子的合法方案。只能按合法方案推荐：`ready=true` 直接买；`ready=false` 但 `can_buy_after_selling=true` 时必须先卖 `sell_plan` 列出的牌再买；两者都不是就不能推荐买。`reroll_cost` 需 `budget_limit >= reroll_cost`；余额按 `after_buy` 写或自己算对。
        10. 若 `state` 是 BLIND_SELECT：`active_blind` 是当前唯一可操作的盲注（`available = true`）；`blind_choices` 已经过滤掉 Defeated/Skipped，只保留当前可选和后续 Upcoming。绝不能建议打已经击败或跳过的盲注；如果 `active_blind.kind == "Boss"`，直接建议打这个 Boss（不能跳过 Boss）。
        11. 若 `state` 是 SELECTING_HAND：`blind_zh` 是当前盲注/限制；`forbidden_hands` / `forbidden_hand_zh` 是本回合 Boss 禁止的牌型，`only_hand_zh` 是唯一允许的牌型（嘴巴 Boss）。`best_plays` 已经按限制过滤，严禁推荐被禁牌型；若 `discards_left == 0`，**严禁建议点弃牌**，如需换牌必须明确写「选废牌后点蓝色「出牌」按钮过牌」。
        12. 若 `state` 是 GAME_OVER：不要给下一步操作，直接输出本局复盘，用三行短段落：`死因：…`（打到了哪个盲注/Boss、限制、构筑或经济问题）、`关键失误：…`（2-3 条，结合最终小丑、牌型等级、Boss）、`下局改进：…`（≤3 条）。总字数 ≤220 字；不要编造状态里没有的牌或数据。
        13. 若 `state` 是开包状态：`pack_cards[].slot` / `slot_ok` 与 `free_joker_slots` / `free_consumable_slots` 已给出；**切勿把 `combat_joker_count` 当成已占槽位数！实际已占槽位 = `jokers.length` = `joker_limit - free_joker_slots`**。推荐的非负极小丑若 `slot_ok=false`（或 `free_joker_slots == 0`），**严禁说「直接拿/不占满」**，必须明确说明先卖哪张非永恒小丑腾格，或建议直接跳过。多张选择时合计格数不能超过剩余。
        14. 对局中 `pass_estimate` 是本地最高分与剩余出牌数的过关预估，不是保证；`mc_lookahead` 是基于真实剩余牌堆的多回合蒙特卡洛前瞻（共同随机数模拟各行动过关率），无未识别小丑时可作为重要参考，但 `has_unmodeled=true` 或随机触发时仍需结合小丑描述综合判断；当 `recommended_action == "play"` 且 `theoretical_pass == true` 时，默认直接出牌省弃牌，不要只因 `avg_total` 更高就建议弃牌凑大牌。
        15. 若 `pivot_advice.should_pivot == true`（当前主力牌型与小丑不搭、牌组不支持或被 `upcoming_boss_zh` 死克），在商店/选盲注/天体包决策中必须明确提醒转向 `pivot_advice.target_hand_zh`，并优先替换 `pivot_advice.drop_candidates` 里的冲突/废槽小丑。

        若 `state` 是 GAME_OVER，按第 12 条输出复盘；否则用极简中文直接告诉我这一步最优决策（≤130字）：
        - 商店：买什么 / 卖什么 / 刷新 / 跳过 + 一句话理由
        - 选盲注：打还是跳过当前可选盲注 + 一句话理由
        - 对局中：直接给行动（出牌/弃牌、具体牌、≤5张）+ 一句话理由（小丑顺序有问题时顺便提醒）
        - 卡包：从 `pack_cards` 中选第几张 / 哪张（必要时跳过）+ 一句话理由
        """

        switch config.provider {
        case .gemini:
            return try await callGeminiText(userText: prompt, apiKey: key, config: config)
        case .openaiCompatible:
            if let onPartial = onPartial {
                return try await callOpenAITextStreaming(userText: prompt, apiKey: key, config: config, onPartial: onPartial)
            }
            return try await callOpenAIText(userText: prompt, apiKey: key, config: config)
        }
    }

    private static func callGeminiText(userText: String, apiKey: String, config: AppConfig) async throws -> String {
        let primaryModel = config.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "gemini-2.5-flash" : config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawBase = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = rawBase.isEmpty ? "https://generativelanguage.googleapis.com" : rawBase.trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        var attempts: [(model: String, delayNs: UInt64, isFallback: Bool)] = [
            (primaryModel, 0, false)
        ]
        if primaryModel != "gemini-2.5-flash" {
            attempts.append(("gemini-2.5-flash", 200_000_000, true))
        } else {
            attempts.append((primaryModel, 800_000_000, false))
        }

        var lastError: Error = CaptureError(message: "Gemini 接口请求失败。")
        for attempt in attempts {
            if attempt.delayNs > 0 { try? await Task.sleep(nanoseconds: attempt.delayNs) }
            guard let url = URL(string: "\(base)/v1beta/models/\(attempt.model):generateContent?key=\(apiKey)") else {
                throw CaptureError(message: "Gemini URL 配置无效。")
            }
            let body: [String: Any] = [
                "systemInstruction": ["parts": [["text": systemPrompt]]],
                "contents": [["parts": [["text": userText]]]],
                "generationConfig": ["temperature": 0.2, "maxOutputTokens": 2500]
            ]
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 12
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)

            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if status >= 200 && status < 300 {
                    guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let candidates = json["candidates"] as? [[String: Any]],
                          let content = candidates.first?["content"] as? [String: Any],
                          let parts = content["parts"] as? [[String: Any]] else {
                        throw CaptureError(message: "无法解析 Gemini 返回内容。")
                    }
                    let text = parts.compactMap { $0["text"] as? String }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    if text.isEmpty { return "（模型没有返回文字）" }
                    return attempt.isFallback ? "\(text)\n（主模型拥堵/超时，已自动切换 \(attempt.model)）" : text
                }
                let errText = String(data: data, encoding: .utf8) ?? ""
                lastError = CaptureError(message: "Gemini 接口报错 (HTTP \(status)):\n\(String(errText.prefix(260)))")
                if status != 503 && status != 429 && status != 500 { throw lastError }
            } catch let err as URLError {
                if err.code == .cancelled { throw err }
                lastError = err
                // Timeout / transient network issue -> immediately try fallback model
                continue
            }
        }
        throw lastError
    }

    private static func isLocalRelay(_ config: AppConfig) -> Bool {
        guard config.provider == .openaiCompatible,
              let url = URL(string: config.baseURL),
              url.port == 8791,
              let host = url.host else { return false }
        return ["127.0.0.1", "localhost", "::1"].contains(host)
    }

    private static func relayScriptPath() -> String {
        ProcessInfo.processInfo.environment["BALATRO_COACH_RELAY_SCRIPT"]
            ?? (NSHomeDirectory() + "/Desktop/test/workbuddy-quota/tools/relay.sh")
    }

    private static func localRelayHealthURL(for config: AppConfig) -> URL? {
        guard isLocalRelay(config), let base = URL(string: config.baseURL) else { return nil }
        var comps = URLComponents()
        comps.scheme = base.scheme ?? "http"
        comps.host = base.host
        comps.port = base.port
        comps.path = "/health"
        return comps.url
    }

    /// Before AI calls on the local WorkBuddy relay: verify it is healthy, and
    /// if it is simply not running, start it through tools/relay.sh. A 503 means
    /// the bridge is up but its WorkBuddy credential is missing (the user must
    /// re-authorize), so that case gets a clear message instead of a spawn loop.
    static func ensureLocalRelay(config: AppConfig) async throws {
        guard let healthURL = localRelayHealthURL(for: config) else { return }
        let key = config.effectiveAPIKey

        func probe() async -> (status: Int, body: Data)? {
            var req = URLRequest(url: healthURL)
            req.timeoutInterval = 2.5
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                return ((resp as? HTTPURLResponse)?.statusCode ?? 0, data)
            } catch {
                return nil
            }
        }

        func describeFailure(_ result: (status: Int, body: Data)?) -> CaptureError {
            guard let result = result else {
                return CaptureError(message: "本地反代没有响应（\(healthURL.absoluteString)）。\n请确认 tools/relay.sh 可以正常启动。")
            }
            if result.status == 503 {
                return CaptureError(message: "本地反代已启动，但没有可用的 WorkBuddy 凭据。\n请重新登录 WorkBuddy，或重新做一次反代设备授权后重试。")
            }
            if result.status == 401 || result.status == 403 {
                return CaptureError(message: "本地反代拒绝了 API Key（HTTP \(result.status)）。\n请检查 Base URL 与 API Key 是否和本机 relay 配置一致。")
            }
            let text = String(data: result.body, encoding: .utf8) ?? ""
            return CaptureError(message: "本地反代异常（HTTP \(result.status)）：\n\(String(text.prefix(200)))")
        }

        var result = await probe()
        if let result = result, result.status == 200 { return }
        if let result = result, result.status == 503 || result.status == 401 || result.status == 403 {
            throw describeFailure(result)
        }

        let script = relayScriptPath()
        guard FileManager.default.isExecutableFile(atPath: script) else {
            throw CaptureError(message: "本地反代没有运行，且找不到启动脚本：\n\(script)\n可用环境变量 BALATRO_COACH_RELAY_SCRIPT 指定 relay.sh 的位置。")
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
        proc.arguments = ["-lc", "exec \"$1\" serve", "--", script]
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:" + (env["PATH"] ?? "")
        proc.environment = env
        let errPipe = Pipe()
        proc.standardError = errPipe
        proc.standardOutput = Pipe()
        do {
            try proc.run()
        } catch {
            throw CaptureError(message: "启动本地反代失败：\(error.localizedDescription)")
        }
        proc.waitUntilExit()

        for _ in 0..<20 {
            try? await Task.sleep(nanoseconds: 500_000_000)
            result = await probe()
            if let result = result, result.status == 200 { return }
            if let result = result, result.status == 503 || result.status == 401 || result.status == 403 {
                throw describeFailure(result)
            }
        }
        let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let suffix = errText.isEmpty ? "" : "\n\(String(errText.prefix(200)))"
        throw CaptureError(message: "本地反代启动后仍没有响应。\(suffix)")
    }

    private static func relayHint(for config: AppConfig) -> String {
        if let url = URL(string: config.baseURL),
           url.port == 8791,
           let host = url.host,
           ["127.0.0.1", "localhost", "::1"].contains(host) {
            return "\n（本地反代未就绪：请先在 WorkBuddy 客户端重新登录）"
        }
        return ""
    }

    private static func callOpenAIText(userText: String, apiKey: String, config: AppConfig) async throws -> String {
        let model = config.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "gpt-4o-mini" : config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawBase = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        var base = rawBase.isEmpty ? "https://api.openai.com/v1" : rawBase.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !base.hasSuffix("/chat/completions") { base += "/chat/completions" }
        guard let url = URL(string: base) else { throw CaptureError(message: "API Base URL 配置无效。") }

        let body: [String: Any] = [
            "model": model,
            "temperature": 0.2,
            "max_tokens": 1600,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userText]
            ]
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status >= 200 && status < 300 else {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw CaptureError(message: "接口报错 (HTTP \(status)):\n\(String(text.prefix(260)))\(relayHint(for: config))")
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any] else {
            throw CaptureError(message: "无法解析接口返回内容。")
        }
        let content = (message["content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !content.isEmpty { return content }
        let reasoning = (message["reasoning_content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !reasoning.isEmpty { return "（模型思考后未输出正文，建议调大输出上限或切换 deepseek-v4-pro）\n" + String(reasoning.prefix(240)) }
        throw CaptureError(message: "无法解析接口返回内容。")
    }

    private static func callOpenAITextStreaming(
        userText: String,
        apiKey: String,
        config: AppConfig,
        onPartial: @escaping @MainActor (String) -> Void
    ) async throws -> String {
        let model = config.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "gpt-4o-mini" : config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawBase = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        var base = rawBase.isEmpty ? "https://api.openai.com/v1"
            : rawBase.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !base.hasSuffix("/chat/completions") { base += "/chat/completions" }
        guard let url = URL(string: base) else { throw CaptureError(message: "API Base URL 配置无效。") }

        let body: [String: Any] = [
            "model": model,
            "temperature": 0.2,
            "max_tokens": 1600,
            "stream": true,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userText]
            ]
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 90
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, resp) = try await URLSession.shared.bytes(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status >= 200 && status < 300 else {
            var text = ""
            for try await line in bytes.lines {
                text += line + "\n"
                if text.count > 700 { break }
            }
            throw CaptureError(message: "接口报错 (HTTP \(status)):\n\(String(text.prefix(260)))\(relayHint(for: config))")
        }

        var accumulated = ""
        var rawNonSSE = ""
        var reasoningChars = 0
        var sawSSE = false
        for try await line in bytes.lines {
            if Task.isCancelled { throw CancellationError() }
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }

            if trimmed.hasPrefix("data:") {
                sawSSE = true
                let payload = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                if payload == "[DONE]" { break }
                guard let data = payload.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                if let errorObj = json["error"] as? [String: Any] {
                    let message = errorObj["message"] as? String ?? "未知错误"
                    throw CaptureError(message: "接口流式返回错误：\(message)")
                }
                if let choices = json["choices"] as? [[String: Any]],
                   let delta = choices.first?["delta"] as? [String: Any] {
                    if let piece = delta["content"] as? String, !piece.isEmpty {
                        accumulated += piece
                        await onPartial(accumulated)
                    } else if let rpiece = delta["reasoning_content"] as? String, !rpiece.isEmpty, accumulated.isEmpty {
                        reasoningChars += rpiece.count
                        await onPartial("正在推理思考中…（已生成 \(reasoningChars) 字思考）")
                    }
                }
            } else if !sawSSE {
                // Buffer plain JSON bodies in case a gateway ignores stream=true and pretty-prints JSON.
                rawNonSSE += trimmed + "\n"
            }
        }
        if !sawSSE && accumulated.isEmpty && !rawNonSSE.isEmpty,
           let data = rawNonSSE.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let choices = json["choices"] as? [[String: Any]],
           let message = choices.first?["message"] as? [String: Any] {
            if let content = message["content"] as? String, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                accumulated = content
                await onPartial(accumulated)
            } else if let reasoning = message["reasoning_content"] as? String, !reasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                accumulated = "（模型思考后未输出正文，建议调大输出上限）\n" + String(reasoning.prefix(240))
                await onPartial(accumulated)
            }
        }

        let final = accumulated.trimmingCharacters(in: .whitespacesAndNewlines)
        return final.isEmpty ? "（模型没有返回文字）" : final
    }

    static func analyze(jpegData: Data, config: AppConfig) async throws -> String {
        let key = config.effectiveAPIKey
        if key.isEmpty {
            throw CaptureError(message: "还没有设置 API Key。\n点浮窗右上角「⚙」填入 Gemini 或 OpenAI 兼容接口的 Key。")
        }
        try await ensureLocalRelay(config: config)

        let b64 = jpegData.base64EncodedString()
        switch config.provider {
        case .gemini:
            return try await callGemini(base64JPEG: b64, apiKey: key, config: config)
        case .openaiCompatible:
            return try await callOpenAICompatible(base64JPEG: b64, apiKey: key, config: config)
        }
    }

    private static func callGemini(base64JPEG: String, apiKey: String, config: AppConfig) async throws -> String {
        let primaryModel = config.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "gemini-2.5-flash" : config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawBase = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = rawBase.isEmpty ? "https://generativelanguage.googleapis.com" : rawBase.trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        // Build attempt list: primary -> wait & retry primary -> fallback gemini-2.5-flash if different
        var attempts: [(model: String, delayNs: UInt64, isFallback: Bool)] = [
            (primaryModel, 0, false),
            (primaryModel, 1_200_000_000, false)
        ]
        if primaryModel != "gemini-2.5-flash" {
            attempts.append(("gemini-2.5-flash", 400_000_000, true))
        }

        var lastError: Error = CaptureError(message: "Gemini 接口请求失败。")

        for attempt in attempts {
            if attempt.delayNs > 0 {
                try? await Task.sleep(nanoseconds: attempt.delayNs)
            }
            guard let url = URL(string: "\(base)/v1beta/models/\(attempt.model):generateContent?key=\(apiKey)") else {
                throw CaptureError(message: "Gemini URL 配置无效。")
            }

            let body: [String: Any] = [
                "systemInstruction": [
                    "parts": [["text": systemPrompt]]
                ],
                "contents": [
                    [
                        "parts": [
                            ["text": "请分析当前 Balatro 截图，告诉我这一步最优怎么操作。"],
                            ["inlineData": ["mimeType": "image/jpeg", "data": base64JPEG]]
                        ]
                    ]
                ],
                "generationConfig": [
                    "temperature": 0.2,
                    "maxOutputTokens": 2500
                ]
            ]

            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 40
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)

            let (data, resp) = try await URLSession.shared.data(for: req)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if status >= 200 && status < 300 {
                guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let candidates = json["candidates"] as? [[String: Any]],
                      let content = candidates.first?["content"] as? [String: Any],
                      let parts = content["parts"] as? [[String: Any]] else {
                    throw CaptureError(message: "无法解析 Gemini 返回内容。")
                }
                let text = parts.compactMap { $0["text"] as? String }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty { return "（模型没有返回文字）" }
                if attempt.isFallback {
                    return "\(text)\n（主模型拥堵，本次自动切换 \(attempt.model)）"
                }
                return text
            }

            let errText = String(data: data, encoding: .utf8) ?? ""
            lastError = CaptureError(message: "Gemini 接口报错 (HTTP \(status)):\n\(String(errText.prefix(260)))")
            // Only retry / fallback on transient overload or rate limit
            if status != 503 && status != 429 && status != 500 {
                throw lastError
            }
        }
        throw lastError
    }

    private static func callOpenAICompatible(base64JPEG: String, apiKey: String, config: AppConfig) async throws -> String {
        let model = config.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "gpt-4o-mini" : config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawBase = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        var base = rawBase.isEmpty ? "https://api.openai.com/v1" : rawBase.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !base.hasSuffix("/chat/completions") {
            base += "/chat/completions"
        }
        guard let url = URL(string: base) else {
            throw CaptureError(message: "API Base URL 配置无效。")
        }

        let body: [String: Any] = [
            "model": model,
            "temperature": 0.2,
            "max_tokens": 1600,
            "messages": [
                ["role": "system", "content": systemPrompt],
                [
                    "role": "user",
                    "content": [
                        ["type": "text", "text": "请分析当前 Balatro 截图，告诉我这一步最优怎么操作。"],
                        ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(base64JPEG)"]]
                    ]
                ]
            ]
        ]

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 40
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status >= 200 && status < 300 else {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw CaptureError(message: "接口报错 (HTTP \(status)):\n\(String(text.prefix(260)))\(relayHint(for: config))")
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any] else {
            throw CaptureError(message: "无法解析接口返回内容。")
        }
        let content = (message["content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !content.isEmpty { return content }
        let reasoning = (message["reasoning_content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !reasoning.isEmpty { return "（模型思考后未输出正文，建议调大输出上限或切换 deepseek-v4-pro）\n" + String(reasoning.prefix(240)) }
        throw CaptureError(message: "无法解析接口返回内容。")
    }
}

// MARK: - Carbon Global Hotkeys

final class HotkeyManager {
    private var hotKeyRefs: [EventHotKeyRef?] = []
    private var eventHandler: EventHandlerRef?
    private var handlers: [UInt32: () -> Void] = [:]
    private var nextID: UInt32 = 1

    static let shared = HotkeyManager()
    private init() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ -> OSStatus in
                var hkID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hkID
                )
                if status == noErr {
                    DispatchQueue.main.async {
                        HotkeyManager.shared.handlers[hkID.id]?()
                    }
                }
                return noErr
            },
            1,
            &eventType,
            nil,
            &eventHandler
        )
    }

    func unregisterAll() {
        for ref in hotKeyRefs {
            if let ref = ref {
                UnregisterEventHotKey(ref)
            }
        }
        hotKeyRefs.removeAll()
        handlers.removeAll()
    }

    func register(keyCode: UInt32, modifiers: UInt32, action: @escaping () -> Void) {
        let id = nextID
        nextID += 1
        handlers[id] = action
        var ref: EventHotKeyRef?
        let hkID = EventHotKeyID(signature: OSType(0x424C5452), id: id) // 'BLTR'
        RegisterEventHotKey(keyCode, modifiers, hkID, GetApplicationEventTarget(), 0, &ref)
        hotKeyRefs.append(ref)
    }
}

// MARK: - Lightweight Markdown Rendering

enum MarkdownRenderer {
    private static let whiteText = NSColor.white.withAlphaComponent(0.95)

    static func render(_ text: String, fontSize: CGFloat = 13.5) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let lines = text.components(separatedBy: "\n")
        var inCodeBlock = false
        let baseFont = NSFont.systemFont(ofSize: fontSize, weight: .regular)

        for (idx, line) in lines.enumerated() {
            if idx > 0 { out.append(NSAttributedString(string: "\n")) }
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                inCodeBlock.toggle()
                continue
            }
            if inCodeBlock {
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedSystemFont(ofSize: fontSize - 1, weight: .regular),
                    .foregroundColor: whiteText,
                    .backgroundColor: NSColor.white.withAlphaComponent(0.08),
                ]
                out.append(NSAttributedString(string: "  " + line, attributes: attrs))
                continue
            }

            var content = line
            var font = baseFont
            var color = whiteText
            if trimmed.hasPrefix("### ") {
                content = String(trimmed.dropFirst(4))
                font = NSFont.systemFont(ofSize: fontSize + 0.5, weight: .semibold)
            } else if trimmed.hasPrefix("## ") {
                content = String(trimmed.dropFirst(3))
                font = NSFont.systemFont(ofSize: fontSize + 1, weight: .bold)
            } else if trimmed.hasPrefix("# ") {
                content = String(trimmed.dropFirst(2))
                font = NSFont.systemFont(ofSize: fontSize + 2, weight: .bold)
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("• ") {
                content = "  • " + String(trimmed.dropFirst(2))
            } else if trimmed.hasPrefix("> ") {
                content = String(trimmed.dropFirst(2))
                color = NSColor.white.withAlphaComponent(0.7)
            }
            appendInline(content, font: font, color: color, to: out)
        }

        let para = NSMutableParagraphStyle()
        para.lineSpacing = 3
        para.paragraphSpacing = 2
        if out.length > 0 {
            out.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: out.length))
        }
        return out
    }

    private static func appendInline(_ text: String, font: NSFont, color: NSColor, to out: NSMutableAttributedString) {
        guard let regex = try? NSRegularExpression(pattern: "(\\*\\*[^*\\n]+\\*\\*)|(`[^`\\n]+`)") else {
            out.append(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color]))
            return
        }
        let ns = text as NSString
        var cursor = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            if match.range.location > cursor {
                let plain = ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                out.append(NSAttributedString(string: plain, attributes: [.font: font, .foregroundColor: color]))
            }
            let token = ns.substring(with: match.range)
            if token.hasPrefix("**"), token.hasSuffix("**"), token.count >= 4 {
                let inner = String(token.dropFirst(2).dropLast(2))
                let bold = NSFont.systemFont(ofSize: font.pointSize, weight: .semibold)
                out.append(NSAttributedString(string: inner, attributes: [.font: bold, .foregroundColor: color]))
            } else if token.hasPrefix("`"), token.hasSuffix("`"), token.count >= 2 {
                let inner = String(token.dropFirst().dropLast())
                let mono = NSFont.monospacedSystemFont(ofSize: font.pointSize - 0.5, weight: .regular)
                out.append(NSAttributedString(string: inner, attributes: [
                    .font: mono,
                    .foregroundColor: color,
                    .backgroundColor: NSColor.white.withAlphaComponent(0.1),
                ]))
            } else {
                out.append(NSAttributedString(string: token, attributes: [.font: font, .foregroundColor: color]))
            }
            cursor = match.range.location + match.range.length
        }
        if cursor < ns.length {
            let rest = ns.substring(from: cursor)
            out.append(NSAttributedString(string: rest, attributes: [.font: font, .foregroundColor: color]))
        }
    }
}

// MARK: - Current Build Menu (menu bar + HUD)

enum BuildMenuBuilder {
    static func editionZh(_ edition: String) -> String {
        switch edition {
        case "Polychrome": return "多彩"
        case "Holo": return "全息"
        case "Foil": return "闪箔"
        case "Negative": return "负极"
        default: return edition
        }
    }

    static func handZh(_ name: String) -> String {
        switch name {
        case "High Card": return "高牌"
        case "Pair": return "对子"
        case "Two Pair": return "两对"
        case "Three of a Kind": return "三条"
        case "Straight": return "顺子"
        case "Flush": return "同花"
        case "Full House": return "葫芦"
        case "Four of a Kind": return "四条"
        case "Straight Flush": return "同花顺"
        case "Five of a Kind": return "五条"
        case "Flush House": return "同花葫芦"
        case "Flush Five": return "五条同花"
        default: return name
        }
    }

    static func infoItem(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private static func clipped(_ text: String, limit: Int) -> String {
        let oneLine = text.replacingOccurrences(of: "\n", with: " ")
        return oneLine.count > limit ? String(oneLine.prefix(limit)) + "…" : oneLine
    }

    static func summaryItem(from dict: [String: Any]?) -> NSMenuItem {
        guard let dict = dict else {
            return infoItem("暂无插件状态（用 start_modded.sh 启动游戏）")
        }
        let ante = dict["ante"] as? Int ?? 0
        let round = dict["round"] as? Int ?? 0
        let dollars = dict["dollars"] as? Int ?? 0
        let deckTotal = dict["deck_total"] as? Int ?? 0
        return infoItem("底注 \(ante) · 回合 \(round) · $\(dollars) · 牌堆 \(deckTotal) 张")
    }

    static func overviewItems(from dict: [String: Any]) -> [NSMenuItem] {
        var items: [NSMenuItem] = []

        // 当前小丑牌
        let jokers = dict["jokers"] as? [[String: Any]] ?? []
        let jokerParent = NSMenuItem(title: "当前小丑牌（\(jokers.count)）", action: nil, keyEquivalent: "")
        let jokerMenu = NSMenu(title: "当前小丑牌")
        if jokers.isEmpty {
            jokerMenu.addItem(infoItem("当前没有小丑牌"))
        } else {
            for (i, j) in jokers.enumerated() {
                let name = j["name"] as? String ?? "?"
                let edition = j["edition"] as? String ?? ""
                let desc = clipped(j["desc"] as? String ?? "", limit: 64)
                var title = "\(i + 1). \(name)"
                if !edition.isEmpty { title += " [\(editionZh(edition))]" }
                if !desc.isEmpty { title += " — \(desc)" }
                jokerMenu.addItem(infoItem(title))
            }
        }
        jokerParent.submenu = jokerMenu
        jokerParent.isEnabled = true
        items.append(jokerParent)

        // 消耗品 / 塔罗牌
        let consumables = dict["consumables"] as? [[String: Any]] ?? []
        let consParent = NSMenuItem(title: "消耗品 / 塔罗牌（\(consumables.count)）", action: nil, keyEquivalent: "")
        let consMenu = NSMenu(title: "消耗品 / 塔罗牌")
        if consumables.isEmpty {
            consMenu.addItem(infoItem("当前没有消耗品"))
        } else {
            for (i, c) in consumables.enumerated() {
                let name = c["name"] as? String ?? "?"
                let desc = clipped(c["desc"] as? String ?? "", limit: 64)
                var title = "\(i + 1). \(name)"
                if !desc.isEmpty { title += " — \(desc)" }
                consMenu.addItem(infoItem(title))
            }
        }
        consParent.submenu = consMenu
        consParent.isEnabled = true
        items.append(consParent)

        // 牌型等级
        let levels = dict["hand_levels"] as? [String: Any] ?? [:]
        var rows: [(name: String, level: Int, played: Int, chips: Int, mult: Int)] = []
        for (name, value) in levels {
            guard let h = value as? [String: Any] else { continue }
            rows.append((
                name: handZh(name),
                level: h["level"] as? Int ?? 1,
                played: h["played"] as? Int ?? 0,
                chips: h["chips"] as? Int ?? 0,
                mult: h["mult"] as? Int ?? 0
            ))
        }
        rows.sort { a, b in
            if a.level != b.level { return a.level > b.level }
            if a.played != b.played { return a.played > b.played }
            return a.name < b.name
        }
        let levelsParent = NSMenuItem(title: "牌型等级（\(rows.count)）", action: nil, keyEquivalent: "")
        let levelsMenu = NSMenu(title: "牌型等级")
        if rows.isEmpty {
            levelsMenu.addItem(infoItem("暂无牌型等级数据"))
        } else {
            for row in rows {
                levelsMenu.addItem(infoItem("\(row.name) · Lv.\(row.level) · \(row.chips)×\(row.mult) · 已出 \(row.played) 次"))
            }
        }
        levelsParent.submenu = levelsMenu
        levelsParent.isEnabled = true
        items.append(levelsParent)

        return items
    }

    static func makeOverviewMenu(from dict: [String: Any]?) -> NSMenu {
        let menu = NSMenu(title: "当前构筑")
        menu.autoenablesItems = false
        menu.addItem(summaryItem(from: dict))
        if let dict = dict {
            for item in overviewItems(from: dict) { menu.addItem(item) }
        }
        return menu
    }
}

// MARK: - Floating Non-Activating HUD Panel

final class FloatingPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.nonactivatingPanel, .titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        minSize = NSSize(width: 290, height: 240)
        maxSize = NSSize(width: 780, height: 760)
        setFrameAutosaveName("BalatroCoachHUDPanel")
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class OverlayController {
    private let panel: FloatingPanel
    private let statusLabel = NSTextField(labelWithString: "🃏 Balatro 军师")
    private let bodyTextView = NSTextView()
    private let buildButton = NSButton()
    private let autoButton = NSButton()
    private let selectButton = NSButton()
    private let discardButton = NSButton()
    private let execPlayButton = NSButton()
    private let execDiscardButton = NSButton()
    private let refreshButton = NSButton()
    private let settingsButton = NSButton()
    private let hideButton = NSButton()
    private let footer = NSTextField(labelWithString: "⌥Q 选牌 · ⌥D 弃牌 · ⌥W 问AI · ⌥E 显示/隐藏")
    private var selectHotkeyText = "⌥Q"
    private var discardHotkeyText = "⌥D"
    private let spinner = NSProgressIndicator()
    private var localTitle = "🃏 Balatro 军师"
    private var localBody = ""
    private var aiTitle = ""
    private var aiBody = ""
    private var aiLoading = false
    private var busy = false
    private var scrollToTop = false
    private var scrollToAI = false
    private var userHidden = false

    var onToggleAuto: (() -> Void)?
    var onSelectBest: (() -> Void)?
    var onSelectDiscard: (() -> Void)?
    var onExecPlay: (() -> Void)?
    var onExecDiscard: (() -> Void)?
    var onRefresh: (() -> Void)?
    var onSettings: (() -> Void)?

    init() {
        let frame = NSRect(x: 0, y: 0, width: 360, height: 340)
        panel = FloatingPanel(contentRect: frame)

        if let screen = NSScreen.main?.visibleFrame {
            if !panel.setFrameUsingName("BalatroCoachHUDPanel") {
                let x = screen.maxX - frame.width - 20
                let y = screen.maxY - frame.height - 20
                panel.setFrameOrigin(NSPoint(x: x, y: y))
            } else {
                // Clamp frame inside visible screen so header buttons are never cut off
                var f = panel.frame
                if f.maxY > screen.maxY { f.origin.y = screen.maxY - f.height }
                if f.minY < screen.minY { f.origin.y = screen.minY }
                if f.maxX > screen.maxX { f.origin.x = screen.maxX - f.width }
                if f.minX < screen.minX { f.origin.x = screen.minX }
                panel.setFrame(f, display: false)
            }
        }

        let visual = NSVisualEffectView(frame: frame)
        visual.material = .hudWindow
        visual.blendingMode = .behindWindow
        visual.state = .active
        visual.wantsLayer = true
        visual.layer?.cornerRadius = 14
        visual.layer?.masksToBounds = true
        visual.layer?.borderWidth = 1
        visual.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        visual.autoresizingMask = [.width, .height]

        // Header
        statusLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        statusLabel.textColor = .white
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.appearance = NSAppearance(named: .darkAqua)
        spinner.translatesAutoresizingMaskIntoConstraints = false

        configureIconButton(buildButton, title: "览", tip: "当前构筑：小丑牌 / 消耗品 / 牌型等级")
        buildButton.target = self
        buildButton.action = #selector(handleBuildOverview)

        configureIconButton(autoButton, title: "自", tip: "切换：画面变动时自动问 AI")
        autoButton.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        autoButton.wantsLayer = true
        autoButton.layer?.cornerRadius = 5
        autoButton.target = self
        autoButton.action = #selector(handleToggleAuto)

        configureActionButton(selectButton, title: "选出牌 (⌥Q)", bg: NSColor.systemBlue.withAlphaComponent(0.72), tip: "选中推荐手牌 / 开包推荐（需确认）(⌥Q)")
        selectButton.target = self
        selectButton.action = #selector(handleSelectBest)

        configureActionButton(discardButton, title: "选弃牌 (⌥D)", bg: NSColor.systemOrange.withAlphaComponent(0.78), tip: "高亮推荐弃牌 / 无弃牌时选废牌过牌 (⌥D)")
        discardButton.target = self
        discardButton.action = #selector(handleSelectDiscard)

        configureActionButton(execPlayButton, title: "立即出牌", bg: NSColor.systemGreen.withAlphaComponent(0.62), tip: "直接按推荐选牌并出牌（公牛清零会二次确认）")
        execPlayButton.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        execPlayButton.target = self
        execPlayButton.action = #selector(handleExecPlay)

        configureActionButton(execDiscardButton, title: "立即弃牌", bg: NSColor.systemRed.withAlphaComponent(0.62), tip: "直接按推荐选牌并弃牌（剩 0 次弃牌时禁用）")
        execDiscardButton.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        execDiscardButton.target = self
        execDiscardButton.action = #selector(handleExecDiscard)

        configureIconButton(refreshButton, title: "↻", tip: "问 AI 深度策略 (⌥W)")
        refreshButton.target = self
        refreshButton.action = #selector(handleRefresh)

        configureIconButton(settingsButton, title: "⚙", tip: "设置 API Key / 模型")
        settingsButton.target = self
        settingsButton.action = #selector(handleSettings)

        configureIconButton(hideButton, title: "×", tip: "隐藏浮窗 (⌥E)")
        hideButton.target = self
        hideButton.action = #selector(handleHide)

        let toolbar = NSStackView(views: [buildButton, autoButton, refreshButton, settingsButton])
        toolbar.orientation = .horizontal
        toolbar.spacing = 6
        toolbar.alignment = .centerY
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        for btn in [buildButton, autoButton, refreshButton, settingsButton] {
            btn.widthAnchor.constraint(equalToConstant: 24).isActive = true
            btn.heightAnchor.constraint(equalToConstant: 21).isActive = true
        }

        // Ergonomic bottom Play/Discard action bar (matches Balatro's spatial layout: Play left, Discard right).
        let selectRow = NSStackView(views: [selectButton, discardButton])
        selectRow.orientation = .horizontal
        selectRow.distribution = .fillEqually
        selectRow.spacing = 8
        selectRow.translatesAutoresizingMaskIntoConstraints = false

        let execRow = NSStackView(views: [execPlayButton, execDiscardButton])
        execRow.orientation = .horizontal
        execRow.distribution = .fillEqually
        execRow.spacing = 8
        execRow.translatesAutoresizingMaskIntoConstraints = false

        let actionBar = NSStackView(views: [selectRow, execRow])
        actionBar.orientation = .vertical
        actionBar.alignment = .leading
        actionBar.spacing = 5
        actionBar.translatesAutoresizingMaskIntoConstraints = false

        // Text body
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        bodyTextView.isEditable = false
        bodyTextView.isSelectable = true
        bodyTextView.drawsBackground = false
        bodyTextView.textColor = NSColor.white.withAlphaComponent(0.95)
        bodyTextView.font = NSFont.systemFont(ofSize: 13.5, weight: .regular)
        bodyTextView.textContainerInset = NSSize(width: 2, height: 2)
        bodyTextView.isVerticallyResizable = true
        bodyTextView.isHorizontallyResizable = false
        bodyTextView.autoresizingMask = [.width]
        scroll.documentView = bodyTextView

        footer.font = NSFont.systemFont(ofSize: 10.5)
        footer.textColor = NSColor.white.withAlphaComponent(0.55)
        footer.translatesAutoresizingMaskIntoConstraints = false

        visual.addSubview(statusLabel)
        visual.addSubview(spinner)
        visual.addSubview(hideButton)
        visual.addSubview(toolbar)
        visual.addSubview(scroll)
        visual.addSubview(actionBar)
        visual.addSubview(footer)

        NSLayoutConstraint.activate([
            statusLabel.topAnchor.constraint(equalTo: visual.topAnchor, constant: 10),
            statusLabel.leadingAnchor.constraint(equalTo: visual.leadingAnchor, constant: 14),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: hideButton.leadingAnchor, constant: -24),

            spinner.centerYAnchor.constraint(equalTo: statusLabel.centerYAnchor),
            spinner.leadingAnchor.constraint(equalTo: statusLabel.trailingAnchor, constant: 6),

            hideButton.centerYAnchor.constraint(equalTo: statusLabel.centerYAnchor),
            hideButton.trailingAnchor.constraint(equalTo: visual.trailingAnchor, constant: -10),
            hideButton.widthAnchor.constraint(equalToConstant: 24),
            hideButton.heightAnchor.constraint(equalToConstant: 22),

            toolbar.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 5),
            toolbar.leadingAnchor.constraint(equalTo: visual.leadingAnchor, constant: 12),

            scroll.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: visual.leadingAnchor, constant: 12),
            scroll.trailingAnchor.constraint(equalTo: visual.trailingAnchor, constant: -12),
            scroll.bottomAnchor.constraint(equalTo: actionBar.topAnchor, constant: -8),

            actionBar.leadingAnchor.constraint(equalTo: visual.leadingAnchor, constant: 12),
            actionBar.trailingAnchor.constraint(equalTo: visual.trailingAnchor, constant: -12),
            actionBar.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -6),

            selectRow.widthAnchor.constraint(equalTo: actionBar.widthAnchor),
            selectRow.heightAnchor.constraint(equalToConstant: 29),
            execRow.widthAnchor.constraint(equalTo: actionBar.widthAnchor),
            execRow.heightAnchor.constraint(equalToConstant: 23),

            footer.leadingAnchor.constraint(equalTo: visual.leadingAnchor, constant: 14),
            footer.trailingAnchor.constraint(equalTo: visual.trailingAnchor, constant: -14),
            footer.bottomAnchor.constraint(equalTo: visual.bottomAnchor, constant: -8)
        ])

        panel.contentView = visual
        setContent(title: "🃏 Balatro 军师", text: "准备就绪！\n切到小丑牌按问 AI 快捷键（默认 ⌥W）分析，浮窗不会抢游戏焦点。\n首次使用请点右上角 ⚙ 填入 API Key。", loading: false)
    }

    private func configureIconButton(_ btn: NSButton, title: String, tip: String) {
        btn.title = title
        btn.toolTip = tip
        btn.isBordered = false
        btn.font = NSFont.systemFont(ofSize: 14, weight: .medium)
        btn.contentTintColor = NSColor.white.withAlphaComponent(0.85)
        btn.translatesAutoresizingMaskIntoConstraints = false
    }

    private func configureActionButton(_ btn: NSButton, title: String, bg: NSColor, tip: String) {
        btn.title = title
        btn.toolTip = tip
        btn.isBordered = false
        btn.wantsLayer = true
        btn.layer?.cornerRadius = 7
        btn.layer?.backgroundColor = bg.cgColor
        btn.layer?.borderWidth = 1
        btn.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        btn.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        btn.contentTintColor = .white
        btn.translatesAutoresizingMaskIntoConstraints = false
    }

    @objc private func handleToggleAuto() { onToggleAuto?() }
    @objc private func handleSelectBest() { onSelectBest?() }
    @objc private func handleSelectDiscard() { onSelectDiscard?() }
    @objc private func handleExecPlay() { onExecPlay?() }
    @objc private func handleExecDiscard() { onExecDiscard?() }

    func updateActionButtons(from dict: [String: Any]?, isStale: Bool) {
        guard let d = dict, !isStale else {
            selectButton.title = "选出牌 (\(selectHotkeyText))"
            discardButton.title = "选弃牌 (\(discardHotkeyText))"
            selectButton.isEnabled = false
            discardButton.isEnabled = false
            execPlayButton.isEnabled = false
            execDiscardButton.isEnabled = false
            execDiscardButton.title = "立即弃牌"
            selectButton.alphaValue = 0.45
            discardButton.alphaValue = 0.45
            execPlayButton.alphaValue = 0.35
            execDiscardButton.alphaValue = 0.35
            return
        }
        let state = d["state"] as? String ?? ""
        let packKind = d["pack_kind"] as? String ?? ""
        let selecting = (state == "SELECTING_HAND")
        let discardsLeft = d["discards_left"] as? Int ?? 0
        let recAction = d["recommended_action"] as? String ?? "play"
        let est = d["pass_estimate"] as? [String: Any]
        let guaranteed = (est?["guaranteed_now"] as? Bool) == true
        let hasPlays = !((d["best_plays"] as? [[String: Any]]) ?? []).isEmpty
        let hasDiscard = ((d["draw_advice"] as? [String: Any])?["discard_indices"] as? [Int]).map { !$0.isEmpty } ?? false
            || ((d["mc_lookahead"] as? [String: Any])?["options"] as? [[String: Any]])?.contains(where: {
                let a = $0["action"] as? String ?? ""
                return (a == "discard" || a == "hand_as_discard") && !(($0["indices"] as? [Int]) ?? []).isEmpty
            }) == true

        if !packKind.isEmpty {
            selectButton.title = "选推荐卡 (\(selectHotkeyText))"
            selectButton.isEnabled = true
            selectButton.alphaValue = 1.0
            selectButton.layer?.backgroundColor = NSColor.systemPurple.withAlphaComponent(0.75).cgColor
            selectButton.layer?.borderColor = NSColor.systemPurple.cgColor
            selectButton.layer?.borderWidth = 1.5
            discardButton.title = "选弃牌 (\(discardHotkeyText))"
            discardButton.isEnabled = false
            discardButton.alphaValue = 0.35
            execPlayButton.isEnabled = false
            execPlayButton.alphaValue = 0.3
            execDiscardButton.title = "立即弃牌"
            execDiscardButton.isEnabled = false
            execDiscardButton.alphaValue = 0.3
            return
        }

        let playRec = selecting && (recAction == "play" || guaranteed)
        let discRec = selecting && (recAction == "discard" || recAction == "hand_as_discard")
        let isCycle = selecting && discardsLeft == 0

        selectButton.title = guaranteed ? "稳过出牌 (\(selectHotkeyText))" : "选出牌 (\(selectHotkeyText))"
        selectButton.isEnabled = selecting && hasPlays
        selectButton.alphaValue = selectButton.isEnabled ? 1.0 : 0.4
        selectButton.layer?.backgroundColor = (guaranteed ? NSColor.systemGreen : NSColor.systemBlue).withAlphaComponent(playRec ? 0.88 : 0.52).cgColor
        selectButton.layer?.borderWidth = playRec ? 2.0 : 1.0
        selectButton.layer?.borderColor = (playRec ? NSColor.white : NSColor.white.withAlphaComponent(0.2)).cgColor

        discardButton.title = isCycle ? "选废牌过牌 (\(discardHotkeyText))" : "选弃牌 (\(discardHotkeyText))"
        discardButton.isEnabled = selecting && hasDiscard
        discardButton.alphaValue = discardButton.isEnabled ? 1.0 : 0.4
        discardButton.layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(discRec ? 0.90 : 0.52).cgColor
        discardButton.layer?.borderWidth = discRec ? 2.0 : 1.0
        discardButton.layer?.borderColor = (discRec ? NSColor.white : NSColor.white.withAlphaComponent(0.2)).cgColor

        execPlayButton.title = guaranteed ? "直接出牌(稳过)" : (isCycle && discRec ? "出废牌过牌" : "立即出牌")
        execPlayButton.isEnabled = selecting && (hasPlays || (isCycle && hasDiscard))
        execPlayButton.alphaValue = execPlayButton.isEnabled ? 1.0 : 0.35

        execDiscardButton.title = isCycle ? "无弃牌次数" : "立即弃牌"
        execDiscardButton.isEnabled = selecting && discardsLeft > 0 && hasDiscard
        execDiscardButton.alphaValue = execDiscardButton.isEnabled ? 1.0 : 0.32
    }

    func updateAutoState(_ enabled: Bool) {
        if enabled {
            autoButton.contentTintColor = .systemGreen
            autoButton.layer?.backgroundColor = NSColor.systemGreen.withAlphaComponent(0.22).cgColor
            autoButton.toolTip = "自动问 AI：已开启（点一下关闭）"
        } else {
            autoButton.contentTintColor = NSColor.white.withAlphaComponent(0.65)
            autoButton.layer?.backgroundColor = NSColor.clear.cgColor
            autoButton.toolTip = "自动问 AI：已关闭（点一下开启）"
        }
    }
    @objc private func handleRefresh() { onRefresh?() }
    @objc private func handleSettings() { onSettings?() }
    @objc private func handleHide() { hide() }

    @objc private func handleBuildOverview() {
        let fresh = CoachClient.loadFreshState(maxAgeSeconds: 3600)
        let menu = BuildMenuBuilder.makeOverviewMenu(from: fresh?.dict)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: buildButton)
    }

    func updateHotkeyLabels(select: String, discard: String, ask: String, toggle: String) {
        selectHotkeyText = select
        discardHotkeyText = discard
        footer.stringValue = "\(select) 选牌 · \(discard) 弃牌 · \(ask) 问AI · \(toggle) 浮窗"
        selectButton.toolTip = "选中推荐手牌 / 开包推荐（需确认）(\(select))"
        discardButton.toolTip = "高亮推荐弃牌 / 无弃牌时选废牌过牌 (\(discard))"
        refreshButton.toolTip = "问 AI 深度策略 (\(ask))"
        hideButton.toolTip = "隐藏浮窗 (\(toggle))"
    }

    func show() {
        userHidden = false
        panel.orderFrontRegardless()
    }

    func hide() {
        userHidden = true
        panel.orderOut(nil)
    }

    func toggle() {
        if panel.isVisible {
            hide()
        } else {
            show()
        }
    }

    /// One-shot message: replaces the local block and clears the AI block.
    func setContent(title: String, text: String, loading: Bool, forceShow: Bool = true) {
        localTitle = title
        localBody = text
        aiTitle = ""
        aiBody = ""
        aiLoading = false
        busy = loading
        scrollToTop = true
        scrollToAI = false
        render(forceShow: forceShow)
    }

    /// Fresh game state: refresh the local block and drop stale AI advice.
    /// Does not pop the panel back open if the user hid it via the toggle hotkey.
    func resetForNewState(title: String, text: String) {
        setContent(title: title, text: text, loading: false, forceShow: false)
    }

    func setAI(title: String, text: String, loading: Bool, forceShow: Bool = false) {
        aiTitle = title
        aiBody = text
        aiLoading = loading
        scrollToAI = !loading
        scrollToTop = false
        render(forceShow: forceShow)
    }

    /// Streaming update: keep the spinner/title, append newly arrived text.
    func updateAIStream(title: String, text: String) {
        aiTitle = title
        aiBody = text
        aiLoading = true
        scrollToAI = false
        scrollToTop = false
        render(forceShow: false)
    }

    func clearAI() {
        aiTitle = ""
        aiBody = ""
        aiLoading = false
        render(forceShow: false)
    }

    private func render(forceShow: Bool = false) {
        statusLabel.stringValue = aiLoading ? "\(localTitle) · AI 思考中…" : localTitle

        let out = NSMutableAttributedString()
        out.append(MarkdownRenderer.render(localBody))
        var aiSectionStart = 0
        if aiLoading || !aiTitle.isEmpty || !aiBody.isEmpty {
            aiSectionStart = out.length
            let sep = "\n\n────────  \(aiTitle.isEmpty ? "AI 建议" : aiTitle)  ────────\n"
            out.append(NSAttributedString(string: sep, attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: NSColor.white.withAlphaComponent(0.5),
            ]))
            if aiLoading && aiBody.isEmpty {
                out.append(NSAttributedString(string: "正在请求模型，请稍候…", attributes: [
                    .font: NSFont.systemFont(ofSize: 12.5, weight: .regular),
                    .foregroundColor: NSColor.white.withAlphaComponent(0.65),
                ]))
            } else {
                out.append(MarkdownRenderer.render(aiBody))
            }
        }
        bodyTextView.textStorage?.setAttributedString(out)
        if scrollToAI && aiSectionStart > 0 && aiSectionStart < out.length {
            // Bring the beginning of the AI block into view after an answer arrives.
            bodyTextView.scrollRangeToVisible(NSRange(location: aiSectionStart, length: out.length - aiSectionStart))
        } else if scrollToTop {
            bodyTextView.scrollToBeginningOfDocument(nil)
        }
        scrollToTop = false
        scrollToAI = false

        if aiLoading || busy {
            spinner.startAnimation(nil)
        } else {
            spinner.stopAnimation(nil)
        }
        refreshButton.isEnabled = true
        if forceShow {
            show()
        } else if !userHidden {
            panel.orderFrontRegardless()
        }
    }
}

// MARK: - Settings Window

final class SettingsWindowController: NSWindowController {
    private let presetPopup = NSPopUpButton()
    private let providerPopup = NSPopUpButton()
    private let apiKeyField = NSSecureTextField()
    private let pasteKeyButton = NSButton()
    private let keyStatusLabel = NSTextField(labelWithString: "")
    private let baseURLField = NSTextField()
    private let modelField = NSTextField()
    private let modelButton = NSButton()
    private let testButton = NSButton()
    private let selectKeyPopup = NSPopUpButton()
    private let discardKeyPopup = NSPopUpButton()
    private let askKeyPopup = NSPopUpButton()
    private let toggleKeyPopup = NSPopUpButton()
    private let strictVisibleCheck = NSButton(checkboxWithTitle: "忽略背面牌及牌堆暗面增强（严格按玩家可见信息）", target: nil, action: nil)
    private let inGameOverlayCheck = NSButton(checkboxWithTitle: "启用游戏内 love.draw() 叠层（首次需重启游戏生效）", target: nil, action: nil)
    private let overlayPosPopup = NSPopUpButton()
    private static let overlayPositions: [(id: String, title: String)] = [
        ("mid_right", "右中（避开消耗品）"),
        ("top_right", "右上"),
        ("top_left", "左上"),
        ("bottom_left", "左下"),
    ]
    private let baseConfig: AppConfig
    private let onSave: (AppConfig) -> Void

    init(config: AppConfig, onSave: @escaping (AppConfig) -> Void) {
        self.baseConfig = config
        self.onSave = onSave
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 525, height: 486),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "Balatro 军师设置"
        win.center()
        win.isReleasedWhenClosed = false
        super.init(window: win)
        setupUI(config: config)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupUI(config: AppConfig) {
        guard let content = window?.contentView else { return }

        presetPopup.addItems(withTitles: ProviderPreset.all.map { $0.title })
        presetPopup.selectItem(at: ProviderPreset.matching(config) ?? 0)
        presetPopup.target = self
        presetPopup.action = #selector(presetChanged)

        providerPopup.addItems(withTitles: ["Google Gemini (推荐)", "OpenAI 兼容接口（含本地反代）"])
        providerPopup.selectItem(at: config.provider == .gemini ? 0 : 1)
        providerPopup.target = self
        providerPopup.action = #selector(providerChanged)

        apiKeyField.placeholderString = "填入 API Key（仅保存在本机 ~/.balatro-coach.json）"
        apiKeyField.stringValue = config.apiKey
        apiKeyField.translatesAutoresizingMaskIntoConstraints = false
        apiKeyField.widthAnchor.constraint(equalToConstant: 245).isActive = true

        pasteKeyButton.title = "粘贴"
        pasteKeyButton.bezelStyle = .rounded
        pasteKeyButton.target = self
        pasteKeyButton.action = #selector(pasteKeyClicked)
        pasteKeyButton.translatesAutoresizingMaskIntoConstraints = false

        let keyRow = NSStackView(views: [apiKeyField, pasteKeyButton])
        keyRow.spacing = 6
        keyRow.translatesAutoresizingMaskIntoConstraints = false

        keyStatusLabel.font = NSFont.systemFont(ofSize: 11)
        keyStatusLabel.textColor = .secondaryLabelColor
        keyStatusLabel.translatesAutoresizingMaskIntoConstraints = false
        if !config.apiKey.isEmpty {
            keyStatusLabel.stringValue = "当前已保存 Key（长度 \(config.apiKey.count) 字符）"
        }

        baseURLField.placeholderString = "留空使用官方地址，如 https://api.openai.com/v1"
        baseURLField.stringValue = config.baseURL

        modelField.placeholderString = "例如 gemini-2.5-flash / gpt-4o-mini / qwen-vl-max"
        modelField.stringValue = config.model

        modelButton.title = "拉取模型"
        modelButton.bezelStyle = .rounded
        modelButton.target = self
        modelButton.action = #selector(fetchModelsClicked)
        modelButton.translatesAutoresizingMaskIntoConstraints = false

        testButton.title = "测试连接"
        testButton.bezelStyle = .rounded
        testButton.target = self
        testButton.action = #selector(testConnectionClicked)
        testButton.translatesAutoresizingMaskIntoConstraints = false

        let modelRow = NSStackView(views: [modelField, modelButton, testButton])
        modelRow.spacing = 6
        modelRow.translatesAutoresizingMaskIntoConstraints = false

        let saveBtn = NSButton(title: "保存", target: self, action: #selector(saveClicked))
        saveBtn.bezelStyle = .rounded
        saveBtn.keyEquivalent = "\r"

        let cancelBtn = NSButton(title: "取消", target: self, action: #selector(cancelClicked))
        cancelBtn.bezelStyle = .rounded

        for popup in [selectKeyPopup, discardKeyPopup, askKeyPopup, toggleKeyPopup] {
            for opt in HotkeyPresets.all {
                popup.addItem(withTitle: opt.label)
            }
        }
        if let idx = HotkeyPresets.all.firstIndex(where: { $0.id == config.selectHotkeyID }) {
            selectKeyPopup.selectItem(at: idx)
        }
        if let idx = HotkeyPresets.all.firstIndex(where: { $0.id == config.discardHotkeyID }) {
            discardKeyPopup.selectItem(at: idx)
        }
        if let idx = HotkeyPresets.all.firstIndex(where: { $0.id == config.askHotkeyID }) {
            askKeyPopup.selectItem(at: idx)
        }
        if let idx = HotkeyPresets.all.firstIndex(where: { $0.id == config.toggleHotkeyID }) {
            toggleKeyPopup.selectItem(at: idx)
        }

        let hotkeyRow = NSStackView(views: [
            NSTextField(labelWithString: "选:"), selectKeyPopup,
            NSTextField(labelWithString: "弃:"), discardKeyPopup,
            NSTextField(labelWithString: "AI:"), askKeyPopup,
            NSTextField(labelWithString: "窗:"), toggleKeyPopup,
        ])
        hotkeyRow.spacing = 4
        hotkeyRow.translatesAutoresizingMaskIntoConstraints = false

        strictVisibleCheck.state = config.strictVisibleOnly ? .on : .off
        strictVisibleCheck.font = NSFont.systemFont(ofSize: 12)
        strictVisibleCheck.translatesAutoresizingMaskIntoConstraints = false

        inGameOverlayCheck.state = config.inGameOverlay ? .on : .off
        inGameOverlayCheck.font = NSFont.systemFont(ofSize: 12)
        inGameOverlayCheck.translatesAutoresizingMaskIntoConstraints = false

        overlayPosPopup.addItems(withTitles: Self.overlayPositions.map { $0.title })
        let posIdx = Self.overlayPositions.firstIndex(where: { $0.id == config.overlayPosition }) ?? 0
        overlayPosPopup.selectItem(at: posIdx)
        overlayPosPopup.translatesAutoresizingMaskIntoConstraints = false

        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "快速预设:"), presetPopup],
            [NSTextField(labelWithString: "接口类型:"), providerPopup],
            [NSTextField(labelWithString: "API Key:"), keyRow],
            [NSTextField(labelWithString: "Base URL:"), baseURLField],
            [NSTextField(labelWithString: "模型名:"), modelRow],
            [NSTextField(labelWithString: "快捷键:"), hotkeyRow],
            [NSTextField(labelWithString: "公平模式:"), strictVisibleCheck],
            [NSTextField(labelWithString: "游戏内叠层:"), inGameOverlayCheck],
            [NSTextField(labelWithString: "叠层位置:"), overlayPosPopup],
        ])
        grid.rowSpacing = 12
        grid.columnSpacing = 10
        grid.translatesAutoresizingMaskIntoConstraints = false

        for field in [baseURLField] {
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalToConstant: 350).isActive = true
        }
        modelField.translatesAutoresizingMaskIntoConstraints = false
        modelField.widthAnchor.constraint(equalToConstant: 195).isActive = true

        let note = NSTextField(labelWithString: "提示：WorkBuddy 本地反代使用独立设备码凭据；也可用环境变量 GEMINI_API_KEY / OPENAI_API_KEY。")
        note.font = NSFont.systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.translatesAutoresizingMaskIntoConstraints = false

        let btnStack = NSStackView(views: [cancelBtn, saveBtn])
        btnStack.spacing = 10
        btnStack.translatesAutoresizingMaskIntoConstraints = false

        content.addSubview(grid)
        content.addSubview(keyStatusLabel)
        content.addSubview(note)
        content.addSubview(btnStack)

        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 22),
            grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 22),
            grid.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -22),

            keyStatusLabel.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 10),
            keyStatusLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 22),
            keyStatusLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -22),

            note.topAnchor.constraint(equalTo: keyStatusLabel.bottomAnchor, constant: 6),
            note.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 22),
            note.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -22),

            btnStack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -22),
            btnStack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18)
        ])
    }

    @objc private func pasteKeyClicked() {
        let raw = NSPasteboard.general.string(forType: .string) ?? ""
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            keyStatusLabel.textColor = .systemRed
            keyStatusLabel.stringValue = "剪贴板里没有文字，请先复制 API Key。"
            return
        }
        apiKeyField.stringValue = trimmed
        keyStatusLabel.textColor = .systemGreen
        keyStatusLabel.stringValue = "已从剪贴板粘贴（长度 \(trimmed.count) 字符），点「保存」生效。"
    }

    @objc private func presetChanged() {
        let idx = presetPopup.indexOfSelectedItem
        guard idx > 0, idx < ProviderPreset.all.count else { return }
        let preset = ProviderPreset.all[idx]
        guard let provider = preset.provider, let baseURL = preset.baseURL, let model = preset.model else { return }
        providerPopup.selectItem(at: provider == .gemini ? 0 : 1)
        baseURLField.stringValue = baseURL
        modelField.stringValue = model
        baseURLField.placeholderString = provider == .gemini ? "留空使用 Google 官方地址" : "如 https://api.openai.com/v1"
        if keyStatusLabel.stringValue.isEmpty {
            keyStatusLabel.stringValue = "已套用预设：填好 API Key 后点「保存」。"
        }
    }

    @objc private func fetchModelsClicked() {
        let provider: APIProvider = providerPopup.indexOfSelectedItem == 0 ? .gemini : .openaiCompatible
        let key = apiKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            keyStatusLabel.textColor = .systemRed
            keyStatusLabel.stringValue = "请先填写 API Key，再拉取模型列表。"
            return
        }
        let rawBase = baseURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let urlString: String
        if provider == .gemini {
            let base = rawBase.isEmpty ? "https://generativelanguage.googleapis.com"
                : rawBase.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            urlString = "\(base)/v1beta/models?key=\(key)"
        } else {
            var base = rawBase.isEmpty ? "https://api.openai.com/v1"
                : rawBase.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let suffix = "/chat/completions"
            if base.hasSuffix(suffix) {
                base = String(base.dropLast(suffix.count))
            }
            if !base.hasSuffix("/models") { base += "/models" }
            // The local WorkBuddy relay exposes its full catalog only with all=1.
            if let u = URL(string: base), u.port == 8791,
               let host = u.host, ["127.0.0.1", "localhost", "::1"].contains(host) {
                urlString = "\(base)?all=1"
            } else {
                urlString = base
            }
        }
        guard let url = URL(string: urlString) else {
            keyStatusLabel.textColor = .systemRed
            keyStatusLabel.stringValue = "Base URL 无效，无法拉取模型。"
            return
        }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 20
        if provider == .openaiCompatible {
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }

        modelButton.isEnabled = false
        modelButton.title = "拉取中…"
        keyStatusLabel.textColor = .secondaryLabelColor
        keyStatusLabel.stringValue = "正在拉取模型列表…"

        URLSession.shared.dataTask(with: req) { [weak self] data, resp, err in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.modelButton.isEnabled = true
                self.modelButton.title = "拉取模型"
                if let err = err {
                    self.keyStatusLabel.textColor = .systemRed
                    self.keyStatusLabel.stringValue = "拉取失败：\(err.localizedDescription)"
                    return
                }
                let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard let data = data else {
                    self.keyStatusLabel.textColor = .systemRed
                    self.keyStatusLabel.stringValue = "拉取失败：没有返回数据（HTTP \(status)）"
                    return
                }
                var models: [String] = []
                if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    if provider == .gemini {
                        if let arr = json["models"] as? [[String: Any]] {
                            models = arr.compactMap {
                                ($0["name"] as? String)?.replacingOccurrences(of: "models/", with: "")
                            }
                        }
                    } else if let arr = json["data"] as? [[String: Any]] {
                        models = arr.compactMap { $0["id"] as? String }
                    }
                }
                guard !models.isEmpty else {
                    let text = String(data: data, encoding: .utf8) ?? ""
                    self.keyStatusLabel.textColor = .systemRed
                    self.keyStatusLabel.stringValue = "没有解析到模型（HTTP \(status)）：\(text.prefix(120))"
                    return
                }
                var seen = Set<String>()
                models = models.filter { seen.insert($0).inserted }
                self.keyStatusLabel.textColor = .systemGreen
                self.keyStatusLabel.stringValue = "拉取到 \(models.count) 个模型，点开菜单选择。"
                let menu = NSMenu()
                for id in models {
                    let item = NSMenuItem(title: id, action: #selector(self.modelChosen(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = id
                    menu.addItem(item)
                }
                menu.popUp(positioning: nil, at: NSPoint(x: 0, y: self.modelButton.bounds.height + 4), in: self.modelButton)
            }
        }.resume()
    }

    @objc private func modelChosen(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        modelField.stringValue = id
        keyStatusLabel.textColor = .systemGreen
        keyStatusLabel.stringValue = "已选择模型：\(id)，点「保存」生效。"
    }

    @objc private func testConnectionClicked() {
        var cfg = AppConfig()
        cfg.provider = providerPopup.indexOfSelectedItem == 0 ? .gemini : .openaiCompatible
        cfg.apiKey = apiKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        cfg.baseURL = baseURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        cfg.model = modelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cfg.effectiveAPIKey.isEmpty else {
            keyStatusLabel.textColor = .systemRed
            keyStatusLabel.stringValue = "请先填写 API Key，再测试连接。"
            return
        }
        testButton.isEnabled = false
        testButton.title = "测试中…"
        keyStatusLabel.textColor = .secondaryLabelColor
        keyStatusLabel.stringValue = "正在向 \(cfg.model) 发送测试请求…"
        let start = Date()
        Task {
            do {
                let reply = try await CoachClient.analyzeStateText(
                    stateJSON: "{\"state\":\"PING\"}",
                    recentMemory: [],
                    config: cfg
                )
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                await MainActor.run {
                    self.testButton.isEnabled = true
                    self.testButton.title = "测试连接"
                    self.keyStatusLabel.textColor = .systemGreen
                    let sample = reply.replacingOccurrences(of: "\n", with: " ").prefix(30)
                    self.keyStatusLabel.stringValue = "连接成功（\(ms)ms）：\(sample)"
                }
            } catch {
                await MainActor.run {
                    self.testButton.isEnabled = true
                    self.testButton.title = "测试连接"
                    self.keyStatusLabel.textColor = .systemRed
                    let msg = error.localizedDescription.replacingOccurrences(of: "\n", with: " ").prefix(90)
                    self.keyStatusLabel.stringValue = "连接失败：\(msg)"
                }
            }
        }
    }

    @objc private func providerChanged() {
        let isGemini = providerPopup.indexOfSelectedItem == 0
        if isGemini {
            if modelField.stringValue.isEmpty || modelField.stringValue == "gpt-4o-mini" {
                modelField.stringValue = "gemini-2.5-flash"
            }
            baseURLField.placeholderString = "留空使用 Google 官方地址"
        } else {
            if modelField.stringValue.isEmpty || modelField.stringValue == "gemini-2.5-flash" {
                modelField.stringValue = "gpt-4o-mini"
            }
            baseURLField.placeholderString = "如 https://api.openai.com/v1"
        }
    }

    @objc private func saveClicked() {
        var cfg = baseConfig
        cfg.provider = providerPopup.indexOfSelectedItem == 0 ? .gemini : .openaiCompatible
        cfg.apiKey = apiKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        cfg.baseURL = baseURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        cfg.model = modelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let sIdx = max(0, selectKeyPopup.indexOfSelectedItem)
        let dIdx = max(0, discardKeyPopup.indexOfSelectedItem)
        let aIdx = max(0, askKeyPopup.indexOfSelectedItem)
        let tIdx = max(0, toggleKeyPopup.indexOfSelectedItem)
        cfg.selectHotkeyID = HotkeyPresets.all[sIdx].id
        cfg.discardHotkeyID = HotkeyPresets.all[dIdx].id
        cfg.askHotkeyID = HotkeyPresets.all[aIdx].id
        cfg.toggleHotkeyID = HotkeyPresets.all[tIdx].id
        cfg.hotkeyLabel = HotkeyPresets.all[aIdx].label
        cfg.strictVisibleOnly = (strictVisibleCheck.state == .on)
        cfg.inGameOverlay = (inGameOverlayCheck.state == .on)
        let posIdx = max(0, min(Self.overlayPositions.count - 1, overlayPosPopup.indexOfSelectedItem))
        cfg.overlayPosition = Self.overlayPositions[posIdx].id
        do {
            try cfg.save()
            onSave(cfg)
            window?.close()
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
        }
    }

    @objc private func cancelClicked() {
        window?.close()
    }
}

// MARK: - App Delegate

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var statusMenu: NSMenu?
    private let overlay = OverlayController()
    private var settingsWC: SettingsWindowController?
    private var config = AppConfig.load()
    private var isAnalyzing = false
    private var analyzeTask: Task<Void, Never>?
    private var analyzeToken: Int = 0
    private var stateTimer: Timer?
    private var autoAIDebounce: DispatchWorkItem?
    private var lastStateMod: Date?
    private var lastAutoAISig: String = ""
    private var currentStateSig: String = ""
    private var recentMemory: [String] = []
    private var lastRoundSeen: Int = -1
    private var lastStateNameSeen: String = ""
    private var lastRenderedStale: Bool = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        config.syncLuaPrefs()
        setupMainMenu()
        setupMenuBar()

        overlay.onToggleAuto = { [weak self] in self?.toggleAutoAI() }
        overlay.onSelectBest = { [weak self] in self?.triggerSelectBest() }
        overlay.onSelectDiscard = { [weak self] in self?.triggerSelectDiscard() }
        overlay.onExecPlay = { [weak self] in self?.triggerExecPlay() }
        overlay.onExecDiscard = { [weak self] in self?.triggerExecDiscard() }
        overlay.onRefresh = { [weak self] in self?.triggerAnalyze(isAuto: false) }
        overlay.onSettings = { [weak self] in self?.openSettings() }
        overlay.updateAutoState(config.autoAskAI)
        overlay.updateActionButtons(from: nil, isStale: true)
        overlay.show()
        startStateWatcher()
        applyHotkeys()
    }

    private func toggleAutoAI() {
        config.autoAskAI.toggle()
        try? config.save()
        overlay.updateAutoState(config.autoAskAI)
        let askLabel = HotkeyPresets.find(config.askHotkeyID, fallback: "opt_w").label
        if config.autoAskAI {
            overlay.setAI(title: "🤖 自动问 AI 已开启", text: "接下来换牌/进商店/选盲注会自动更新策略（本地稳过关时跳过请求省额度）。", loading: false, forceShow: true)
            triggerAnalyze(isAuto: true)
        } else {
            autoAIDebounce?.cancel()
            overlay.setAI(title: "⚡ 自动问 AI 已关闭", text: "切回纯本地 0 延迟秒算，需要 AI 时按 \(askLabel)。", loading: false, forceShow: true)
        }
    }

    private func applyHotkeys() {
        HotkeyManager.shared.unregisterAll()
        let sOpt = HotkeyPresets.find(config.selectHotkeyID, fallback: "opt_q")
        let dOpt = HotkeyPresets.find(config.discardHotkeyID, fallback: "opt_d")
        let aOpt = HotkeyPresets.find(config.askHotkeyID, fallback: "opt_w")
        let tOpt = HotkeyPresets.find(config.toggleHotkeyID, fallback: "opt_e")

        HotkeyManager.shared.register(keyCode: sOpt.keyCode, modifiers: sOpt.modifiers) { [weak self] in
            self?.triggerSelectBest()
        }
        HotkeyManager.shared.register(keyCode: dOpt.keyCode, modifiers: dOpt.modifiers) { [weak self] in
            self?.triggerSelectDiscard()
        }
        HotkeyManager.shared.register(keyCode: aOpt.keyCode, modifiers: aOpt.modifiers) { [weak self] in
            self?.triggerAnalyze(isAuto: false)
        }
        HotkeyManager.shared.register(keyCode: tOpt.keyCode, modifiers: tOpt.modifiers) { [weak self] in
            self?.overlay.toggle()
        }
        overlay.updateHotkeyLabels(select: sOpt.label, discard: dOpt.label, ask: aOpt.label, toggle: tOpt.label)
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(NSMenuItem(title: "退出 Balatro 军师", action: #selector(menuQuit), keyEquivalent: "q"))
        appMenuItem.submenu = appMenu

        // Standard Edit menu so Cmd+C / Cmd+V / Cmd+X / Cmd+A work in text fields
        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(NSMenuItem(title: "撤销", action: Selector(("undo:")), keyEquivalent: "z"))
        editMenu.addItem(NSMenuItem(title: "重做", action: Selector(("redo:")), keyEquivalent: "Z"))
        editMenu.addItem(.separator())
        editMenu.addItem(NSMenuItem(title: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editMenuItem.submenu = editMenu

        NSApp.mainMenu = mainMenu
    }

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "🃏"
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        statusMenu = menu
        rebuildStatusMenu(menu)
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        // Re-read the state every time the menu bar icon is clicked.
        rebuildStatusMenu(menu)
    }

    private func rebuildStatusMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let fresh = CoachClient.loadFreshState(maxAgeSeconds: 3600)
        menu.addItem(BuildMenuBuilder.summaryItem(from: fresh?.dict))

        let isGameOver = (fresh?.dict["state"] as? String) == "GAME_OVER"
        let analyzeItem = NSMenuItem(title: isGameOver ? "复盘本局（AI）" : "问 AI 分析 Balatro", action: #selector(menuAnalyze), keyEquivalent: "")
        analyzeItem.target = self
        analyzeItem.isEnabled = true
        menu.addItem(analyzeItem)

        let toggleOpt = HotkeyPresets.find(config.toggleHotkeyID, fallback: "opt_e")
        let toggleItem = NSMenuItem(title: "显示 / 隐藏浮窗（\(toggleOpt.label)）", action: #selector(menuToggle), keyEquivalent: "")
        toggleItem.target = self
        toggleItem.isEnabled = true
        menu.addItem(toggleItem)
        menu.addItem(.separator())

        if let dict = fresh?.dict {
            for item in BuildMenuBuilder.overviewItems(from: dict) { menu.addItem(item) }
        }
        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "设置 API Key / 模型…", action: #selector(menuSettings), keyEquivalent: ",")
        settingsItem.target = self
        settingsItem.isEnabled = true
        menu.addItem(settingsItem)
        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 Balatro 军师", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        quitItem.isEnabled = true
        menu.addItem(quitItem)
    }

    @objc private func menuAnalyze() { triggerAnalyze() }
    @objc private func menuToggle() { overlay.toggle() }
    @objc private func menuSettings() { openSettings() }
    @objc private func menuQuit() { NSApp.terminate(nil) }

    private func openSettings() {
        settingsWC = SettingsWindowController(config: config) { [weak self] newCfg in
            guard let self = self else { return }
            self.config = newCfg
            self.applyHotkeys()
            let sOpt = HotkeyPresets.find(newCfg.selectHotkeyID, fallback: "opt_q")
            let dOpt = HotkeyPresets.find(newCfg.discardHotkeyID, fallback: "opt_d")
            let aOpt = HotkeyPresets.find(newCfg.askHotkeyID, fallback: "opt_w")
            let mode = newCfg.strictVisibleOnly ? "严格可见" : "完整内存"
            self.overlay.setContent(title: "🃏 设置已保存", text: "模型：\(newCfg.model)\n快捷键：\(sOpt.label) 选牌 · \(dOpt.label) 弃牌 · \(aOpt.label) 问AI\n背面牌策略：\(mode)（已立即生效）", loading: false, forceShow: true)
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWC?.showWindow(nil)
        settingsWC?.window?.makeKeyAndOrderFront(nil)
    }

    private func isStateStale(modDate: Date) -> Bool {
        if Date().timeIntervalSince(modDate) > 120 { return true }
        let balatroRunning = NSWorkspace.shared.runningApplications.contains { app in
            let name = (app.localizedName ?? "").lowercased()
            let bid = (app.bundleIdentifier ?? "").lowercased()
            return name.contains("balatro") || name == "love" || bid.contains("balatro") || bid.contains("love")
        }
        return !balatroRunning
    }

    private func startStateWatcher() {
        stateTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            let url = CoachClient.stateURL
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let modDate = attrs[.modificationDate] as? Date else {
                return
            }
            let staleNow = self.isStateStale(modDate: modDate)
            let fileChanged = (self.lastStateMod == nil || modDate > self.lastStateMod!)
            if !fileChanged && staleNow == self.lastRenderedStale { return }
            self.lastStateMod = modDate
            self.lastRenderedStale = staleNow
            if let fresh = CoachClient.loadFreshState() {
                let round = fresh.dict["round"] as? Int ?? 0
                let stateName = fresh.dict["state"] as? String ?? ""
                // Also clear run memory after Round 1 GAME_OVER or returning to MENU.
                let newRunAfterLoss = (self.lastStateNameSeen == "GAME_OVER" && stateName != "GAME_OVER")
                let returnedToMenu = (stateName == "MENU" && self.lastStateNameSeen != "MENU")
                let roundReset = (self.lastRoundSeen > 1 && round <= 1) || (self.lastRoundSeen >= 1 && round < self.lastRoundSeen)
                if newRunAfterLoss || returnedToMenu || roundReset {
                    self.recentMemory.removeAll()
                    self.lastAutoAISig = ""
                }
                self.lastRoundSeen = round
                self.lastStateNameSeen = stateName
                let handLabels = (fresh.dict["hand"] as? [[String: Any]] ?? []).compactMap { $0["label"] as? String }.joined(separator: ",")
                let shopNames = (fresh.dict["shop"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }.joined(separator: ",")
                let packNames = (fresh.dict["pack_cards"] as? [[String: Any]] ?? []).compactMap { ($0["display"] as? String) ?? ($0["name"] as? String) }.joined(separator: ",")
                let packChoices = fresh.dict["pack_choices"] ?? 0
                // Prefer the signature computed by coach.lua: it covers dollars,
                // jokers, consumables, shop, pack cards, hand levels and blind choices.
                // Fallback keeps compatibility with an older plugin file.
                let sig: String
                if let pluginSig = fresh.dict["signature"] as? String, !pluginSig.isEmpty {
                    sig = pluginSig
                } else {
                    sig = "\(stateName)|\(round)|\(fresh.dict["hands_left"] ?? 0)|\(fresh.dict["discards_left"] ?? 0)|\(handLabels)|\(shopNames)|\(packChoices)|\(packNames)"
                }
                let sigChanged = (sig != self.currentStateSig)
                self.currentStateSig = sig

                if sigChanged && self.isAnalyzing {
                    // Game state moved on -> cancel stale AI request
                    self.analyzeTask?.cancel()
                    self.analyzeToken += 1
                    self.isAnalyzing = false
                }

                if sigChanged || !fileChanged {
                    let (title, body) = CoachClient.formatLocalAdvice(from: fresh.dict, isStale: staleNow)
                    self.overlay.resetForNewState(title: title, text: body)
                    self.overlay.updateActionButtons(from: fresh.dict, isStale: staleNow)
                }

                // If Auto-AI is enabled, debounce slightly and query AI once per meaningful state change
                if self.config.autoAskAI && !staleNow && sigChanged {
                    let packStates: Set<String> = ["BUFFOON_PACK", "TAROT_PACK", "PLANET_PACK", "SPECTRAL_PACK", "STANDARD_PACK"]
                    let autoStates = packStates.union(["SELECTING_HAND", "SHOP", "BLIND_SELECT", "GAME_OVER"])
                    var shouldAuto = (sig != self.lastAutoAISig && autoStates.contains(stateName))
                    // Skip auto-AI call when local solver already guarantees a clean win.
                    if shouldAuto && stateName == "SELECTING_HAND",
                       let est = fresh.dict["pass_estimate"] as? [String: Any],
                       (est["guaranteed_now"] as? Bool) == true,
                       (est["has_unmodeled"] as? Bool) != true,
                       ((fresh.dict["boss_warnings"] as? [String] ?? []).isEmpty) {
                        shouldAuto = false
                    }
                    if shouldAuto {
                        self.lastAutoAISig = sig
                        self.autoAIDebounce?.cancel()
                        let work = DispatchWorkItem { [weak self] in
                            self?.triggerAnalyze(isAuto: true)
                        }
                        self.autoAIDebounce = work
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
                    }
                }
            }
        }
    }

    private func recommendedDiscardPlan(from dict: [String: Any]) -> (indices: [Int], mode: String, label: String)? {
        let discardsLeft = dict["discards_left"] as? Int ?? 0
        if let mc = dict["mc_lookahead"] as? [String: Any],
           (mc["enabled"] as? Bool) == true,
           let action = mc["best_action"] as? String,
           (action == "discard" || action == "hand_as_discard"),
           let indices = mc["best_indices"] as? [Int],
           !indices.isEmpty {
            return (indices, action, mc["best_label"] as? String ?? "蒙特卡洛推荐")
        }
        if let draw = dict["draw_advice"] as? [String: Any],
           let indices = draw["discard_indices"] as? [Int],
           !indices.isEmpty {
            let mode = discardsLeft == 0 ? "hand_as_discard" : (draw["action_mode"] as? String ?? "discard")
            return (indices, mode, draw["type"] as? String ?? "听牌弃牌")
        }
        if let ra = dict["recommended_action"] as? String,
           (ra == "discard" || ra == "hand_as_discard"),
           let mc = dict["mc_lookahead"] as? [String: Any],
           let opts = mc["options"] as? [[String: Any]],
           let dopt = opts.first(where: { ($0["action"] as? String) == ra && !(($0["indices"] as? [Int]) ?? []).isEmpty }),
           let dindices = dopt["indices"] as? [Int] {
            return (dindices, ra, dopt["label"] as? String ?? "备选弃牌")
        }
        return nil
    }

    private func triggerSelectDiscard() {
        let dOpt = HotkeyPresets.find(config.discardHotkeyID, fallback: "opt_d").label
        guard let fresh = CoachClient.loadFreshState(maxAgeSeconds: 3600) else {
            overlay.setContent(title: "弃 暂无游戏状态", text: "还没有收到插件状态；请用 start_modded.sh 启动 Balatro。", loading: false, forceShow: true)
            return
        }
        let stateName = fresh.dict["state"] as? String ?? ""
        guard stateName == "SELECTING_HAND" else {
            overlay.setAI(title: "弃 非出牌阶段", text: "请在对局出牌阶段使用 \(dOpt) 高亮推荐弃牌/过牌。", loading: false, forceShow: true)
            return
        }
        guard let plan = recommendedDiscardPlan(from: fresh.dict) else {
            overlay.setAI(title: "弃 暂无推荐弃牌", text: "当前手牌没有识别到明显听牌或 MC 弃牌建议（\(dOpt)）。", loading: false, forceShow: true)
            return
        }
        CoachClient.sendSelectCommand(indices: plan.indices)
        if plan.mode == "hand_as_discard" {
            overlay.setAI(title: "无弃牌 · 点蓝色出牌过牌", text: "已高亮废牌（\(plan.label)），请点蓝色「出牌」按钮（或底部「出废牌过牌」）。", loading: false, forceShow: true)
        }
    }

    private func triggerExecPlay() {
        guard let fresh = CoachClient.loadFreshState(maxAgeSeconds: 15),
              (fresh.dict["state"] as? String) == "SELECTING_HAND" else {
            overlay.setAI(title: "无法直接出牌", text: "当前不在出牌阶段或状态已停更，请确认游戏正常运行。", loading: false, forceShow: true)
            return
        }
        let discardsLeft = fresh.dict["discards_left"] as? Int ?? 0
        let recAction = fresh.dict["recommended_action"] as? String ?? "play"
        if discardsLeft == 0 && recAction == "hand_as_discard",
           let plan = recommendedDiscardPlan(from: fresh.dict) {
            CoachClient.sendCardActionCommand(action: "play_cards", indices: plan.indices)
            return
        }
        guard let plays = fresh.dict["best_plays"] as? [[String: Any]],
              let top = plays.first,
              let indices = top["indices"] as? [Int],
              !indices.isEmpty else {
            overlay.setAI(title: "无法直接出牌", text: "当前没有合法可出的牌型。", loading: false, forceShow: true)
            return
        }
        if (top["ox_risk"] as? Bool) == true {
            let alert = NSAlert()
            alert.messageText = "公牛 Boss 警告：确定出这手牌？"
            alert.informativeText = "打出当前最常用牌型会把金钱清零。"
            alert.addButton(withTitle: "仍然出牌")
            alert.addButton(withTitle: "取消")
            alert.window.level = .floating
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        CoachClient.sendCardActionCommand(action: "play_cards", indices: indices)
    }

    private func triggerExecDiscard() {
        guard let fresh = CoachClient.loadFreshState(maxAgeSeconds: 15),
              (fresh.dict["state"] as? String) == "SELECTING_HAND" else {
            overlay.setAI(title: "无法直接弃牌", text: "当前不在出牌阶段或状态已停更。", loading: false, forceShow: true)
            return
        }
        let discardsLeft = fresh.dict["discards_left"] as? Int ?? 0
        guard discardsLeft > 0 else {
            overlay.setAI(title: "已无弃牌次数", text: "当前剩余弃牌为 0；若要换牌请点「出废牌过牌」。", loading: false, forceShow: true)
            return
        }
        guard let plan = recommendedDiscardPlan(from: fresh.dict) else {
            overlay.setAI(title: "暂无推荐弃牌", text: "当前没有可执行的弃牌方案。", loading: false, forceShow: true)
            return
        }
        CoachClient.sendCardActionCommand(action: "discard_cards", indices: plan.indices)
    }

    private func triggerSelectBest() {
        guard let fresh = CoachClient.loadFreshState(maxAgeSeconds: 3600) else {
            overlay.setContent(title: "☝ 暂无游戏状态", text: "还没有收到插件状态；请用 start_modded.sh 启动 Balatro。", loading: false)
            return
        }

        // Pack opening: confirm before consuming a pack choice (irreversible).
        let packKind = fresh.dict["pack_kind"] as? String ?? ""
        if !packKind.isEmpty {
            guard let advice = fresh.dict["pack_advice"] as? [String: Any],
                  let picks = advice["picks"] as? [[String: Any]],
                  let top = picks.first,
                  let idx = top["index"] as? Int else {
                overlay.setContent(title: "🎁 开包阶段", text: "候选牌还没翻开，或本地暂无推荐。\n按问 AI 快捷键（默认 ⌥W）复核。", loading: false)
                return
            }
            let display = top["display"] as? String ?? top["name"] as? String ?? "?"
            let reason = top["reason"] as? String ?? advice["reason"] as? String ?? ""
            let topSlot = top["slot"] as? String ?? "none"
            let topSlotOK = top["slot_ok"] as? Bool ?? true
            if !topSlotOK {
                let slotName = topSlot == "joker" ? "小丑格" : "格子"
                overlay.setContent(title: "☝ 推荐牌需要先腾格", text: "「\(display)」需要\(slotName)，但当前已满。请先卖/用一张腾格；本次不会自动选择。", loading: false, forceShow: true)
                return
            }
            let packCards = fresh.dict["pack_cards"] as? [[String: Any]] ?? []
            if let matchCard = packCards.first(where: { ($0["index"] as? Int) == idx }) {
                if (matchCard["needs_hand_select"] as? Bool) == true {
                    overlay.setContent(title: "☝ 需先在手牌选牌", text: "「\(display)」需要先选中手牌目标再使用；本次不会自动触发，请手动操作。", loading: false, forceShow: true)
                    return
                }
                if (matchCard["can_direct_use"] as? Bool) == false {
                    overlay.setContent(title: "☝ 当前无法直接使用", text: "「\(display)」不满足当前使用条件；本次不会自动触发，请手动确认。", loading: false, forceShow: true)
                    return
                }
            }
            let alert = NSAlert()
            alert.messageText = "选择开包推荐：\(display)？"
            alert.informativeText = (reason.isEmpty ? "" : "理由：\(reason)\n") + "这会消耗一次开包选择，确认后不可撤销。"
            alert.addButton(withTitle: "选择")
            alert.addButton(withTitle: "取消")
            alert.window.level = .floating
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else { return }

            // Re-read right before sending: the pack may have changed while the dialog was open.
            guard let now = CoachClient.loadFreshState(maxAgeSeconds: 3600),
                  (now.dict["pack_kind"] as? String) == packKind,
                  let nowAdvice = now.dict["pack_advice"] as? [String: Any],
                  let nowPicks = nowAdvice["picks"] as? [[String: Any]],
                  let nowTop = nowPicks.first else {
                overlay.setContent(title: "☝ 画面已变化", text: "卡包候选或状态已经变了，请按 ⌥Q 重新确认。", loading: false)
                return
            }
            let nowIdx = nowTop["index"] as? Int ?? -1
            let nowDisplay = nowTop["display"] as? String ?? nowTop["name"] as? String ?? "?"
            let nowSlotOK = nowTop["slot_ok"] as? Bool ?? true
            if nowIdx != idx || nowDisplay != display || !nowSlotOK {
                overlay.setContent(title: "☝ 画面已变化", text: "卡包候选、状态或格子已经变了，请按 ⌥Q 重新确认。", loading: false)
                return
            }
            CoachClient.sendPackChoiceCommand(index: idx)
            overlay.setContent(title: "☝ 已选择开包推荐", text: "已选择：\(display)\n等待游戏状态更新…", loading: false)
            return
        }

        guard let plays = fresh.dict["best_plays"] as? [[String: Any]],
              let top = plays.first,
              let indices = top["indices"] as? [Int],
              !indices.isEmpty else {
            overlay.setContent(title: "☝ 暂无可选手牌", text: "请在对局出牌阶段（且已通过插件启动游戏）按选牌快捷键（默认 ⌥Q）。", loading: false)
            return
        }
        CoachClient.sendSelectCommand(indices: indices)
        if let ra = fresh.dict["recommended_action"] as? String, ra != "play" {
            let dOpt = HotkeyPresets.find(config.discardHotkeyID, fallback: "opt_d").label
            let reason = fresh.dict["recommended_reason"] as? String ?? ""
            let hint: String
            switch ra {
            case "use_consumable": hint = "当前推荐先用消耗品"
            case "hand_as_discard": hint = "当前已无弃牌，推荐先打废牌过牌（按 \(dOpt) 高亮废牌）"
            default: hint = "当前推荐先弃牌（按 \(dOpt) 高亮弃牌）"
            }
            overlay.setAI(title: "⚠️ 肌肉记忆提醒", text: "\(hint)：\(reason)\n已按你的操作抬起最高分出牌，请确认是否强出。", loading: false, forceShow: true)
        }
    }

    private func triggerAnalyze(isAuto: Bool = false) {
        if isAuto && isAnalyzing { return }

        // Manual click / hotkey always cancels any previous stuck request
        analyzeTask?.cancel()
        analyzeToken += 1
        let myToken = analyzeToken
        isAnalyzing = true

        let requestSig = currentStateSig
        let currentConfig = config
        if let fresh = CoachClient.loadFreshState() {
            let ante = fresh.dict["ante"] as? Int ?? 1
            let stateName = fresh.dict["state"] as? String ?? ""
            let isReview = stateName == "GAME_OVER"
            let reviewTitle = "📋 本局复盘"
            let finalTitle = isReview ? reviewTitle : (isAuto ? "🤖 自动 AI 建议（含局内记忆）" : "🧠 AI 深度建议（含局内记忆）")
            let streamingTitle = isReview ? "📋 正在复盘…" : finalTitle
            let memorySnapshot = recentMemory
            overlay.setAI(
                title: isReview ? streamingTitle : (isAuto ? "🤖 自动 AI 思考中" : "🧠 AI 深度建议"),
                text: "",
                loading: true,
                forceShow: !isAuto
            )
            analyzeTask = Task {
                do {
                    let advice = try await CoachClient.analyzeStateText(
                        stateJSON: fresh.rawJSON,
                        recentMemory: memorySnapshot,
                        config: currentConfig,
                        onPartial: { partial in
                            guard self.analyzeToken == myToken,
                                  self.currentStateSig == requestSig else { return }
                            self.overlay.updateAIStream(
                                title: streamingTitle,
                                text: partial
                            )
                        }
                    )
                    await MainActor.run {
                        guard self.analyzeToken == myToken, self.currentStateSig == requestSig else { return }
                        self.isAnalyzing = false
                        var guardNotes: [String] = []
                        if let note = CoachClient.budgetGuardNote(for: advice, state: fresh.dict) { guardNotes.append(note) }
                        if let note = CoachClient.blindGuardNote(for: advice, state: fresh.dict) { guardNotes.append(note) }
                        if let note = CoachClient.actionGuardNote(for: advice, state: fresh.dict) { guardNotes.append(note) }
                        if let note = CoachClient.slotGuardNote(for: advice, state: fresh.dict) { guardNotes.append(note) }
                        let displayAdvice = guardNotes.isEmpty ? advice : guardNotes.joined(separator: "\n") + "\n\n" + advice
                        let compact = displayAdvice.replacingOccurrences(of: "\n", with: " ")
                        let entry = "[底注\(ante)/\(stateName)] \(String(compact.prefix(110)))"
                        self.recentMemory.append(entry)
                        if self.recentMemory.count > 6 {
                            self.recentMemory.removeFirst(self.recentMemory.count - 6)
                        }
                        self.overlay.setAI(title: finalTitle, text: displayAdvice, loading: false)
                    }
                } catch is CancellationError {
                    // Replaced by a newer request
                } catch let uerr as URLError where uerr.code == .cancelled {
                    // Replaced by a newer request
                } catch {
                    await MainActor.run {
                        guard self.analyzeToken == myToken else { return }
                        self.isAnalyzing = false
                        self.overlay.setAI(title: "⚠️ AI 未能完成", text: error.localizedDescription, loading: false)
                    }
                }
            }
            return
        }
        if isAuto {
            isAnalyzing = false
            return
        }

        overlay.setContent(title: "🃏 正在抓图分析…", text: "未检测到插件实时数据，回退到截图模式。\n（用 start_modded.sh 启动游戏可启用 0 延迟插件模式）", loading: true)
        analyzeTask = Task {
            do {
                let jpeg = try WindowCapturer.captureBalatroJPEG()
                let advice = try await CoachClient.analyze(jpegData: jpeg, config: currentConfig)
                await MainActor.run {
                    guard self.analyzeToken == myToken else { return }
                    self.isAnalyzing = false
                    self.overlay.setContent(title: "🃏 建议出招（截图）", text: advice, loading: false)
                }
            } catch is CancellationError {
                // Replaced by a newer request
            } catch let uerr as URLError where uerr.code == .cancelled {
                // Replaced by a newer request
            } catch {
                await MainActor.run {
                    guard self.analyzeToken == myToken else { return }
                    self.isAnalyzing = false
                    self.overlay.setContent(title: "⚠️ 未能完成", text: error.localizedDescription, loading: false)
                }
            }
        }
    }
}

// Single-instance guard: only one HUD may run at a time. The lock is released
// by the kernel when the process exits or is killed.
let coachLockURL = FileManager.default.temporaryDirectory.appendingPathComponent("balatro-coach.lock")
let coachLockFD = open(coachLockURL.path, O_CREAT | O_RDWR, 0o600)
if coachLockFD >= 0, flock(coachLockFD, LOCK_EX | LOCK_NB) != 0 {
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
