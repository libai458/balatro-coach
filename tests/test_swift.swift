// Unit & integration test suite for BalatroCoach.swift core logic
// Compiled by concatenating BalatroCoach.swift (minus main entrypoint) + this file into /tmp/bc_swift_test

var sPassed = 0
var sFailed = 0

func sCheck(_ name: String, _ cond: Bool, _ detail: String = "") {
    if cond {
        sPassed += 1
    } else {
        sFailed += 1
        print("FAIL [\(name)]: \(detail)")
    }
}

func sEq<T: Equatable>(_ name: String, _ got: T, _ want: T) {
    if got == want {
        sPassed += 1
    } else {
        sFailed += 1
        print("FAIL [\(name)]: got=\(got) want=\(want)")
    }
}

// 1. budgetGuardNote tests
do {
    let state: [String: Any] = [
        "state": "SHOP",
        "dollars": 5,
        "bankrupt_at": 0,
        "budget_limit": 5,
        "shop": [
            ["name": "小丑", "cost": 8, "ready": false, "can_buy_after_selling": false],
            ["name": "小丑包", "cost": 4, "ready": true, "can_buy_after_selling": false],
            ["name": "蓝图", "cost": 10, "ready": false, "can_buy_after_selling": false],
        ],
    ]
    // Must NOT flag "小丑" when user recommends buying "小丑包"
    let note1 = CoachClient.budgetGuardNote(for: "推荐直接买小丑包。", state: state)
    sCheck("budget_guard_no_false_hit_pack", note1 == nil, "got \(note1 ?? "nil")")

    // Must flag buying unaffordable "蓝图"
    let note2 = CoachClient.budgetGuardNote(for: "建议立刻买蓝图补强。", state: state)
    sCheck("budget_guard_flags_unaffordable", note2?.contains("蓝图") == true, "got \(note2 ?? "nil")")

    // Must NOT flag explicit negation "不要买蓝图"
    let note3 = CoachClient.budgetGuardNote(for: "不要买蓝图，太贵了，直接跳过。", state: state)
    sCheck("budget_guard_ignores_negation", note3 == nil, "got \(note3 ?? "nil")")

    // Credit Card overdraft: budget_limit 25 lets user afford $10 item even with $5 cash
    let stateCC: [String: Any] = [
        "state": "SHOP",
        "dollars": 5,
        "bankrupt_at": -20,
        "budget_limit": 25,
        "shop": [
            ["name": "蓝图", "cost": 10, "ready": true, "can_buy_after_selling": false],
            ["name": "头脑风暴", "cost": 30, "ready": false, "can_buy_after_selling": false],
        ],
    ]
    sCheck("budget_guard_credit_allows_10", CoachClient.budgetGuardNote(for: "买蓝图。", state: stateCC) == nil)
    sCheck("budget_guard_credit_blocks_30", CoachClient.budgetGuardNote(for: "买头脑风暴。", state: stateCC)?.contains("头脑风暴") == true)
}

// 2. slotGuardNote tests
do {
    let fullPack: [String: Any] = [
        "state": "BUFFOON_PACK",
        "pack_kind": "BUFFOON_PACK",
        "joker_limit": 5,
        "free_joker_slots": 0,
        "jokers": [["name": "1"], ["name": "2"], ["name": "3"], ["name": "4"], ["name": "5"]],
        "pack_cards": [
            ["name": "卡文迪什", "edition": ""],
            ["name": "负片蓝图", "edition": "Negative"],
        ],
    ]
    sCheck("slot_guard_flags_full_direct_take", CoachClient.slotGuardNote(for: "直接拿卡文迪什", state: fullPack) != nil)
    sCheck("slot_guard_allows_sell_first", CoachClient.slotGuardNote(for: "先卖 1 号腾格再拿卡文迪什", state: fullPack) == nil)
    sCheck("slot_guard_allows_negative", CoachClient.slotGuardNote(for: "直接拿负片蓝图", state: fullPack) == nil)
}

// 3. actionGuardNote tests
do {
    let noDiscards: [String: Any] = [
        "state": "SELECTING_HAND",
        "discards_left": 0,
    ]
    sCheck("action_guard_flags_discard_at_zero", CoachClient.actionGuardNote(for: "动作：弃牌\n选牌：♠2 ♣3", state: noDiscards) != nil)
    sCheck("action_guard_allows_play_cycle", CoachClient.actionGuardNote(for: "动作：点出牌过牌\n选牌：♠2 ♣3", state: noDiscards) == nil)
}

// 4. blindGuardNote tests
do {
    let bossActive: [String: Any] = [
        "state": "BLIND_SELECT",
        "active_blind": ["kind": "Boss", "blind_zh": "灵媒（必须出满5张牌）"],
    ]
    sCheck("blind_guard_flags_small_on_boss", CoachClient.blindGuardNote(for: "选择打小盲注更稳。", state: bossActive) != nil)
    sCheck("blind_guard_allows_boss", CoachClient.blindGuardNote(for: "直接打 Boss。", state: bossActive) == nil)
}

// 5. compactStateJSON tests
do {
    let raw = """
    {"state":"SELECTING_HAND","ante":2,"dollars":12,"timestamp":123,"signature":"abc","deck_key":"b_red","hot_reload_error":"","most_played_hand":"Flush","only_hand":"","recommended_action":"play","pass_estimate":{"theoretical_pass":true,"guaranteed_now":true},"hand_levels":{"Flush":{"level":3,"played":5},"High Card":{"level":1,"played":0},"Pair":{"level":2,"played":0}},"best_plays":[{"hand":"Flush","score":1200,"scoring_indices":[1,2,3,4,5],"ev_note":""}],"draw_advice":{"type":"同花听牌"},"shop":[{"name":"x"}],"pack_cards":[],"pack_kind":"","jokers":[],"hand":[],"consumables":[]}
    """
    let compacted = CoachClient.compactStateJSON(from: raw)
    sCheck("compact_drops_timestamp", !compacted.contains("\"timestamp\""))
    sCheck("compact_drops_signature", !compacted.contains("\"signature\""))
    sCheck("compact_drops_unused_hand", !compacted.contains("\"High Card\""))
    sCheck("compact_keeps_leveled_hand", compacted.contains("\"Pair\""))
    sCheck("compact_hides_draw_when_guaranteed", !compacted.contains("\"draw_advice\""))
    sCheck("compact_drops_shop_outside_shop", !compacted.contains("\"shop\""))
    sCheck("compact_keeps_jokers_array", compacted.contains("\"jokers\""))
}

// 6. survivalSummaryBlock + formatLocalAdvice tests
do {
    let raw = """
    {"state":"SELECTING_HAND","ante":2,"round":4,"dollars":1,"hands_left":2,"discards_left":0,"chips":100,"blind_chips":900,"blind_name":"Small Blind","blind_zh":"小盲注","best_plays":[{"hand":"Pair","hand_zh":"对子","cards":["♠8","♣8"],"chips":30,"mult":2,"score":60}],"pass_estimate":{"top_score":60,"remaining_need":800,"hands_left":2,"required_average":400,"guaranteed_now":false,"theoretical_pass":false,"has_unmodeled":false},"recommended_action":"hand_as_discard","recommended_reason":"连打小牌必死","jokers":[],"consumables":[],"hand":[],"last_verification":{"hand":"对子","actual":120,"predicted":120}}
    """
    let summary = CoachClient.survivalSummaryBlock(from: raw)
    sCheck("summary_warns_lethal_gap", summary.contains("必死"), summary)
    let parsed = try! JSONSerialization.jsonObject(with: raw.data(using: .utf8)!) as! [String: Any]
    let (title, body) = CoachClient.formatLocalAdvice(from: parsed)
    sCheck("local_title_nonempty", !title.isEmpty)
    sCheck("local_body_mentions_cycle", body.contains("出牌过牌"), body)
    sCheck("local_body_shows_verify", body.contains("与本地估算一致"), body)

    // 6b. Round 2 SHOP rendering: archetype_report, pivot_advice, anti-synergy & T0 voucher tags
    let shopRaw = """
    {
      "state":"SHOP","ante":3,"dollars":20,"interest_floor":20,"reroll_cost":5,
      "jokers":[{"name":"窃贼"},{"name":"烧焦小丑"}],
      "joker_limit":5,"free_joker_slots":3,"consumables":[],
      "archetype_report":{"top_name":"顺子流","top_score":26,"target_hand":"Straight","target_hand_zh":"顺子"},
      "pivot_advice":{"should_pivot":true,"target_hand":"Straight","target_hand_zh":"顺子","reason":"即将撞Boss克制人头流，改升顺子"},
      "shop":[
        {"kind":"voucher","key":"v_antimatter","name":"反物质","cost":10,"ready":true,"shop_score":48,"shop_note":"T0·+1小丑槽位（无脑必买）"},
        {"kind":"card","slot":"joker","key":"j_burglar","name":"窃贼","cost":6,"ready":true,"synergy_bonus":-12,"synergy_note":"反协同：窃贼清零弃牌，废掉烧焦小丑！","shop_score":10}
      ]
    }
    """
    let shopParsed = try! JSONSerialization.jsonObject(with: shopRaw.data(using: .utf8)!) as! [String: Any]
    let (sTitle, sBody) = CoachClient.formatLocalAdvice(from: shopParsed)
    sCheck("shop_title_nonempty", !sTitle.isEmpty)
    sCheck("shop_renders_archetype", sBody.contains("流派匹配") && sBody.contains("顺子流"), sBody)
    sCheck("shop_renders_pivot", sBody.contains("转型建议") && sBody.contains("改升顺子"), sBody)
    sCheck("shop_renders_anti_syn", sBody.contains("反协同"), sBody)
    sCheck("shop_renders_t0_voucher", sBody.contains("T0必买"), sBody)
}

// 7. MarkdownRenderer smoke test
do {
    let attr = MarkdownRenderer.render("**动作**：出牌\n- `♠A` `♠K`\n普通文本")
    sCheck("markdown_strips_bold_stars", !attr.string.contains("**"), attr.string)
    sCheck("markdown_keeps_text", attr.string.contains("出牌") && attr.string.contains("♠A"), attr.string)
}

// 8. AppConfig roundtrip decoding (backward compatibility with old JSON missing new fields)
do {
    let oldJSON = #"{"provider":"gemini","apiKey":"test-key","baseURL":"","model":"gemini-2.5-flash"}"#.data(using: .utf8)!
    let cfg = try! JSONDecoder().decode(AppConfig.self, from: oldJSON)
    sEq("cfg_default_select_key", cfg.selectHotkeyID, "opt_q")
    sEq("cfg_default_discard_key", cfg.discardHotkeyID, "opt_d")
    sEq("cfg_default_ask_key", cfg.askHotkeyID, "opt_w")
    sEq("cfg_default_overlay", cfg.inGameOverlay, true)
    sEq("cfg_default_strict", cfg.strictVisibleOnly, false)
}

// 9. callOpenAITextStreaming against local mock HTTP server (SSE + pretty multi-line non-SSE + error)
if let portStr = ProcessInfo.processInfo.environment["MOCK_LLM_PORT"], let port = Int(portStr) {
    var done = false
    Task {
        var cfg = AppConfig()
        cfg.provider = .openaiCompatible
        cfg.apiKey = "mock-key"
        cfg.model = "mock-model"

        // 9a. Standard SSE streaming
        cfg.baseURL = "http://127.0.0.1:\(port)/sse/v1"
        var partials: [String] = []
        do {
            let res = try await CoachClient.analyzeStateText(
                stateJSON: #"{"state":"SHOP","dollars":10,"shop":[]}"#,
                recentMemory: [],
                config: cfg,
                onPartial: { txt in partials.append(txt) }
            )
            sEq("stream_sse_final", res, "推荐直接跳过商店。")
            sCheck("stream_sse_had_partials", partials.count >= 2, "count=\(partials.count)")
        } catch {
            sCheck("stream_sse_no_error", false, "\(error)")
        }

        // 9b. Gateway ignoring stream=true and returning pretty-printed multi-line JSON
        cfg.baseURL = "http://127.0.0.1:\(port)/multiline/v1"
        do {
            let res = try await CoachClient.analyzeStateText(
                stateJSON: #"{"state":"SHOP","dollars":10,"shop":[]}"#,
                recentMemory: [],
                config: cfg,
                onPartial: { _ in }
            )
            sEq("stream_multiline_json_fallback", res, "多行JSON回退成功")
        } catch {
            sCheck("stream_multiline_json_no_error", false, "\(error)")
        }

        // 9c. Gateway returning reasoning_content only (no content)
        cfg.baseURL = "http://127.0.0.1:\(port)/reasoning_only/v1"
        do {
            let res = try await CoachClient.analyzeStateText(
                stateJSON: #"{"state":"SHOP","dollars":10,"shop":[]}"#,
                recentMemory: [],
                config: cfg,
                onPartial: { _ in }
            )
            sCheck("stream_reasoning_fallback", res.contains("思考"), res)
        } catch {
            sCheck("stream_reasoning_no_error", false, "\(error)")
        }

        // 9d. HTTP 500 error propagation
        cfg.baseURL = "http://127.0.0.1:\(port)/err/v1"
        do {
            _ = try await CoachClient.analyzeStateText(
                stateJSON: #"{"state":"SHOP","dollars":10,"shop":[]}"#,
                recentMemory: [],
                config: cfg,
                onPartial: { _ in }
            )
            sCheck("stream_error_throws", false, "expected throw")
        } catch {
            sCheck("stream_error_throws", "\(error)".contains("500"), "\(error)")
        }

        await MainActor.run { done = true }
    }
    let deadline = Date().addingTimeInterval(12)
    while !done && Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }
    sCheck("stream_tests_completed_without_hang", done)
}

print("\nSWIFT TEST SUMMARY: \(sPassed) passed, \(sFailed) failed")
if sFailed > 0 { exit(1) }
