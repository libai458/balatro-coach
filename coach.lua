-- BalatroCoach Lua Mod (Hybrid Mode)
-- 1) Exports 100% accurate live game state to ~/.balatro-coach-state.json
-- 2) Runs an instant (<1ms) local brute-force solver for best hand + exact draw odds

local M = {}

local HOME = os.getenv("HOME") or ""
local MOD_PATH = HOME .. "/Library/Application Support/Balatro/Mods/BalatroCoach/coach.lua"
local STATE_PATH = HOME .. "/.balatro-coach-state.json"
local TMP_PATH = STATE_PATH .. ".tmp"
local CMD_PATH = HOME .. "/.balatro-coach-cmd.json"
local PREFS_PATH = HOME .. "/.balatro-coach-prefs.json"
local VERIFY_LOG_PATH = HOME .. "/.balatro-coach-verify.jsonl"
local POLL_INTERVAL = 0.35
local CMD_POLL_INTERVAL = 0.15

local function load_prefs()
    local f = io.open(PREFS_PATH, "r")
    if not f then return { strict_visible_only = false, in_game_overlay = true, overlay_position = "mid_right" } end
    local raw = f:read("*a") or ""
    f:close()
    local strict = raw:find('"strict_visible_only"%s*:%s*true') ~= nil
    local overlay = true
    if raw:find('"in_game_overlay"%s*:%s*false') ~= nil then
        overlay = false
    end
    local pos = raw:match('"overlay_position"%s*:%s*"([%a_]+)"') or "mid_right"
    if pos ~= "mid_right" and pos ~= "top_right" and pos ~= "top_left" and pos ~= "bottom_left" then
        pos = "mid_right"
    end
    return { strict_visible_only = strict, in_game_overlay = overlay, overlay_position = pos }
end

local cached_prefs = load_prefs()
local overlay_state = nil
local overlay_font = nil
local overlay_font_size = 0
local overlay_font_tried = false
local overlay_font_is_cjk = false
local last_reload_error = ""

local timer = 0
local cmd_timer = 0
local last_sig = ""
local last_write_ts = 0
-- Keep the last processed command timestamp across hot reloads so an old
-- command cannot be replayed by a freshly loaded module.
local last_cmd_ts = tonumber(_BALATRO_COACH_LAST_CMD_TS) or 0
-- On a fresh game process, do not replay the last HUD command from disk.
do
    local f = io.open(CMD_PATH, "r")
    if f then
        local raw = f:read("*a")
        f:close()
        local ts = raw and tonumber(raw:match('"ts"%s*:%s*([%d%.]+)')) or nil
        if ts and ts > last_cmd_ts then last_cmd_ts = ts end
    end
end
local loaded_source = nil
do
    local f = io.open(MOD_PATH, "r")
    if f then
        loaded_source = f:read("*a")
        f:close()
    end
end
local reload_timer = 0
local RELOAD_POLL = 3
-- Last played hand verification: predicted by the local model vs what the
-- game actually displayed while scoring ("界面对账").
local play_tracker = nil
local last_verification = nil
-- Snapshot from the last SELECTING_HAND frame (hands_left and per-hand
-- played_this_round). Used at HAND_PLAYED so Card Sharp/Dusk are predicted
-- with pre-play values even after the game increments/decrements them.
local pre_play = nil

-- MARK: - Minimal JSON encoder

local function json_escape(s)
    s = tostring(s or "")
    s = s:gsub("\\", "\\\\")
    s = s:gsub('"', '\\"')
    s = s:gsub("\n", "\\n")
    s = s:gsub("\r", "\\r")
    s = s:gsub("\t", "\\t")
    return '"' .. s .. '"'
end

local function is_array(t)
    local count = 0
    for k, _ in pairs(t) do
        if type(k) ~= "number" or k < 1 or math.floor(k) ~= k then
            return false
        end
        count = count + 1
    end
    return count == #t
end

local function to_json(val)
    local tv = type(val)
    if val == nil then
        return "null"
    elseif tv == "boolean" then
        return val and "true" or "false"
    elseif tv == "number" then
        if val ~= val or val == math.huge or val == -math.huge then
            return "0"
        end
        if math.floor(val) == val then
            return string.format("%.0f", val)
        end
        return string.format("%.2f", val)
    elseif tv == "string" then
        return json_escape(val)
    elseif tv == "table" then
        if is_array(val) then
            local parts = {}
            for i = 1, #val do
                parts[#parts + 1] = to_json(val[i])
            end
            return "[" .. table.concat(parts, ",") .. "]"
        else
            local parts = {}
            for k, v in pairs(val) do
                parts[#parts + 1] = json_escape(tostring(k)) .. ":" .. to_json(v)
            end
            return "{" .. table.concat(parts, ",") .. "}"
        end
    end
    return json_escape(tostring(val))
end

-- MARK: - Card Helpers

local SUIT_SYMBOL = {
    Spades = "♠",
    Hearts = "♥",
    Clubs = "♣",
    Diamonds = "♦",
}

local RANK_LABEL = {
    [2] = "2", [3] = "3", [4] = "4", [5] = "5",
    [6] = "6", [7] = "7", [8] = "8", [9] = "9",
    [10] = "10", [11] = "J", [12] = "Q", [13] = "K", [14] = "A",
}

local BOOSTER_ZH = {
    ["Buffoon Pack"] = "小丑包",
    ["Jumbo Buffoon Pack"] = "巨型小丑包",
    ["Mega Buffoon Pack"] = "超级小丑包",
    ["Arcana Pack"] = "秘术包（塔罗）",
    ["Jumbo Arcana Pack"] = "巨型秘术包",
    ["Mega Arcana Pack"] = "超级秘术包",
    ["Celestial Pack"] = "天体包（星球）",
    ["Jumbo Celestial Pack"] = "巨型天体包",
    ["Mega Celestial Pack"] = "超级天体包",
    ["Standard Pack"] = "标准包（扑克）",
    ["Jumbo Standard Pack"] = "巨型标准包",
    ["Mega Standard Pack"] = "超级标准包",
    ["Spectral Pack"] = "幻灵包",
    ["Jumbo Spectral Pack"] = "巨型幻灵包",
    ["Mega Spectral Pack"] = "超级幻灵包",
}

local TAG_ZH = {
    tag_uncommon = "罕见标签（商店免费罕见小丑）",
    tag_rare = "稀有标签（商店免费稀有小丑）",
    tag_negative = "负片标签（商店免费负片小丑）",
    tag_foil = "闪箔标签（商店免费闪箔小丑）",
    tag_holo = "全息标签（商店免费全息小丑）",
    tag_polychrome = "多彩标签（商店免费多彩小丑）",
    tag_investment = "投资标签（击败Boss+$25）",
    tag_voucher = "优惠券标签（下一商店多1张优惠券）",
    tag_boss = "Boss标签（重随Boss盲注）",
    tag_standard = "标准标签（免费超级标准包）",
    tag_charm = "魅力标签（免费超级秘术包）",
    tag_meteor = "流星标签（免费超级天体包）",
    tag_buffoon = "小丑标签（免费超级小丑包）",
    tag_ethereal = "空灵标签（免费幻灵包）",
    tag_coupon = "优惠标签（下一商店初始免费）",
    tag_double = "双倍标签（复制下一个标签）",
    tag_juggle = "杂耍标签（下回合+3手牌上限）",
    tag_d_six = "D6标签（下一商店刷新免费起）",
    tag_top_up = "补充标签（最多生成2张普通小丑）",
    tag_skip = "速度标签（本局每跳过1次+$5）",
    tag_orbital = "轨道标签（某个牌型升3级）",
    tag_economy = "经济标签（金钱翻倍，最多+$40）",
    tag_garbage = "垃圾标签（本局每剩余1次弃牌+$1）",
    tag_handy = "方便标签（本局每出1次牌+$1）",
}

local BOSS_ZH = {
    bl_small = "小盲注",
    bl_big = "大盲注",
    bl_hook = "钩子（每次出牌随机弃2张）",
    bl_ox = "公牛（出最常用牌型金钱归零）",
    bl_house = "房子（首次发牌背面朝上）",
    bl_wall = "高墙（超高目标分数）",
    bl_wheel = "轮子（1/7牌背面朝上）",
    bl_arm = "手臂（打出的牌型降1级）",
    bl_club = "梅花（梅花牌被削弱）",
    bl_fish = "鱼（出牌后抽的牌背面朝上）",
    bl_psychic = "灵媒（必须出满5张牌）",
    bl_goad = "刺棒（黑桃牌被削弱）",
    bl_water = "水（初始弃牌次数为0）",
    bl_window = "窗户（方块牌被削弱）",
    bl_manacle = "手铐（手牌上限-1）",
    bl_eye = "眼睛（不能重复出同一种牌型）",
    bl_mouth = "嘴巴（只能出一种牌型）",
    bl_plant = "植物（人头牌被削弱）",
    bl_serpent = "毒蛇（出牌/弃牌后只补3张）",
    bl_pillar = "支柱（本底注打过的牌被削弱）",
    bl_needle = "针（只能出1次牌）",
    bl_head = "头颅（红桃牌被削弱）",
    bl_tooth = "牙齿（每打1张牌扣$1）",
    bl_flint = "燧石（基础筹码和倍率减半）",
    bl_mark = "标记（人头牌背面朝上）",
    bl_final_acorn = "琥珀橡果（翻转并洗乱小丑）",
    bl_final_leaf = "翠绿树叶（售卖1张小丑前所有牌削弱）",
    bl_final_vessel = "紫罗兰杯（超大目标分数）",
    bl_final_heart = "深红之心（每回合禁用1张小丑）",
    bl_final_bell = "蔚蓝铃铛（每回合强制选中1张牌）",
}

local function translate_booster(nm)
    if BOOSTER_ZH[nm] then return BOOSTER_ZH[nm] end
    return nm
end

local function translate_tag(tag_key)
    if not tag_key or tag_key == "" then return "" end
    if TAG_ZH[tag_key] then return TAG_ZH[tag_key] end
    if G and G.localization and G.localization.descriptions and G.localization.descriptions.Tag then
        local loc = G.localization.descriptions.Tag[tag_key]
        if loc and loc.name then return tostring(loc.name) end
    end
    return tostring(tag_key)
end

local function translate_boss(blind_key)
    if not blind_key or blind_key == "" then return "" end
    if BOSS_ZH[blind_key] then return BOSS_ZH[blind_key] end
    if G and G.localization and G.localization.descriptions and G.localization.descriptions.Blind then
        local loc = G.localization.descriptions.Blind[blind_key]
        if loc and loc.name then return tostring(loc.name) end
    end
    return tostring(blind_key)
end

local function is_expiring_joker(c)
    local a = c and c.ability
    if not a then return false, "" end
    local ck = (c.config and c.config.center and c.config.center.key) or ""
    if a.perishable and tonumber(a.perish_tally) and tonumber(a.perish_tally) <= 1 then
        return true, "易腐剩最后1回合"
    end
    if ck == "j_turtle_bean" and type(a.extra) == "table" then
        local hs = tonumber(a.extra.h_size or 0) or 0
        local hm = tonumber(a.extra.h_mod or 1) or 1
        if hs <= hm then return true, string.format("手牌+%d将自毁", hs) end
    elseif ck == "j_popcorn" then
        local m = tonumber(a.mult or 0) or 0
        local step = tonumber(a.extra or 4) or 4
        if m <= step then return true, string.format("仅剩+%d倍率将归零", m) end
    elseif ck == "j_ice_cream" and type(a.extra) == "table" then
        local ch = tonumber(a.extra.chips or 0) or 0
        local step = tonumber(a.extra.chip_mod or 5) or 5
        if ch <= step * 4 then return true, string.format("仅剩+%d筹码即将融化", ch) end
    elseif ck == "j_selzer" then
        local rem = tonumber(a.extra or 0) or 0
        if rem <= 2 then return true, string.format("仅剩%d手触发", rem) end
    end
    return false, ""
end

local function extract_joker_stats(c, dollars)
    local a = c and c.ability
    if not a then return "", false, false, 1 end
    local ck = (c.config and c.config.center and c.config.center.key) or ""
    local parts = {}
    local is_xmult = false
    local is_add_mult = false
    local xmult_val = 1

    if c.edition and c.edition.polychrome then
        is_xmult = true
        xmult_val = xmult_val * 1.5
        parts[#parts + 1] = "多彩×1.5"
    elseif c.edition and c.edition.holo then
        is_add_mult = true
        parts[#parts + 1] = "全息+10倍率"
    elseif c.edition and c.edition.foil then
        parts[#parts + 1] = "闪箔+50筹码"
    end

    if ck == "j_bootstraps" and type(a.extra) == "table" then
        local d = math.max(0, tonumber(dollars or 0) or 0)
        local per = tonumber(a.extra.mult or 2) or 2
        local step = math.max(1, tonumber(a.extra.dollars or 5) or 5)
        local live_m = per * math.floor(d / step)
        if live_m > 0 then
            is_add_mult = true
            parts[#parts + 1] = string.format("当前+%d倍率", live_m)
        end
        return table.concat(parts, " "), is_xmult, is_add_mult, xmult_val
    end
    if ck == "j_turtle_bean" and type(a.extra) == "table" then
        local hs = tonumber(a.extra.h_size or 0) or 0
        local exp, _ = is_expiring_joker(c)
        if hs > 0 then
            parts[#parts + 1] = string.format("手牌+%d%s", hs, exp and "(即将过期)" or "")
        end
        return table.concat(parts, " "), is_xmult, is_add_mult, xmult_val
    end

    local mult = tonumber(a.mult or 0) or 0
    if mult > 0 then
        is_add_mult = true
        parts[#parts + 1] = string.format("+%.0f倍率", mult)
    end
    local t_mult = tonumber(a.t_mult or 0) or 0
    if t_mult > 0 then
        is_add_mult = true
        parts[#parts + 1] = string.format("触发+%.0f倍率", t_mult)
    end
    local t_chips = tonumber(a.t_chips or 0) or 0
    if t_chips > 0 then
        parts[#parts + 1] = string.format("触发+%.0f筹码", t_chips)
    end
    local x_mult = tonumber(a.x_mult or a.Xmult or 1) or 1
    if x_mult > 1 then
        is_xmult = true
        xmult_val = xmult_val * x_mult
        parts[#parts + 1] = string.format("×%.2g倍率", x_mult)
    end

    if type(a.extra) == "table" then
        local ex_xm = tonumber(a.extra.Xmult or a.extra.x_mult or 1) or 1
        if ex_xm > 1 and x_mult <= 1 then
            is_xmult = true
            xmult_val = xmult_val * ex_xm
            parts[#parts + 1] = string.format("×%.2g倍率", ex_xm)
        end
        local ex_m = tonumber(a.extra.mult or 0) or 0
        if ex_m > 0 and mult == 0 then
            is_add_mult = true
            parts[#parts + 1] = string.format("当前+%.0f倍率", ex_m)
        end
        local ex_c = tonumber(a.extra.chips or 0) or 0
        if ex_c > 0 and t_chips == 0 then
            parts[#parts + 1] = string.format("当前+%.0f筹码", ex_c)
        end
        local ex_em = tonumber(a.extra.extra_mult or 0) or 0
        if ex_em > 0 then
            is_add_mult = true
            parts[#parts + 1] = string.format("成长+%.0f", ex_em)
        end
    end

    -- Capture Caino's ability.caino_xmult if present.
    local caino_xm = tonumber(a.caino_xmult or 1) or 1
    if caino_xm > 1 and x_mult <= 1 then
        is_xmult = true
        xmult_val = xmult_val * caino_xm
        parts[#parts + 1] = string.format("×%.2g倍率", caino_xm)
    end

    if xmult_val <= 1 or (c.edition and c.edition.polychrome and xmult_val == 1.5) then
        local DEFAULT_XM = {
            j_cavendish = 3, j_family = 4, j_trio = 3, j_order = 3,
            j_blackboard = 3, j_card_sharp = 3, j_acrobat = 3, j_flower_pot = 3,
            j_duo = 2, j_tribe = 2, j_triboulet = 2, j_idol = 2,
            j_photograph = 2, j_seeing_double = 2, j_baseball = 1.5,
            j_ancient = 1.5, j_bloodstone = 1.5,
        }
        if DEFAULT_XM[ck] then
            is_xmult = true
            xmult_val = xmult_val * DEFAULT_XM[ck]
        end
    end

    return table.concat(parts, " "), is_xmult, is_add_mult, xmult_val
end

-- Shared Joker classification tables (single source of truth across
-- scoring, pack weighting, shop synergy, and order tips).
local XMULT_JOKER_KEYS = {
    j_duo = true, j_trio = true, j_family = true, j_order = true, j_tribe = true,
    j_cavendish = true, j_photograph = true, j_triboulet = true, j_blackboard = true,
    j_seeing_double = true, j_flower_pot = true, j_card_sharp = true, j_acrobat = true,
    j_stencil = true, j_baron = true, j_baseball = true, j_hologram = true,
    j_constellation = true, j_madness = true, j_obelisk = true, j_ramen = true,
    j_campfire = true, j_drivers_license = true, j_throwback = true, j_glass = true,
    j_lucky_cat = true, j_caino = true, j_yorick = true, j_vampire = true,
    j_steel_joker = true, j_hit_the_road = true, j_bloodstone = true, j_idol = true, j_ancient = true,
}

local CHIPS_JOKER_KEYS = {
    j_blue_joker = true, j_bull = true, j_stuntman = true, j_banner = true,
    j_ice_cream = true, j_runner = true, j_square = true, j_wee = true,
    j_sly = true, j_wily = true, j_clever = true, j_devious = true, j_crafty = true,
    j_scary_face = true, j_odd_todd = true, j_arrowhead = true, j_scholar = true,
    j_walkie_talkie = true, j_hiker = true, j_castle = true, j_stone = true,
}

local ECON_JOKER_KEYS = {
    j_rocket = true, j_golden = true, j_cloud_9 = true, j_to_the_moon = true,
    j_satellite = true, j_delayed_grat = true, j_business = true,
    j_reserved_parking = true, j_mail = true, j_egg = true,
    j_faceless = true, j_trading = true, j_midas_mask = true, j_ticket = true,
    j_matador = true, j_todo_list = true, j_gift = true,
}

local HAND_TYPE_JOKER_REQ = {
    j_jolly = "Pair", j_sly = "Pair", j_duo = "Pair",
    j_mad = "Two Pair", j_clever = "Two Pair",
    j_zany = "Three of a Kind", j_wily = "Three of a Kind", j_trio = "Three of a Kind",
    j_crazy = "Straight", j_devious = "Straight", j_order = "Straight",
    j_droll = "Flush", j_crafty = "Flush", j_tribe = "Flush",
    j_family = "Four of a Kind",
}

local SUIT_SYNERGY_JOKERS = {
    j_greedy_joker = true, j_lusty_joker = true, j_wrathful_joker = true, j_gluttenous_joker = true,
    j_arrowhead = true, j_onyx_agate = true, j_bloodstone = true, j_rough_gem = true,
    j_tribe = true, j_droll = true, j_crafty = true,
}

local RETRIGGER_FACE_JOKERS = {
    j_photograph = true, j_triboulet = true, j_smiley = true, j_scary_face = true,
}

local HAND_CONTAINS_SYNERGY = {
    Pair = { Pair = true, ["Two Pair"] = true, ["Three of a Kind"] = true, ["Full House"] = true, ["Four of a Kind"] = true },
    ["Two Pair"] = { ["Two Pair"] = true, ["Full House"] = true },
    ["Three of a Kind"] = { ["Three of a Kind"] = true, ["Full House"] = true, ["Four of a Kind"] = true },
    Straight = { Straight = true, ["Straight Flush"] = true },
    Flush = { Flush = true, ["Straight Flush"] = true, ["Flush House"] = true, ["Flush Five"] = true },
}

local HAND_ZH

-- Full 12-Planet fallback map (covers preview/shop cards missing consumeable.hand_type)
local PLANET_HAND_MAP = {
    c_pluto = "High Card",
    c_mercury = "Pair",
    c_uranus = "Two Pair",
    c_venus = "Three of a Kind",
    c_saturn = "Straight",
    c_jupiter = "Flush",
    c_earth = "Full House",
    c_mars = "Four of a Kind",
    c_neptune = "Straight Flush",
    c_planet_x = "Five of a Kind",
    c_ceres = "Flush House",
    c_eris = "Flush Five",
}

-- Complete 32-Voucher strategic valuation table (base score, tier, concise Chinese note)
local VOUCHER_META = {
    v_antimatter       = { score = 48, tier = "T0", note = "+1小丑槽位（无脑必买）" },
    v_grabber          = { score = 42, tier = "T0", note = "+1出牌次数（兼顾经济与容错）" },
    v_nacho_tong       = { score = 42, tier = "T0", note = "+1出牌次数（T0神器）" },
    v_wasteful         = { score = 38, tier = "T0", note = "+1弃牌次数（极大降低卡手死）" },
    v_recyclomancy     = { score = 38, tier = "T0", note = "+1弃牌次数（稳定追大牌/烧焦）" },
    v_overstock_norm   = { score = 36, tier = "T0", note = "商店+1槽位（显著提高找核心概率）" },
    v_overstock_plus   = { score = 38, tier = "T0", note = "商店+1槽位（后期滚雪球）" },
    v_clearance_sale   = { score = 38, tier = "T0", note = "全场75折（长期巨额省钱）" },
    v_liquidation      = { score = 40, tier = "T0", note = "全场5折（无脑必买）" },
    v_seed_money       = { score = 36, tier = "T0", note = "利息上限升至$50（经济起飞）" },
    v_money_tree       = { score = 36, tier = "T0", note = "利息上限升至$100（后期神券）" },
    v_observatory      = { score = 36, tier = "T1", note = "槽内星球提供×1.5倍率（极强上限）" },
    v_telescope        = { score = 34, tier = "T1", note = "天体包必出最常用牌型星球" },
    v_paint_brush      = { score = 34, tier = "T1", note = "+1手牌上限（顺子/同花/手持全受益）" },
    v_palette          = { score = 35, tier = "T1", note = "+1手牌上限（T1强推）" },
    v_retcon           = { score = 34, tier = "T1", note = "无限重随Boss（彻底告别天敌死局）" },
    v_directors_cut    = { score = 30, tier = "T1", note = "每底注可重随1次Boss（防植物/克制）" },
    v_reroll_surplus   = { score = 30, tier = "T1", note = "重掷费用-$2（后期找核心必备）" },
    v_reroll_glut      = { score = 32, tier = "T1", note = "重掷费用再-$2（刷新自由）" },
    v_crystal_ball     = { score = 28, tier = "T1", note = "+1消耗品槽（配天文台/佩尔科更香）" },
    v_blank            = { score = 26, tier = "T1", note = "解锁反物质(+1小丑槽)，闲钱值得投资" },
    v_tarot_merchant   = { score = 22, tier = "T2", note = "商店塔罗变多（适合改牌/占卜师）" },
    v_tarot_tycoon     = { score = 24, tier = "T2", note = "商店塔罗大幅变多（强改牌）" },
    v_planet_merchant  = { score = 22, tier = "T2", note = "商店星球变多（适合星座/天文台）" },
    v_planet_tycoon    = { score = 24, tier = "T2", note = "商店星球大幅变多（配星座极强）" },
    v_omen_globe       = { score = 24, tier = "T2", note = "秘术包可出幻灵（蜡封/魂牌上限）" },
    v_hone             = { score = 22, tier = "T2", note = "闪箔/全息/多彩概率×2" },
    v_glow_up          = { score = 26, tier = "T2", note = "闪箔/全息/多彩概率×4" },
    v_hieroglyph       = { score = 16, tier = "T2", note = "底注-1但-1出牌（有强成长核才买，否则慎买）" },
    v_petroglyph       = { score = 14, tier = "T2", note = "底注-1但-1弃牌（慎买，缺弃牌易卡死）" },
    v_magic_trick      = { score = 8,  tier = "陷阱", note = "普通扑克牌挤占商店小丑槽（仅配全息影像推荐）" },
    v_illusion         = { score = 10, tier = "陷阱", note = "商店牌带增强/版本（仅配全息影像推荐）" },
}

-- Archetype definitions for dynamic build evaluation & pivoting
local ARCHETYPE_INFO = {
    pair_hc = {
        name = "高牌/对子稳健流",
        target_hand = "Pair",
        alt_hand = "High Card",
        jokers = {
            j_green_joker=3, j_ride_the_bus=3, j_supernova=3, j_burnt=3, j_card_sharp=3,
            j_duo=3, j_blackboard=3, j_half=2, j_stuntman=3, j_square=2, j_jolly=2, j_sly=2,
            j_blue_joker=1, j_banner=1, j_mystic_summit=2, j_burglar=2, j_raised_fist=2,
            j_space=1, j_splash=1,
        },
    },
    two_pair = {
        name = "两对/葫芦流",
        target_hand = "Two Pair",
        alt_hand = "Full House",
        jokers = {
            j_trousers=4, j_mad=2, j_clever=2, j_square=3, j_card_sharp=2,
            j_burnt=2, j_supernova=2, j_green_joker=2, j_duo=2, j_trio=2,
        },
    },
    flush = {
        name = "同花/花色流",
        target_hand = "Flush",
        alt_hand = "Flush House",
        jokers = {
            j_smeared=4, j_four_fingers=3, j_tribe=3, j_droll=2, j_crafty=2,
            j_bloodstone=4, j_arrowhead=3, j_onyx_agate=3, j_rough_gem=2, j_ancient=3,
            j_greedy_joker=2, j_lusty_joker=2, j_wrathful_joker=2, j_gluttenous_joker=2,
            j_oops=2, j_castle=2,
        },
    },
    straight = {
        name = "顺子流",
        target_hand = "Straight",
        alt_hand = "Straight Flush",
        jokers = {
            j_shortcut=4, j_four_fingers=4, j_order=4, j_runner=4, j_crazy=2,
            j_devious=2, j_superposition=2, j_seance=1, j_juggler=2, j_drunkard=2,
            j_merry_andy=2, j_turtle_bean=2,
        },
    },
    face_retrigger = {
        name = "人头/重触发流",
        target_hand = "Pair",
        alt_hand = "Full House",
        jokers = {
            j_photograph=4, j_hanging_chad=4, j_triboulet=5, j_sock_and_buskin=4,
            j_pareidolia=3, j_smiley=3, j_scary_face=3, j_business=2,
            j_reserved_parking=2, j_midas_mask=2, j_caino=3, j_faceless=1,
        },
    },
    held_in_hand = {
        name = "手持钢铁/K/Q流",
        target_hand = "High Card",
        alt_hand = "Pair",
        jokers = {
            j_baron=5, j_mime=5, j_shoot_the_moon=3, j_steel_joker=3,
            j_dna=3, j_blackboard=2, j_raised_fist=2, j_juggler=2, j_troubadour=3,
            j_turtle_bean=2, j_burglar=1,
        },
    },
    big_rank = {
        name = "四条/五条爆分流",
        target_hand = "Four of a Kind",
        alt_hand = "Five of a Kind",
        jokers = {
            j_family=4, j_trio=3, j_dna=4, j_idol=3, j_triboulet=3, j_trading=2,
            j_sixth_sense=1, j_hack=2, j_wee=2, j_invisible=2,
        },
    },
    low_retrigger = {
        name = "低牌重触发流（2-5）",
        target_hand = "Pair",
        alt_hand = "Two Pair",
        jokers = {
            j_wee=5, j_hack=4, j_fibonacci=3, j_even_steven=2, j_odd_todd=2,
            j_walkie_talkie=2, j_scholar=2, j_hanging_chad=2, j_dna=2,
        },
    },
}

-- Complete synergy pairs & anti-synergy conflict guards across all 150 Jokers
local SYNERGY_RULES = {
    { "j_photograph", "j_hanging_chad", 10, "照片+未断选票神级×8爆发" },
    { "j_triboulet", "j_sock_and_buskin", 12, "特里布莱+喜与悲核弹联动" },
    { "j_baron", "j_mime", 12, "男爵+哑剧指数爆炸" },
    { "j_shoot_the_moon", "j_mime", 8, "射月+哑剧双倍手持倍率" },
    { "j_raised_fist", "j_mime", 6, "拳头+哑剧双倍手持倍率" },
    { "j_bloodstone", "j_oops", 12, "血石+全六=100%稳定×1.5" },
    { "j_lucky_cat", "j_oops", 9, "招财猫+全六高速叠加×倍率" },
    { "j_lucky_cat", "j_hanging_chad", 7, "招财猫+未断选票多触发幸运" },
    { "j_lucky_cat", "j_sock_and_buskin", 7, "招财猫+喜与悲多触发幸运" },
    { "j_wee", "j_hack", 10, "小小丑+骇客每张2双倍成长" },
    { "j_fibonacci", "j_hack", 6, "斐波那契+骇客重触发2/3/5" },
    { "j_midas_mask", "j_vampire", 10, "迈达斯面具+吸血鬼每手稳定吸金成长" },
    { "j_pareidolia", "j_scary_face", 7, "幻视+吓人面孔全员+30筹码" },
    { "j_pareidolia", "j_smiley", 7, "幻视+喜笑颜开全员+5倍率" },
    { "j_pareidolia", "j_photograph", 6, "幻视让任意首牌触发照片×2" },
    { "j_pareidolia", "j_sock_and_buskin", 8, "幻视+喜与悲全员重触发" },
    { "j_pareidolia", "j_midas_mask", 7, "幻视+迈达斯面具全员镀金" },
    { "j_pareidolia", "j_business", 5, "幻视+名片稳定产钱" },
    { "j_pareidolia", "j_caino", 9, "幻视+卡尼奥删任何牌都涨×倍率" },
    { "j_marble", "j_stone", 8, "大理石+石头小丑自动养筹码" },
    { "j_marble", "j_hologram", 8, "大理石+全息影像每回合稳涨×0.25" },
    { "j_dna", "j_hologram", 9, "DNA+全息影像每回合稳涨×0.25" },
    { "j_dna", "j_steel_joker", 6, "DNA复制钢铁牌放大×倍率" },
    { "j_dna", "j_baron", 7, "DNA复制K养男爵" },
    { "j_dna", "j_wee", 6, "DNA复制2养小小丑" },
    { "j_egg", "j_swashbuckler", 9, "蛋+侠盗每回合稳+3倍率" },
    { "j_egg", "j_ceremonial", 7, "蛋养肥了喂仪式匕首" },
    { "j_ceremonial", "j_riff_raff", 7, "乌合之众造免费小丑喂匕首" },
    { "j_burglar", "j_green_joker", 8, "窃贼+3出牌加速绿小丑成长" },
    { "j_burglar", "j_ride_the_bus", 7, "窃贼+3出牌加速乘巴士成长" },
    { "j_burglar", "j_square", 7, "窃贼+3出牌加速方形小丑成长" },
    { "j_burglar", "j_card_sharp", 7, "窃贼多出牌让老千小丑稳生效" },
    { "j_burglar", "j_supernova", 6, "窃贼多出牌加速超新星成长" },
    { "j_merry_andy", "j_yorick", 8, "快乐安迪+3弃牌加速约里克" },
    { "j_merry_andy", "j_castle", 7, "快乐安迪+3弃牌加速城堡" },
    { "j_merry_andy", "j_mail", 6, "快乐安迪+3弃牌放大回扣" },
    { "j_drunkard", "j_yorick", 5, "酒鬼+1弃牌助约里克" },
    { "j_drunkard", "j_burnt", 5, "酒鬼+1弃牌助烧焦稳定弃大牌" },
    { "j_shortcut", "j_order", 9, "捷径让秩序(顺子×3)质变稳定" },
    { "j_shortcut", "j_runner", 8, "捷径让跑步者每回合稳涨筹码" },
    { "j_four_fingers", "j_order", 8, "四指让秩序(顺子×3)大幅提稳" },
    { "j_four_fingers", "j_runner", 7, "四指让跑步者稳定成长" },
    { "j_four_fingers", "j_tribe", 7, "四指让部落(同花×2)更好凑" },
    { "j_four_fingers", "j_seance", 8, "四指大幅降低同花顺难度" },
    { "j_splash", "j_flower_pot", 8, "飞溅盘活花盆(×3)" },
    { "j_splash", "j_seeing_double", 6, "飞溅盘活重影(×2)" },
    { "j_splash", "j_hiker", 6, "飞溅让5张牌全部吃徒步者加成" },
    { "j_vagabond", "j_fortune_teller", 8, "流浪汉每手造塔罗养占卜师" },
    { "j_cartomancer", "j_fortune_teller", 6, "卡牌术士每回合免费养占卜师" },
    { "j_hallucination", "j_fortune_teller", 5, "幻觉开包造塔罗养占卜师" },
    { "j_astronomer", "j_constellation", 10, "天文学家免费星球光速养星座" },
    { "j_satellite", "j_constellation", 6, "卫星+星座双星球收益" },
    { "j_trading", "j_caino", 7, "交易卡稳删人头牌养卡尼奥" },
    { "j_trading", "j_erosion", 8, "交易卡删牌放大侵蚀倍率" },
    { "j_trousers", "j_square", 6, "备用裤子+方形4张两对双成长" },
    { "j_stuntman", "j_blackboard", 6, "特技演员+高牌/对子易留黑牌" },
    { "j_stuntman", "j_half", 6, "特技演员+半张小丑稳健高牌/对子" },
    { "j_stuntman", "j_card_sharp", 6, "特技演员+老千小丑稳定爆发" },
    { "j_blueprint", "j_dna", 7, "蓝图复制DNA双倍造牌" },
    { "j_blueprint", "j_burnt", 7, "蓝图复制烧焦双倍升级牌型" },
    { "j_blueprint", "j_perkeo", 10, "蓝图复制帕奇欧双倍负片消耗品" },
    -- Anti-synergies (negative bonus = real trap warning!)
    { "j_burglar", "j_burnt", -12, "反协同：窃贼清零弃牌，废掉烧焦小丑！" },
    { "j_burglar", "j_yorick", -12, "反协同：窃贼清零弃牌，废掉约里克！" },
    { "j_burglar", "j_banner", -10, "反协同：窃贼清零弃牌，废掉旗帜！" },
    { "j_burglar", "j_mail", -10, "反协同：窃贼清零弃牌，废掉邮件回扣！" },
    { "j_burglar", "j_castle", -10, "反协同：窃贼清零弃牌，废掉城堡！" },
    { "j_burglar", "j_delayed_grat", -10, "反协同：窃贼清零弃牌，废掉延迟满足！" },
    { "j_burglar", "j_trading", -10, "反协同：窃贼清零弃牌，废掉交易卡！" },
    { "j_burglar", "j_hit_the_road", -10, "反协同：窃贼清零弃牌，废掉上路吧杰克！" },
    { "j_pareidolia", "j_ride_the_bus", -14, "反协同：幻视让所有牌算人头，乘巴士必清零！" },
    { "j_midas_mask", "j_ride_the_bus", -6, "冲突：迈达斯面具与乘巴士(忌人头牌)打架" },
    { "j_ramen", "j_yorick", -8, "反协同：弃牌养约里克会一直扣拉面倍率" },
    { "j_ramen", "j_burnt", -6, "冲突：弃牌触发烧焦会小幅扣拉面" },
    { "j_stuntman", "j_baron", -9, "反协同：特技演员手牌-2严重削弱男爵" },
    { "j_stuntman", "j_shoot_the_moon", -7, "反协同：特技演员手牌-2削弱射月" },
    { "j_stuntman", "j_order", -7, "反协同：手牌-2极难凑顺子" },
    { "j_stuntman", "j_tribe", -6, "冲突：手牌-2降低凑同花稳定性" },
}

local function compute_joker_synergy(key, owned_keys, most_played_hand)
    local bonus = 0
    local notes = {}
    if not owned_keys then return 0, "" end
    local req = HAND_TYPE_JOKER_REQ[key]
    if req and most_played_hand and most_played_hand ~= "" then
        local match_map = HAND_CONTAINS_SYNERGY[req]
        if match_map and match_map[most_played_hand] then
            bonus = bonus + 5
            notes[#notes + 1] = "匹配主力「" .. ((HAND_ZH and HAND_ZH[most_played_hand]) or most_played_hand) .. "」"
        end
    end
    for _, rule in ipairs(SYNERGY_RULES) do
        local a, b, pts, txt = rule[1], rule[2], rule[3], rule[4]
        if key == a and owned_keys[b] then
            bonus = bonus + pts
            notes[#notes + 1] = txt
        elseif key == b and owned_keys[a] then
            bonus = bonus + pts
            notes[#notes + 1] = txt
        end
    end
    if owned_keys["j_smeared"] and SUIT_SYNERGY_JOKERS[key] then
        bonus = bonus + 6
        notes[#notes + 1] = "配合模糊小丑"
    end
    if key == "j_smeared" then
        local sc = 0
        for sk, _ in pairs(SUIT_SYNERGY_JOKERS) do
            if owned_keys[sk] then sc = sc + 1 end
        end
        if sc > 0 then
            bonus = bonus + 6 * math.min(sc, 2)
            notes[#notes + 1] = "放大现有花色/同花小丑"
        end
    end
    if (owned_keys["j_blueprint"] or owned_keys["j_brainstorm"]) and XMULT_JOKER_KEYS[key] then
        bonus = bonus + 6
        notes[#notes + 1] = "可被蓝图/风暴复制"
    end
    local seen, dedup = {}, {}
    for _, n in ipairs(notes) do
        if not seen[n] then seen[n] = true; dedup[#dedup + 1] = n end
    end
    return bonus, table.concat(dedup, " · ")
end

local function compute_joker_order_tip(jokers, rt_ctx)
    local list = jokers or {}
    local hands_played = (rt_ctx and tonumber(rt_ctx.hands_played)) or 0
    local most_hand = (rt_ctx and rt_ctx.most_played_hand) or ""
    local hand_levels = (rt_ctx and rt_ctx.hand_levels) or {}
    local main_ptr = (most_hand ~= "" and hand_levels[most_hand] and tonumber(hand_levels[most_hand].played_this_round)) or 0

    -- Pick the strongest active ×Mult Joker (not just the leftmost one!).
    local best_x_idx, best_x_val = nil, 1
    for i, j in ipairs(list) do
        local k = j.key or ""
        local xv = tonumber(j.xmult_val or 1) or 1
        if k ~= "j_blueprint" and k ~= "j_brainstorm" and (j.is_xmult or XMULT_JOKER_KEYS[k]) then
            local eff_xv = (xv > 1) and xv or 1.5
            if k == "j_card_sharp" and main_ptr == 0 then eff_xv = 1.0 end
            if eff_xv > best_x_val then
                best_x_val = eff_xv
                best_x_idx = i
            end
        end
    end
    local function copier_target_val(target)
        if not target then return 0 end
        local tk = target.key or ""
        local tv = tonumber(target.xmult_val or 1) or 1
        if tk == "j_card_sharp" and main_ptr == 0 then return 1 end
        if target.is_xmult or XMULT_JOKER_KEYS[tk] then return (tv > 1) and tv or 1.5 end
        return 1
    end
    local has_bp, has_bs = false, false
    for _, j in ipairs(list) do
        if j.key == "j_blueprint" then has_bp = true
        elseif j.key == "j_brainstorm" then has_bs = true end
    end
    if has_bp and has_bs and best_x_idx then
        local first, second, last = list[1], list[2], list[#list]
        if not (first and first.key == "j_blueprint" and second and second.key == list[best_x_idx].key and last and last.key == "j_brainstorm") then
            return string.format("同时有蓝图+头脑风暴：摆成「蓝图 → %s → … → 头脑风暴」，可把主力 ×%.2g 复制两次！", list[best_x_idx].name, best_x_val)
        end
    end
    for i, j in ipairs(list) do
        local k = j.key or ""
        if k == "j_blueprint" then
            if i == #list then
                return "「蓝图」在最右侧没有可复制的小丑，请移到主力小丑左侧"
            end
            local right = list[i + 1]
            local rk = right and right.key or ""
            local intentional_dna = (rk == "j_dna" and hands_played == 0)
            if best_x_idx and right and rk ~= "j_blueprint" and rk ~= "j_brainstorm" and not intentional_dna then
                local rval = copier_target_val(right)
                if rk == "j_card_sharp" and main_ptr == 0 and best_x_val > 1 then
                    return string.format("「老千小丑」本手尚未生效，建议先把「蓝图」移到「%s」左侧", list[best_x_idx].name)
                elseif best_x_val > rval + 0.05 then
                    return string.format("建议把「蓝图」移到「%s」左侧（复制 ×%.2g 比当前收益更高）", list[best_x_idx].name, best_x_val)
                end
            end
        elseif k == "j_brainstorm" then
            if i == 1 then
                return "「头脑风暴」在最左侧无法复制自己，请把主力小丑放到第 1 位"
            end
            local first = list[1]
            local fk = first and first.key or ""
            local intentional_dna = (fk == "j_dna" and hands_played == 0)
            if best_x_idx and first and fk ~= "j_blueprint" and fk ~= "j_brainstorm" and not intentional_dna then
                local fval = copier_target_val(first)
                if fk == "j_card_sharp" and main_ptr == 0 and best_x_val > 1 then
                    return string.format("「老千小丑」本手尚未生效，建议先把「%s」放到第 1 位供「头脑风暴」复制", list[best_x_idx].name)
                elseif best_x_val > fval + 0.05 then
                    return string.format("建议把「%s」放到第 1 位供「头脑风暴」复制（×%.2g 更强）", list[best_x_idx].name, best_x_val)
                end
            end
        end
    end
    -- Only compare jokers whose +mult / ×mult both fire during joker_main.
    -- Card-triggered (+mult like Smiley Face) always runs before joker_main,
    -- so telling the player to drag Blackboard past Smiley Face does nothing.
    local first_x_idx = nil
    local last_add_idx = nil
    for i, j in ipairs(list) do
        if j.is_main_xmult and not first_x_idx then
            first_x_idx = i
        end
        if j.is_main_add_mult then
            last_add_idx = i
        end
    end
    if first_x_idx and last_add_idx and first_x_idx < last_add_idx then
        local xj = list[first_x_idx]
        local aj = list[last_add_idx]
        return string.format("建议把「%s」移到「%s」右边（×倍率放右侧收益更高）", xj.name, aj.name)
    end
    return ""
end

local function strip_loc_tags(s)
    if type(s) ~= "string" then return "" end
    -- Remove Balatro formatting tags like {C:mult}, {X:mult,C:white}, {s:0.8}, {}
    s = s:gsub("{[^}]*}", "")
    s = s:gsub("%s+", " ")
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local rich_desc_cache = setmetatable({}, { __mode = "k" })

local function collect_text_nodes(node, parts, depth)
    if type(node) ~= "table" or (depth or 0) > 24 then return end
    local config = node.config
    if type(config) == "table" and type(config.text) == "string" and config.text ~= "" then
        parts[#parts + 1] = config.text
    end
    if type(node.nodes) == "table" then
        for _, child in ipairs(node.nodes) do
            collect_text_nodes(child, parts, (depth or 0) + 1)
        end
    elseif config == nil then
        for _, child in ipairs(node) do
            collect_text_nodes(child, parts, (depth or 0) + 1)
        end
    end
end

-- The base game computes `loc_vars` inside Card:generate_UIBox_ability_table()
-- (not in G.P_CENTERS[key].loc_vars), so the old fallback guessed placeholder
-- order and could show wrong numbers (e.g. Gros Michel "+6 Mult" instead of +15,
-- or "#3#" leftovers). Ask the card's own UI table for the localized plain text,
-- with a short weak cache so we don't build UI tables on every snapshot tick.
local function get_ui_desc(c)
    if not (c and c.generate_UIBox_ability_table) then return "" end
    local key = c.config and c.config.center and c.config.center.key
    -- Misprint instantiates two live DynaText objects (inserted into G.I.MOVEABLE
    -- and G.STAGE_OBJECTS) every time generate_UIBox_ability_table() is called.
    -- Never call it for Misprint, and defensively remove any Moveable spawned by
    -- any other/modded card so objects cannot leak and drag FPS down to 15 FPS.
    if key == "j_misprint" or (c.ability and c.ability.name == "Misprint") then
        local ex = c.ability and c.ability.extra
        local lo = (type(ex) == "table" and ex.min) or 0
        local hi = (type(ex) == "table" and ex.max) or 23
        return string.format("+%s-%s倍率（随机）", tostring(lo), tostring(hi))
    end
    local a = c.ability
    local ex = a and a.extra
    local game = G and G.GAME
    local cr = game and game.current_round
    local cache_sig = table.concat({
        tostring(key or ""), tostring(a and a.name or ""), tostring(c.debuff and 1 or 0),
        tostring(a and a.mult or ""), tostring(a and a.chips or ""),
        tostring(a and a.t_mult or ""), tostring(a and a.t_chips or ""),
        tostring(a and (a.x_mult or a.Xmult) or ""), tostring(a and a.perish_tally or ""),
        tostring(a and a.loyalty_remaining or ""), tostring(c.sell_cost or ""),
        tostring(type(ex) == "table" and ((ex.mult or "") .. "," .. (ex.chips or "") .. "," .. (ex.h_size or "") .. "," .. (ex.Xmult or ex.x_mult or "") .. "," .. (ex.dollars or "") .. "," .. (ex.odds or "") .. "," .. (ex.extra or "")) or ex or ""),
        tostring(game and game.dollars or ""), tostring(game and game.round or ""),
        tostring(cr and cr.hands_left or ""), tostring(cr and cr.discards_left or ""),
        tostring(G and G.jokers and G.jokers.cards and #G.jokers.cards or ""),
        tostring(G and G.deck and G.deck.cards and #G.deck.cards or ""),
    }, "|")
    local now = os.time()
    local hit = rich_desc_cache[c]
    if hit and hit.sig == cache_sig and (now - hit.t) < 15 then return hit.text end
    local mov = G and G.I and type(G.I.MOVEABLE) == "table" and G.I.MOVEABLE or nil
    local mov_n = mov and #mov or 0
    local ok, ui = pcall(function() return c:generate_UIBox_ability_table() end)
    local text = ""
    if ok and type(ui) == "table" and type(ui.main) == "table" then
        local parts = {}
        collect_text_nodes(ui.main, parts, 0)
        text = strip_loc_tags(table.concat(parts, " "))
        if #text > 700 then text = text:sub(1, 700) end
    end
    if mov and #mov > mov_n then
        for i = #mov, mov_n + 1, -1 do
            local obj = mov[i]
            if obj and type(obj.remove) == "function" then
                pcall(obj.remove, obj)
            end
        end
    end
    rich_desc_cache[c] = { t = now, sig = cache_sig, text = text }
    return text
end

local function get_loc_desc(c)
    if not c or not G or not G.localization or not G.localization.descriptions then
        return ""
    end
    local a = c.ability or {}
    local set = a.set
    local key = c.config and c.config.center and c.config.center.key
    if not set or not key then return "" end
    local bucket = G.localization.descriptions[set]
    local loc = bucket and bucket[key]
    if not loc or not loc.text then return "" end

    local function raw_text(entry)
        if type(entry.text) == "table" then
            return table.concat(entry.text, " ")
        end
        return tostring(entry.text)
    end

    local cleaned = strip_loc_tags(raw_text(loc))

    -- Prefer the game's own loc_vars(card) for exact #1#/#2# substitutions.
    -- It also tells us the real localization key when a card swaps descriptions.
    local vars = nil
    local center = G.P_CENTERS and G.P_CENTERS[key]
    if center and type(center.loc_vars) == "function" then
        local ok, res = pcall(center.loc_vars, center, {}, c)
        if ok and type(res) == "table" then
            if type(res.vars) == "table" then vars = res.vars end
            if type(res.key) == "string" and bucket then
                local alt = bucket[res.key]
                if alt and alt.text then
                    cleaned = strip_loc_tags(raw_text(alt))
                end
            end
        end
    end

    -- Base game cards have no center.loc_vars; let the card's own ability table
    -- produce the already-localized description with live values.
    if not vars then
        local uiDesc = get_ui_desc(c)
        if uiDesc ~= "" then return uiDesc end
    end

    -- Fallback: derive a few simple live values from the card's ability table.
    if not vars then
        vars = {}
        if type(a.extra) == "number" or type(a.extra) == "string" then
            vars[#vars + 1] = a.extra
        elseif type(a.extra) == "table" then
            if a.extra.odds then vars[#vars + 1] = a.extra.odds end
            if a.extra.mult then vars[#vars + 1] = a.extra.mult end
            if a.extra.chips then vars[#vars + 1] = a.extra.chips end
            if a.extra.Xmult then vars[#vars + 1] = a.extra.Xmult end
            if a.extra.x_mult then vars[#vars + 1] = a.extra.x_mult end
            if a.extra.dollars then vars[#vars + 1] = a.extra.dollars end
        end
        if #vars == 0 then
            if (tonumber(a.mult) or 0) > 0 then vars[#vars + 1] = a.mult end
            if (tonumber(a.t_mult) or 0) > 0 then vars[#vars + 1] = a.t_mult end
            if (tonumber(a.t_chips) or 0) > 0 then vars[#vars + 1] = a.t_chips end
            if (tonumber(a.x_mult) or 1) > 1 then vars[#vars + 1] = a.x_mult end
        end
    end

    for i = 1, #vars do
        local value = vars[i]
        if value ~= nil then
            local replacement = tostring(value)
            cleaned = cleaned:gsub("#" .. i .. "#", function() return replacement end)
        end
    end
    return strip_loc_tags(cleaned)
end

local function get_card_name(c)
    if not c then return "?" end
    local nm = (c.ability and c.ability.name and tostring(c.ability.name)) or tostring(c.label or "?")
    if G and G.localization and G.localization.descriptions then
        local set = c.ability and c.ability.set
        local key = c.config and c.config.center and c.config.center.key
        if set and key and G.localization.descriptions[set] and G.localization.descriptions[set][key] then
            local loc = G.localization.descriptions[set][key]
            if loc.name and type(loc.name) == "string" then
                nm = loc.name
            end
        end
    end
    if c.ability and c.ability.set == "Booster" then
        nm = translate_booster(nm)
    end
    return nm
end

local function extract_card(c, idx, strict_visible_only)
    local facing_back = (c.facing == "back")
    if strict_visible_only and facing_back then
        return {
            index = idx,
            label = "?",
            suit = "",
            rank = "?",
            id = 0,
            nominal = 0,
            bonus = 0,
            perma_bonus = 0,
            enhancement = "",
            edition = "",
            seal = "",
            debuff = c.debuff and true or false,
            facing_back = true,
            hidden = true,
        }
    end
    local base = c.base or {}
    local suit = tostring(base.suit or "")
    local id = tonumber(base.id or 0) or 0
    local value = tostring(base.value or RANK_LABEL[id] or "")
    local rank = RANK_LABEL[id] or value
    local sym = SUIT_SYMBOL[suit] or ""
    local enh = (c.ability and c.ability.name) or "Default Base"
    if enh == "Default Base" then enh = "" end
    local edition = ""
    if c.edition then
        if c.edition.polychrome then edition = "Polychrome"
        elseif c.edition.holo then edition = "Holo"
        elseif c.edition.foil then edition = "Foil"
        elseif c.edition.negative then edition = "Negative"
        end
    end
    local seal = c.seal and tostring(c.seal) or ""
    local debuff = c.debuff and true or false
    local nominal = tonumber(base.nominal or 0) or 0
    local bonus = tonumber(c.ability and c.ability.bonus or 0) or 0
    local perma_bonus = tonumber(c.ability and c.ability.perma_bonus or 0) or 0

    return {
        index = idx,
        label = (enh == "Stone Card") and "Stone" or (sym .. rank),
        suit = suit,
        rank = rank,
        id = id,
        nominal = nominal,
        bonus = bonus,
        perma_bonus = perma_bonus,
        enhancement = enh,
        edition = edition,
        seal = seal,
        debuff = debuff,
        facing_back = facing_back,
        hidden = false,
    }
end

-- MARK: - Local Poker Hand Evaluator & Scorer

local function comb(n, k)
    if k < 0 or k > n then return 0 end
    if k == 0 or k == n then return 1 end
    if k > n - k then k = n - k end
    local res = 1
    for i = 1, k do
        res = res * (n - i + 1) / i
    end
    return res
end

local function prob_at_least_one(deck_n, success_n, draw_n)
    if success_n <= 0 or draw_n <= 0 or deck_n <= 0 then return 0 end
    if success_n >= deck_n or draw_n > (deck_n - success_n) then return 1 end
    return 1 - (comb(deck_n - success_n, draw_n) / comb(deck_n, draw_n))
end

local function prob_at_least_two(deck_n, success_n, draw_n)
    if success_n < 2 or draw_n < 2 or deck_n <= 0 then return 0 end
    if draw_n > deck_n then draw_n = deck_n end
    local denom = comb(deck_n, draw_n)
    if denom <= 0 then return 0 end
    local p0 = comb(deck_n - success_n, draw_n)
    local p1 = success_n * comb(deck_n - success_n, draw_n - 1)
    local res = 1 - ((p0 + p1) / denom)
    if res < 0 then return 0 end
    if res > 1 then return 1 end
    return res
end

local function find_straight_cards(cards, need_len, shortcut)
    -- Returns boolean + table of card indices forming a straight of length need_len.
    local max_gap = shortcut and 2 or 1
    local by_rank = {}
    local ranks = {}
    for _, c in ipairs(cards) do
        if c.enhancement ~= "Stone Card" and c.id > 0 then
            if not by_rank[c.id] then
                by_rank[c.id] = c
                ranks[#ranks + 1] = c.id
            end
        end
    end
    if #ranks < need_len then return false, nil end
    table.sort(ranks)

    local function check_seq(list)
        local run_start = 1
        for i = 2, #list do
            local diff = list[i] - list[i - 1]
            if diff >= 1 and diff <= max_gap then
                if i - run_start + 1 >= need_len then
                    local set = {}
                    for j = run_start, run_start + need_len - 1 do
                        local rid = list[j] == 1 and 14 or list[j]
                        if by_rank[rid] then set[by_rank[rid].index] = true end
                    end
                    return true, set
                end
            else
                run_start = i
            end
        end
        return false, nil
    end

    local ok, set = check_seq(ranks)
    if ok then return true, set end
    -- Wheel check: Ace as 1
    if by_rank[14] then
        local ext = { 1 }
        for _, r in ipairs(ranks) do
            if r ~= 14 then ext[#ext + 1] = r end
        end
        ok, set = check_seq(ext)
        if ok then return true, set end
    end
    return false, nil
end

local function suit_bucket(suit, smeared)
    if smeared then
        if suit == "Hearts" or suit == "Diamonds" then return "Red" end
        if suit == "Spades" or suit == "Clubs" then return "Black" end
    end
    return suit
end

local function eval_poker_hand(cards, mods)
    local smeared = mods and mods.smeared
    local four_fingers = mods and mods.four_fingers
    local shortcut = mods and mods.shortcut
    local splash = mods and mods.splash
    local need_len = four_fingers and 4 or 5

    local non_stone = {}
    local rank_counts = {}
    local suit_counts = {}
    local suit_groups = {}

    for _, c in ipairs(cards) do
        if c.enhancement ~= "Stone Card" and c.id > 0 then
            non_stone[#non_stone + 1] = c
            rank_counts[c.id] = (rank_counts[c.id] or 0) + 1
            if c.enhancement == "Wild Card" then
                local keys = smeared and { "Red", "Black" } or { "Spades", "Hearts", "Clubs", "Diamonds" }
                for _, k in ipairs(keys) do
                    suit_counts[k] = (suit_counts[k] or 0) + 1
                    suit_groups[k] = suit_groups[k] or {}
                    suit_groups[k][c.index] = true
                end
            elseif c.suit ~= "" then
                local k = suit_bucket(c.suit, smeared)
                suit_counts[k] = (suit_counts[k] or 0) + 1
                suit_groups[k] = suit_groups[k] or {}
                suit_groups[k][c.index] = true
            end
        end
    end

    local flush = false
    local flush_set = nil
    if #non_stone >= need_len then
        local best_cnt = 0
        for k, cnt in pairs(suit_counts) do
            if cnt >= need_len and cnt > best_cnt then
                flush = true
                flush_set = suit_groups[k]
                best_cnt = cnt
            end
        end
    end

    local straight, straight_set = false, nil
    if #non_stone >= need_len then
        straight, straight_set = find_straight_cards(cards, need_len, shortcut)
    end

    local counts = {}
    for _, cnt in pairs(rank_counts) do
        counts[#counts + 1] = cnt
    end
    table.sort(counts, function(a, b) return a > b end)

    local top = counts[1] or 0
    local second = counts[2] or 0

    local hand_name = "High Card"
    local scoring = {}

    local function add_by_rank_count(target)
        for _, c in ipairs(cards) do
            if c.enhancement == "Stone Card" then
                scoring[#scoring + 1] = c
            elseif rank_counts[c.id] == target then
                scoring[#scoring + 1] = c
            end
        end
    end

    local function add_by_index_set(set)
        for _, c in ipairs(cards) do
            if c.enhancement == "Stone Card" or (set and set[c.index]) then
                scoring[#scoring + 1] = c
            end
        end
    end

    if top >= 5 and flush then
        hand_name = "Flush Five"
        scoring = cards
    elseif top == 3 and second == 2 and flush then
        hand_name = "Flush House"
        scoring = cards
    elseif top >= 5 then
        hand_name = "Five of a Kind"
        scoring = cards
    elseif straight and flush then
        hand_name = "Straight Flush"
        if #cards == 5 and four_fingers then
            local union = {}
            for k, v in pairs(straight_set or {}) do union[k] = v end
            for k, v in pairs(flush_set or {}) do union[k] = v end
            add_by_index_set(union)
        else
            scoring = cards
        end
    elseif top == 4 then
        hand_name = "Four of a Kind"
        add_by_rank_count(4)
    elseif top == 3 and second == 2 then
        hand_name = "Full House"
        scoring = cards
    elseif flush then
        hand_name = "Flush"
        if four_fingers and #cards > 4 then
            add_by_index_set(flush_set)
        else
            scoring = cards
        end
    elseif straight then
        hand_name = "Straight"
        if four_fingers and #cards > 4 then
            add_by_index_set(straight_set)
        else
            scoring = cards
        end
    elseif top == 3 then
        hand_name = "Three of a Kind"
        add_by_rank_count(3)
    elseif top == 2 and second == 2 then
        hand_name = "Two Pair"
        add_by_rank_count(2)
    elseif top == 2 then
        hand_name = "Pair"
        add_by_rank_count(2)
    else
        hand_name = "High Card"
        local best_c = nil
        for _, c in ipairs(cards) do
            if c.enhancement ~= "Stone Card" and (not best_c or c.id > best_c.id) then
                best_c = c
            end
        end
        -- Match Balatro state_events.lua: scoring_hand is sorted left-to-right
        -- (a.T.x < b.T.x). Appending best_c after Stone Cards broke Hanging Chad!
        for _, c in ipairs(cards) do
            if c.enhancement == "Stone Card" or c == best_c then
                scoring[#scoring + 1] = c
            end
        end
    end

    -- Splash: every played card counts in scoring regardless of hand type.
    if splash then
        scoring = cards
    end

    return hand_name, scoring
end

HAND_ZH = {
    ["High Card"] = "高牌",
    ["Pair"] = "对子",
    ["Two Pair"] = "两对",
    ["Three of a Kind"] = "三条",
    ["Straight"] = "顺子",
    ["Flush"] = "同花",
    ["Full House"] = "葫芦",
    ["Four of a Kind"] = "四条",
    ["Straight Flush"] = "同花顺",
    ["Five of a Kind"] = "五条",
    ["Flush House"] = "同花葫芦",
    ["Flush Five"] = "五条同花",
}

-- MARK: - Static Joker Effect Model (approximate, deterministic effects only)

local FACE_RANKS = { [11] = true, [12] = true, [13] = true }

local HAS_PAIR = {
    ["Pair"] = true, ["Two Pair"] = true, ["Three of a Kind"] = true,
    ["Full House"] = true, ["Four of a Kind"] = true, ["Five of a Kind"] = true,
    ["Flush House"] = true, ["Flush Five"] = true,
}
local HAS_TWO_PAIR = {
    ["Two Pair"] = true, ["Full House"] = true, ["Flush House"] = true,
}
local HAS_THREE = {
    ["Three of a Kind"] = true, ["Full House"] = true, ["Four of a Kind"] = true,
    ["Five of a Kind"] = true, ["Flush House"] = true, ["Flush Five"] = true,
}
local HAS_FOUR = {
    ["Four of a Kind"] = true, ["Five of a Kind"] = true, ["Flush Five"] = true,
}
local HAS_FLUSH = {
    ["Flush"] = true, ["Straight Flush"] = true, ["Flush House"] = true, ["Flush Five"] = true,
}
local HAS_STRAIGHT = { ["Straight"] = true, ["Straight Flush"] = true }

local function joker_key(c)
    return c and c.config and c.config.center and c.config.center.key or ""
end

-- Resolve Blueprint / Brainstorm chains to the Joker whose ability is actually
-- copied. The copier keeps its own edition; only the ability stats and effect
-- come from the returned card. A missing/debuffed target copies nothing.
local function resolve_effective_joker(jc, jokers)
    if not jc then return nil end
    local list = jokers or (G and G.jokers and G.jokers.cards) or {}
    local cur = jc
    local seen = {}
    while cur do
        if cur.debuff then return nil end
        local key = joker_key(cur)
        if key ~= "j_blueprint" and key ~= "j_brainstorm" then return cur end
        if seen[cur] then return nil end
        seen[cur] = true
        local target = nil
        if key == "j_brainstorm" then
            target = list[1]
        else
            for i, cand in ipairs(list) do
                if cand == cur then target = list[i + 1] break end
            end
        end
        if not target or target == cur then return nil end
        cur = target
    end
    return nil
end

local function ability_number(c, field)
    local a = c and c.ability or {}
    local extra = type(a.extra) == "table" and a.extra or {}
    local v = tonumber(a[field])
    if v and v ~= 0 then return v end
    local ev = tonumber(extra[field])
    if ev ~= nil then return ev end
    return v or 0
end

local function scored_count(cards, pred)
    local n = 0
    for _, card in ipairs(cards) do
        if not card.debuff and pred(card) then n = n + 1 end
    end
    return n
end

local function has_suit(card, suit, smeared)
    if card.debuff then return false end
    if card.enhancement == "Stone Card" then return false end
    if card.enhancement == "Wild Card" then return true end
    if smeared then
        return suit_bucket(card.suit, true) == suit_bucket(suit, true)
    end
    return card.suit == suit
end

-- Natural suit presence plus the number of Wild Cards. Wild Cards fill one
-- missing suit each, matching G.FUNCS.evaluate_poker_hand / the joker code.
local function suit_coverage(cards, smeared)
    local has = { Spades = false, Hearts = false, Clubs = false, Diamonds = false }
    local wilds = 0
    for _, card in ipairs(cards) do
        if not card.debuff and card.enhancement ~= "Stone Card" then
            if card.enhancement == "Wild Card" then
                wilds = wilds + 1
            elseif has[card.suit] ~= nil then
                has[card.suit] = true
                if smeared then
                    if card.suit == "Hearts" then has.Diamonds = true
                    elseif card.suit == "Diamonds" then has.Hearts = true
                    elseif card.suit == "Spades" then has.Clubs = true
                    elseif card.suit == "Clubs" then has.Spades = true
                    end
                end
            end
        end
    end
    return has, wilds
end

-- Deterministic scoring Joker effects are modelled here. Random chance effects
-- (Bloodstone, Lucky cards, etc.) stay out so the local number remains a
-- lower-bound-ish estimate. Retriggers, Card Sharp and Blueprint/Brainstorm
-- copies are handled by score_combo/resolve_effective_joker.
local function joker_static_effect(c, scoring, ctx, effective)
    local ec = effective or c
    local key = joker_key(ec)
    local chips, mult, xmult = 0, 0, 1

    if c and c.edition then
        if c.edition.foil then chips = chips + 50 end
        if c.edition.holo then mult = mult + 10 end
        if c.edition.polychrome then xmult = xmult * 1.5 end
    end

    local hand = ctx and ctx.hand_name or ""
    local dollars = (ctx and ctx.dollars) or 0
    local discards_left = (ctx and ctx.discards_left) or 0

    if key == "j_joker" then
        mult = mult + 4
    elseif key == "j_gros_michel" then
        mult = mult + 15
    elseif key == "j_cavendish" then
        xmult = xmult * 3
    elseif key == "j_abstract" then
        mult = mult + 3 * ((ctx and ctx.joker_count) or 0)
    elseif key == "j_banner" then
        chips = chips + 30 * discards_left
    elseif key == "j_mystic_summit" then
        if discards_left == 0 then mult = mult + 15 end
    elseif key == "j_blue_joker" then
        chips = chips + 2 * ((ctx and ctx.deck_total) or 0)
    elseif key == "j_bull" then
        if dollars > 0 then chips = chips + 2 * dollars end
    elseif key == "j_bootstraps" then
        local groups = math.floor(dollars / 5)
        if groups >= 1 then mult = mult + 2 * groups end
    elseif key == "j_stuntman" then
        chips = chips + 250
    elseif key == "j_half" then
        local ex = ec and ec.ability and ec.ability.extra
        local size = (type(ex) == "table" and tonumber(ex.size)) or 3
        local hm = (type(ex) == "table" and tonumber(ex.mult)) or 20
        if (ctx and ctx.played_count_cards or 0) <= size then mult = mult + hm end
    elseif key == "j_acrobat" then
        if ctx and ctx.final_hand then
            local xm = tonumber(ec and ec.ability and ec.ability.extra) or 3
            xmult = xmult * xm
        end
    elseif key == "j_stencil" then
        local xm = tonumber(ec and ec.ability and ec.ability.x_mult) or 0
        if xm <= 0 then
            local free_j = math.max(0, ((ctx and ctx.joker_limit) or 5) - ((ctx and ctx.joker_count) or 0))
            local sc = (ctx and ctx.stencil_count) or 1
            xm = math.max(1, free_j + sc)
        end
        xmult = xmult * xm
    elseif key == "j_popcorn" then
        local pm = tonumber(ec and ec.ability and ec.ability.mult) or 0
        if pm > 0 then mult = mult + pm end
    elseif key == "j_swashbuckler" then
        local sm = tonumber(ec and ec.ability and ec.ability.mult) or 0
        if sm <= 0 then sm = (ctx and ctx.other_joker_sell_sum) or 0 end
        if sm > 0 then mult = mult + sm end
    elseif key == "j_ice_cream" or key == "j_runner" or key == "j_square" or key == "j_wee" then
        chips = chips + ability_number(ec, "chips")
    elseif key == "j_green_joker" or key == "j_ceremonial" or key == "j_red_card"
        or key == "j_flash" or key == "j_trousers" or key == "j_ride_the_bus" then
        mult = mult + ability_number(ec, "mult")
    elseif key == "j_supernova" then
        mult = mult + ((ctx and ctx.played_count) or 0)
    elseif key == "j_loyalty_card" then
        local rem = tonumber(ec and ec.ability and ec.ability.loyalty_remaining)
        if rem == 0 then
            local ex = ec and ec.ability and ec.ability.extra
            local xm = (type(ex) == "table" and tonumber(ex.Xmult)) or 4
            xmult = xmult * xm
        end
    elseif key == "j_madness" or key == "j_hologram" or key == "j_constellation"
        or key == "j_obelisk" or key == "j_ramen" or key == "j_campfire"
        or key == "j_lucky_cat" or key == "j_vampire" or key == "j_throwback"
        or key == "j_yorick" or key == "j_glass" or key == "j_hit_the_road" then
        local x = ability_number(ec, "x_mult")
        if x <= 0 then x = ability_number(ec, "Xmult") end
        if x > 0 then xmult = xmult * x end
    elseif key == "j_caino" then
        local x = tonumber(ec and ec.ability and ec.ability.caino_xmult) or 1
        if x > 0 then xmult = xmult * x end
    elseif key == "j_drivers_license" then
        local tally = tonumber(ec and ec.ability and ec.ability.driver_tally) or 0
        if tally >= 16 then xmult = xmult * (tonumber(ec.ability.extra) or 3) end
    elseif key == "j_steel_joker" then
        local extra = tonumber(ec and ec.ability and ec.ability.extra) or 0.2
        local tally = tonumber(ec and ec.ability and ec.ability.steel_tally) or 0
        local x = 1 + extra * tally
        if x > 1 then xmult = xmult * x end
    elseif key == "j_stone" then
        local extra = tonumber(ec and ec.ability and ec.ability.extra) or 25
        local tally = tonumber(ec and ec.ability and ec.ability.stone_tally) or 0
        chips = chips + extra * tally
    elseif key == "j_castle" then
        chips = chips + ability_number(ec, "chips")
    elseif key == "j_erosion" then
        local extra = tonumber(ec and ec.ability and ec.ability.extra) or 4
        local start_sz = (ctx and ctx.starting_deck_size) or 52
        local cur_sz = (ctx and ctx.playing_cards_count) or start_sz
        if start_sz > cur_sz then mult = mult + extra * (start_sz - cur_sz) end
    elseif key == "j_fortune_teller" then
        mult = mult + ((ctx and ctx.tarots_used) or 0)
    elseif key == "j_jolly" then
        if HAS_PAIR[hand] then mult = mult + 8 end
    elseif key == "j_zany" then
        if HAS_THREE[hand] then mult = mult + 12 end
    elseif key == "j_mad" then
        if HAS_TWO_PAIR[hand] then mult = mult + 10 end
    elseif key == "j_crazy" then
        if HAS_STRAIGHT[hand] then mult = mult + 12 end
    elseif key == "j_droll" then
        if HAS_FLUSH[hand] then mult = mult + 10 end
    elseif key == "j_sly" then
        if HAS_PAIR[hand] then chips = chips + 50 end
    elseif key == "j_wily" then
        if HAS_THREE[hand] then chips = chips + 100 end
    elseif key == "j_clever" then
        if HAS_TWO_PAIR[hand] then chips = chips + 80 end
    elseif key == "j_devious" then
        if HAS_STRAIGHT[hand] then chips = chips + 100 end
    elseif key == "j_crafty" then
        if HAS_FLUSH[hand] then chips = chips + 80 end
    elseif key == "j_duo" then
        if HAS_PAIR[hand] then xmult = xmult * 2 end
    elseif key == "j_trio" then
        if HAS_THREE[hand] then xmult = xmult * 3 end
    elseif key == "j_family" then
        if HAS_FOUR[hand] then xmult = xmult * 4 end
    elseif key == "j_order" then
        if HAS_STRAIGHT[hand] then xmult = xmult * 3 end
    elseif key == "j_tribe" then
        if HAS_FLUSH[hand] then xmult = xmult * 2 end
    elseif key == "j_seeing_double" then
        -- Club + any one of Hearts/Diamonds/Spades, with Wild Cards filling
        -- at most one missing suit each.
        local has, wilds = suit_coverage(scoring, ctx and ctx.smeared)
        local ok = false
        for _, suit in ipairs({ "Hearts", "Diamonds", "Spades" }) do
            local missing = (has.Clubs and 0 or 1) + (has[suit] and 0 or 1)
            if wilds >= missing then ok = true break end
        end
        if ok then xmult = xmult * 2 end
    elseif key == "j_flower_pot" then
        local has, wilds = suit_coverage(scoring, ctx and ctx.smeared)
        local missing = 0
        for _, suit in ipairs({ "Spades", "Hearts", "Clubs", "Diamonds" }) do
            if not has[suit] then missing = missing + 1 end
        end
        if missing <= wilds then xmult = xmult * 3 end
    elseif key == "j_blackboard" then
        if ctx and ctx.held_count > 0 and ctx.held_all_black then xmult = xmult * 3 end
    elseif key == "j_card_sharp" then
        -- At scoring time the game has already incremented played_this_round
        -- for the current hand; sctx carries that post-increment count.
        local n = (ctx and ctx.played_this_round) or 0
        if n > 1 then xmult = xmult * 3 end
    end

    return chips, mult, xmult
end

-- Card-triggered ("individual") joker effects. These happen while each
-- scoring card is processed, before held-card and joker_main effects, so they
-- must be applied in joker order at this stage to get ×mult/+mult ordering right.
local function joker_individual_effect(jc, sc, first_face_index, effective, smeared, round_targets, pareidolia)
    local chips, mult, xmult = 0, 0, 1
    if not sc or sc.debuff then return chips, mult, xmult end
    local key = joker_key(effective or jc)
    local id = tonumber(sc.id) or 0
    local face = (FACE_RANKS[id] == true) or (pareidolia == true and sc.enhancement ~= "Stone Card")
    if key == "j_smiley" and face then
        mult = mult + 5
    elseif key == "j_scary_face" and face then
        chips = chips + 30
    elseif key == "j_scholar" and id == 14 then
        chips = chips + 20
        mult = mult + 4
    elseif key == "j_even_steven" and id >= 2 and id <= 10 and id % 2 == 0 then
        mult = mult + 4
    elseif key == "j_odd_todd" and ((id >= 1 and id <= 10 and id % 2 == 1) or id == 14) then
        chips = chips + 31
    elseif key == "j_arrowhead" and has_suit(sc, "Spades", smeared) then
        chips = chips + 50
    elseif key == "j_onyx_agate" and has_suit(sc, "Clubs", smeared) then
        mult = mult + 7
    elseif key == "j_greedy_joker" and has_suit(sc, "Diamonds", smeared) then
        mult = mult + 3
    elseif key == "j_lusty_joker" and has_suit(sc, "Hearts", smeared) then
        mult = mult + 3
    elseif key == "j_wrathful_joker" and has_suit(sc, "Spades", smeared) then
        mult = mult + 3
    elseif key == "j_gluttenous_joker" and has_suit(sc, "Clubs", smeared) then
        mult = mult + 3
    elseif key == "j_ancient" and round_targets and round_targets.ancient_suit and round_targets.ancient_suit ~= "" then
        if has_suit(sc, round_targets.ancient_suit, smeared) then
            local xm = tonumber((effective or jc) and (effective or jc).ability and (effective or jc).ability.extra) or 1.5
            xmult = xmult * xm
        end
    elseif key == "j_idol" and round_targets and round_targets.idol_suit and round_targets.idol_suit ~= ""
        and round_targets.idol_rank and round_targets.idol_rank ~= "" then
        if sc.rank == round_targets.idol_rank and has_suit(sc, round_targets.idol_suit, smeared) then
            local xm = tonumber((effective or jc) and (effective or jc).ability and (effective or jc).ability.extra) or 2
            xmult = xmult * xm
        end
    elseif key == "j_photograph" and face and sc.index == first_face_index then
        xmult = xmult * 2
    elseif key == "j_triboulet" and (id == 12 or id == 13) then
        xmult = xmult * 2
    elseif key == "j_fibonacci" and (id == 2 or id == 3 or id == 5 or id == 8 or id == 14) then
        mult = mult + (tonumber(effective and effective.ability and effective.ability.extra or jc and jc.ability and jc.ability.extra) or 8)
    elseif key == "j_walkie_talkie" and (id == 4 or id == 10) then
        local ex = (effective or jc) and (effective or jc).ability and (effective or jc).ability.extra
        chips = chips + ((type(ex) == "table" and tonumber(ex.chips)) or 10)
        mult = mult + ((type(ex) == "table" and tonumber(ex.mult)) or 4)
    end
    return chips, mult, xmult
end

-- Jokers whose deterministic hand-score effect is modelled locally. Used to
-- warn when an unmodelled joker makes the local estimate incomplete.
local JOKER_MODELED_KEYS = {
    j_joker = true, j_gros_michel = true, j_cavendish = true, j_abstract = true,
    j_banner = true, j_mystic_summit = true, j_blue_joker = true, j_bull = true,
    j_bootstraps = true, j_stuntman = true, j_ice_cream = true, j_runner = true,
    j_square = true, j_green_joker = true, j_ceremonial = true, j_red_card = true,
    j_flash = true, j_trousers = true, j_ride_the_bus = true, j_supernova = true,
    j_madness = true, j_hologram = true, j_constellation = true, j_obelisk = true,
    j_ramen = true, j_campfire = true, j_jolly = true, j_zany = true, j_mad = true,
    j_crazy = true, j_droll = true, j_sly = true, j_wily = true,
    j_clever = true, j_devious = true, j_crafty = true, j_duo = true, j_trio = true,
    j_family = true, j_order = true, j_tribe = true, j_seeing_double = true,
    j_flower_pot = true, j_blackboard = true, j_baron = true,
    j_smiley = true, j_scary_face = true, j_scholar = true, j_even_steven = true,
    j_odd_todd = true, j_arrowhead = true, j_onyx_agate = true, j_greedy_joker = true,
    j_lusty_joker = true, j_wrathful_joker = true, j_gluttenous_joker = true,
    j_photograph = true, j_triboulet = true,
    j_sock_and_buskin = true, j_hack = true, j_dusk = true, j_hanging_chad = true,
    j_mime = true, j_card_sharp = true,
    j_half = true, j_raised_fist = true, j_shoot_the_moon = true, j_acrobat = true,
    j_stencil = true, j_fibonacci = true, j_walkie_talkie = true, j_popcorn = true,
    j_swashbuckler = true, j_wee = true, j_baseball = true,
    j_smeared = true, j_splash = true, j_four_fingers = true, j_shortcut = true,
    j_selzer = true, j_erosion = true, j_fortune_teller = true,
    j_lucky_cat = true, j_vampire = true, j_throwback = true,
    j_caino = true, j_yorick = true, j_drivers_license = true,
    j_steel_joker = true, j_stone = true, j_glass = true,
    j_castle = true, j_ancient = true, j_idol = true,
    j_pareidolia = true, j_loyalty_card = true, j_hit_the_road = true,
}

-- Card-triggered jokers (their +mult / ×mult fire while scoring cards, BEFORE
-- joker_main). Used to keep joker_order_tip from giving pointless drag advice.
local INDIVIDUAL_JOKER_KEYS = {
    j_smiley = true, j_scary_face = true, j_scholar = true, j_even_steven = true,
    j_odd_todd = true, j_arrowhead = true, j_onyx_agate = true, j_greedy_joker = true,
    j_lusty_joker = true, j_wrathful_joker = true, j_gluttenous_joker = true,
    j_photograph = true, j_triboulet = true, j_fibonacci = true, j_walkie_talkie = true,
    j_bloodstone = true, j_ancient = true, j_idol = true, j_raised_fist = true,
    j_shoot_the_moon = true, j_baron = true,
}

local UNMODELED_SCORING_KEYS = {
    -- Smeared, Splash, Four Fingers, Shortcut and Pareidolia are now modelled.
    j_oops = true,
}

-- Non-scoring utility/economy/generation jokers that should never be flagged
-- as "unmodeled scoring jokers" just because their description says 复制/触发.
local NON_SCORING_JOKER_KEYS = {
    j_dna = true, j_matador = true, j_trading = true, j_burnt = true,
    j_cartomancer = true, j_certificate = true, j_marble = true, j_midas_mask = true,
    j_perkeo = true, j_vagabond = true, j_sixth_sense = true, j_credit_card = true,
    j_chaos = true, j_diet_cola = true, j_drunkard = true, j_egg = true,
    j_faceless = true, j_gift = true, j_golden = true, j_invisible = true,
    j_juggler = true, j_luchador = true, j_mail = true, j_merry_andy = true,
    j_mr_bones = true, j_reserved_parking = true, j_riff_raff = true, j_rocket = true,
    j_satellite = true, j_seance = true, j_ring_master = true,
    j_superposition = true, j_ticket = true, j_to_the_moon = true, j_todo_list = true,
    j_troubadour = true, j_turtle_bean = true, j_burglar = true, j_business = true,
    j_cloud_9 = true, j_delayed_grat = true, j_hallucination = true, j_hiker = true,
    j_space = true, j_8_ball = true, j_astronomer = true, j_shortcut = true,
    j_four_fingers = true, j_splash = true, j_smeared = true, j_pareidolia = true,
    j_blueprint = true, j_brainstorm = true, j_chicot = true,
    j_rough_gem = true,
}

local function joker_desc_looks_scoring(key, c)
    if NON_SCORING_JOKER_KEYS[key] then return false end
    local text = (get_loc_desc(c) or "") .. " " .. tostring((c.ability and c.ability.name) or "")
    return UNMODELED_SCORING_KEYS[key] or text:find("倍率") or text:find("筹码") or text:find("重新触发")
        or text:find("触发") or text:find("复制")
        or text:find("Mult") or text:find("Chips") or text:find("Retrigger")
end

local function unmodeled_scoring_jokers()
    local out = {}
    if not G or not G.jokers or not G.jokers.cards then return out end
    local list = G.jokers.cards
    for _, c in ipairs(list) do
        if not c.debuff then
            local key = joker_key(c)
            if key == "j_blueprint" or key == "j_brainstorm" then
                local eff = resolve_effective_joker(c, list)
                if eff then
                    local ek = joker_key(eff)
                    if not JOKER_MODELED_KEYS[ek] and joker_desc_looks_scoring(ek, eff) then
                        out[#out + 1] = get_card_name(c) .. "→" .. get_card_name(eff)
                    end
                end
            elseif key ~= "" and not JOKER_MODELED_KEYS[key] and joker_desc_looks_scoring(key, c) then
                out[#out + 1] = get_card_name(c)
            end
        end
    end
    return out
end

local function hand_mods_from_jokers(jokers)
    local mods = { smeared = false, splash = false, four_fingers = false, shortcut = false, pareidolia = false }
    if not jokers then return mods end
    for _, jc in ipairs(jokers) do
        if jc and not jc.debuff then
            local k = joker_key(jc)
            if k == "j_smeared" then mods.smeared = true
            elseif k == "j_splash" then mods.splash = true
            elseif k == "j_four_fingers" then mods.four_fingers = true
            elseif k == "j_shortcut" then mods.shortcut = true
            elseif k == "j_pareidolia" then mods.pareidolia = true
            end
        end
    end
    return mods
end

local function score_combo(combo, all_hand, hand_levels, jokers, ctx)
    local mods = hand_mods_from_jokers(jokers)
    local hname, scoring = eval_poker_hand(combo, mods)
    local hinfo = hand_levels[hname] or { chips = 5, mult = 1, level = 1 }
    local chips = hinfo.chips
    local mult = hinfo.mult
    -- The Flint halves base chips/mult before cards and jokers score
    -- (Blind:modify_hand in blind.lua). The half-rounding matches the game.
    if ctx and ctx.flint_active then
        mult = math.max(math.floor(mult * 0.5 + 0.5), 1)
        chips = math.max(math.floor(chips * 0.5 + 0.5), 0)
    end

    local selected_set = {}
    for _, c in ipairs(combo) do
        selected_set[c.index] = true
    end

    local active_jokers = {}
    local joker_list = jokers or {}
    if jokers then
        for _, jc in ipairs(jokers) do
            if jc and not jc.debuff then active_jokers[#active_jokers + 1] = jc end
        end
    end
    -- Resolve Blueprint/Brainstorm once per active Joker. The copier keeps
    -- its own edition; the returned card supplies the copied ability/key.
    local effective_for = {}
    local eff_key_count = {}
    for _, jc in ipairs(active_jokers) do
        local eff = resolve_effective_joker(jc, joker_list)
        effective_for[jc] = eff
        if eff then
            local ek = joker_key(eff)
            eff_key_count[ek] = (eff_key_count[ek] or 0) + 1
        end
    end
    local sock_count = eff_key_count["j_sock_and_buskin"] or 0
    local hack_count = eff_key_count["j_hack"] or 0
    local dusk_count = eff_key_count["j_dusk"] or 0
    local chad_count = eff_key_count["j_hanging_chad"] or 0
    local selzer_count = eff_key_count["j_selzer"] or 0
    local mime_count = eff_key_count["j_mime"] or 0
    local baron_count = eff_key_count["j_baron"] or 0
    local bloodstone_count = eff_key_count["j_bloodstone"] or 0
    local oops_count = eff_key_count["j_oops"] or 0
    local shoot_moon_count = eff_key_count["j_shoot_the_moon"] or 0
    local raised_fist_count = eff_key_count["j_raised_fist"] or 0
    local baseball_count = eff_key_count["j_baseball"] or 0
    local stencil_count = eff_key_count["j_stencil"] or 0

    -- Photograph triggers on the first face card in scoring order (even if
    -- that card ends up debuffed, in which case it simply does not fire).
    local first_face_index = nil
    for _, sc in ipairs(scoring) do
        if FACE_RANKS[sc.id] or (mods.pareidolia and sc.enhancement ~= "Stone Card") then
            first_face_index = sc.index
            break
        end
    end
    local first_scoring_index = scoring[1] and scoring[1].index
    local preview = (ctx and ctx.preview) and true or false
    local simulate_before = preview and not (ctx and ctx.before_done)
    -- Match Balatro state_events.lua:574 & card.lua:3411-3569 context.before:
    -- played increments and scaling jokers update BEFORE scoring runs (and
    -- Blueprint/Brainstorm do NOT trigger before, though they DO read the
    -- updated values from their original target card during joker_main).
    local before_chips = {}
    local before_mult = {}
    local before_mult_reset = {}
    local before_xmult_delta = {}
    local before_xmult_reset = {}
    local vampired_cards = {}
    if simulate_before then
        local has_face_in_scoring = false
        for _, sc in ipairs(scoring) do
            local is_f = (not sc.debuff) and (FACE_RANKS[sc.id] == true or (mods.pareidolia and sc.enhancement ~= "Stone Card"))
            if is_f then has_face_in_scoring = true; break end
        end
        local played_after = (tonumber(hinfo.played or 0) or 0) + 1
        local obelisk_reset = true
        for k_h, v_h in pairs(hand_levels or {}) do
            if k_h ~= hname then
                local vp = tonumber(v_h.played or 0) or 0
                if vp >= played_after and (vp > 0 or v_h.visible) then
                    obelisk_reset = false
                    break
                end
            end
        end
        -- Check Vampire first so enhanced cards it strips are counted accurately.
        for _, jc in ipairs(active_jokers) do
            if joker_key(jc) == "j_vampire" then
                local stripped = 0
                for _, sc in ipairs(scoring) do
                    if not sc.debuff and sc.enhancement and sc.enhancement ~= "" and not vampired_cards[sc] then
                        vampired_cards[sc] = true
                        stripped = stripped + 1
                    end
                end
                if stripped > 0 then
                    local step = tonumber(jc.ability and jc.ability.extra) or 0.1
                    before_xmult_delta[jc] = (before_xmult_delta[jc] or 0) + step * stripped
                end
            end
        end
        for _, jc in ipairs(active_jokers) do
            local k = joker_key(jc)
            local a = jc.ability or {}
            local ex = type(a.extra) == "table" and a.extra or nil
            if k == "j_green_joker" then
                before_mult[jc] = (before_mult[jc] or 0) + ((ex and tonumber(ex.hand_add)) or 1)
            elseif k == "j_ride_the_bus" then
                if has_face_in_scoring then
                    before_mult_reset[jc] = true
                else
                    before_mult[jc] = (before_mult[jc] or 0) + (tonumber(a.extra) or 1)
                end
            elseif k == "j_trousers" and (HAS_TWO_PAIR[hname] or hname == "Full House" or hname == "Flush House") then
                before_mult[jc] = (before_mult[jc] or 0) + (tonumber(a.extra) or 2)
            elseif k == "j_square" and #combo == 4 then
                before_chips[jc] = (before_chips[jc] or 0) + ((ex and tonumber(ex.chip_mod)) or 4)
            elseif k == "j_runner" and HAS_STRAIGHT[hname] then
                before_chips[jc] = (before_chips[jc] or 0) + ((ex and tonumber(ex.chip_mod)) or 15)
            elseif k == "j_obelisk" then
                if obelisk_reset then
                    before_xmult_reset[jc] = true
                else
                    before_xmult_delta[jc] = (before_xmult_delta[jc] or 0) + (tonumber(a.extra) or 0.2)
                end
            end
        end
    end

    local final_hand = false
    if preview then
        final_hand = ((ctx and ctx.hands_left) or 0) <= 1
    else
        final_hand = ((ctx and ctx.hands_left) or 0) == 0
    end
    local dusk_active = (dusk_count > 0 and final_hand)
    local lucky_triggers = 0
    local bloodstone_hits = 0
    local mc_rng = ctx and ctx.mc_rng or nil
    local prob_mult = (oops_count > 0) and math.pow(2, oops_count) or 1

    for _, c in ipairs(scoring) do
        if not c.debuff and not c.hidden then
            local reps = 1
            if c.seal == "Red" then reps = reps + 1 end
            local face = (FACE_RANKS[c.id] == true) or (mods.pareidolia and c.enhancement ~= "Stone Card")
            local id = tonumber(c.id) or 0
            if sock_count > 0 and face then reps = reps + sock_count end
            if hack_count > 0 and id >= 2 and id <= 5 then reps = reps + hack_count end
            if dusk_active then reps = reps + dusk_count end
            if selzer_count > 0 then reps = reps + selzer_count end
            if chad_count > 0 and c.index == first_scoring_index then
                reps = reps + 2 * chad_count
            end
            for _ = 1, reps do
                local card_perma = tonumber(c.perma_bonus or 0) or 0
                local card_bonus = tonumber(c.bonus or 0) or 0
                local enh_now = vampired_cards[c] and "" or c.enhancement
                if enh_now == "Stone Card" then
                    chips = chips + ((card_bonus ~= 0) and card_bonus or 50) + card_perma
                else
                    chips = chips + c.nominal + card_perma
                    if not vampired_cards[c] then
                        if card_bonus ~= 0 then
                            chips = chips + card_bonus
                        elseif enh_now == "Bonus Card" then
                            chips = chips + 30
                        end
                    end
                    if enh_now == "Mult Card" then mult = mult + 4 end
                    if enh_now == "Glass Card" then mult = mult * 2 end
                    if enh_now == "Lucky Card" then
                        lucky_triggers = lucky_triggers + 1
                        if mc_rng and mc_rng() < math.min(1, 0.2 * prob_mult) then
                            mult = mult + 20
                        end
                    end
                end
                if c.edition == "Foil" then chips = chips + 50 end
                if c.edition == "Holo" then mult = mult + 10 end
                if c.edition == "Polychrome" then mult = mult * 1.5 end
                if bloodstone_count > 0 and has_suit(c, "Hearts", mods.smeared) then
                    bloodstone_hits = bloodstone_hits + bloodstone_count
                    if mc_rng then
                        local bp = math.min(1, 0.5 * prob_mult)
                        for _ = 1, bloodstone_count do
                            if mc_rng() < bp then mult = mult * 1.5 end
                        end
                    end
                end
                -- Wee Joker grows +chip_mod (+8) per scored 2 trigger (card.lua:3083),
                -- before joker_main fires. Blueprint does NOT grow it, but reads it.
                if simulate_before and id == 2 and c.enhancement ~= "Stone Card" then
                    for _, jc in ipairs(active_jokers) do
                        if joker_key(jc) == "j_wee" then
                            local ex = jc.ability and type(jc.ability.extra) == "table" and jc.ability.extra or nil
                            before_chips[jc] = (before_chips[jc] or 0) + ((ex and tonumber(ex.chip_mod)) or 8)
                        end
                    end
                end
                -- Individual joker effects for this scoring card, in joker order.
                for _, jc in ipairs(active_jokers) do
                    local eff = effective_for[jc]
                    local jch, jmu, jxm = joker_individual_effect(jc, c, first_face_index, eff, mods.smeared, ctx and ctx.round_targets, mods.pareidolia)
                    chips = chips + jch
                    mult = (mult + jmu) * jxm
                end
            end
        end
    end

    -- Held-in-hand effects: Steel cards, Baron (each held King ×1.5),
    -- Shoot the Moon (each held Queen +13 Mult), Raised Fist (2× lowest held
    -- non-Stone card's nominal; rightmost wins ties). Red Seal and Mime retrigger.
    local held_cards = {}
    local held_count = 0
    local held_all_black = true
    local lowest_held = nil
    for _, c in ipairs(all_hand) do
        if not selected_set[c.index] then
            held_count = held_count + 1
            held_cards[#held_cards + 1] = c
            if c.hidden or c.enhancement == "Stone Card" or (c.enhancement == "Wild Card" and c.debuff) then
                held_all_black = false
            elseif c.enhancement ~= "Wild Card" and c.suit ~= "Spades" and c.suit ~= "Clubs" then
                held_all_black = false
            end
            if not c.hidden and c.enhancement ~= "Stone Card" and (tonumber(c.id) or 0) > 0 then
                if not lowest_held or c.id <= lowest_held.id then
                    lowest_held = c
                end
            end
        end
    end
    for _, c in ipairs(held_cards) do
        if not c.debuff and not c.hidden then
            local has_steel = (c.enhancement == "Steel Card")
            local has_baron = (baron_count > 0 and c.id == 13)
            local has_moon = (shoot_moon_count > 0 and c.id == 12)
            local has_fist = (raised_fist_count > 0 and lowest_held == c)
            local has_effect = has_steel or has_baron or has_moon or has_fist
            local reps = 1
            if has_effect then
                if c.seal == "Red" then reps = reps + 1 end
                if mime_count > 0 then reps = reps + mime_count end
            end
            for _ = 1, reps do
                if has_steel then mult = mult * 1.5 end
                if has_baron then
                    for _ = 1, baron_count do mult = mult * 1.5 end
                end
                if has_moon then
                    for _ = 1, shoot_moon_count do mult = mult + 13 end
                end
                if has_fist then
                    for _ = 1, raised_fist_count do mult = mult + (2 * (tonumber(c.nominal) or 0)) end
                end
            end
        end
    end

    local total_sell = 0
    if jokers then
        for _, jc in ipairs(jokers) do
            total_sell = total_sell + (tonumber(jc.sell_cost or 0) or 0)
        end
    end

    local sctx = {}
    for k, v in pairs(ctx or {}) do sctx[k] = v end
    sctx.hand_name = hname
    sctx.played_count = (tonumber(hinfo.played or 0) or 0) + (simulate_before and 1 or 0)
    sctx.played_count_cards = #combo
    sctx.final_hand = final_hand
    sctx.played_this_round = tonumber(hinfo.played_this_round or 0) or 0
    if ctx and ctx.preview then
        sctx.played_this_round = sctx.played_this_round + 1
    end
    sctx.joker_count = jokers and #jokers or 0
    sctx.joker_limit = (ctx and ctx.joker_limit) or (G and G.jokers and G.jokers.config and G.jokers.config.card_limit) or 5
    sctx.stencil_count = stencil_count
    sctx.held_count = held_count
    sctx.held_all_black = held_all_black
    sctx.smeared = mods.smeared

    for _, jc in ipairs(active_jokers) do
        local eff = effective_for[jc]
        sctx.other_joker_sell_sum = math.max(0, total_sell - (tonumber(jc.sell_cost or 0) or 0))
        local jc_chips, jc_mult, jc_xmult = joker_static_effect(jc, scoring, sctx, eff)
        if simulate_before and eff then
            local ek = joker_key(eff)
            if before_chips[eff] then jc_chips = jc_chips + before_chips[eff] end
            if before_mult_reset[eff] then
                jc_mult = jc_mult - ability_number(eff, "mult")
            elseif before_mult[eff] then
                jc_mult = jc_mult + before_mult[eff]
            end
            if ek == "j_obelisk" or ek == "j_vampire" then
                local cur_x = ability_number(eff, "x_mult")
                if cur_x <= 0 then cur_x = 1 end
                if before_xmult_reset[eff] then
                    jc_xmult = (jc_xmult / cur_x) * 1
                elseif before_xmult_delta[eff] then
                    jc_xmult = (jc_xmult / cur_x) * (cur_x + before_xmult_delta[eff])
                end
            end
        end
        chips = chips + jc_chips
        mult = (mult + jc_mult) * jc_xmult
        -- Baseball Card triggers ×1.5 for each other Uncommon Joker (rarity == 2)
        if baseball_count > 0 then
            local rarity = tonumber(jc.config and jc.config.center and jc.config.center.rarity or 0) or 0
            if rarity == 2 then
                for _ = 1, baseball_count do mult = mult * 1.5 end
            end
        end
    end

    -- Observatory voucher (card.lua:2295 & state_events.lua:878):
    -- each non-debuffed Planet card in consumable slots matching this hand
    -- gives ×1.5 Mult after joker_main effects.
    if ctx and ctx.has_observatory and type(ctx.consumable_planets) == "table" then
        local obs_n = tonumber(ctx.consumable_planets[hname] or 0) or 0
        for _ = 1, obs_n do mult = mult * 1.5 end
    end

    -- Plasma Deck balances Chips and Mult before multiplying: ((C + M) / 2)^2.
    if ctx and ctx.is_plasma then
        local avg = (chips + mult) * 0.5
        chips = avg
        mult = avg
    end
    -- Match Balatro state_events.lua:1031,1049: floor (NOT round-half-up).
    local total = math.floor(chips * mult)
    local ev_note = ""
    if bloodstone_hits > 0 or lucky_triggers > 0 then
        local parts = {}
        local prob_mult = math.pow(2, oops_count)
        if bloodstone_hits > 0 then
            local p = math.min(1, 0.5 * prob_mult)
            local ev_x = math.pow(1 + p * 0.5, bloodstone_hits)
            parts[#parts + 1] = string.format("血石期望×%.2f", ev_x)
        end
        if lucky_triggers > 0 then
            local p = math.min(1, 0.2 * prob_mult)
            parts[#parts + 1] = string.format("幸运牌%d次触发(每次%.0f%%得+20倍率)", lucky_triggers, p * 100)
        end
        ev_note = table.concat(parts, "；")
    end
    return {
        hand = hname,
        hand_zh = HAND_ZH[hname] or hname,
        level = hinfo.level,
        chips = chips,
        mult = mult,
        score = total,
        cards = combo,
        scoring = scoring,
        ev_note = ev_note,
    }
end

local BOSS_DEBUFF_SUIT = {
    bl_club = "Clubs",
    bl_goad = "Spades",
    bl_window = "Diamonds",
    bl_head = "Hearts",
}

local function compute_draw_advice(hand, deck_suits, deck_ranks, deck_total, discards_left, hands_left, boss_key, blind_disabled, deck_wilds, best_play, hand_levels, must_fish_bigger, mods)
    if deck_total <= 0 or #hand < 5 then
        return nil
    end
    local action_mode = "discard"
    if discards_left <= 0 then
        if (hands_left or 0) > 1 then
            action_mode = "hand_as_discard"
        else
            return nil
        end
    end

    -- Protect strong made hands (Three of a Kind / Full House / Four of a Kind /
    -- Straight / Flush or leveled Pair) from being broken for a weak draw.
    -- In survival mode (must_fish_bigger = true: current best hand × hands_left
    -- cannot clear the blind), allow breaking Pair / Two Pair to chase big hands!
    local top_hand = best_play and best_play.hand or ""
    local top_idx = {}
    if best_play and best_play.indices then
        for _, ix in ipairs(best_play.indices) do top_idx[ix] = true end
    end
    local strong_made = (top_hand == "Three of a Kind" or top_hand == "Full House"
        or top_hand == "Four of a Kind" or top_hand == "Straight"
        or top_hand == "Flush" or top_hand == "Straight Flush"
        or top_hand == "Five of a Kind" or top_hand == "Flush House"
        or top_hand == "Flush Five")
    local top_level = (best_play and tonumber(best_play.level)) or 1
    local serpent_active = (not blind_disabled and boss_key == "bl_serpent")
    local debuffed_suit = (not blind_disabled and BOSS_DEBUFF_SUIT[boss_key]) or nil
    local wild_outs = tonumber(deck_wilds or 0) or 0

    local function effective_draw(n)
        if serpent_active then return math.min(n, 3) end
        return n
    end

    local function breaks_protected(discard_indices)
        if must_fish_bigger then
            -- Last hand / bl_needle: playing an underpowered made hand is guaranteed death,
            -- so allow breaking it to chase a stronger hand or scoring cards.
            if (hands_left or 1) <= 1 then return false end
            if not strong_made then return false end
        else
            if not strong_made and not (top_hand == "Pair" and top_level >= 3) then return false end
        end
        for _, ix in ipairs(discard_indices) do
            if top_idx[ix] then return true end
        end
        return false
    end

    -- 1) Check flush draw (4-to-a-flush, or 3-to-a-flush with Four Fingers).
    -- With Smeared Joker, Hearts+Diamonds merge into Red and Spades+Clubs into Black.
    local smeared = mods and mods.smeared
    local flush_target = (mods and mods.four_fingers) and 4 or 5
    local draw_flush_need = flush_target - 1
    local suit_groups = smeared
        and { Red = {}, Black = {} }
        or { Spades = {}, Hearts = {}, Clubs = {}, Diamonds = {} }
    for _, c in ipairs(hand) do
        if not c.hidden and c.enhancement ~= "Stone Card" then
            if c.enhancement == "Wild Card" then
                for k, _ in pairs(suit_groups) do
                    suit_groups[k][#suit_groups[k] + 1] = c
                end
            else
                local k = suit_bucket(c.suit, smeared)
                if suit_groups[k] then
                    suit_groups[k][#suit_groups[k] + 1] = c
                end
            end
        end
    end

    local function suit_rem_count(sk)
        if sk == "Red" then
            return (deck_suits.Hearts or 0) + (deck_suits.Diamonds or 0) + wild_outs
        elseif sk == "Black" then
            return (deck_suits.Spades or 0) + (deck_suits.Clubs or 0) + wild_outs
        end
        return (deck_suits[sk] or 0) + wild_outs
    end

    local function suit_label(sk)
        if sk == "Red" then return "红(♥/♦)" end
        if sk == "Black" then return "黑(♠/♣)" end
        return SUIT_SYMBOL[sk] or sk
    end

    local function is_suit_debuffed(sk)
        if not debuffed_suit then return false end
        -- Under Smeared Joker, debuffing one suit of a color debuffs the whole color!
        if sk == "Red" then return (debuffed_suit == "Hearts" or debuffed_suit == "Diamonds") end
        if sk == "Black" then return (debuffed_suit == "Spades" or debuffed_suit == "Clubs") end
        return debuffed_suit == sk
    end

    local function valuable_tag(c)
        if not c or c.hidden or c.debuff then return nil end
        local parts = {}
        if c.enhancement == "Steel Card" then parts[#parts + 1] = "钢铁" end
        if c.enhancement == "Gold Card" then parts[#parts + 1] = "金卡" end
        if c.seal == "Blue" then parts[#parts + 1] = "蓝封" end
        if c.seal == "Red" then parts[#parts + 1] = "红封" end
        if c.edition == "Polychrome" then parts[#parts + 1] = "多彩" end
        if #parts == 0 then return nil end
        return tostring(c.label or "") .. "(" .. table.concat(parts, "/") .. ")"
    end

    local best_draw = nil
    local function consider(candidate)
        if not candidate then return end
        if breaks_protected(candidate.discard_indices) then return end
        -- Warn & penalize draw candidates that throw away held-in-hand value cards
        -- (Steel ×1.5, Gold, Blue/Red Seal, Polychrome).
        local dropped = {}
        for _, ix in ipairs(candidate.discard_indices or {}) do
            local tag = valuable_tag(hand[ix])
            if tag then dropped[#dropped + 1] = tag end
        end
        candidate.drops_valuable_count = #dropped
        if #dropped > 0 then
            candidate.detail = tostring(candidate.detail or "") .. "（⚠️会弃掉 " .. table.concat(dropped, "、") .. "）"
        end
        -- Don't recommend chasing a weak Lv.1 gutshot if we already hold a leveled Pair
        if not must_fish_bigger and top_hand == "Pair" and top_level >= 2 and candidate.prob < 0.25 and candidate.target_hand then
            local target_lv = (hand_levels and hand_levels[candidate.target_hand] and tonumber(hand_levels[candidate.target_hand].level)) or 1
            if target_lv <= 1 then return end
        end
        if not best_draw then
            best_draw = candidate
            return
        end
        -- Prefer non-debuffed suits, then avoid throwing away Steel/Gold/Seal cards.
        if best_draw.debuffed_suit and not candidate.debuffed_suit then
            best_draw = candidate
        elseif best_draw.debuffed_suit == candidate.debuffed_suit then
            local bdc = best_draw.drops_valuable_count or 0
            local cdc = candidate.drops_valuable_count or 0
            if cdc < bdc then
                best_draw = candidate
            elseif cdc == bdc and candidate.prob > best_draw.prob then
                best_draw = candidate
            end
        end
    end

    local function discard_keep_value(c)
        local v = tonumber(c.nominal or 0) or 0
        if c.enhancement == "Steel Card" then v = v + 40 end
        if c.enhancement == "Gold Card" then v = v + 35 end
        if c.enhancement == "Glass Card" then v = v + 30 end
        if c.seal == "Blue" then v = v + 45 end
        if c.seal == "Red" then v = v + 35 end
        if c.seal == "Gold" then v = v + 25 end
        if c.edition == "Polychrome" then v = v + 35 end
        if c.edition == "Holo" or c.edition == "Foil" then v = v + 15 end
        return v
    end

    local function pick_discards(keep_idx_set)
        local cands = {}
        for _, c in ipairs(hand) do
            if not keep_idx_set[c.index] then
                cands[#cands + 1] = c
            end
        end
        -- Discard lowest-value cards first so Steel/Gold/Blue Seal/Polychrome
        -- cards stay in hand when #hand > 9 (Juggle tag / Serpent).
        table.sort(cands, function(a, b)
            local va, vb = discard_keep_value(a), discard_keep_value(b)
            if va ~= vb then return va < vb end
            return a.index < b.index
        end)
        local labels, indices = {}, {}
        local max_drop = math.min(5, #cands, math.max(0, tonumber(deck_total) or 0))
        for i = 1, max_drop do
            labels[#labels + 1] = cands[i].label
            indices[#indices + 1] = cands[i].index
        end
        return labels, indices
    end

    for s, grp in pairs(suit_groups) do
        if #grp == draw_flush_need then
            local rem = suit_rem_count(s)
            if rem > 0 then
                local keep_idx = {}
                for _, kc in ipairs(grp) do keep_idx[kc.index] = true end
                local discards, discard_indices = pick_discards(keep_idx)
                if #discards > 0 then
                    local draw_n = effective_draw(#discards)
                    local p = prob_at_least_one(deck_total, rem, draw_n)
                    local is_deb = is_suit_debuffed(s)
                    consider({
                        type = "同花听牌",
                        target_hand = "Flush",
                        detail = "差1张" .. suit_label(s) .. "同花" .. (is_deb and "（⚠️该花色被Boss削弱）" or ""),
                        outs = rem,
                        discard_labels = discards,
                        discard_indices = discard_indices,
                        prob = p,
                        action_mode = action_mode,
                        serpent_capped = serpent_active and #discards > 3,
                        debuffed_suit = is_deb,
                    })
                end
            end
        end
    end

    -- 2) Check 4-to-a-straight (open-ended, gutshot, or Shortcut gap-1)
    local id_to_card = {}
    local uniq_ids = {}
    for _, c in ipairs(hand) do
        if not c.hidden and c.enhancement ~= "Stone Card" and c.id > 0 and not id_to_card[c.id] then
            id_to_card[c.id] = c
            uniq_ids[#uniq_ids + 1] = c.id
        end
    end
    table.sort(uniq_ids)

    local function count_rank_rem(rid)
        if rid == 1 then rid = 14 end
        local rl = RANK_LABEL[rid]
        if not rl then return 0 end
        return deck_ranks[rl] or 0
    end

    if #uniq_ids >= 4 then
        local ext_ids = {}
        local ext_card = {}
        if id_to_card[14] then
            ext_ids[#ext_ids + 1] = 1
            ext_card[1] = id_to_card[14]
        end
        for _, rid in ipairs(uniq_ids) do
            ext_ids[#ext_ids + 1] = rid
            ext_card[rid] = id_to_card[rid]
        end
        local shortcut_on = mods and mods.shortcut

        for i = 1, #ext_ids - 3 do
            local r1, r2, r3, r4 = ext_ids[i], ext_ids[i + 1], ext_ids[i + 2], ext_ids[i + 3]
            local span = r4 - r1
            local need_ranks = {}
            local is_shortcut_draw = false
            if span == 3 then
                if r1 > 1 then need_ranks[#need_ranks + 1] = r1 - 1 end
                if r4 < 14 then need_ranks[#need_ranks + 1] = r4 + 1 end
            elseif span == 4 then
                local present = { [r1] = true, [r2] = true, [r3] = true, [r4] = true }
                for rv = r1 + 1, r4 - 1 do
                    if not present[rv] then need_ranks[#need_ranks + 1] = rv end
                end
            elseif shortcut_on and span <= 6 then
                -- With Shortcut, adjacent gaps <= 2 already form a run; any
                -- rank within 2 below r1 or 2 above r4 (plus interior gaps) helps.
                local ok_gap = (r2 - r1 <= 2) and (r3 - r2 <= 2) and (r4 - r3 <= 2)
                if ok_gap then
                    is_shortcut_draw = true
                    local seen_nr = {}
                    for rv = math.max(2, r1 - 2), r1 - 1 do
                        need_ranks[#need_ranks + 1] = rv; seen_nr[rv] = true
                    end
                    for rv = r4 + 1, math.min(14, r4 + 2) do
                        if not seen_nr[rv] then need_ranks[#need_ranks + 1] = rv; seen_nr[rv] = true end
                    end
                end
            end
            if #need_ranks > 0 then
                local outs = 0
                local need_labels = {}
                for _, nr in ipairs(need_ranks) do
                    outs = outs + count_rank_rem(nr)
                    local lbl = RANK_LABEL[nr == 1 and 14 or nr]
                    if lbl then need_labels[#need_labels + 1] = lbl end
                end
                if outs > 0 then
                    local keep_idx = {
                        [ext_card[r1].index] = true,
                        [ext_card[r2].index] = true,
                        [ext_card[r3].index] = true,
                        [ext_card[r4].index] = true,
                    }
                    local discards, discard_indices = pick_discards(keep_idx)
                    if #discards > 0 then
                        local draw_n = effective_draw(#discards)
                        local p = prob_at_least_one(deck_total, outs, draw_n)
                        local kind = is_shortcut_draw and "捷径顺子" or ((#need_ranks == 2) and "两头顺" or "卡顺")
                        consider({
                            type = "顺子听牌",
                            target_hand = "Straight",
                            detail = kind .. "（缺 " .. table.concat(need_labels, "/") .. "）",
                            outs = outs,
                            discard_labels = discards,
                            discard_indices = discard_indices,
                            prob = p,
                            action_mode = action_mode,
                            serpent_capped = serpent_active and #discards > 3,
                            debuffed_suit = false,
                        })
                    end
                end
            end
        end
    end

    -- 2.5) Full House / Four-of-a-Kind draws (holding Two Pair or Three of a Kind).
    if not best_draw then
        local rank_buckets = {}
        for _, c in ipairs(hand) do
            if not c.hidden and c.enhancement ~= "Stone Card" and c.id > 0 then
                rank_buckets[c.id] = rank_buckets[c.id] or {}
                rank_buckets[c.id][#rank_buckets[c.id] + 1] = c
            end
        end
        local pair_ranks, trip_ranks = {}, {}
        for rid, b in pairs(rank_buckets) do
            if #b == 3 then trip_ranks[#trip_ranks + 1] = rid
            elseif #b == 2 then pair_ranks[#pair_ranks + 1] = rid end
        end
        if #trip_ranks == 1 and #pair_ranks == 0 then
            local rid = trip_ranks[1]
            local rl = RANK_LABEL[rid]
            local outs = (rl and deck_ranks[rl] or 0)
            local keep_idx = {}
            for _, c in ipairs(rank_buckets[rid]) do keep_idx[c.index] = true end
            local discards, discard_indices = pick_discards(keep_idx)
            if outs > 0 and #discards > 0 then
                consider({
                    type = "四条/葫芦听牌",
                    target_hand = "Four of a Kind",
                    detail = "留三条 " .. tostring(rl or rid) .. " 追四条或葫芦",
                    outs = outs,
                    discard_labels = discards,
                    discard_indices = discard_indices,
                    prob = prob_at_least_one(deck_total, outs, effective_draw(#discards)),
                    action_mode = action_mode,
                    serpent_capped = serpent_active and #discards > 3,
                    debuffed_suit = false,
                })
            end
        elseif #pair_ranks >= 2 then
            local r1, r2 = pair_ranks[1], pair_ranks[2]
            local outs = (RANK_LABEL[r1] and deck_ranks[RANK_LABEL[r1]] or 0)
                + (RANK_LABEL[r2] and deck_ranks[RANK_LABEL[r2]] or 0)
            local keep_idx = {}
            for _, c in ipairs(rank_buckets[r1]) do keep_idx[c.index] = true end
            for _, c in ipairs(rank_buckets[r2]) do keep_idx[c.index] = true end
            local discards, discard_indices = pick_discards(keep_idx)
            if outs > 0 and #discards > 0 then
                consider({
                    type = "葫芦听牌",
                    target_hand = "Full House",
                    detail = "留两对冲葫芦（补 " .. tostring(RANK_LABEL[r1]) .. "/" .. tostring(RANK_LABEL[r2]) .. "）",
                    outs = outs,
                    discard_labels = discards,
                    discard_indices = discard_indices,
                    prob = prob_at_least_one(deck_total, outs, effective_draw(#discards)),
                    action_mode = action_mode,
                    serpent_capped = serpent_active and #discards > 3,
                    debuffed_suit = false,
                })
            end
        end
    end

    -- 3) In survival mode (must_fish_bigger), fall back to 3-to-a-flush so
    -- players with 7 cards (Manacle) or early-round bricks dig aggressively
    -- for a Flush instead of playing doomed Pairs.
    if not best_draw and must_fish_bigger and draw_flush_need >= 4 then
        for s, grp in pairs(suit_groups) do
            if #grp == 3 then
                local rem = suit_rem_count(s)
                if rem >= 2 then
                    local keep_idx = {}
                    for _, kc in ipairs(grp) do keep_idx[kc.index] = true end
                    local discards, discard_indices = pick_discards(keep_idx)
                    if #discards >= 2 then
                        local draw_n = effective_draw(#discards)
                        local p = prob_at_least_two(deck_total, rem, draw_n)
                        local is_deb = is_suit_debuffed(s)
                        consider({
                            type = "同花深听（绝境）",
                            target_hand = "Flush",
                            detail = "3张" .. suit_label(s) .. "留着冲同花" .. (is_deb and "（⚠️该花色被Boss削弱）" or ""),
                            outs = rem,
                            discard_labels = discards,
                            discard_indices = discard_indices,
                            prob = p,
                            action_mode = action_mode,
                            serpent_capped = serpent_active and #discards > 3,
                            debuffed_suit = is_deb,
                            deep_draw = true,
                        })
                    end
                end
            end
        end
    end

    return best_draw
end

local function compute_best_plays(hand, hand_levels, must_play_5, jokers, ctx, forbidden_hands)
    local results = {}
    local n = #hand
    if n == 0 then return results end

    -- Performance guard for large hands (Juggle tag / Serpent boss): keep exact
    -- brute force for <= 10 cards; for > 10 cards prune to the strongest 10
    -- candidate cards (preserving rank multiples, flush suits, enhanced/sealed
    -- cards) so G:update never hitches.
    local pool = hand
    if n > 10 then
        local rcount = {}
        local scount = {}
        local mods = hand_mods_from_jokers(jokers)
        for _, c in ipairs(hand) do
            if not c.hidden and c.id > 0 then
                rcount[c.id] = (rcount[c.id] or 0) + 1
                local sk = suit_bucket(c.suit, mods.smeared)
                if sk ~= "" then scount[sk] = (scount[sk] or 0) + 1 end
            end
        end
        local scored_pool = {}
        for _, c in ipairs(hand) do
            local p = (tonumber(c.nominal) or 0)
            if c.hidden then p = -10 end
            if not c.hidden and c.id > 0 then
                p = p + ((rcount[c.id] or 1) - 1) * 18
                local sk = suit_bucket(c.suit, mods.smeared)
                if (scount[sk] or 0) >= 4 then p = p + 20 end
            end
            if c.enhancement and c.enhancement ~= "" then p = p + 12 end
            if c.edition and c.edition ~= "" then p = p + 18 end
            if c.seal == "Red" then p = p + 15 end
            scored_pool[#scored_pool + 1] = { c = c, p = p }
        end
        table.sort(scored_pool, function(a, b)
            if a.p ~= b.p then return a.p > b.p end
            return a.c.index < b.c.index
        end)
        pool = {}
        for i = 1, 10 do pool[i] = scored_pool[i].c end
        table.sort(pool, function(a, b) return a.index < b.index end)
        n = #pool
    end

    local max_k = math.min(5, n)
    local min_k = must_play_5 and math.min(5, n) or 1
    local cur = {}
    local mods_bp = hand_mods_from_jokers(jokers)
    local has_photo, has_chad = false, false
    if jokers then
        for _, jc in ipairs(jokers) do
            if jc and not jc.debuff then
                local eff = resolve_effective_joker(jc, jokers)
                local ek = eff and joker_key(eff) or ""
                if ek == "j_photograph" then has_photo = true
                elseif ek == "j_hanging_chad" then has_chad = true end
            end
        end
    end

    local function reorder_for_best(combo, res)
        if not (has_photo or has_chad) or not res or not res.scoring or #res.scoring < 2 then
            return res
        end
        local best_res = res
        -- Photograph: if the leftmost face card is debuffed (or weaker than a later live face card),
        -- try moving the strongest non-debuffed face card to position 1 so Photograph ×2 fires!
        if has_photo then
            local first_face, best_live_face = nil, nil
            local function fscore(c)
                local s = tonumber(c.nominal) or 0
                if c.enhancement == "Glass Card" then s = s + 100 end
                if c.edition == "Polychrome" then s = s + 80 end
                if c.seal == "Red" then s = s + 60 end
                if c.enhancement == "Mult Card" then s = s + 20 end
                if c.edition == "Holo" then s = s + 25 end
                return s
            end
            for _, sc in ipairs(res.scoring) do
                local is_f = FACE_RANKS[sc.id] or (mods_bp.pareidolia and sc.enhancement ~= "Stone Card")
                if is_f then
                    if not first_face then first_face = sc end
                    if not sc.debuff and not sc.hidden then
                        if not best_live_face or fscore(sc) > fscore(best_live_face) then
                            best_live_face = sc
                        end
                    end
                end
            end
            if first_face and best_live_face and first_face.index ~= best_live_face.index
               and (first_face.debuff or fscore(best_live_face) > fscore(first_face)) then
                local reordered = { best_live_face }
                for _, c in ipairs(combo) do
                    if c.index ~= best_live_face.index then reordered[#reordered + 1] = c end
                end
                local alt = score_combo(reordered, hand, hand_levels, jokers, ctx)
                if alt and alt.score > best_res.score then
                    alt.reorder_note = first_face.debuff
                        and string.format("出牌前把 %s 拖到 %s 右边（否则照片×2会被削弱牌吃掉！）", first_face.label, best_live_face.label)
                        or string.format("出牌前把 %s 拖到最左先触发照片×2", best_live_face.label)
                    best_res = alt
                end
            end
        end
        -- Hanging Chad: try moving the strongest non-debuffed scoring card to position 1
        -- so it gets retriggered 2 extra times.
        if has_chad then
            local function cscore(c)
                if c.debuff or c.hidden then return -1 end
                local s = tonumber(c.nominal) or 0
                if c.enhancement == "Glass Card" then s = s + 120 end
                if c.edition == "Polychrome" then s = s + 100 end
                if c.seal == "Red" then s = s + 40 end
                if c.seal == "Gold" then s = s + 25 end
                if c.enhancement == "Mult Card" then s = s + 28 end
                if c.enhancement == "Bonus Card" then s = s + 20 end
                if c.enhancement == "Lucky Card" then s = s + 22 end
                if c.edition == "Holo" then s = s + 35 end
                if c.edition == "Foil" then s = s + 18 end
                if has_photo and (FACE_RANKS[c.id] or (mods_bp.pareidolia and c.enhancement ~= "Stone Card")) then
                    s = s + 90
                end
                return s
            end
            local cur1 = best_res.scoring[1]
            local best_sc = cur1
            for _, sc in ipairs(best_res.scoring) do
                if cscore(sc) > cscore(best_sc) then best_sc = sc end
            end
            if best_sc and cur1 and best_sc.index ~= cur1.index then
                local reordered = { best_sc }
                for _, c in ipairs(best_res.cards) do
                    if c.index ~= best_sc.index then reordered[#reordered + 1] = c end
                end
                local alt = score_combo(reordered, hand, hand_levels, jokers, ctx)
                if alt and alt.score > best_res.score then
                    alt.reorder_note = string.format("出牌前把 %s 拖到最左先吃未断选票重触发", best_sc.label)
                    best_res = alt
                end
            end
        end
        return best_res
    end

    local function dfs(start_idx, k)
        if #cur == k then
            local combo = {}
            for i = 1, k do combo[i] = cur[i] end
            local result = score_combo(combo, hand, hand_levels, jokers, ctx)
            result = reorder_for_best(combo, result)
            if not (forbidden_hands and forbidden_hands[result.hand]) then
                results[#results + 1] = result
            end
            return
        end
        local need = k - #cur
        for i = start_idx, n - need + 1 do
            cur[#cur + 1] = pool[i]
            dfs(i + 1, k)
            cur[#cur] = nil
        end
    end

    for k = min_k, max_k do
        dfs(1, k)
    end

    local has_square_opt = false
    local has_bb_opt = false
    if jokers then
        for _, jc in ipairs(jokers) do
            if jc and not jc.debuff then
                local eff = resolve_effective_joker(jc, jokers)
                local ek = eff and joker_key(eff) or ""
                if ek == "j_square" then has_square_opt = true
                elseif ek == "j_blackboard" then has_bb_opt = true end
            end
        end
    end
    local function red_card_count(cards)
        local rc = 0
        for _, c in ipairs(cards) do
            if not c.hidden and (c.suit == "Hearts" or c.suit == "Diamonds") then rc = rc + 1 end
        end
        return rc
    end
    table.sort(results, function(a, b)
        if a.score ~= b.score then return a.score > b.score end
        -- Square Joker: prefer exactly 4 cards when tied (+4 permanent chips free every hand!)
        if has_square_opt then
            local asq, bsq = (#a.cards == 4), (#b.cards == 4)
            if asq ~= bsq then return asq end
        end
        -- Blackboard: when tied, shed more red cards so remaining hand triggers ×3!
        if has_bb_opt then
            local ar, br = red_card_count(a.cards), red_card_count(b.cards)
            if ar ~= br then return ar > br end
        end
        -- Prefer fewer cards played when tied so you keep more cards
        return #a.cards < #b.cards
    end)

    local top = {}
    local seen_label = {}
    local safe_pool = {}
    local seen_hand = {}
    local best_faceless = nil
    local function pack_entry(r)
        local labels, indices, sc_idx = {}, {}, {}
        for _, c in ipairs(r.cards) do
            labels[#labels + 1] = c.label
            indices[#indices + 1] = c.index
        end
        for _, c in ipairs(r.scoring or {}) do sc_idx[#sc_idx + 1] = c.index end
        return {
            hand = r.hand,
            hand_zh = r.hand_zh,
            level = r.level,
            chips = r.chips,
            mult = r.mult,
            score = r.score,
            cards = labels,
            indices = indices,
            scoring_indices = sc_idx,
            ev_note = r.ev_note or "",
            reorder_note = r.reorder_note or "",
        }
    end
    local function r_has_face(r)
        for _, sc in ipairs(r.scoring or {}) do
            if not sc.debuff and (FACE_RANKS[tonumber(sc.id) or 0] or (mods_bp.pareidolia and sc.enhancement ~= "Stone Card")) then
                return true
            end
        end
        return false
    end
    for _, r in ipairs(results) do
        local labels = {}
        for _, c in ipairs(r.cards) do labels[#labels + 1] = c.label end
        local key = table.concat(labels, " ")
        if not seen_label[key] then
            seen_label[key] = true
            local entry = pack_entry(r)
            if #top < 3 then
                top[#top + 1] = entry
            end
            if not seen_hand[r.hand] then
                seen_hand[r.hand] = true
                safe_pool[#safe_pool + 1] = entry
            end
            if not best_faceless and not r_has_face(r) then
                best_faceless = entry
                safe_pool[#safe_pool + 1] = entry
            end
            if #top >= 3 and best_faceless and seen_hand["High Card"] and seen_hand["Pair"] and seen_hand["Two Pair"] then
                break
            end
        end
    end
    return top, safe_pool
end

-- MARK: - Multi-Turn Monte-Carlo Lookahead (CRN, bounded CPU budget)

local function mc_rng_new(seed)
    local s = math.floor(math.abs(tonumber(seed) or 1)) % 2147483647
    if s == 0 then s = 1337 end
    return function(max_n)
        s = (s * 1103515245 + 12345) % 2147483648
        if max_n and max_n > 0 then
            return (s % max_n) + 1
        end
        return s / 2147483648
    end
end

local function mc_shuffle(arr, rng)
    local out = {}
    for i = 1, #arr do out[i] = arr[i] end
    for i = #out, 2, -1 do
        local j = rng(i)
        out[i], out[j] = out[j], out[i]
    end
    return out
end

local function mc_copy_hand_levels(hl)
    local out = {}
    for k, v in pairs(hl or {}) do
        out[k] = {
            level = v.level,
            chips = v.chips,
            mult = v.mult,
            played = v.played,
            played_this_round = v.played_this_round or 0,
        }
    end
    return out
end

local function mc_keep_value(c, rcount, scount, mods)
    local v = tonumber(c.nominal or 0) or 0
    if c.hidden then return -20 end
    if c.debuff then v = v - 25 end
    if c.id and c.id > 0 then
        local rc = rcount[c.id] or 1
        if rc >= 2 then v = v + (rc - 1) * 26 end
        local sk = suit_bucket(c.suit, mods and mods.smeared)
        local sc = (sk ~= "" and scount[sk]) or 0
        if sc >= 3 then v = v + (sc - 2) * 14 end
    end
    if c.enhancement == "Steel Card" then v = v + 40 end
    if c.enhancement == "Gold Card" then v = v + 32 end
    if c.enhancement == "Glass Card" then v = v + 28 end
    if c.enhancement == "Wild Card" then v = v + 22 end
    if c.seal == "Blue" then v = v + 42 end
    if c.seal == "Red" then v = v + 32 end
    if c.seal == "Gold" then v = v + 20 end
    if c.edition == "Polychrome" then v = v + 34 end
    if c.edition == "Holo" or c.edition == "Foil" then v = v + 14 end
    return v
end

local function mc_pick_discards(cur_hand, max_n, mods)
    local rcount, scount = {}, {}
    for _, c in ipairs(cur_hand) do
        if not c.hidden and c.enhancement ~= "Stone Card" and c.id > 0 then
            rcount[c.id] = (rcount[c.id] or 0) + 1
            if c.enhancement == "Wild Card" then
                if mods and mods.smeared then
                    scount.Red = (scount.Red or 0) + 1
                    scount.Black = (scount.Black or 0) + 1
                else
                    for _, s in ipairs({ "Spades", "Hearts", "Clubs", "Diamonds" }) do
                        scount[s] = (scount[s] or 0) + 1
                    end
                end
            else
                local sk = suit_bucket(c.suit, mods and mods.smeared)
                if sk ~= "" then scount[sk] = (scount[sk] or 0) + 1 end
            end
        end
    end
    local scored = {}
    for i, c in ipairs(cur_hand) do
        scored[i] = { c = c, pos = i, v = mc_keep_value(c, rcount, scount, mods) }
    end
    table.sort(scored, function(a, b)
        if a.v ~= b.v then return a.v < b.v end
        return a.pos < b.pos
    end)
    local count = math.min(max_n or 5, #scored)
    local pos_set = {}
    local idx_list = {}
    for i = 1, count do
        pos_set[scored[i].pos] = true
        idx_list[#idx_list + 1] = scored[i].c.index
    end
    return pos_set, idx_list
end

local function mc_remove_and_refill(cur_hand, remove_pos_set, deck, deck_pos, target_size, serpent_active)
    local next_hand = {}
    local removed = 0
    for i, c in ipairs(cur_hand) do
        if remove_pos_set[i] then
            removed = removed + 1
        else
            next_hand[#next_hand + 1] = c
        end
    end
    local draw_need = math.max(0, target_size - #next_hand)
    if serpent_active then draw_need = math.min(draw_need, 3) end
    local drawn = 0
    while drawn < draw_need and deck_pos <= #deck do
        next_hand[#next_hand + 1] = deck[deck_pos]
        deck_pos = deck_pos + 1
        drawn = drawn + 1
    end
    return next_hand, deck_pos
end

local function mc_best_play(cur_hand, hand_levels, must_play_5, jlist, sctx, forbidden_hands, mods)
    local n = #cur_hand
    if n == 0 then return nil, nil end
    local pool = cur_hand
    local pool_pos = nil
    if n > 8 then
        local rcount, scount = {}, {}
        for _, c in ipairs(cur_hand) do
            if not c.hidden and c.id > 0 then
                rcount[c.id] = (rcount[c.id] or 0) + 1
                local sk = suit_bucket(c.suit, mods and mods.smeared)
                if sk ~= "" then scount[sk] = (scount[sk] or 0) + 1 end
            end
        end
        local cand = {}
        for i, c in ipairs(cur_hand) do
            cand[i] = { c = c, pos = i, v = mc_keep_value(c, rcount, scount, mods) }
        end
        table.sort(cand, function(a, b)
            if a.v ~= b.v then return a.v > b.v end
            return a.pos < b.pos
        end)
        pool, pool_pos = {}, {}
        for i = 1, 8 do
            pool[i] = cand[i].c
            pool_pos[i] = cand[i].pos
        end
        n = 8
    end

    local k = math.min(5, n)
    local best_res = nil
    local best_pos_set = nil
    local cur = {}
    local cur_pos = {}

    local function dfs(start_i)
        if #cur == k then
            local combo = {}
            for i = 1, k do combo[i] = cur[i] end
            local r = score_combo(combo, cur_hand, hand_levels, jlist, sctx)
            if not (forbidden_hands and forbidden_hands[r.hand]) then
                if not best_res or r.score > best_res.score then
                    best_res = r
                    local ps = {}
                    for i = 1, k do ps[cur_pos[i]] = true end
                    best_pos_set = ps
                end
            end
            return
        end
        local need = k - #cur
        for i = start_i, n - need + 1 do
            cur[#cur + 1] = pool[i]
            cur_pos[#cur_pos + 1] = pool_pos and pool_pos[i] or i
            dfs(i + 1)
            cur[#cur] = nil
            cur_pos[#cur_pos] = nil
        end
    end
    dfs(1)

    -- If not Psychic and we have a small-hand-friendly Joker (e.g. Half Joker),
    -- also check the winning scoring subset directly without extra kickers.
    if best_res and not must_play_5 and best_res.scoring and #best_res.scoring > 0 and #best_res.scoring < k then
        local sr = score_combo(best_res.scoring, cur_hand, hand_levels, jlist, sctx)
        if not (forbidden_hands and forbidden_hands[sr.hand]) and sr.score >= best_res.score then
            local keep = {}
            for _, sc in ipairs(sr.cards) do keep[sc.index] = true end
            local ps = {}
            for i, hc in ipairs(cur_hand) do
                if keep[hc.index] then ps[i] = true end
            end
            best_res = sr
            best_pos_set = ps
        end
    end
    return best_res, best_pos_set
end

local function mc_index_list_to_pos_set(cur_hand, indices)
    local want = {}
    for _, ix in ipairs(indices or {}) do want[ix] = true end
    local ps = {}
    for i, c in ipairs(cur_hand) do
        if want[c.index] then ps[i] = true end
    end
    return ps
end

local PLANET_STEP = {
    ["High Card"] = { 10, 1 }, ["Pair"] = { 15, 1 }, ["Two Pair"] = { 20, 1 },
    ["Three of a Kind"] = { 20, 2 }, ["Straight"] = { 30, 3 }, ["Flush"] = { 15, 2 },
    ["Full House"] = { 25, 2 }, ["Four of a Kind"] = { 30, 3 }, ["Straight Flush"] = { 40, 4 },
    ["Five of a Kind"] = { 35, 3 }, ["Flush House"] = { 40, 4 }, ["Flush Five"] = { 50, 3 },
}

local function mc_apply_burnt_upgrade(discarded_cards, hl_copy, mods)
    if not discarded_cards or #discarded_cards == 0 then return end
    local hname = eval_poker_hand(discarded_cards, mods)
    local h = hname and hl_copy[hname]
    if not h then return end
    local step = PLANET_STEP[hname] or { 15, 1 }
    h.level = (tonumber(h.level) or 1) + 1
    h.chips = (tonumber(h.chips) or 0) + step[1]
    h.mult = (tonumber(h.mult) or 1) + step[2]
end

local function mc_find_rank_core_discards(cur_hand)
    local rb = {}
    for _, c in ipairs(cur_hand) do
        if not c.hidden and c.enhancement ~= "Stone Card" and (c.id or 0) > 0 then
            rb[c.id] = rb[c.id] or {}
            rb[c.id][#rb[c.id] + 1] = c
        end
    end
    local keep = {}
    local kept_n = 0
    for _, grp in pairs(rb) do
        if #grp >= 2 then
            for _, c in ipairs(grp) do keep[c.index] = true; kept_n = kept_n + 1 end
        end
    end
    if kept_n == 0 or kept_n >= #cur_hand then return nil end
    local cands = {}
    for _, c in ipairs(cur_hand) do
        if not keep[c.index] then cands[#cands + 1] = c end
    end
    table.sort(cands, function(a, b)
        local va, vb = tonumber(a.nominal) or 0, tonumber(b.nominal) or 0
        if a.enhancement == "Steel Card" or a.seal == "Blue" then va = va + 40 end
        if b.enhancement == "Steel Card" or b.seal == "Blue" then vb = vb + 40 end
        if va ~= vb then return va < vb end
        return (a.index or 0) < (b.index or 0)
    end)
    local idx = {}
    for i = 1, math.min(5, #cands) do idx[#idx + 1] = cands[i].index end
    return (#idx > 0) and idx or nil
end

local function mc_find_flush_core_discards(cur_hand, mods)
    local smeared = mods and mods.smeared
    local groups = smeared and { Red = {}, Black = {} } or { Spades = {}, Hearts = {}, Clubs = {}, Diamonds = {} }
    for _, c in ipairs(cur_hand) do
        if not c.hidden and c.enhancement ~= "Stone Card" then
            if c.enhancement == "Wild Card" then
                for k, _ in pairs(groups) do groups[k][#groups[k] + 1] = c end
            else
                local sk = suit_bucket(c.suit, smeared)
                if groups[sk] then groups[sk][#groups[sk] + 1] = c end
            end
        end
    end
    local best_grp = nil
    for _, g in pairs(groups) do
        if #g >= 3 and (not best_grp or #g > #best_grp) then best_grp = g end
    end
    if not best_grp or #best_grp >= 5 then return nil end
    local keep = {}
    for _, kc in ipairs(best_grp) do keep[kc.index] = true end
    local cands = {}
    for _, c in ipairs(cur_hand) do
        if not keep[c.index] then cands[#cands + 1] = c end
    end
    table.sort(cands, function(a, b)
        local function kv(c)
            local v = tonumber(c.nominal) or 0
            if c.enhancement == "Steel Card" then v = v + 40 end
            if c.enhancement == "Gold Card" then v = v + 32 end
            if c.enhancement == "Glass Card" then v = v + 28 end
            if c.seal == "Blue" then v = v + 42 end
            if c.seal == "Red" then v = v + 32 end
            if c.edition == "Polychrome" then v = v + 34 end
            return v
        end
        local va, vb = kv(a), kv(b)
        if va ~= vb then return va < vb end
        return (a.index or 0) < (b.index or 0)
    end)
    local idx = {}
    for i = 1, math.min(5, #cands) do idx[#idx + 1] = cands[i].index end
    return (#idx > 0) and idx or nil
end

local function mc_rollout_loop(cur_hand, deck, deck_pos, target_size, rem_need, hands_left, discards_left, hl_copy, must_play_5, jlist, base_sctx, forbidden_hands, serpent_active, mods, total_scored, rng, burnt_left)
    local steps = 0
    while rem_need > 0 and hands_left > 0 and steps < 20 do
        steps = steps + 1
        local sctx = {}
        for k, v in pairs(base_sctx) do sctx[k] = v end
        sctx.hands_left = hands_left
        sctx.discards_left = discards_left
        sctx.deck_total = math.max(0, #deck - deck_pos + 1)
        sctx.mc_rng = rng

        local bp, bp_pos = mc_best_play(cur_hand, hl_copy, must_play_5, jlist, sctx, forbidden_hands, mods)
        if bp and bp.score >= rem_need then
            return true, total_scored + bp.score
        end

        if hands_left >= 1 and discards_left > 0 and (not bp or bp.score * hands_left < rem_need) and deck_pos <= #deck then
            local dpos = nil
            if hands_left == 1 then
                local fidx = mc_find_flush_core_discards(cur_hand, mods)
                if fidx and #fidx > 0 then
                    dpos = mc_index_list_to_pos_set(cur_hand, fidx)
                end
            end
            if not dpos then dpos = mc_pick_discards(cur_hand, 5, mods) end
            if burnt_left then
                local dcards = {}
                for i, c in ipairs(cur_hand) do if dpos[i] then dcards[#dcards + 1] = c end end
                mc_apply_burnt_upgrade(dcards, hl_copy, mods)
                burnt_left = false
            end
            cur_hand, deck_pos = mc_remove_and_refill(cur_hand, dpos, deck, deck_pos, target_size, serpent_active)
            discards_left = discards_left - 1
        elseif not bp then
            if discards_left > 0 and deck_pos <= #deck then
                local dpos = mc_pick_discards(cur_hand, 5, mods)
                if burnt_left then
                    local dcards = {}
                    for i, c in ipairs(cur_hand) do if dpos[i] then dcards[#dcards + 1] = c end end
                    mc_apply_burnt_upgrade(dcards, hl_copy, mods)
                    burnt_left = false
                end
                cur_hand, deck_pos = mc_remove_and_refill(cur_hand, dpos, deck, deck_pos, target_size, serpent_active)
                discards_left = discards_left - 1
            else
                local dpos = mc_pick_discards(cur_hand, 5, mods)
                cur_hand, deck_pos = mc_remove_and_refill(cur_hand, dpos, deck, deck_pos, target_size, serpent_active)
                hands_left = hands_left - 1
            end
        else
            total_scored = total_scored + bp.score
            rem_need = rem_need - bp.score
            if hl_copy[bp.hand] then
                hl_copy[bp.hand].played_this_round = (hl_copy[bp.hand].played_this_round or 0) + 1
            end
            hands_left = hands_left - 1
            cur_hand, deck_pos = mc_remove_and_refill(cur_hand, bp_pos, deck, deck_pos, target_size, serpent_active)
        end
    end
    return (rem_need <= 0), total_scored
end

local function compute_mc_lookahead(hand, deck_cards, best_plays, draw_advice, remaining_need, hands_left, discards_left, hand_levels, must_play_5, jlist, base_sctx, forbidden_hands, boss_key, blind_disabled, mods, burnt_ready)
    if not hand or #hand == 0 or not deck_cards or #deck_cards == 0 then return nil end
    local need = tonumber(remaining_need) or 0
    local hands = tonumber(hands_left) or 0
    local discards = tonumber(discards_left) or 0
    if need <= 0 or hands <= 0 then return nil end
    if best_plays and best_plays[1] and (tonumber(best_plays[1].score) or 0) >= need then return nil end
    if hands == 1 and discards == 0 then return nil end

    local serpent_active = (not blind_disabled and boss_key == "bl_serpent")
    local target_size = #hand

    -- Collect unique candidate first-turn actions.
    local candidates = {}
    local seen_sig = {}
    local function add_cand(action, label, indices, precomputed_bp)
        if not indices or #indices == 0 then return end
        local sorted = {}
        for _, ix in ipairs(indices) do sorted[#sorted + 1] = ix end
        table.sort(sorted)
        local sig = action .. ":" .. table.concat(sorted, ",")
        if seen_sig[sig] then return end
        seen_sig[sig] = true
        candidates[#candidates + 1] = {
            action = action,
            label = label,
            indices = indices,
            precomputed_bp = precomputed_bp,
            ox_risk = (precomputed_bp and precomputed_bp.ox_risk) and true or false,
            wins = 0,
            total = 0,
            trials = 0,
        }
    end

    if best_plays and best_plays[1] then
        add_cand("play", "立即出最佳牌", best_plays[1].indices, best_plays[1])
    end
    if draw_advice and draw_advice.action_mode == "discard" and discards > 0 and draw_advice.discard_indices and #draw_advice.discard_indices > 0 then
        add_cand("discard", "弃牌追" .. (draw_advice.type or "听牌"), draw_advice.discard_indices)
    end
    if discards > 0 and #deck_cards > 0 then
        local max_mc_drop = math.min(5, #deck_cards)
        local _, trash_idx = mc_pick_discards(hand, max_mc_drop, mods)
        add_cand("discard", "弃杂牌换牌", trash_idx)
        local flush_idx = mc_find_flush_core_discards(hand, mods)
        if flush_idx and #flush_idx <= #deck_cards then add_cand("discard", "留同花核心弃牌", flush_idx) end
        local rank_idx = mc_find_rank_core_discards(hand)
        if rank_idx and #rank_idx <= #deck_cards then add_cand("discard", "留对子/三条弃牌", rank_idx) end
    elseif hands > 1 and #deck_cards > 0 then
        if draw_advice and draw_advice.action_mode == "hand_as_discard" and draw_advice.discard_indices and #draw_advice.discard_indices > 0 and #draw_advice.discard_indices <= #deck_cards then
            add_cand("hand_as_discard", "打废牌追" .. (draw_advice.type or "听牌"), draw_advice.discard_indices)
        end
        local _, trash_idx = mc_pick_discards(hand, math.min(5, #deck_cards), mods)
        add_cand("hand_as_discard", "打废牌过牌", trash_idx)
    end
    if #candidates < 2 then return nil end

    -- Deterministic seed from current visible/state integers (never touches game RNG).
    local seed = need * 31 + hands * 97 + discards * 53 + #deck_cards * 17 + #hand * 7
    for i, c in ipairs(hand) do
        seed = (seed + (tonumber(c.id) or 0) * (i + 3) + (c.index or 0) * 11) % 2147483647
    end
    local rng = mc_rng_new(seed)
    local roll_rng = mc_rng_new(seed + 7919)

    local t0 = (os and os.clock) and os.clock() or 0
    local MAX_TRIALS = 20
    local MIN_TRIALS = 6
    local TIME_BUDGET = 0.012
    local trials_done = 0

    for t = 1, MAX_TRIALS do
        local deck = mc_shuffle(deck_cards, rng)
        for _, cand in ipairs(candidates) do
            local hl_copy = mc_copy_hand_levels(hand_levels)
            local pos_set = mc_index_list_to_pos_set(hand, cand.indices)
            local rem_need = need
            local h_left = hands
            local d_left = discards
            local scored = 0
            local burnt_left = burnt_ready and true or false

            if cand.action == "play" and cand.precomputed_bp then
                local bp = cand.precomputed_bp
                -- Re-score stochastically only when Bloodstone/Lucky EV applies so
                -- stochastic builds get realistic win probabilities in rollouts.
                if bp.ev_note and bp.ev_note ~= "" then
                    local sctx_p = {}
                    for k, v in pairs(base_sctx) do sctx_p[k] = v end
                    sctx_p.mc_rng = roll_rng
                    local cs = {}
                    for i, hc in ipairs(hand) do
                        if pos_set[i] then cs[#cs + 1] = hc end
                    end
                    local r = score_combo(cs, hand, hl_copy, jlist, sctx_p)
                    scored = tonumber(r.score) or tonumber(bp.score) or 0
                else
                    scored = tonumber(bp.score) or 0
                end
                rem_need = rem_need - scored
                if hl_copy[bp.hand] then
                    hl_copy[bp.hand].played_this_round = (hl_copy[bp.hand].played_this_round or 0) + 1
                end
                h_left = h_left - 1
            elseif cand.action == "discard" then
                if burnt_left then
                    local dcards = {}
                    for i, c in ipairs(hand) do if pos_set[i] then dcards[#dcards + 1] = c end end
                    mc_apply_burnt_upgrade(dcards, hl_copy, mods)
                    burnt_left = false
                end
                d_left = d_left - 1
            else
                h_left = h_left - 1
            end

            local next_hand, deck_pos = mc_remove_and_refill(hand, pos_set, deck, 1, target_size, serpent_active)
            local won, tot = mc_rollout_loop(next_hand, deck, deck_pos, target_size, rem_need, h_left, d_left, hl_copy, must_play_5, jlist, base_sctx, forbidden_hands, serpent_active, mods, scored, roll_rng, burnt_left)
            if won then cand.wins = cand.wins + 1 end
            cand.total = cand.total + tot
            cand.trials = cand.trials + 1
        end
        trials_done = t
        if t >= MIN_TRIALS and os and os.clock and (os.clock() - t0) >= TIME_BUDGET then
            break
        end
    end

    local elapsed_ms = math.floor((((os and os.clock) and (os.clock() - t0) or 0) * 1000) + 0.5)
    local options = {}
    local play_opt = nil
    local function idx_to_labels(ix_list)
        local lbls = {}
        local by_idx = {}
        for _, hc in ipairs(hand) do by_idx[hc.index] = hc.label end
        for _, ix in ipairs(ix_list or {}) do
            if by_idx[ix] then lbls[#lbls + 1] = by_idx[ix] end
        end
        return lbls
    end
    for _, cand in ipairs(candidates) do
        local wp = cand.trials > 0 and (cand.wins / cand.trials) or 0
        local avg = cand.trials > 0 and math.floor((cand.total / cand.trials) + 0.5) or 0
        local opt = {
            action = cand.action,
            label = cand.label,
            indices = cand.indices,
            labels = idx_to_labels(cand.indices),
            win_prob = wp,
            avg_total = avg,
            trials = cand.trials,
            ox_risk = cand.ox_risk or false,
        }
        options[#options + 1] = opt
        if cand.action == "play" and not play_opt then play_opt = opt end
    end
    local on_pace = (best_plays and best_plays[1] and (tonumber(best_plays[1].score) or 0) * hands >= need) or false
    local function action_rank(opt)
        if opt.action == "play" and not opt.ox_risk then return 3 end
        if opt.action == "discard" then return 2 end
        if opt.action == "hand_as_discard" then return 1 end
        return 0
    end
    table.sort(options, function(a, b)
        if math.abs(a.win_prob - b.win_prob) > 1e-9 then return a.win_prob > b.win_prob end
        -- When both options are winning (>=50% clear rate), preserve discards
        -- instead of chasing overkill average score.
        if a.win_prob >= 0.50 and action_rank(a) ~= action_rank(b) then
            return action_rank(a) > action_rank(b)
        end
        return a.avg_total > b.avg_total
    end)

    local best = options[1]
    local alt_discard = nil
    for _, opt in ipairs(options) do
        if opt.action ~= "play" then alt_discard = opt; break end
    end
    local play_wp = play_opt and play_opt.win_prob or 0
    local play_avg = play_opt and play_opt.avg_total or 0
    local kept_play_for_safety = false
    if on_pace and play_opt and not play_opt.ox_risk and best.action ~= "play"
       and (play_opt.win_prob >= 0.90 or (best.win_prob - play_opt.win_prob) < 0.20) then
        alt_discard = best
        best = play_opt
        kept_play_for_safety = true
    end
    local ox_tag = (play_opt and play_opt.ox_risk) and "（⚠️立即出牌会触发公牛清零）" or ""
    local best_card_str = (#(best.labels or {}) > 0) and ("（" .. table.concat(best.labels, " ") .. "）") or ""
    local summary
    if kept_play_for_safety and alt_discard then
        summary = string.format("蒙特卡洛(%d局)：%s%s 过关率 %.0f%%（稳步可过，省弃牌；若%s %.0f%%）%s",
            trials_done, best.label, best_card_str, best.win_prob * 100, alt_discard.label, alt_discard.win_prob * 100, ox_tag)
    elseif best.action == "play" then
        local alt = options[2]
        if alt then
            summary = string.format("蒙特卡洛(%d局)：%s%s 过关率 %.0f%% vs %s %.0f%%（均分 %d vs %d）%s",
                trials_done, best.label, best_card_str, best.win_prob * 100, alt.label, alt.win_prob * 100, best.avg_total, alt.avg_total, ox_tag)
        else
            summary = string.format("蒙特卡洛(%d局)：%s%s 过关率 %.0f%%（均分 %d）%s",
                trials_done, best.label, best_card_str, best.win_prob * 100, best.avg_total, ox_tag)
        end
    else
        summary = string.format("蒙特卡洛(%d局)：%s%s 过关率 %.0f%% vs 立即出牌 %.0f%%（均分 %d vs %d）%s",
            trials_done, best.label, best_card_str, best.win_prob * 100, play_wp * 100, best.avg_total, play_avg, ox_tag)
    end

    return {
        enabled = true,
        iterations = trials_done,
        elapsed_ms = elapsed_ms,
        best_action = best.action,
        best_label = best.label,
        best_win_prob = best.win_prob,
        best_avg_total = best.avg_total,
        best_indices = best.indices,
        best_labels = best.labels,
        play_win_prob = play_wp,
        play_ox_risk = (play_opt and play_opt.ox_risk) or false,
        options = options,
        overrides_heuristic = false,
        summary = summary,
    }
end

-- MARK: - Booster Pack Analysis

local PACK_STATES = {
    BUFFOON_PACK = true,
    TAROT_PACK = true,
    PLANET_PACK = true,
    SPECTRAL_PACK = true,
    STANDARD_PACK = true,
}
local PACK_ZH = {
    BUFFOON_PACK = "小丑包",
    TAROT_PACK = "秘术包",
    PLANET_PACK = "天体包",
    SPECTRAL_PACK = "幻灵包",
    STANDARD_PACK = "标准包",
}
local EDITION_ZH = {
    Foil = "闪箔", Holo = "全息", Polychrome = "多彩", Negative = "负极",
}

local PACK_ENH_SCORE = {
    ["Glass Card"] = 12, ["Steel Card"] = 9, ["Gold Card"] = 7, ["Lucky Card"] = 7,
    ["Mult Card"] = 7, ["Bonus Card"] = 5, ["Wild Card"] = 4, ["Stone Card"] = 2,
}

-- Only used to add a little pack-pick weight; not the local scoring engine.
local PACK_SCALING_KEYS = {
    j_green_joker = true, j_ride_the_bus = true, j_trousers = true, j_runner = true,
    j_square = true, j_flash = true, j_red_card = true, j_ceremonial = true,
    j_madness = true, j_hologram = true, j_constellation = true, j_obelisk = true,
    j_campfire = true, j_ramen = true, j_loyalty_card = true, j_wee = true,
    j_glass = true, j_lucky_cat = true, j_hit_the_road = true, j_swashbuckler = true,
    j_steel_joker = true, j_stone = true, j_caino = true, j_yorick = true,
    j_supernova = true, j_vampire = true, j_hiker = true, j_castle = true,
    j_erosion = true, j_fortune_teller = true, j_dna = true, j_burnt = true,
}
local PACK_ECON_KEYS = {
    j_egg = true, j_golden = true, j_rocket = true, j_to_the_moon = true,
    j_delayed_grat = true, j_cloud_9 = true, j_rough_gem = true,
    j_business = true, j_reserved_parking = true, j_satellite = true,
    j_credit_card = true, j_mail = true, j_faceless = true, j_trading = true,
    j_midas_mask = true, j_ticket = true, j_matador = true, j_vagabond = true,
    j_todo_list = true, j_gift = true, j_burglar = true,
}

local PACK_TAROT_SCORE = {
    c_judgement = 28, c_emperor = 26, c_hermit = 24, c_high_priestess = 22,
    c_temperance = 22, c_fool = 21, c_death = 20, c_wheel_of_fortune = 18,
    c_strength = 18, c_empress = 18, c_hanged_man = 17, c_devil = 17,
    c_chariot = 17, c_heirophant = 17, c_justice = 17, c_magician = 16,
    c_lovers = 16, c_star = 14, c_moon = 14, c_sun = 14, c_world = 14, c_tower = 12,
}
local PACK_TAROT_NOTE = {
    c_fool = "复制上一张塔罗/星球", c_magician = "幸运增强", c_high_priestess = "生成2张星球",
    c_empress = "倍率增强", c_emperor = "生成2张塔罗", c_heirophant = "筹码增强",
    c_lovers = "万能牌", c_chariot = "钢铁增强", c_justice = "玻璃增强",
    c_hermit = "金钱翻倍（最多+$20）", c_wheel_of_fortune = "随机版本",
    c_strength = "点数+1", c_hanged_man = "销毁至多2张牌", c_death = "复制一张牌",
    c_temperance = "按小丑总售价得钱", c_devil = "黄金增强", c_tower = "石头牌",
    c_star = "方块化", c_moon = "梅花化", c_sun = "红桃化", c_judgement = "生成一张小丑",
    c_world = "黑桃化",
}
local PACK_SPECTRAL_SCORE = {
    c_soul = 42, c_black_hole = 32, c_wraith = 28, c_ectoplasm = 24,
    c_cryptid = 22, c_hex = 20, c_ankh = 18, c_immolate = 18,
    c_deja_vu = 18, c_talisman = 17, c_aura = 17, c_familiar = 16,
    c_grim = 16, c_incantation = 16, c_medium = 14, c_trance = 14,
    c_sigil = 12, c_ouija = 8,
}
local PACK_SPECTRAL_NOTE = {
    c_familiar = "销毁1张，加入3张增强人头牌", c_grim = "销毁1张，加入2张增强A",
    c_incantation = "销毁1张，加入4张增强数字牌", c_talisman = "金蜡封",
    c_aura = "随机版本+增强", c_wraith = "生成稀有小丑，金钱归零",
    c_sigil = "手牌全变同一花色", c_ouija = "手牌全变同一点数，手牌上限-1",
    c_ectoplasm = "负极小丑，手牌上限-1", c_immolate = "销毁5张，+$20",
    c_ankh = "复制一张小丑并摧毁其余小丑", c_deja_vu = "红蜡封",
    c_hex = "多彩小丑并摧毁其余小丑", c_cryptid = "复制2张手牌",
    c_medium = "紫蜡封", c_trance = "蓝蜡封", c_soul = "生成传奇小丑",
    c_black_hole = "所有牌型等级+1",
}

local function edition_label_of(c)
    if not (c and c.edition) then return "" end
    if c.edition.polychrome then return "Polychrome" end
    if c.edition.holo then return "Holo" end
    if c.edition.foil then return "Foil" end
    if c.edition.negative then return "Negative" end
    return ""
end

local function extract_pack_card(c, idx)
    if not c then return nil end
    local set = (c.ability and c.ability.set) or ""
    local key = c.config and c.config.center and c.config.center.key or ""
    local pc = {
        index = idx,
        set = tostring(set),
        key = tostring(key),
        edition = edition_label_of(c),
        debuff = c.debuff and true or false,
        sell_cost = tonumber(c.sell_cost or 0) or 0,
    }
    local slot = "none"
    if set == "Joker" then slot = "joker"
    elseif set == "Tarot" or set == "Planet" or set == "Spectral" then slot = "consumable" end
    pc.slot = slot

    if c.base and c.base.suit and tostring(c.base.suit) ~= "" then
        local ex = extract_card(c, idx)
        pc.kind = "playing"
        pc.name = ex.label
        pc.label = ex.label
        pc.suit = ex.suit
        pc.rank = ex.rank
        pc.id = ex.id
        pc.nominal = ex.nominal
        pc.enhancement = ex.enhancement
        pc.seal = ex.seal
        if ex.edition and ex.edition ~= "" then pc.edition = ex.edition end
    else
        pc.name = get_card_name(c)
        pc.desc = get_loc_desc(c)
        local a = c.ability or {}
        if set == "Joker" then
            pc.kind = "joker"
            local extra = type(a.extra) == "table" and a.extra or {}
            local stats, is_xmult, is_add_mult = extract_joker_stats(c)
            pc.stats = stats
            pc.is_xmult = is_xmult
            pc.is_add_mult = is_add_mult
            pc.xmult = tonumber(a.x_mult) or tonumber(a.Xmult)
                or tonumber(extra.x_mult) or tonumber(extra.Xmult) or 1
            pc.mult = tonumber(a.mult) or tonumber(a.t_mult) or tonumber(extra.mult) or 0
            pc.chips = tonumber(a.t_chips) or tonumber(extra.chips) or tonumber(a.chips) or 0
            pc.rarity = tonumber(c.config and c.config.center and c.config.center.rarity or 0) or 0
        elseif set == "Planet" then
            pc.kind = "planet"
            pc.hand_type = ""
            if a.consumeable and a.consumeable.hand_type then
                pc.hand_type = tostring(a.consumeable.hand_type)
            elseif c.config and c.config.center and c.config.center.config
                and c.config.center.config.hand_type then
                pc.hand_type = tostring(c.config.center.config.hand_type)
            end
        elseif set == "Tarot" then
            pc.kind = "tarot"
        elseif set == "Spectral" then
            pc.kind = "spectral"
        else
            pc.kind = tostring(set):lower() ~= "" and tostring(set):lower() or "other"
        end
    end

    local display = pc.name or "?"
    if pc.edition ~= "" then
        display = (EDITION_ZH[pc.edition] or pc.edition) .. " " .. display
    end
    if pc.kind == "playing" and pc.enhancement and pc.enhancement ~= "" then
        display = display .. "（" .. pc.enhancement .. "）"
    end
    pc.display = display
    return pc
end

local HARD_CONDITION_JOKERS = {
    j_flower_pot = "需4花色同时计分，极易卡死",
    j_idol = "每回合锁1张随机牌，无删牌难触发",
    j_ancient = "每回合切花色，难稳定凑同花",
    j_seeing_double = "需梅花+异花色同时计分，偏苛刻",
    j_family = "需四条，前期难凑",
    j_order = "需顺子，无捷径/四指偏难",
    j_tribe = "需同花，遇克制或卡色易断",
    j_obelisk = "需避开主力牌型，操作容错低",
    j_seance = "需同花顺，极难触发",
    j_superposition = "需带A顺子，触发偏难",
    j_hit_the_road = "需弃掉J，稳定性低",
    j_baron = "需手里留K，前期无改造收益低",
}

local EASY_RELIABLE_JOKERS = {
    j_joker = true, j_gros_michel = true, j_abstract = true, j_half = true,
    j_mystic_summit = true, j_popcorn = true, j_swashbuckler = true, j_raised_fist = true,
    j_ride_the_bus = true, j_green_joker = true, j_supernova = true,
    j_trousers = true, j_flash = true, j_red_card = true, j_fortune_teller = true,
    j_smiley = true, j_scholar = true, j_fibonacci = true,
    j_blue_joker = true, j_bull = true, j_stuntman = true, j_ice_cream = true,
    j_banner = true, j_runner = true, j_square = true, j_scary_face = true,
    j_cavendish = true, j_card_sharp = true, j_duo = true, j_trio = true,
    j_blackboard = true, j_hologram = true, j_constellation = true, j_lucky_cat = true,
    j_ramen = true, j_stencil = true,
    j_campfire = true, j_blueprint = true, j_brainstorm = true,
    j_hanging_chad = true, j_photograph = true, j_burnt = true,
    j_rocket = true, j_golden = true, j_mail = true,
}

local function is_hard_condition_unmet(key, joker_keys, ante, deck_wilds, deck_total, main_h, req_played, ctx_extra)
    local reason = HARD_CONDITION_JOKERS[key]
    if not reason then return false, "" end
    joker_keys = joker_keys or {}
    local wilds = tonumber(deck_wilds or 0) or 0
    local hl = ctx_extra and ctx_extra.hand_levels or nil
    local suit_ratio = (ctx_extra and ctx_extra.suit_ratio) or 0
    local pivot_h = (ctx_extra and ctx_extra.pivot_target_hand) or ""
    if key == "j_flower_pot" then
        if joker_keys["j_splash"] or wilds >= 2 then return false, "" end
        return true, reason
    elseif key == "j_seeing_double" then
        if joker_keys["j_splash"] or joker_keys["j_smeared"] or wilds >= 2 then return false, "" end
        return true, reason
    elseif key == "j_order" then
        local lv = (hl and hl["Straight"] and tonumber(hl["Straight"].level)) or 1
        if joker_keys["j_shortcut"] or joker_keys["j_four_fingers"] or main_h == "Straight" or pivot_h == "Straight" or lv >= 2 or (req_played or 0) >= 3 then
            return false, ""
        end
        return true, reason
    elseif key == "j_tribe" then
        local lv = (hl and hl["Flush"] and tonumber(hl["Flush"].level)) or 1
        if joker_keys["j_smeared"] or joker_keys["j_four_fingers"] or main_h == "Flush" or pivot_h == "Flush" or lv >= 2 or suit_ratio >= 0.34 or (req_played or 0) >= 3 then
            return false, ""
        end
        return true, reason
    elseif key == "j_family" then
        local lv = (hl and hl["Four of a Kind"] and tonumber(hl["Four of a Kind"].level)) or 1
        if main_h == "Four of a Kind" or pivot_h == "Four of a Kind" or lv >= 2 or (req_played or 0) >= 2 then return false, "" end
        return true, reason
    elseif key == "j_idol" then
        if (ante or 1) >= 5 and (deck_total or 52) <= 30 then return false, "" end
        return true, reason
    elseif key == "j_baron" then
        if joker_keys["j_mime"] or (ante or 1) >= 4 then return false, "" end
        return true, reason
    elseif key == "j_ancient" then
        if joker_keys["j_smeared"] or wilds >= 3 then return false, "" end
        return true, reason
    end
    return true, reason
end

local function score_pack_joker(pc, ctx)
    local rarity = pc.rarity or 0
    local score = 16
    if rarity == 2 then score = 22
    elseif rarity == 3 then score = 30
    elseif rarity >= 4 then score = 38 end

    local notes = {}
    local function add(points, text)
        score = score + points
        if text and text ~= "" then notes[#notes + 1] = text end
    end

    if pc.edition == "Negative" then add(20, "负极不占槽位")
    elseif pc.edition == "Polychrome" then add(14, "多彩×1.5")
    elseif pc.edition == "Holo" then add(7, "全息+10倍率")
    elseif pc.edition == "Foil" then add(4, "闪箔+50筹码") end

    local key = pc.key or ""
    if (pc.xmult or 1) > 1 then add(10, string.format("×%g倍率", pc.xmult)) end
    if (pc.mult or 0) > 0 then add(5, string.format("+%g倍率", pc.mult)) end
    if (pc.chips or 0) > 0 then add(3, string.format("+%g筹码", pc.chips)) end
    if PACK_SCALING_KEYS[key] then add(5, "成长型") end
    if PACK_ECON_KEYS[key] then add(2, "经济型") end

    if key == "j_bull" then
        local chips = 2 * math.max(0, ctx.dollars or 0)
        add(math.min(12, chips), string.format("$%d→+%d筹码", ctx.dollars or 0, chips))
    elseif key == "j_baseball" then
        local uc = tonumber(ctx.uncommon_count or 0) or 0
        if uc == 0 then add(-22, "当前0张罕见小丑，纯白板别买")
        elseif uc == 1 then add(-6, "仅1张罕见小丑(×1.5)，偏贵")
        else add(10 + math.min(6, (uc - 2) * 3), string.format("配合%d张罕见小丑，爆炸×%.2g", uc, 1.5 ^ uc)) end
    elseif key == "j_drivers_license" then
        local ec = tonumber(ctx.enhanced_count or 0) or 0
        if ec < 8 then add(-16, string.format("仅%d/16张增强牌，前期白板", ec))
        elseif ec < 16 then add(-4, string.format("已有%d/16张增强牌，差一点激活×3", ec))
        else add(12, "已达16张增强牌，稳定×3！") end
    elseif key == "j_steel_joker" then
        local sc = tonumber(ctx.steel_count or 0) or 0
        if sc == 0 then add(-16, "牌组0张钢铁牌，白板")
        elseif sc <= 2 then add(-4, string.format("仅%d张钢铁牌(×%.1f)", sc, 1 + 0.2 * sc))
        else add(10, string.format("%d张钢铁牌，×%.1f强核心", sc, 1 + 0.2 * sc)) end
    elseif key == "j_egg" then
        add(-2, "只涨售价，短期无战力")
    elseif key == "j_blueprint" or key == "j_brainstorm" then
        add(10, "复制小丑(T0)")
    elseif key == "j_burnt" then
        add(12, "每回合免费升级牌型(T0)")
    elseif key == "j_card_sharp" or key == "j_blackboard" then
        add(6, "强力×倍率核心")
    elseif key == "j_cavendish" then
        if (ctx.ante or 1) >= 3 or ctx.has_add_mult_joker then
            add(6, "强力×倍率核心")
        else
            add(2, "后期×3核心（前期先补基础+倍率）")
        end
    elseif key == "j_hologram" or key == "j_constellation" then
        if (ctx.ante or 1) >= 3 or (ctx.combat_joker_count or 0) >= 1 then
            add(6, "顶级成长×倍率")
        else
            add(-2, "前期零基础分，需先有即战力")
        end
    elseif key == "j_baron" then
        add(4, "手持K×1.5配合")
    elseif key == "j_mime" then
        local jk = ctx.joker_keys or {}
        if jk["j_baron"] or jk["j_shoot_the_moon"] or jk["j_raised_fist"] then
            add(8, "配合手持小丑大幅放大收益")
        else
            add(-6, "当前无手持核心(男爵/射月/拳头)，暂缓")
        end
    elseif key == "j_dna" then
        add(4, "复制首张出牌")
    end

    -- Early-game survival weighting: when Ante <= 2 with zero live scoring
    -- power, prioritize immediate +mult / ×mult / +chips over +0 scalers.
    if (ctx.ante or 1) <= 2 and (ctx.combat_joker_count or 0) == 0 then
        local IMMEDIATE_SCORING_KEYS = {
            j_joker = true, j_gros_michel = true, j_cavendish = true, j_abstract = true,
            j_half = true, j_popcorn = true, j_mystic_summit = true, j_raised_fist = true,
            j_shoot_the_moon = true, j_banner = true, j_blue_joker = true, j_stuntman = true,
            j_ice_cream = true, j_smiley = true, j_scary_face = true, j_scholar = true,
            j_even_steven = true, j_odd_todd = true, j_fibonacci = true, j_walkie_talkie = true,
            j_arrowhead = true, j_onyx_agate = true, j_greedy_joker = true, j_lusty_joker = true,
            j_wrathful_joker = true, j_gluttenous_joker = true, j_jolly = true, j_sly = true,
            j_wily = true, j_clever = true, j_devious = true, j_crafty = true,
            j_duo = true, j_trio = true, j_family = true, j_order = true, j_tribe = true,
            j_photograph = true, j_triboulet = true, j_blackboard = true, j_seeing_double = true,
            j_stencil = true, j_acrobat = true, j_card_sharp = true,
        }
        local has_now = IMMEDIATE_SCORING_KEYS[key]
            or ((pc.xmult or 1) > 1)
            or ((pc.mult or 0) > 0)
            or ((pc.chips or 0) > 0)
            or (pc.edition == "Polychrome" or pc.edition == "Holo" or pc.edition == "Foil")
        if has_now then
            add(12, "急缺即时战力")
        elseif key == "j_red_card" or key == "j_egg" or key == "j_golden"
            or key == "j_obelisk" or key == "j_constellation" or key == "j_vampire"
            or key == "j_hologram" or key == "j_baseball" or key == "j_trading"
            or key == "j_castle" or key == "j_fortune_teller" or key == "j_mail"
            or key == "j_steel_joker" or key == "j_drivers_license" or key == "j_flash"
            or key == "j_dna" or key == "j_blueprint" or key == "j_brainstorm" then
            add(-12, "前期零即时战力")
        end
    end

    local req = HAND_TYPE_JOKER_REQ[key]
    local req_played = (req and ctx.hand_levels and ctx.hand_levels[req] and tonumber(ctx.hand_levels[req].played)) or 0
    local hard_unmet, hard_reason = is_hard_condition_unmet(
        key, ctx.joker_keys, ctx.ante, ctx.deck_wilds, ctx.deck_total, ctx.most_played_hand, req_played,
        { hand_levels = ctx.hand_levels, suit_ratio = ctx.suit_ratio, pivot_target_hand = ctx.pivot_target_hand }
    )
    if hard_unmet then
        add(-10, "难凑(" .. hard_reason .. ")")
    elseif EASY_RELIABLE_JOKERS[key] then
        add(8, "稳定百搭")
    end

    -- Ante 3+ scaling priority: reliable ×Mult, +Mult, and +Chips win mid/late game,
    -- while weak flat commons (+3/+4 mult) fall off and should make room for engines.
    local LOW_FLAT_COMMONS = {
        j_joker = true, j_jolly = true, j_zany = true, j_mad = true, j_crazy = true,
        j_droll = true, j_sly = true, j_wily = true, j_clever = true, j_devious = true,
        j_crafty = true, j_greedy_joker = true, j_lusty_joker = true,
        j_wrathful_joker = true, j_gluttenous_joker = true, j_even_steven = true,
        j_odd_todd = true, j_walkie_talkie = true,
    }
    local cond_xm_dead = (key == "j_baseball" and (tonumber(ctx.uncommon_count or 0) or 0) < 2)
        or (key == "j_drivers_license" and (tonumber(ctx.enhanced_count or 0) or 0) < 16)
        or (key == "j_steel_joker" and (tonumber(ctx.steel_count or 0) or 0) < 2)
    if (ctx.ante or 1) >= 3 then
        local is_xm = ((pc.xmult or 1) > 1) or XMULT_JOKER_KEYS[key] or (pc.edition == "Polychrome")
        local is_ch = ((pc.chips or 0) > 0) or CHIPS_JOKER_KEYS[key] or (pc.edition == "Foil")
        if is_xm and not hard_unmet and not cond_xm_dead then
            local xc = tonumber(ctx.xmult_count or 0) or 0
            if xc == 0 then
                add((ctx.ante or 1) >= 4 and 24 or 16, "缺×倍率核心，最高优先级必买")
            elseif xc == 1 then
                add((ctx.ante or 1) >= 5 and 18 or 10, "补第2个×倍率乘区")
            elseif xc == 2 then
                add(10, "补第3个×倍率乘区")
            else
                add(4, "叠加×倍率")
            end
        end
        if not ctx.has_chips_joker and is_ch then
            add(6, "急缺+筹码")
        end
        if (ctx.ante or 1) >= 4 and (ctx.has_add_mult_joker or (tonumber(ctx.joker_count or 0) or 0) >= 3) and LOW_FLAT_COMMONS[key] and not (pc.edition == "Polychrome" or pc.edition == "Negative") then
            add(-12, "中后期扁平低值过渡牌")
        end
        local SLOW_FLAT_SCALERS = {
            j_green_joker = true, j_ride_the_bus = true, j_square = true,
            j_runner = true, j_trousers = true, j_red_card = true,
            j_flash = true, j_castle = true, j_wee = true,
        }
        if (ctx.ante or 1) >= 5 and SLOW_FLAT_SCALERS[key] and (pc.edition ~= "Polychrome" and pc.edition ~= "Negative") then
            add(-14, "底注5+慢热起步太晚")
        end
    end
    if req and ctx.pivot_target_hand and ctx.pivot_target_hand ~= "" then
        local pmap = HAND_CONTAINS_SYNERGY[req]
        if pmap and pmap[ctx.pivot_target_hand] and ctx.pivot_target_hand ~= ctx.most_played_hand then
            add(5, "契合转型目标「" .. (HAND_ZH[ctx.pivot_target_hand] or ctx.pivot_target_hand) .. "」")
        end
    end
    if not ctx.has_add_mult_joker then
        local is_am = ((pc.mult or 0) > 0) or (pc.edition == "Holo")
            or key == "j_joker" or key == "j_gros_michel" or key == "j_abstract"
            or key == "j_half" or key == "j_mystic_summit" or key == "j_popcorn"
            or key == "j_swashbuckler" or key == "j_raised_fist" or key == "j_smiley"
            or key == "j_ride_the_bus" or key == "j_green_joker" or key == "j_supernova"
            or key == "j_trousers" or key == "j_flash" or key == "j_fortune_teller"
        if is_am and not hard_unmet then
            add(8, "急缺+倍率")
        end
    end

    -- Generic Joker synergy / anti-synergy bonus with the current lineup & main hand.
    local syn_bonus, syn_note = compute_joker_synergy(key, ctx.joker_keys, ctx.most_played_hand)
    if syn_bonus ~= 0 then add(syn_bonus, syn_note) end

    -- On Plasma Deck, early +Chips scales way faster than +Mult.
    if ctx.is_plasma and (CHIPS_JOKER_KEYS[key] or (pc.chips or 0) > 0 or pc.edition == "Foil") then
        add(8, "等离子牌组优先+筹码")
    end

    if ctx.joker_keys and ctx.joker_keys[key] then
        add(-2, "已有同款")
    end

    local reason = #notes > 0 and table.concat(notes, " · ") or "按当前构筑补充"
    return score, reason, hard_unmet
end

local function score_pack_planet(pc, ctx)
    local ht = pc.hand_type or ""
    local h = (ctx.hand_levels and ctx.hand_levels[ht]) or { level = 1, played = 0 }
    local played = tonumber(h.played or 0) or 0
    local level = tonumber(h.level or 1) or 1
    local score = 10 + played * 4 + level * 2
    local zh = HAND_ZH[ht] or ht
    return score, string.format("%s：已出 %d 次 / 等级 %d", zh, played, level)
end

local function score_pack_tarot(pc, ctx)
    local key = pc.key or ""
    local score = PACK_TAROT_SCORE[key] or 15
    local notes = {}
    if key == "c_hermit" and (ctx.dollars or 0) <= 0 then
        score = 2
        notes[#notes + 1] = "当前无资金，收益 $0"
    end
    if key == "c_fool" then
        if not ctx.last_tarot_planet or ctx.last_tarot_planet == "" then
            score = 2
            notes[#notes + 1] = "本局尚未使用塔罗/星球，无法复制"
        elseif (ctx.free_consumable_slots or 0) <= 0 then
            score = 2
            notes[#notes + 1] = "消耗品槽已满，需先用/卖腾格"
        end
    end
    if key == "c_emperor" or key == "c_high_priestess" then
        local fc = tonumber(ctx.free_consumable_slots)
        if fc ~= nil then
            if fc <= 0 then
                score = 2
                notes[#notes + 1] = "消耗品槽已满，需先用/卖腾格，否则无法生成"
            elseif fc == 1 then
                score = score - 5
                notes[#notes + 1] = "只剩1个消耗品格，最多生成1张"
            end
        end
    end
    if key == "c_wheel_of_fortune" and (ctx.editionless_jokers or 0) <= 0 then
        score = 1
        notes[#notes + 1] = "没有可贴版本的无版本小丑"
    end
    if key == "c_judgement" and ctx.joker_count >= ctx.joker_limit then
        score = 2
        notes[#notes + 1] = "小丑槽位已满，需先卖1张腾格"
    end
    if key == "c_temperance" then
        local sv = math.min(50, tonumber(ctx.total_joker_sell or 0) or 0)
        if sv == 0 then
            score = score - 12
            notes[#notes + 1] = "当前小丑售价 $0"
        elseif sv < 8 then
            score = score - 6
            notes[#notes + 1] = string.format("预计得 $%d", sv)
        else
            score = score + math.min(8, math.floor((sv - 8) / 4))
            notes[#notes + 1] = string.format("预计得 $%d", sv)
        end
    end
    local note = PACK_TAROT_NOTE[key] or "塔罗牌"
    if #notes > 0 then note = note .. " · " .. table.concat(notes, " · ") end
    return score, note
end

local function score_pack_spectral(pc, ctx)
    local key = pc.key or ""
    local score = PACK_SPECTRAL_SCORE[key] or 15
    local notes = {}
    local note = PACK_SPECTRAL_NOTE[key] or "幻灵牌"
    if (key == "c_wraith" or key == "c_soul") and (ctx.joker_count or 0) >= (ctx.joker_limit or 5) then
        score = score - 18
        notes[#notes + 1] = "需要空余小丑格"
    end
    if (key == "c_ankh" or key == "c_hex") then
        local destructible = tonumber(ctx.destructible_jokers or 0) or 0
        local eternals = tonumber(ctx.eternal_jokers or 0) or 0
        if (ctx.joker_count or 0) == 0 then
            score = 1
            notes[#notes + 1] = "当前没有小丑"
        elseif destructible <= 1 and eternals > 0 then
            notes[#notes + 1] = "永恒小丑不会被摧毁"
        elseif destructible > 1 then
            score = score - 10
            notes[#notes + 1] = "会摧毁其余非永恒小丑"
        end
    end
    if key == "c_wraith" and (ctx.dollars or 0) >= 15 then
        score = score - 8
        notes[#notes + 1] = "金钱会归零"
    end
    if #notes > 0 then note = note .. " · " .. table.concat(notes, " · ") end
    return score, note
end

local function score_pack_playing(pc, ctx)
    local score = 10
    local notes = {}
    local function add(points, text)
        score = score + points
        if text and text ~= "" then notes[#notes + 1] = text end
    end
    if pc.edition == "Polychrome" then add(16, "多彩")
    elseif pc.edition == "Holo" then add(8, "全息")
    elseif pc.edition == "Foil" then add(6, "闪箔") end

    local enh = pc.enhancement or ""
    local enhScore = PACK_ENH_SCORE[enh]
    if enhScore then add(enhScore, enh) end

    local seal = pc.seal or ""
    if seal:find("Blue") then add(7, "蓝蜡封")
    elseif seal:find("Red") then add(6, "红蜡封")
    elseif seal:find("Purple") then add(5, "紫蜡封")
    elseif seal:find("Gold") then add(5, "金蜡封") end

    if (pc.id or 0) >= 11 then add(2, "人头牌") end
    if (pc.id or 0) == 14 then add(1, "A") end
    local reason = #notes > 0 and table.concat(notes, " · ") or "普通牌"
    return score, reason
end

local function compute_pack_advice(cards, choices, ctx)
    if not cards or #cards == 0 then return nil end
    local ranked = {}
    for _, pc in ipairs(cards) do
        local score, reason
        if pc.kind == "joker" then
            score, reason = score_pack_joker(pc, ctx)
        elseif pc.kind == "planet" then
            score, reason = score_pack_planet(pc, ctx)
        elseif pc.kind == "tarot" then
            score, reason = score_pack_tarot(pc, ctx)
        elseif pc.kind == "spectral" then
            score, reason = score_pack_spectral(pc, ctx)
        elseif pc.kind == "playing" then
            score, reason = score_pack_playing(pc, ctx)
        else
            score, reason = 10, "按效果判断"
        end
        if pc.slot == "joker" and pc.slot_ok == false then
            score = score - 6
            reason = tostring(reason or "") .. "；小丑格已满，拿它前需先卖一张小丑"
        elseif pc.slot == "consumable" and pc.slot_ok == false then
            score = score - 3
            reason = tostring(reason or "") .. "；消耗品格已满，拿它前需先腾格"
        end
        ranked[#ranked + 1] = {
            index = pc.index,
            display = pc.display or pc.name or "?",
            name = pc.name or "?",
            score = score,
            reason = reason,
            slot = pc.slot or "none",
            slot_ok = (pc.slot_ok ~= false),
            edition = pc.edition or "",
        }
    end
    table.sort(ranked, function(a, b)
        if a.score ~= b.score then return a.score > b.score end
        return a.index < b.index
    end)

    local n = math.max(1, math.min(tonumber(choices) or 1, #ranked))
    local picks = {}
    local names = {}
    for i = 1, n do
        picks[#picks + 1] = ranked[i]
        names[#names + 1] = ranked[i].display
    end
    return {
        action = "pick",
        count = n,
        picks = picks,
        ranked = ranked,
        reason = ranked[1].reason,
        summary = table.concat(names, "、"),
        note = "本地启发式排序；拿不准按问 AI 快捷键复核",
    }
end

-- MARK: - State Snapshot

local STATE_MAP = {}
local function init_state_map()
    if not G or not G.STATES then return end
    for k, v in pairs(G.STATES) do
        STATE_MAP[v] = k
    end
end

local function collect_game_context(game)
    local cr = game.current_round or {}
    local deck_name = ""
    local deck_key = ""
    if game.selected_back then
        deck_name = tostring(game.selected_back.name or "")
        deck_key = tostring((game.selected_back.effect and game.selected_back.effect.center and game.selected_back.effect.center.key) or game.selected_back.key or "")
    end
    local is_plasma = (deck_key == "b_plasma" or deck_name == "Plasma Deck")
    local used_vouchers = {}
    if type(game.used_vouchers) == "table" then
        for vk, owned in pairs(game.used_vouchers) do
            if owned then used_vouchers[#used_vouchers + 1] = tostring(vk) end
        end
        table.sort(used_vouchers)
    end
    local has_observatory = (type(game.used_vouchers) == "table" and game.used_vouchers["v_observatory"]) and true or false
    local consumable_planets = {}
    if has_observatory and G and G.consumeables and type(G.consumeables.cards) == "table" then
        for _, c in ipairs(G.consumeables.cards) do
            if c and not c.debuff and c.ability and c.ability.set == "Planet" then
                local ht = c.ability.consumeable and c.ability.consumeable.hand_type
                if ht and ht ~= "" then
                    local hts = tostring(ht)
                    consumable_planets[hts] = (consumable_planets[hts] or 0) + 1
                end
            end
        end
    end
    local owned_tags = {}
    if type(game.tags) == "table" then
        for _, t in ipairs(game.tags) do
            local tk = t and t.key
            if tk then owned_tags[#owned_tags + 1] = translate_tag(tk) end
        end
    end
    local round_targets = {
        ancient_suit = (cr.ancient_card and cr.ancient_card.suit and tostring(cr.ancient_card.suit)) or "",
        idol_rank = (cr.idol_card and cr.idol_card.rank and tostring(cr.idol_card.rank)) or "",
        idol_suit = (cr.idol_card and cr.idol_card.suit and tostring(cr.idol_card.suit)) or "",
        mail_rank = (cr.mail_card and cr.mail_card.rank and tostring(cr.mail_card.rank)) or "",
        castle_suit = (cr.castle_card and cr.castle_card.suit and tostring(cr.castle_card.suit)) or "",
        to_do_hand = (cr.to_do_hand and tostring(cr.to_do_hand)) or "",
    }
    return {
        deck_name = deck_name,
        deck_key = deck_key,
        is_plasma = is_plasma,
        stake = tonumber(game.stake or 1) or 1,
        win_ante = tonumber(game.win_ante or 8) or 8,
        used_vouchers = used_vouchers,
        has_observatory = has_observatory,
        consumable_planets = consumable_planets,
        owned_tags = owned_tags,
        round_targets = round_targets,
        starting_deck_size = tonumber(game.starting_deck_size or 52) or 52,
        playing_cards_count = (G.playing_cards and #G.playing_cards) or 52,
        tarots_used = (game.consumeable_usage_total and tonumber(game.consumeable_usage_total.tarot)) or 0,
    }
end

local SCORING_ALWAYS_LIVE = {
    j_joker = true, j_gros_michel = true, j_cavendish = true, j_abstract = true,
    j_half = true, j_mystic_summit = true, j_raised_fist = true, j_shoot_the_moon = true,
    j_banner = true, j_blue_joker = true, j_stuntman = true, j_smiley = true,
    j_scary_face = true, j_scholar = true, j_even_steven = true, j_odd_todd = true,
    j_fibonacci = true, j_walkie_talkie = true, j_arrowhead = true, j_onyx_agate = true,
    j_greedy_joker = true, j_lusty_joker = true, j_wrathful_joker = true, j_gluttenous_joker = true,
    j_jolly = true, j_zany = true, j_mad = true, j_crazy = true, j_droll = true,
    j_sly = true, j_wily = true, j_clever = true, j_devious = true, j_crafty = true,
    j_duo = true, j_trio = true, j_family = true, j_order = true, j_tribe = true,
    j_photograph = true, j_triboulet = true, j_blackboard = true, j_seeing_double = true,
    j_flower_pot = true, j_stencil = true, j_acrobat = true, j_card_sharp = true,
    j_bloodstone = true, j_ancient = true, j_idol = true, j_baseball = true, j_baron = true,
}

local FLAT_POWER_KEYS = {
    j_joker = true, j_gros_michel = true, j_abstract = true, j_half = true,
    j_mystic_summit = true, j_raised_fist = true, j_shoot_the_moon = true,
    j_banner = true, j_blue_joker = true, j_stuntman = true, j_ice_cream = true,
    j_popcorn = true, j_smiley = true, j_scary_face = true, j_scholar = true,
    j_even_steven = true, j_odd_todd = true, j_fibonacci = true, j_walkie_talkie = true,
    j_arrowhead = true, j_onyx_agate = true, j_swashbuckler = true, j_stone = true,
    j_greedy_joker = true, j_lusty_joker = true, j_wrathful_joker = true, j_gluttenous_joker = true,
    j_jolly = true, j_zany = true, j_mad = true, j_crazy = true, j_droll = true,
    j_sly = true, j_wily = true, j_clever = true, j_devious = true, j_crafty = true,
}

local HARD_EARLY_BOSSES = {
    bl_manacle = true, bl_wall = true, bl_flint = true, bl_psychic = true, bl_water = true, bl_needle = true,
}

local function collect_jokers_info(state_name, dollars, discards_used, discards_left, rt_ctx)
    local jokers = {}
    local joker_keys = {}
    local joker_limit = (G.jokers and G.jokers.config and G.jokers.config.card_limit) or 5
    local meta = {
        joker_limit = joker_limit,
        joker_keys = joker_keys,
        editionless = 0,
        eternal = 0,
        destructible = 0,
        total_sell = 0,
        combat_joker_count = 0,
        has_xmult = false,
        xmult_count = 0,
        uncommon_count = 0,
        has_flat_power = false,
        has_add_mult = false,
        has_chips = false,
        has_econ = false,
        burnt_ready = false,
        hard_jokers = {},
    }
    if G.jokers and G.jokers.cards then
        for _, c in ipairs(G.jokers.cards) do
            local jk0 = joker_key(c)
            if jk0 ~= "" then joker_keys[jk0] = true end
            local rar0 = tonumber(c.config and c.config.center and c.config.center.rarity) or 1
            if rar0 == 2 then meta.uncommon_count = (meta.uncommon_count or 0) + 1 end
        end
    end
    local ante_cur = (rt_ctx and rt_ctx.ante) or (G.GAME and G.GAME.round_resets and G.GAME.round_resets.ante) or 1
    local deck_wilds = (rt_ctx and rt_ctx.deck_wilds) or 0
    local deck_total = (rt_ctx and rt_ctx.deck_total) or (G.deck and G.deck.cards and #G.deck.cards) or 52
    local ADD_MULT_ALWAYS_KEYS = {
        j_joker = true, j_gros_michel = true, j_abstract = true, j_half = true,
        j_mystic_summit = true, j_raised_fist = true, j_shoot_the_moon = true,
        j_popcorn = true, j_smiley = true, j_scholar = true, j_even_steven = true,
        j_odd_todd = true, j_fibonacci = true, j_walkie_talkie = true, j_onyx_agate = true,
        j_swashbuckler = true, j_greedy_joker = true, j_lusty_joker = true,
        j_wrathful_joker = true, j_gluttenous_joker = true,
        j_jolly = true, j_zany = true, j_mad = true, j_crazy = true, j_droll = true,
        j_misprint = true,
    }
    if G.jokers and G.jokers.cards then
        for i, c in ipairs(G.jokers.cards) do
            local edition = edition_label_of(c)
            if edition == "" then meta.editionless = meta.editionless + 1 end
            local jk = joker_key(c)
            if jk ~= "" then joker_keys[jk] = true end
            local is_et = (c.ability and c.ability.eternal) and true or false
            if is_et then meta.eternal = meta.eternal + 1 else meta.destructible = meta.destructible + 1 end
            local scost = tonumber(c.sell_cost or 0) or 0
            meta.total_sell = meta.total_sell + scost
            local stats, is_xmult, is_add_mult, xmult_val = extract_joker_stats(c, dollars)
            local expiring, expiring_reason = is_expiring_joker(c)
            local is_ind = INDIVIDUAL_JOKER_KEYS[jk] == true
            local j = {
                pos = i,
                key = jk,
                name = get_card_name(c),
                desc = get_loc_desc(c),
                edition = edition,
                sell_cost = scost,
                eternal = is_et,
                rental = (c.ability and c.ability.rental) and true or false,
                perishable = (c.ability and c.ability.perishable) and true or false,
                expiring = expiring,
                expiring_reason = expiring_reason,
                stats = stats,
                is_xmult = is_xmult,
                is_add_mult = is_add_mult,
                xmult_val = xmult_val,
                is_main_xmult = (edition == "Polychrome") or (is_xmult and not is_ind),
                is_main_add_mult = (edition == "Holo") or (is_add_mult and not is_ind),
            }
            jokers[#jokers + 1] = j
            if not c.debuff then
                local has_live = is_xmult or is_add_mult
                    or (edition == "Polychrome" or edition == "Holo" or edition == "Foil")
                    or (SCORING_ALWAYS_LIVE[jk] == true)
                    or (jk == "j_bull" and dollars > 0)
                    or (jk == "j_bootstraps" and dollars >= 5)
                    or (stats ~= "")
                if has_live then meta.combat_joker_count = meta.combat_joker_count + 1 end
                local req = HAND_TYPE_JOKER_REQ[jk]
                local hl = (rt_ctx and rt_ctx.hand_levels) or nil
                local main_h = (rt_ctx and rt_ctx.most_played_hand) or ""
                local req_played = (req and hl and hl[req] and tonumber(hl[req].played)) or 0
                local main_played = (main_h ~= "" and hl and hl[main_h] and tonumber(hl[main_h].played)) or 0
                local hard_unmet, hard_reason = is_hard_condition_unmet(jk, joker_keys, ante_cur, deck_wilds, deck_total, main_h, req_played)
                j.is_hard_cond = hard_unmet
                if hard_unmet then
                    meta.hard_jokers[#meta.hard_jokers + 1] = { key = jk, name = j.name, reason = hard_reason }
                end
                local is_dead_req = false
                if is_xmult or edition == "Polychrome" or XMULT_JOKER_KEYS[jk] then
                    is_dead_req = (req ~= nil and req ~= main_h and main_played >= 5 and req_played <= 1 and edition ~= "Polychrome")
                    local unreliable_xm = (hard_unmet and (jk == "j_flower_pot" or jk == "j_idol" or jk == "j_seance" or jk == "j_seeing_double") and edition ~= "Polychrome")
                    if not is_dead_req and not unreliable_xm then
                        meta.has_xmult = true
                        meta.xmult_count = (meta.xmult_count or 0) + 1
                    end
                end
                j.is_dead_xmult = is_dead_req
                local has_live_am = (not hard_unmet or edition == "Holo") and (
                    is_add_mult
                    or (edition == "Holo")
                    or (ADD_MULT_ALWAYS_KEYS[jk] == true)
                    or (jk == "j_bootstraps" and dollars >= 5)
                    or (stats:find("倍率") ~= nil and stats:find("×") == nil and not stats:find("%+0倍率"))
                )
                if has_live_am then meta.has_add_mult = true end
                local has_flat = (FLAT_POWER_KEYS[jk] == true)
                    or is_add_mult
                    or (edition == "Holo" or edition == "Foil")
                    or (stats:find("筹码") ~= nil)
                    or (jk == "j_bull" and dollars > 0)
                    or (jk == "j_bootstraps" and dollars >= 5)
                if has_flat then meta.has_flat_power = true end
                if edition == "Foil" or stats:find("筹码") ~= nil or CHIPS_JOKER_KEYS[jk] then meta.has_chips = true end
                if ECON_JOKER_KEYS[jk] and jk ~= "j_egg" then meta.has_econ = true end
                if state_name == "SELECTING_HAND" and discards_used == 0 and discards_left > 0
                    and (jk == "j_burnt" or j.name:find("烧焦") or j.name:lower():find("burnt")) then
                    meta.burnt_ready = true
                end
            end
        end
    end
    meta.joker_order_tip = compute_joker_order_tip(jokers, rt_ctx)
    meta.unmodeled_jokers = unmodeled_scoring_jokers()
    return jokers, meta
end

local function collect_consumables()
    local consumables = {}
    local limit = (G.consumeables and G.consumeables.config and G.consumeables.config.card_limit) or 2
    if G.consumeables and G.consumeables.cards then
        for _, c in ipairs(G.consumeables.cards) do
            consumables[#consumables + 1] = {
                key = tostring(c.config and c.config.center and c.config.center.key or ""),
                name = get_card_name(c),
                desc = get_loc_desc(c),
                set = tostring((c.ability and c.ability.set) or ""),
                sell_cost = tonumber(c.sell_cost or 0) or 0,
            }
        end
    end
    return consumables, limit
end

local CORE_KEEP_KEYS = {
    j_blueprint = true, j_brainstorm = true, j_invisible = true, j_burnt = true,
    j_dna = true, j_hologram = true, j_constellation = true, j_cavendish = true,
    j_card_sharp = true, j_blackboard = true, j_baron = true, j_hanging_chad = true,
    j_triboulet = true, j_caino = true, j_yorick = true, j_chicot = true, j_perkeo = true,
}

local SOLID_FLAT_KEEP_KEYS = {
    j_mystic_summit = true, j_raised_fist = true, j_abstract = true,
    j_smiley = true, j_scary_face = true, j_banner = true, j_blue_joker = true,
    j_shoot_the_moon = true, j_scholar = true, j_fibonacci = true, j_bull = true,
    j_bootstraps = true, j_stuntman = true, j_half = true, j_photograph = true,
}

local LOW_FLAT_REPLACEABLE_KEYS = {
    j_joker = true, j_jolly = true, j_zany = true, j_mad = true, j_crazy = true,
    j_droll = true, j_sly = true, j_wily = true, j_clever = true, j_devious = true,
    j_crafty = true, j_greedy_joker = true, j_lusty_joker = true,
    j_wrathful_joker = true, j_gluttenous_joker = true, j_even_steven = true,
    j_odd_todd = true, j_walkie_talkie = true, j_splash = true,
}

local function collect_shop_info(state_name, budget_limit, dollars, jokers, consumables, joker_limit, consumable_limit, jmeta, most_played_hand, shop_ctx)
    local free_j = math.max(0, joker_limit - #jokers)
    local free_c = math.max(0, consumable_limit - #consumables)
    local shop = {}
    if state_name ~= "SHOP" then return shop, free_j, free_c end
    local sctx_score = {
        ante = (shop_ctx and shop_ctx.ante) or 1,
        dollars = dollars,
        combat_joker_count = (jmeta and jmeta.combat_joker_count) or 0,
        has_xmult_joker = (jmeta and jmeta.has_xmult) or false,
        xmult_count = (jmeta and jmeta.xmult_count) or 0,
        uncommon_count = (jmeta and jmeta.uncommon_count) or 0,
        joker_count = #jokers,
        enhanced_count = (shop_ctx and shop_ctx.enhanced_count) or 0,
        steel_count = (shop_ctx and shop_ctx.steel_count) or 0,
        has_chips_joker = (jmeta and jmeta.has_chips) or false,
        has_add_mult_joker = (jmeta and jmeta.has_add_mult) or false,
        joker_keys = (jmeta and jmeta.joker_keys) or {},
        most_played_hand = most_played_hand or "",
        pivot_target_hand = (shop_ctx and shop_ctx.pivot_target_hand) or "",
        hand_levels = (shop_ctx and shop_ctx.hand_levels) or nil,
        suit_ratio = (shop_ctx and shop_ctx.suit_ratio) or 0,
        is_plasma = (shop_ctx and shop_ctx.is_plasma) or false,
        deck_wilds = (shop_ctx and shop_ctx.deck_wilds) or 0,
        deck_total = (shop_ctx and shop_ctx.deck_total) or 52,
    }

    local function add_area(area, kind)
        if type(area) ~= "table" or type(area.cards) ~= "table" then return end
        for _, c in ipairs(area.cards) do
            local ok, entry = pcall(function()
                local cost = tonumber(c.cost or 0) or 0
                local set = tostring((c.ability and c.ability.set) or "")
                local key = tostring(c.config and c.config.center and c.config.center.key or "")
                local edition = edition_label_of(c)
                local slot = "none"
                if set == "Joker" then slot = "joker"
                elseif set == "Tarot" or set == "Planet" or set == "Spectral" then slot = "consumable" end
                local syn_bonus, syn_note = 0, ""
                local shop_score, shop_note, hard_cond = nil, "", false
                if set == "Joker" then
                    syn_bonus, syn_note = compute_joker_synergy(key, jmeta and jmeta.joker_keys, most_played_hand)
                    local ab = c.ability or {}
                    local ex = ab.extra
                    local pc = {
                        key = key,
                        rarity = tonumber(c.config and c.config.center and c.config.center.rarity) or 1,
                        edition = edition,
                        mult = tonumber(ab.mult or (type(ex) == "table" and ex.mult)) or 0,
                        chips = tonumber(ab.chips or (type(ex) == "table" and ex.chips)) or 0,
                        xmult = tonumber(ab.x_mult or ab.Xmult or (type(ex) == "table" and (ex.Xmult or ex.x_mult))) or 1,
                    }
                    shop_score, shop_note, hard_cond = score_pack_joker(pc, sctx_score)
                elseif set == "Voucher" then
                    local vm = VOUCHER_META[key]
                    if vm then
                        shop_score = vm.score
                        shop_note = vm.tier .. "·" .. vm.note
                        if (key == "v_magic_trick" or key == "v_illusion") and jmeta and jmeta.joker_keys["j_hologram"] then
                            shop_score = 30
                            shop_note = "T1·配合全息影像买牌稳涨×0.25"
                        elseif key == "v_directors_cut" or key == "v_retcon" then
                            local ub = (shop_ctx and shop_ctx.upcoming_boss) or ""
                            if ub == "bl_plant" and jmeta and (jmeta.joker_keys["j_photograph"] or jmeta.joker_keys["j_triboulet"] or jmeta.joker_keys["j_baron"]) then
                                shop_score = 42
                                shop_note = "T0救命·即将撞植物Boss克制人头流！"
                            end
                        elseif key == "v_observatory" and jmeta and jmeta.joker_keys["j_perkeo"] then
                            shop_score = 48
                            shop_note = "T0神级·配合帕奇欧指数爆发！"
                        elseif (key == "v_planet_merchant" or key == "v_planet_tycoon") and jmeta and jmeta.joker_keys["j_constellation"] then
                            shop_score = shop_score + 10
                            shop_note = shop_note .. " · 配合星座高速成长"
                        end
                        -- Early survival discipline: avoid dumping $10 on slow vouchers
                        -- at Ante 1-2 before having core joker power.
                        local ante_s = (shop_ctx and shop_ctx.ante) or 1
                        if ante_s <= 2 and #jokers < 3 and (dollars - cost) < 6 then
                            local immediate_v = (key == "v_grabber" or key == "v_wasteful" or key == "v_clearance_sale" or key == "v_liquidation" or key == "v_antimatter")
                            if not immediate_v then
                                shop_score = shop_score - 16
                                shop_note = "前期战力不足暂缓 · " .. shop_note
                            else
                                shop_score = shop_score - 6
                            end
                        end
                    end
                elseif set == "Planet" then
                    local ht = (c.ability and c.ability.consumeable and c.ability.consumeable.hand_type) or PLANET_HAND_MAP[key] or ""
                    local pivot_h = (shop_ctx and shop_ctx.pivot_target_hand) or ""
                    if ht ~= "" and (ht == pivot_h or ht == most_played_hand) then
                        shop_score = 26
                        shop_note = (ht == pivot_h and ht ~= most_played_hand)
                            and ("契合转型流派「" .. (HAND_ZH[ht] or ht) .. "」")
                            or ("匹配当前主力牌型「" .. (HAND_ZH[ht] or ht) .. "」")
                    end
                end
                return {
                    kind = kind,
                    key = key,
                    set = set,
                    slot = slot,
                    edition = edition,
                    name = get_card_name(c),
                    desc = get_loc_desc(c),
                    cost = cost,
                    affordable = cost <= budget_limit,
                    synergy_bonus = syn_bonus,
                    synergy_note = syn_note,
                    shop_score = shop_score,
                    shop_note = shop_note,
                    hard_cond = hard_cond and true or false,
                }
            end)
            if ok and entry then shop[#shop + 1] = entry end
        end
    end
    pcall(add_area, G.shop_jokers, "card")
    pcall(add_area, G.shop_vouchers, "voucher")
    pcall(add_area, G.shop_booster, "booster")

    local add_mult_count = 0
    for _, j in ipairs(jokers) do
        if j.is_add_mult and not j.expiring and not j.is_dead_xmult then add_mult_count = add_mult_count + 1 end
    end
    local ante_cur = (shop_ctx and shop_ctx.ante) or 1
    for _, item in ipairs(shop) do
        local slot = item.slot or "none"
        local cost = tonumber(item.cost or 0) or 0
        local is_neg = (item.edition == "Negative")
        local slot_ok = true
        if slot == "joker" and free_j <= 0 and not is_neg then slot_ok = false end
        if slot == "consumable" and free_c <= 0 and not is_neg then slot_ok = false end
        local money_ok = cost <= budget_limit
        item.slot_ok = slot_ok
        item.money_ok = money_ok
        item.ready = (money_ok and slot_ok)
        item.can_buy_after_selling = false
        item.sell_plan = {}
        item.sell_plan_risky = false
        item.sell_plan_warning = ""
        if item.ready then
            item.can_buy_after_selling = true
            item.after_buy = dollars - cost
        else
            local deficit = math.max(0, cost - budget_limit)
            local candidates = {}
            for _, j in ipairs(jokers) do
                if not j.eternal then
                    local syn_b = select(1, compute_joker_synergy(j.key, jmeta and jmeta.joker_keys, most_played_hand))
                    local tier = 0
                    local is_poly_or_neg = (j.edition == "Polychrome" or j.edition == "Negative")
                    local is_core = CORE_KEEP_KEYS[j.key] or is_poly_or_neg or (j.is_xmult and not j.is_dead_xmult and not j.is_hard_cond and not (j.key == "j_ramen" and (tonumber(j.xmult_val) or 2) < 1.4))
                    local is_scaled = (PACK_SCALING_KEYS[j.key] and (j.stats or "") ~= "" and not tostring(j.stats):find("%+0倍率") and not tostring(j.stats):find("%+0筹码"))
                    local is_low_flat = (LOW_FLAT_REPLACEABLE_KEYS[j.key] and not is_poly_or_neg and (syn_b or 0) < 6)
                    if j.expiring then
                        -- Sell expiring/melting Jokers FIRST (e.g. Turtle Bean +1, Popcorn +4)
                        -- before they self-destruct to $0!
                        tier = -1
                    elseif j.is_dead_xmult then
                        tier = -0.5
                    elseif (syn_b or 0) <= -8 and not is_core and not is_scaled then
                        -- Demote the weaker/non-core side of an anti-synergy pair, never the core engine!
                        tier = -0.5
                    elseif is_core or (syn_b or 0) >= 6 then
                        tier = 3
                    elseif is_scaled then
                        tier = 2
                    elseif SOLID_FLAT_KEEP_KEYS[j.key] then
                        -- Solid combat carriers stay protected early/mid game;
                        -- late game (Ante 5+) open non-synergy flat fillers for ×Mult upgrades.
                        if ante_cur <= 4 or (syn_b or 0) >= 6 or (j.key == "j_photograph" and jmeta and jmeta.joker_keys["j_hanging_chad"]) then
                            tier = 2
                        elseif (jmeta and not jmeta.has_xmult) or (add_mult_count >= 2 and (syn_b or 0) <= 0) then
                            tier = 1
                        else
                            tier = 2
                        end
                    elseif j.key == "j_ramen" and (tonumber(j.xmult_val) or 2) < 1.4 then
                        tier = 1
                    elseif j.is_add_mult then
                        -- Protect the sole +Mult carrier; allow replacing redundant flat commons
                        -- (+4 Joker, greedy/jolly/even_steven etc.) cleanly in mid/late game.
                        if is_low_flat and (add_mult_count >= 2 or ante_cur >= 4) then
                            tier = 1
                        elseif j.key == "j_gros_michel" and ante_cur >= 5 then
                            tier = 1
                        else
                            tier = 2
                        end
                    end
                    candidates[#candidates + 1] = {
                        type = "joker", key = j.key, name = j.name,
                        value = tonumber(j.sell_cost or 0) or 0, tier = tier,
                        expiring = j.expiring and true or false,
                    }
                end
            end
            for _, c in ipairs(consumables) do
                candidates[#candidates + 1] = {
                    type = "consumable", name = c.name, value = tonumber(c.sell_cost or 0) or 0, tier = 0,
                }
            end
            table.sort(candidates, function(a, b)
                if a.tier ~= b.tier then return a.tier < b.tier end
                if a.value == b.value then return a.name < b.name end
                return a.value < b.value
            end)
            local picked, picked_flag, proceeds = {}, {}, 0
            local want_type = (slot == "joker") and "joker" or ((slot == "consumable") and "consumable" or nil)
            if not slot_ok and want_type then
                for _, cand in ipairs(candidates) do
                    if cand.type == want_type and not picked_flag[cand] then
                        picked[#picked + 1] = cand
                        picked_flag[cand] = true
                        proceeds = proceeds + cand.value
                        break
                    end
                end
            end
            for _, cand in ipairs(candidates) do
                if proceeds >= deficit then break end
                if not picked_flag[cand] then
                    picked[#picked + 1] = cand
                    picked_flag[cand] = true
                    proceeds = proceeds + cand.value
                end
            end
            local slot_satisfied = slot_ok
            if not slot_ok and want_type then
                slot_satisfied = false
                for _, cand in ipairs(picked) do
                    if cand.type == want_type then slot_satisfied = true break end
                end
            end
            if slot_satisfied and proceeds >= deficit then
                item.sell_plan = picked
                item.proceeds = proceeds
                item.can_buy_after_selling = true
                item.after_buy = dollars + proceeds - cost
                local joker_sells = 0
                local all_disposable = true
                for _, cand in ipairs(picked) do
                    if cand.type == "joker" then
                        joker_sells = joker_sells + 1
                        if (cand.tier or 0) > -0.5 then all_disposable = false end
                    end
                    if (cand.tier or 0) >= 2 then
                        item.sell_plan_risky = true
                        item.sell_plan_warning = "需人工确认：方案涉及核心/成长/负片小丑"
                        break
                    end
                end
                if not item.sell_plan_risky and joker_sells >= 2 and not all_disposable then
                    item.sell_plan_risky = true
                    item.sell_plan_warning = "需卖 ≥2 张小丑换 1 张，容易战力断档"
                end
            end
        end
    end
    return shop, free_j, free_c
end

local function collect_pack_info(state_name, game, jokers, jmeta, hand_levels, dollars, ante, free_j, free_c, is_plasma, most_played_hand)
    if not PACK_STATES[state_name] then return 0, 0, {}, nil end
    local pack_choices = tonumber(game.pack_choices or 1) or 1
    local pack_size = tonumber(game.pack_size or 0) or 0
    local pack_cards = {}
    if G.pack_cards and type(G.pack_cards.cards) == "table" then
        for i, c in ipairs(G.pack_cards.cards) do
            local ok, entry = pcall(extract_pack_card, c, i)
            if ok and entry then
                local cons = c.ability and c.ability.consumeable
                local max_hl = type(cons) == "table" and tonumber(cons.max_highlighted) or nil
                entry.needs_hand_select = (max_hl ~= nil and max_hl > 0)
                local can_use = true
                if entry.needs_hand_select then
                    can_use = false
                elseif cons and type(c.can_use_consumeable) == "function" then
                    local uok, ures = pcall(c.can_use_consumeable, c, true, true)
                    if uok then can_use = (ures and true or false) end
                end
                entry.can_direct_use = can_use
                entry.slot_ok = (entry.slot ~= "joker") or (free_j > 0) or (entry.edition == "Negative")
                pack_cards[#pack_cards + 1] = entry
            end
        end
    end
    local pack_advice = nil
    if #pack_cards > 0 then
        local ok, advice = pcall(compute_pack_advice, pack_cards, pack_choices, {
            ante = ante,
            is_plasma = is_plasma,
            most_played_hand = most_played_hand,
            combat_joker_count = jmeta.combat_joker_count,
            has_xmult_joker = jmeta.has_xmult,
            has_chips_joker = jmeta.has_chips,
            has_add_mult_joker = jmeta.has_add_mult,
            deck_wilds = jmeta.deck_wilds or 0,
            deck_total = jmeta.deck_total or 52,
            dollars = dollars,
            joker_count = #jokers,
            joker_limit = jmeta.joker_limit,
            free_consumable_slots = free_c,
            joker_keys = jmeta.joker_keys,
            hand_levels = hand_levels,
            last_tarot_planet = game.last_tarot_planet and tostring(game.last_tarot_planet) or "",
            editionless_jokers = jmeta.editionless,
            eternal_jokers = jmeta.eternal,
            destructible_jokers = jmeta.destructible,
            total_joker_sell = jmeta.total_sell,
        })
        if ok then pack_advice = advice end
    end
    return pack_choices, pack_size, pack_cards, pack_advice
end

local function collect_blind_info(state_name, game, ante, combat_joker_count, owned_tags, ctx_boss)
    local blind_choices, active_blind = {}, nil
    local upcoming_boss, upcoming_boss_zh = "", ""
    if game.round_resets and game.round_resets.blind_choices and game.round_resets.blind_choices.Boss then
        upcoming_boss = tostring(game.round_resets.blind_choices.Boss)
        upcoming_boss_zh = translate_boss(upcoming_boss)
    end
    if state_name == "BLIND_SELECT" and game.round_resets and game.round_resets.blind_choices then
        local base_amount = nil
        if type(get_blind_amount) == "function" then
            local ok, amount = pcall(get_blind_amount, game.round_resets.blind_ante or ante)
            if ok and tonumber(amount) then base_amount = tonumber(amount) end
        end
        local ante_scale = tonumber(game.starting_params and game.starting_params.ante_scaling or 1) or 1
        local blind_states = game.round_resets.blind_states or {}
        for _, kind in ipairs({ "Small", "Big", "Boss" }) do
            local bk = game.round_resets.blind_choices[kind]
            local tag_key = game.round_resets.blind_tags and game.round_resets.blind_tags[kind] or nil
            local chips = 0
            if base_amount then
                local mult = G.P_BLINDS and G.P_BLINDS[bk] and tonumber(G.P_BLINDS[bk].mult)
                if not mult then mult = (kind == "Small" and 1) or (kind == "Big" and 1.5) or 2 end
                chips = math.floor(base_amount * mult * ante_scale)
            end
            local bstate = tostring(blind_states[kind] or "")
            local available = (bstate == "Select")
            local entry = {
                kind = kind,
                blind_key = tostring(bk or ""),
                blind_zh = translate_boss(tostring(bk or "")),
                chips = chips,
                tag = tostring(tag_key or ""),
                tag_zh = translate_tag(tostring(tag_key or "")),
                state = bstate,
                available = available,
            }
            if bstate ~= "Defeated" and bstate ~= "Skipped" then
                blind_choices[#blind_choices + 1] = entry
            end
            if available then active_blind = entry end
        end
    end
    local blind_advice, skip_risk = "", ""
    if state_name == "BLIND_SELECT" and active_blind then
        if active_blind.kind == "Boss" then
            skip_risk = "blocked"
            blind_advice = "当前只能打 Boss；战力不足时进局后优先用弃牌和消耗品凑同花/葫芦/顺子"
        else
            local tag = active_blind.tag or ""
            local weak_tags = {
                tag_skip = true, tag_garbage = true, tag_handy = true,
                tag_juggle = true, tag_economy = true, tag_boss = true,
            }
            local strong_tags = {
                tag_investment = true, tag_coupon = true, tag_rare = true,
                tag_polychrome = true, tag_negative = true, tag_holo = true, tag_foil = true,
            }
            local has_double = false
            for _, t in ipairs(owned_tags or {}) do
                if tostring(t):find("双倍") then has_double = true break end
            end
            if ante <= 2 and combat_joker_count == 0 then
                skip_risk = "high"
                blind_advice = "🚨 不建议跳过！当前几乎零战力加成，先打盲注进商店买战力小丑再碰 Boss"
            elseif ante == 1 and weak_tags[tag] and not has_double then
                skip_risk = "high"
                blind_advice = "⚠️ 这个跳过标签前期收益低，建议打盲注赚钱并多逛一次商店"
            elseif strong_tags[tag] and (combat_joker_count > 0 or has_double) then
                skip_risk = "low"
                blind_advice = has_double and "✅ 持有双倍标签 + 高价值标签，跳过收益极高！" or "✅ 跳过标签价值高（且已有战力小丑），可权衡跳过"
            else
                skip_risk = "medium"
                blind_advice = "默认打盲注进商店更稳；确认能稳过 Boss 再考虑跳过拿标签"
            end
        end
    end
    local boss_reroll_recommended = false
    local boss_reroll_reason = ""
    if upcoming_boss ~= "" and ctx_boss then
        local uv = ctx_boss.used_vouchers or {}
        local can_reroll = false
        for _, v in ipairs(uv) do
            if v == "v_directors_cut" or v == "v_retcon" then can_reroll = true; break end
        end
        local jkeys = ctx_boss.joker_keys or {}
        local d_now = tonumber(ctx_boss.dollars) or 0
        local main_h = ctx_boss.most_played_hand or ""
        local main_lv = (main_h ~= "" and ctx_boss.hand_levels and ctx_boss.hand_levels[main_h] and tonumber(ctx_boss.hand_levels[main_h].level)) or 1
        local arch_id = ctx_boss.arch_id or ""
        if can_reroll and d_now >= 10 then
            if upcoming_boss == "bl_plant" and (arch_id == "face_retrigger" or jkeys["j_photograph"] or jkeys["j_triboulet"] or jkeys["j_sock_and_buskin"] or jkeys["j_baron"] or jkeys["j_pareidolia"] or jkeys["j_scary_face"] or jkeys["j_smiley"]) then
                boss_reroll_recommended = true
                boss_reroll_reason = "植物Boss禁用人头牌，重随可避免整套核心废掉"
            elseif upcoming_boss == "bl_needle" and (jkeys["j_card_sharp"] or (ante >= 3 and (main_h == "Pair" or main_h == "High Card"))) then
                boss_reroll_recommended = true
                boss_reroll_reason = jkeys["j_card_sharp"] and "针Boss仅1手牌，老千小丑完全无法触发，花$10重随极值" or "针Boss仅1手牌，对子/高牌单手爆发易暴毙，建议重随"
            elseif upcoming_boss == "bl_eye" and (ante >= 4 and (main_lv >= 5 or main_h == "Pair" or main_h == "High Card" or main_h == "Flush")) then
                boss_reroll_recommended = true
                boss_reroll_reason = "眼睛Boss禁重复牌型，死克单修主力牌型，建议花$10重随"
            elseif upcoming_boss == "bl_mouth" and (ante >= 3 and (main_h == "Straight" or main_h == "Full House" or main_h == "Four of a Kind")) then
                boss_reroll_recommended = true
                boss_reroll_reason = "嘴巴Boss锁单一牌型，难凑牌型极易卡死，建议重随"
            elseif upcoming_boss == "bl_water" and (jkeys["j_burnt"] or jkeys["j_yorick"] or jkeys["j_castle"] or jkeys["j_mail"]) then
                boss_reroll_recommended = true
                boss_reroll_reason = "水Boss清零弃牌，废掉烧焦/约里克/城堡/邮件，建议重随"
            elseif (upcoming_boss == "bl_club" or upcoming_boss == "bl_goad" or upcoming_boss == "bl_window" or upcoming_boss == "bl_head") and arch_id == "flush" and not jkeys["j_smeared"] then
                boss_reroll_recommended = true
                boss_reroll_reason = "当前Boss克制同花花色，建议重随"
            end
            if boss_reroll_recommended and state_name == "BLIND_SELECT" then
                blind_advice = "🔄 强烈建议花$10重随Boss：" .. boss_reroll_reason .. "；" .. blind_advice
            end
        end
    end
    return {
        blind_choices = blind_choices,
        active_blind = active_blind,
        blind_advice = blind_advice,
        skip_risk = skip_risk,
        upcoming_boss = upcoming_boss,
        upcoming_boss_zh = upcoming_boss_zh,
        boss_reroll_recommended = boss_reroll_recommended,
        boss_reroll_reason = boss_reroll_reason,
    }
end

local function collect_deck_info(strict_visible_only)
    local deck_suits = { Spades = 0, Hearts = 0, Clubs = 0, Diamonds = 0 }
    local deck_ranks = {}
    local deck_total = 0
    local deck_wilds = 0
    local deck_cards = {}
    if G.deck and G.deck.cards then
        deck_total = #G.deck.cards
        for i, c in ipairs(G.deck.cards) do
            local id = c.base and tonumber(c.base.id or 0) or 0
            local rl = RANK_LABEL[id]
            local s = c.base and c.base.suit or ""
            local enh = c.ability and c.ability.name
            if not strict_visible_only and enh == "Wild Card" then
                deck_wilds = deck_wilds + 1
            elseif s ~= "" and deck_suits[s] ~= nil then
                deck_suits[s] = deck_suits[s] + 1
            end
            if rl then deck_ranks[rl] = (deck_ranks[rl] or 0) + 1 end
            if strict_visible_only then
                -- Strict fair mode: construct plain suit+rank cards without inspecting hidden enhancements/seals/editions.
                deck_cards[i] = {
                    index = 5000 + i, suit = s, id = id, rank = rl or "",
                    nominal = (c.base and tonumber(c.base.nominal)) or ((id == 14) and 11 or math.min(10, id)),
                    label = (SUIT_SYMBOL[s] or "") .. (rl or ""),
                    enhancement = "", edition = "", seal = "", bonus = 0, perma_bonus = 0,
                    debuff = false, hidden = false, facing_back = false,
                }
            else
                deck_cards[i] = extract_card(c, 5000 + i, false)
            end
        end
    end
    return {
        deck_total = deck_total,
        deck_suits = deck_suits,
        deck_wilds = deck_wilds,
        deck_ranks = deck_ranks,
        deck_cards = deck_cards,
    }
end

local function build_shop_strategy(state_name, ante, dollars, budget_limit, jokers, jmeta, shop, free_j, most_played_hand, most_played_hand_zh, hand_levels, gctx, upcoming_boss)
    local interest_cap = tonumber(G.GAME and G.GAME.interest_cap or 25) or 25
    local interest_floor = math.min(interest_cap, math.floor(math.max(0, dollars) / 5) * 5)
    local cash_overflow = ((jmeta.has_econ and dollars >= 18) or dollars >= interest_cap or (ante >= 7 and dollars >= 10) or (ante >= 4 and not jmeta.has_xmult and dollars >= 12))
    if state_name ~= "SHOP" then return "", interest_floor, cash_overflow end

    local stips = {}
    local main_lv = (most_played_hand ~= "" and hand_levels[most_played_hand] and tonumber(hand_levels[most_played_hand].level)) or 1
    local main_played = (most_played_hand ~= "" and hand_levels[most_played_hand] and tonumber(hand_levels[most_played_hand].played)) or 0
    local has_buffoon = false
    local best_shop_joker = nil
    for _, it in ipairs(shop or {}) do
        if it.kind == "booster" and (it.cost or 0) <= budget_limit
            and (tostring(it.name or ""):find("小丑包") or tostring(it.name or ""):lower():find("buffoon")) then
            has_buffoon = true
        elseif it.slot == "joker" and it.ready and not it.hard_cond and (tonumber(it.shop_score) or 0) >= 22 then
            if not best_shop_joker or (tonumber(it.shop_score) or 0) > (tonumber(best_shop_joker.shop_score) or 0) then
                best_shop_joker = it
            end
        end
    end
    local hard_boss = (upcoming_boss ~= nil and HARD_EARLY_BOSSES[upcoming_boss] == true)

    if gctx.is_plasma then
        stips[#stips + 1] = "⚡ 等离子牌组：前期优先拿 +筹码（收益远高于 +倍率）"
    end
    for _, it in ipairs(shop or {}) do
        local c = tonumber(it.cost or 0) or 0
        local is_neg = (it.edition == "Negative")
        if c == 0 and is_neg then
            stips[#stips + 1] = string.format("🎁 免费负极小丑「%s」（$0，不占槽位，白嫖必拿！）", it.name or "?")
        elseif is_neg and c <= budget_limit and it.slot == "joker" then
            stips[#stips + 1] = string.format("🎁 负极小丑「%s」（$%d，不占槽位，强烈推荐拿！）", it.name or "?", c)
        elseif c == 0 then
            stips[#stips + 1] = string.format("🎁 免费商品「%s」（$0，白嫖别错过！）", it.name or "?")
        end
    end
    local recommended_buy = false
    if ante <= 2 and jmeta.combat_joker_count == 0 then
        stips[#stips + 1] = "🚨 急缺即时战力！优先买能立刻 +倍率/+筹码 的小丑，别拿白板成长牌（如+0红牌）空手进 Boss"
    elseif not gctx.is_plasma and not jmeta.has_add_mult and #jokers >= 1 then
        stips[#stips + 1] = string.format("🚨 缺少稳定 +倍率！光靠 +筹码 或难凑 ×倍率 很容易暴毙，优先买百搭 +倍率小丑（别死守 $%d 利息）", interest_floor)
    elseif ante <= 2 and jmeta.has_xmult and not jmeta.has_flat_power then
        stips[#stips + 1] = string.format("🚨 已有 ×倍率但缺少基础 +筹码/+倍率！裸乘低基础分收益很低，优先买小丑包或基础加值牌，别死守 $%d 利息", interest_floor)
    elseif ante <= 2 and #jokers < 4 and free_j > 0 and has_buffoon and interest_floor <= 15 then
        stips[#stips + 1] = string.format("💡 前期小丑不足 4 张且有空槽，低档利息仅 +$%d/回合；优先买「小丑包」补战力/经济，别为低档利息跳过！", math.floor(interest_floor / 5))
    elseif ante <= 2 and hard_boss and #jokers < 3 and interest_floor <= 10 then
        stips[#stips + 1] = string.format("⚠️ 本底注 Boss 偏难，别死守低档利息（$%d），优先补即时 +筹码/+倍率！", interest_floor)
    elseif ante >= 3 and not jmeta.has_xmult then
        stips[#stips + 1] = string.format("🚨 底注 %d 缺少稳定可触发的 ×倍率核心！别死守利息，优先花钱找容易触发的 ×倍率（当前 $%d）", ante, dollars)
    elseif cash_overflow and (not jmeta.has_chips or main_lv <= 2 or free_j > 0) then
        stips[#stips + 1] = string.format("💸 现金溢出（$%d），别攥钱到死！优先刷新找核心或买星球包/增强", dollars)
    elseif not (best_shop_joker and free_j > 0 and (#jokers < 4 or ante <= 3)) and ((ante >= 3 and interest_floor >= 5) or (interest_floor >= 10 and #jokers >= 4)) then
        stips[#stips + 1] = string.format("💰 当前利息档 $%d（每回合 +$%d）；稳过关时尽量保住该档位", interest_floor, math.floor(interest_floor / 5))
    end
    if best_shop_joker and free_j > 0 and (#jokers < 4 or ante <= 3) then
        recommended_buy = true
        stips[#stips + 1] = string.format("🛒 槽位未满（%d/%d，剩 %d 格），货架「%s」（$%d）稳定好凑（%s），优先拿别为低档利息空槽挨打！",
            #jokers, jmeta.joker_limit or 5, free_j, best_shop_joker.name or "?", tonumber(best_shop_joker.cost or 0) or 0, best_shop_joker.shop_note or "百搭")
    end
    if jmeta.hard_jokers and #jmeta.hard_jokers > 0 then
        local h0 = jmeta.hard_jokers[1]
        stips[#stips + 1] = string.format("⚠️ 当前构筑偏难凑：「%s」（%s），别一条路走到黑！优先补百搭战力，合适时果断替换", h0.name, h0.reason)
    end
    local _ = recommended_buy
    if ante >= 3 and main_lv <= 1 and dollars >= 20 then
        stips[#stips + 1] = string.format("🚨 底注 %d 主力「%s」仍为 Lv.1 且有 $%d！立刻买天体/星球包升级，别把钱带进坟墓", ante, most_played_hand_zh ~= "" and most_played_hand_zh or "主力牌型", dollars)
    elseif ante >= 3 and not jmeta.has_chips and main_lv <= 2 then
        stips[#stips + 1] = string.format("⚠️ 缺少 +筹码且主力「%s」仅 Lv.%d；优先补筹码小丑或买星球包升级", most_played_hand_zh ~= "" and most_played_hand_zh or "主力牌型", main_lv)
    end
    if ante >= 3 and free_j == 0 then
        local has_held_syn = (jmeta.joker_keys["j_baron"] or jmeta.joker_keys["j_shoot_the_moon"] or jmeta.joker_keys["j_raised_fist"]) and true or false
        if not has_held_syn then
            for _, area in ipairs({ G.deck, G.hand }) do
                if area and area.cards then
                    for _, c in ipairs(area.cards) do
                        local enh = c.ability and c.ability.name
                        if enh == "Steel Card" or enh == "Gold Card" or c.seal == "Blue" or c.seal == "Gold" then
                            has_held_syn = true; break
                        end
                    end
                end
                if has_held_syn then break end
            end
        end
        for _, j in ipairs(jokers) do
            if j.key == "j_mime" and not has_held_syn then
                stips[#stips + 1] = "♻️ 「哑剧演员」当前几乎无钢铁/金卡/男爵/蓝封配合，满格时可优先替换成 ×倍率/+筹码"
            else
                local req = HAND_TYPE_JOKER_REQ[j.key]
                if req and req ~= most_played_hand and main_played >= 5 then
                    local rp = (hand_levels[req] and tonumber(hand_levels[req].played)) or 0
                    if rp <= 1 then
                        stips[#stips + 1] = string.format("♻️ 「%s」依赖%s（仅出 %d 次），与主力「%s」冲突，满格时可优先替换", j.name, HAND_ZH[req] or req, rp, most_played_hand_zh)
                    end
                end
            end
        end
    end
    for _, j in ipairs(jokers) do
        if j.expiring and not j.eternal then
            stips[#stips + 1] = string.format("♻️ 「%s」%s，卖掉套现 $%d 比等它自毁更划算", j.name, j.expiring_reason or "即将过期", tonumber(j.sell_cost or 0) or 0)
        end
    end
    if jmeta.joker_keys["j_red_card"] then
        for _, it in ipairs(shop) do
            if it.kind == "booster" and (it.cost or 0) <= budget_limit then
                stips[#stips + 1] = "红牌提示：跳过任意补充包永久 +3 倍率（买包跳过 vs 直接买牌权衡）"
                break
            end
        end
    end
    if jmeta.joker_keys["j_ceremonial"] then
        stips[#stips + 1] = "🗡️ 仪式匕首：离开商店选盲注时会吃掉它**右侧**小丑（永久+双倍售价倍率），别把核心放右边！"
    end
    if jmeta.joker_keys["j_madness"] then
        stips[#stips + 1] = "⚠️ 疯狂小丑：选小/大盲注会随机毁掉 1 张非永恒小丑（永恒牌免疫）！"
    end
    if jmeta.joker_keys["j_perkeo"] then
        stips[#stips + 1] = "👑 帕奇欧：离开商店前槽内留最想复制的塔罗/星球/幻灵，会自动生成负片副本！"
    end
    if jmeta.joker_keys["j_diet_cola"] then
        stips[#stips + 1] = "🥤 健怡可乐：卖掉可获得双倍标签（适合留给投资/负片标签）"
    end
    for _, j in ipairs(jokers) do
        if j.key == "j_invisible" then
            stips[#stips + 1] = "👻 隐形小丑：满 2 回合卖掉复制随机小丑（卖前先清掉低效垃圾牌提高复制核心概率！）"
        elseif j.key == "j_campfire" then
            stips[#stips + 1] = "🔥 营火：商店每卖 1 张牌本底注临时 +0.25×倍率（打 Boss 前可卖廉价塔罗/废小丑冲爆发）"
        end
    end
    return table.concat(stips, "\n"), interest_floor, cash_overflow
end

-- Comprehensive passive / scaling / reset-guard / utility tips across all 150 Balatro Jokers.
local function compute_joker_action_tips(jlist, best_plays, hand, remaining_need, hands_left, hands_played, discards_left, discards_used, dollars, consumable_count, consumable_limit, boss_key, blind_disabled, most_played_hand, most_played_hand_zh, hand_levels, gctx, mods)
    local tips = {}
    local seen = {}
    local function push(msg, priority)
        if not msg or msg == "" or seen[msg] then return end
        seen[msg] = true
        tips[#tips + 1] = { p = priority or 50, msg = msg }
    end
    if not jlist or #jlist == 0 then return {}, false end

    local top = best_plays and best_plays[1] or nil
    local top_score = top and (tonumber(top.score) or 0) or 0
    local top_hand = top and top.hand or ""
    local no_farm_boss = (not blind_disabled and (boss_key == "bl_needle" or boss_key == "bl_tooth"))
    local farm_safe = (remaining_need > 0 and hands_left >= 2 and not no_farm_boss
        and (top_score >= remaining_need or top_score * (hands_left - 1) >= remaining_need))
    local rt = gctx and gctx.round_targets or {}
    local boss_active = (not blind_disabled and boss_key and boss_key ~= "")
    local free_c = math.max(0, (tonumber(consumable_limit) or 2) - (tonumber(consumable_count) or 0))
    local has_six, has_two, has_jack, has_eight, has_face = false, false, false, false, false
    local has_king, has_queen, has_lucky, has_enh = false, false, false, false
    local castle_n, mail_n, face_n = 0, 0, 0
    for _, c in ipairs(hand or {}) do
        if not c.hidden and not c.debuff then
            local id = tonumber(c.id) or 0
            if id == 6 then has_six = true end
            if id == 2 then has_two = true end
            if id == 8 then has_eight = true end
            if id == 11 then has_jack = true end
            if id == 12 then has_queen = true end
            if id == 13 then has_king = true end
            if FACE_RANKS[id] or (mods and mods.pareidolia and c.enhancement ~= "Stone Card") then
                has_face = true
                face_n = face_n + 1
            end
            if c.enhancement == "Lucky Card" then has_lucky = true end
            if c.enhancement and c.enhancement ~= "" and c.enhancement ~= "Default Base" then has_enh = true end
            if rt.castle_suit and rt.castle_suit ~= "" and has_suit(c, rt.castle_suit, mods and mods.smeared) then castle_n = castle_n + 1 end
            if rt.mail_rank and rt.mail_rank ~= "" and tostring(c.rank) == tostring(rt.mail_rank) then mail_n = mail_n + 1 end
        end
    end
    local top_has_scoring_face = false
    if top and top.scoring_indices then
        for _, ix in ipairs(top.scoring_indices) do
            local hc = hand[ix]
            if hc and not hc.debuff and (FACE_RANKS[tonumber(hc.id) or 0] or (mods and mods.pareidolia and hc.enhancement ~= "Stone Card")) then
                top_has_scoring_face = true; break
            end
        end
    end

    for _, jc in ipairs(jlist) do
        if jc and not jc.debuff then
            local eff = resolve_effective_joker(jc, jlist)
            local k = eff and joker_key(eff) or ""
            local ab = eff and eff.ability or {}
            local ex = type(ab.extra) == "table" and ab.extra or {}

            -- 1) High-priority reset / boss / turn-1 triggers
            if k == "j_obelisk" then
                local xm = tonumber(ab.x_mult or ab.Xmult) or 1
                if xm > 1.01 and most_played_hand ~= "" and top_hand == most_played_hand then
                    push(string.format("🚨 方尖碑警告：推荐牌「%s」是最常出牌型，打出会把 ×%.2g 清零！优先改出次选/其他牌型", HAND_ZH[top_hand] or top_hand, xm), 100)
                elseif farm_safe and most_played_hand ~= "" then
                    push(string.format("方尖碑叠层：稳过时多打非「%s」牌型，每手永久 +0.2×", most_played_hand_zh ~= "" and most_played_hand_zh or most_played_hand), 72)
                end
            elseif k == "j_ride_the_bus" then
                local cur_m = tonumber(ab.mult or ex.mult) or 0
                if mods and mods.pareidolia then
                    push("⚠️ 乘巴士冲突：有「幻视」，所有牌都算人头牌，出牌会清零巴士！", 98)
                elseif cur_m > 0 and top_has_scoring_face then
                    push(string.format("🚨 乘巴士警告：最佳牌含计分人头牌，会把当前 +%g 倍率清零！稳过优先打不含人头牌的组合", cur_m), 97)
                elseif farm_safe then
                    push("稳过可叠「乘巴士」：先打不含人头牌的废牌，每手永久 +1 倍率（少赚 $1/手，通常更值）", 78)
                end
            elseif k == "j_dna" and hands_played == 0 then
                push("🧬 DNA 就绪：本回合第 1 手恰好只出 1 张最强牌（玻璃/红封/钢K/蓝封）可永久复制进牌库！", 95)
            elseif k == "j_sixth_sense" and hands_played == 0 and has_six then
                push("🔮 第六感就绪：第 1 手单出 1 张「6」销毁它并白嫖 1 张幻灵牌！", 92)
            elseif k == "j_trading" and discards_used == 0 and discards_left > 0 then
                push("💰 交易卡就绪：第 1 次弃牌只弃 1 张废牌，销毁删牌并赚 $3！", 90)
            elseif k == "j_luchador" and boss_active then
                push("🤼 摔跤手提醒：若当前 Boss 限制致命，直接卖掉摔跤手可当场禁用 Boss！", 94)
            elseif k == "j_loyalty_card" then
                local rem = tonumber(ab.loyalty_remaining)
                if rem == 0 then
                    push("⭐ 忠诚卡已就绪：本手触发 ×4 倍率大爆发，别浪费在废牌上！", 93)
                elseif rem and rem <= 2 then
                    push(string.format("忠诚卡：再出 %d 手触发 ×4 倍率（可提前用便宜手垫好留给大牌）", rem), 45)
                end
            elseif k == "j_card_sharp" and top_hand ~= "" and hands_left >= 2 then
                local ptr = hand_levels and hand_levels[top_hand] and tonumber(hand_levels[top_hand].played_this_round) or 0
                if ptr == 0 then
                    push(string.format("老千小丑：本回合首次出「%s」不触发 ×3，稳过可先垫 1 手同牌型再爆发", HAND_ZH[top_hand] or top_hand), 60)
                end
            -- 2) Farmable per-hand scaling / value Jokers (Green Joker etc.)
            elseif k == "j_green_joker" then
                if farm_safe then
                    push("🟢 绿色小丑可叠被动：已稳过！别弃牌（-1倍率），先打便宜高牌/废牌每手永久 +1 倍率再收尾（少赚 $1/手通常更值）", 88)
                else
                    push("🟢 绿色小丑：每出 1 手 +1 倍率、每弃 1 次 -1 倍率；非绝境尽量别弃牌！", 62)
                end
            elseif k == "j_square" and farm_safe then
                push("🟦 方形小丑可叠被动：稳过时恰好凑满 4 张牌打（可带废牌凑数），每手永久 +4 筹码！", 80)
            elseif k == "j_trousers" and farm_safe then
                push("👖 备用裤可叠被动：稳过时尽量打含「两对/葫芦」的牌，每手永久 +2 倍率！", 79)
            elseif k == "j_runner" and farm_safe then
                push("🏃 跑步者可叠被动：稳过时尽量打顺子，每手永久 +15 筹码！", 74)
            elseif k == "j_wee" and has_two then
                push("2️⃣ 微小丑：手里有「2」，尽量把 2 带入计分位，每张永久 +8 筹码！", 76)
            elseif k == "j_hiker" and farm_safe then
                push("🥾 徒步者：稳过时多带非废计分牌（5张同花/葫芦等）永久镀 +5 筹码！", 70)
            elseif k == "j_supernova" and farm_safe and most_played_hand_zh ~= "" then
                push(string.format("✨ 超新星：稳过尽量多打主力「%s」，每次出牌永久 +1 倍率", most_played_hand_zh), 64)
            elseif k == "j_space" and farm_safe then
                push("🚀 太空小丑：稳过可多出主力牌型，每次 1/4 概率直接升级牌型！", 60)
            elseif k == "j_vagabond" and dollars <= 4 and free_c > 0 then
                push("🎒 流浪汉：当前资金 ≤$4 且消耗品有空位，每次出牌白嫖 1 张塔罗牌！稳过尽量多打几手", 84)
            elseif k == "j_todo_list" and rt.to_do_hand and rt.to_do_hand ~= "" then
                push(string.format("📝 待办清单：本回合打出「%s」赚 $4！稳过可顺手做掉", HAND_ZH[rt.to_do_hand] or rt.to_do_hand), 73)
            elseif k == "j_vampire" and has_enh then
                push("🧛 吸血鬼：把不急着保留的增强牌放进计分位喂吸血鬼 +0.1×（避开主力钢铁/金卡）", 66)
            elseif k == "j_midas_mask" and has_face then
                push("👑 迈达斯面具：尽量让人头牌参与计分变成金卡（回合末留手里 +$3/张）", 67)
            elseif k == "j_lucky_cat" and has_lucky then
                push("🐱 招财猫：手里有幸运牌，尽量让它计分触发 +0.25×！", 68)
            elseif k == "j_business" and has_face and farm_safe then
                push("💼 名片：尽量让人头牌计分（1/2 概率 +$2）", 52)
            elseif k == "j_8_ball" and has_eight and free_c > 0 then
                push("🎱 8号球：手里有「8」且消耗品有空位，计分 1/4 概率白嫖塔罗", 54)
            elseif k == "j_splash" and farm_safe then
                push("💧 飞溅：打出的所有牌都计分，可顺带塞增强/2/人头/幸运牌进去触发特效", 50)
            -- 3) Discard / held-in-hand / threshold triggers
            elseif k == "j_castle" and castle_n > 0 and discards_left > 0 then
                push(string.format("🏰 城堡：本回合弃 %s（手里有 %d 张）每张永久 +3 筹码！", SUIT_SYMBOL[rt.castle_suit] or rt.castle_suit, castle_n), 75)
            elseif k == "j_mail" and mail_n > 0 and discards_left > 0 then
                push(string.format("✉️ 邮寄返利：本回合弃「%s」（手里有 %d 张）每张赚 $5！", tostring(rt.mail_rank), mail_n), 82)
            elseif k == "j_faceless" and face_n >= 3 and discards_left > 0 then
                push("🎭 无面小丑：手里有 ≥3 张人头牌，一次弃 3 张废人头牌赚 $5！", 70)
            elseif k == "j_hit_the_road" and has_jack and discards_left > 0 then
                push("🛣️ 启程：本回合弃「J」每张临时 +0.5× 倍率！", 65)
            elseif k == "j_yorick" then
                local yd = tonumber(ab.yorick_discards)
                if yd and yd > 0 then
                    push(string.format("💀 约里克：再弃 %d 张牌永久 +1× 倍率", yd), 55)
                end
            elseif k == "j_delayed_grat" and discards_used == 0 and discards_left > 0 then
                push(string.format("🪙 延迟满足：本回合保持 0 弃牌，回合末白拿 $%d！", discards_left * 2), 77)
            elseif k == "j_mystic_summit" and discards_left == 1 and not farm_safe then
                push("🏔️ 神秘之峰：仅剩 1 次弃牌，弃光即可激活 +15 倍率！", 69)
            elseif k == "j_baron" and has_king then
                push("🤴 男爵：出牌时尽量把「K」留在手里（每张 ×1.5）", 71)
            elseif k == "j_shoot_the_moon" and has_queen then
                push("🌙 射月：出牌时尽量把「Q」留在手里（每张 +13 倍率）", 71)
            elseif k == "j_reserved_parking" and has_face then
                push("🅿️ 预留停车位：手牌尽量留废人头牌（1/2 概率 +$1/张）", 56)
            elseif k == "j_acrobat" and hands_left == 1 then
                push("🎪 杂技演员：本手是最后 1 手，触发 ×3 倍率！", 63)
            elseif k == "j_dusk" and hands_left == 1 then
                push("🌇 黄昏：本手是最后 1 手，重触发所有计分牌！", 63)
            elseif k == "j_ramen" and discards_left > 0 then
                push("🍜 拉面：每弃 1 张牌永久 -0.01×，非绝境别弃牌！", 61)
            end
        end
    end

    table.sort(tips, function(a, b) return a.p > b.p end)
    local out = {}
    for i = 1, math.min(4, #tips) do
        out[#out + 1] = tips[i].msg
    end
    return out, farm_safe
end

local function analyze_selecting_hand(hand, hand_levels, must_play_5, forbidden_hands, blind_key, blind_disabled, blind_chips, chips_scored, hands_left, discards_left, dollars, flint_active, most_played_hand, most_played_hand_zh, jmeta, consumables, free_j, deck_info, gctx)
    local out = {
        best_plays = {}, draw_advice = nil, mc_lookahead = nil, boss_warnings = {},
        card_order_tip = "", hold_tip = "", consumable_tips = {}, joker_action_tips = {},
        farm_safe = false, pass_estimate = nil, recommended_action = "play", recommended_reason = "",
    }
    if #hand == 0 then return out end
    local jlist = G.jokers and G.jokers.cards or nil
    local mods = hand_mods_from_jokers(jlist)
    local sctx = {
        discards_left = discards_left, dollars = dollars, deck_total = deck_info.deck_total,
        hands_left = hands_left, joker_limit = jmeta.joker_limit, flint_active = flint_active,
        preview = true, is_plasma = gctx.is_plasma, round_targets = gctx.round_targets,
        has_observatory = gctx.has_observatory, consumable_planets = gctx.consumable_planets,
        starting_deck_size = gctx.starting_deck_size, playing_cards_count = gctx.playing_cards_count,
        tarots_used = gctx.tarots_used,
    }
    local best_plays, safe_pool = compute_best_plays(hand, hand_levels, must_play_5, jlist, sctx, forbidden_hands)
    local cand_pool = safe_pool or best_plays

    -- Active engine protection: avoid throwing away scaled Ride the Bus / Obelisk
    -- or locking an unrepeatable hand on Mouth Boss when a safe alternative exists!
    local remaining_need_pre = math.max(0, (tonumber(blind_chips) or 0) - (tonumber(chips_scored) or 0))
    local hands_pre = math.max(1, tonumber(hands_left) or 1)
    if #best_plays >= 1 and #cand_pool >= 1 and jlist then
        local has_rtb, rtb_mult = false, 0
        local has_obelisk, ob_xm = false, 1
        for _, jc in ipairs(jlist) do
            if jc and not jc.debuff then
                local eff = resolve_effective_joker(jc, jlist)
                local ek = eff and joker_key(eff) or ""
                if ek == "j_ride_the_bus" then
                    local m = tonumber((eff.ability and eff.ability.mult) or 0) or 0
                    if m >= 2 then has_rtb = true; rtb_mult = m end
                elseif ek == "j_obelisk" then
                    local xm = tonumber((eff.ability and (eff.ability.x_mult or eff.ability.Xmult)) or 1) or 1
                    if xm > 1.2 then has_obelisk = true; ob_xm = xm end
                end
            end
        end
        local function bp_has_scoring_face(bp)
            for _, ix in ipairs(bp.scoring_indices or {}) do
                local hc = hand[ix]
                if hc and not hc.debuff and (FACE_RANKS[tonumber(hc.id) or 0] or (mods and mods.pareidolia and hc.enhancement ~= "Stone Card")) then
                    return true
                end
            end
            return false
        end
        local function insert_top(alt, note)
            local sig = table.concat(alt.cards or {}, " ")
            for i, bp in ipairs(best_plays) do
                if table.concat(bp.cards or {}, " ") == sig then
                    table.remove(best_plays, i)
                    break
                end
            end
            table.insert(best_plays, 1, alt)
            while #best_plays > 3 do table.remove(best_plays) end
            if note and note ~= "" then
                out.joker_action_tips = out.joker_action_tips or {}
                out.joker_action_tips[#out.joker_action_tips + 1] = note
            end
        end
        local function promote_safe(pred, note)
            local top = best_plays[1]
            if not top or pred(top) then return false end
            for _, alt in ipairs(cand_pool) do
                local as = tonumber(alt.score) or 0
                if pred(alt) and (as >= remaining_need_pre or as * hands_pre >= remaining_need_pre) then
                    insert_top(alt, note)
                    return true
                end
            end
            return false
        end
        if has_rtb and not (mods and mods.pareidolia) and bp_has_scoring_face(best_plays[1]) then
            promote_safe(function(bp) return not bp_has_scoring_face(bp) end,
                string.format("已自动避开计分人头牌，保护「乘巴士 +%d」不清零", rtb_mult))
        end
        if has_obelisk and most_played_hand ~= "" and best_plays[1].hand == most_played_hand then
            promote_safe(function(bp) return bp.hand ~= most_played_hand end,
                string.format("已自动避开「%s」，保护「方尖碑 ×%.2g」不清零", most_played_hand_zh, ob_xm))
        end
    end
    -- Mouth Boss turn-1 safety: avoid locking into an unrepeatable big hand when unable to one-shot.
    if #best_plays >= 1 and #cand_pool >= 1 and not blind_disabled and blind_key == "bl_mouth" then
        local only_cur = G and G.GAME and G.GAME.blind and G.GAME.blind.only_hand
        if (only_cur == nil or only_cur == "") and (tonumber(best_plays[1].score) or 0) < remaining_need_pre then
            local hard_mouth = { ["Full House"] = true, ["Straight"] = true, ["Four of a Kind"] = true, ["Straight Flush"] = true }
            local easy_mouth = { ["Pair"] = true, ["High Card"] = true, ["Two Pair"] = true }
            if hard_mouth[best_plays[1].hand] then
                for _, alt in ipairs(cand_pool) do
                    local as = tonumber(alt.score) or 0
                    if (alt.hand == most_played_hand or easy_mouth[alt.hand]) and as * hands_pre >= remaining_need_pre * 0.85 then
                        local sig = table.concat(alt.cards or {}, " ")
                        for i, bp in ipairs(best_plays) do
                            if table.concat(bp.cards or {}, " ") == sig then table.remove(best_plays, i); break end
                        end
                        table.insert(best_plays, 1, alt)
                        while #best_plays > 3 do table.remove(best_plays) end
                        out.boss_warnings[#out.boss_warnings + 1] = "嘴巴 Boss 首手锁定保护：优先用可重复打出的「" .. (alt.hand_zh or alt.hand) .. "」，避免后续断牌"
                        break
                    end
                end
            end
        end
    end
    out.best_plays = best_plays

    local remaining_need = math.max(0, (tonumber(blind_chips) or 0) - (tonumber(chips_scored) or 0))
    local hands = math.max(1, tonumber(hands_left) or 1)
    local top_score = (#best_plays > 0 and tonumber(best_plays[1].score)) or 0
    local must_fish_bigger = (remaining_need > 0 and top_score * hands < remaining_need and (discards_left > 0 or hands > 1))
    if #best_plays > 0 then
        out.pass_estimate = {
            top_score = top_score,
            remaining_need = remaining_need,
            hands_left = hands,
            guaranteed_now = (remaining_need <= 0) or (top_score >= remaining_need),
            theoretical_pass = (top_score * hands >= remaining_need),
            required_average = (remaining_need > 0) and math.ceil(remaining_need / hands) or 0,
            has_unmodeled = (#jmeta.unmodeled_jokers > 0),
            must_fish_bigger = must_fish_bigger,
        }
    end

    if not blind_disabled then
        if blind_key == "bl_ox" and most_played_hand ~= "" then
            out.boss_warnings[#out.boss_warnings + 1] = "公牛 Boss：出「" .. most_played_hand_zh .. "」会把金钱清零！"
            for _, bp in ipairs(best_plays) do
                if bp.hand == most_played_hand then bp.ox_risk = true end
            end
        elseif blind_key == "bl_tooth" then
            out.boss_warnings[#out.boss_warnings + 1] = "牙齿 Boss：每打 1 张牌扣 $1，能少出牌过关就别多带"
            for _, bp in ipairs(best_plays) do bp.tooth_cost = #(bp.cards or {}) end
        elseif blind_key == "bl_arm" then
            local top = best_plays[1]
            if top and (tonumber(top.level) or 1) > 1 then
                out.boss_warnings[#out.boss_warnings + 1] = "手臂 Boss：打「" .. (top.hand_zh or top.hand) .. "」会让该牌型降 1 级（Lv." .. top.level .. "→" .. (top.level - 1) .. "）"
            else
                out.boss_warnings[#out.boss_warnings + 1] = "手臂 Boss：打出的高等级牌型会降 1 级"
            end
        end
    end

    if #best_plays > 0 then
        local top = best_plays[1]
        local eff_keys = {}
        if jlist then
            for _, jc in ipairs(jlist) do
                local eff = resolve_effective_joker(jc, jlist)
                if eff then eff_keys[joker_key(eff)] = true end
            end
        end
        local ctips = {}
        if eff_keys["j_hanging_chad"] and top.scoring_indices and #top.scoring_indices > 1 then
            ctips[#ctips + 1] = "有未断选票：把最强计分牌（玻璃/多彩/红蜡封）拖到最左"
        end
        if eff_keys["j_photograph"] then
            ctips[#ctips + 1] = "有照片：把最强人头牌拖到最左先触发 ×2"
        end
        local fx, la = nil, nil
        for pos, ix in ipairs(top.scoring_indices or {}) do
            local hc = hand[ix]
            if hc and not hc.hidden and not hc.debuff then
                if (hc.enhancement == "Glass Card" or hc.edition == "Polychrome") and not fx then fx = pos end
                if hc.enhancement == "Mult Card" or hc.edition == "Holo" then la = pos end
            end
        end
        if fx and la and fx < la then
            ctips[#ctips + 1] = "出牌顺序：把 +倍率牌拖到玻璃/多彩牌左侧"
        end
        out.card_order_tip = table.concat(ctips, "；")

        local pset = {}
        for _, ix in ipairs(top.indices or {}) do pset[ix] = true end
        local pv, hv = {}, {}
        for _, c in ipairs(hand) do
            if not c.hidden and not c.debuff then
                local ig, ib = (c.enhancement == "Gold Card"), (c.seal == "Blue")
                if ig or ib then
                    local tag = c.label .. (ig and "(金)" or "") .. (ib and "(蓝封)" or "")
                    if pset[c.index] then pv[#pv + 1] = tag else hv[#hv + 1] = tag end
                end
            end
        end
        if (tonumber(top.score) or 0) >= remaining_need and remaining_need > 0 then
            if #pv > 0 then
                out.hold_tip = "推荐出牌里含 " .. table.concat(pv, "、") .. "；若次选也能过关，优先留手里"
            elseif #hv > 0 then
                out.hold_tip = "本手可过关，同时保住手里 " .. table.concat(hv, "、")
            end
        end
    end

    -- Observatory-aware consumable hints.
    local sc = { Spades = 0, Hearts = 0, Clubs = 0, Diamonds = 0 }
    for _, c in ipairs(hand) do
        if not c.hidden and c.enhancement ~= "Stone Card" then
            if c.enhancement == "Wild Card" then
                for _, s in ipairs({ "Spades", "Hearts", "Clubs", "Diamonds" }) do sc[s] = sc[s] + 1 end
            elseif sc[c.suit] ~= nil then
                sc[c.suit] = sc[c.suit] + 1
            end
        end
    end
    local deb_suit = (not blind_disabled and BOSS_DEBUFF_SUIT[blind_key]) or nil
    local bsuit, bcnt = "", 0
    for s, cnt in pairs(sc) do
        if s ~= deb_suit and cnt > bcnt then bsuit, bcnt = s, cnt end
    end
    local SUIT_TAROT = { c_sun = "Hearts", c_moon = "Clubs", c_star = "Diamonds", c_world = "Spades" }
    local urgent = false
    for _, co in ipairs(consumables) do
        local ck = co.key or ""
        if co.set == "Planet" then
            if gctx.has_observatory then
                out.consumable_tips[#out.consumable_tips + 1] = "🔭 天文台生效：保留「" .. co.name .. "」在槽里提供 ×1.5 倍率（别随便用掉）"
            else
                out.consumable_tips[#out.consumable_tips + 1] = "立刻用「" .. co.name .. "」升级对应牌型（别攥着不用）"
                if must_fish_bigger then urgent = true end
            end
        elseif ck == "c_judgement" and free_j > 0 then
            out.consumable_tips[#out.consumable_tips + 1] = "立刻用「" .. co.name .. "」白嫖一张小丑补战力！"
            urgent = true
        elseif ck == "c_lovers" then
            if bcnt == 4 then
                out.consumable_tips[#out.consumable_tips + 1] = "🔥 立刻用「" .. co.name .. "」把非" .. (SUIT_SYMBOL[bsuit] or "") .. "牌变万能牌，直接凑成 5 张同花！"
                urgent = true
            elseif bcnt == 3 and (must_fish_bigger or discards_left > 0) then
                out.consumable_tips[#out.consumable_tips + 1] = "可用「" .. co.name .. "」把 " .. (SUIT_SYMBOL[bsuit] or "") .. " 3 张变 4 张听同花（若要过关建议别留着）"
                if must_fish_bigger then urgent = true end
            end
        elseif SUIT_TAROT[ck] then
            local ts = SUIT_TAROT[ck]
            local cnt = sc[ts] or 0
            if ts ~= deb_suit and cnt >= 2 and cnt < 5 then
                out.consumable_tips[#out.consumable_tips + 1] = "🔥 立刻用「" .. co.name .. "」把非" .. (SUIT_SYMBOL[ts] or "") .. "牌转花色，凑 5 张同花！"
                if must_fish_bigger or cnt >= 3 then urgent = true end
            end
        elseif must_fish_bigger and (ck == "c_justice" or ck == "c_empress" or ck == "c_heirophant" or ck == "c_chariot" or ck == "c_strength" or ck == "c_death") then
            out.consumable_tips[#out.consumable_tips + 1] = "绝境救命：考虑用掉「" .. co.name .. "」强化当前关键牌"
            urgent = true
        end
    end

    local top_is_ox = (best_plays[1] and best_plays[1].ox_risk) and true or false
    local guaranteed_clear = (remaining_need <= 0) or (top_score >= remaining_need and not top_is_ox)
    local draw = nil
    if not guaranteed_clear then
        draw = compute_draw_advice(
            hand, deck_info.deck_suits, deck_info.deck_ranks, deck_info.deck_total,
            discards_left, hands_left, blind_key, blind_disabled,
            deck_info.deck_wilds, best_plays[1], hand_levels, must_fish_bigger, mods
        )
        if draw then
            local dt = tostring(draw.type or "")
            if (dt:find("同花") and forbidden_hands["Flush"]) or (dt:find("顺子") and forbidden_hands["Straight"]) then
                draw = nil
            elseif draw.action_mode == "hand_as_discard" and not must_fish_bigger then
                draw = nil
            end
        end
    end
    out.draw_advice = draw

    local mc = compute_mc_lookahead(
        hand, deck_info.deck_cards, best_plays, draw,
        remaining_need, hands, discards_left, hand_levels,
        must_play_5, jlist, sctx, forbidden_hands,
        blind_key, blind_disabled, mods, jmeta.burnt_ready
    )
    out.mc_lookahead = mc

    local discard_pen = {}
    local has_green_joker = false
    local discards_used = tonumber(G and G.GAME and G.GAME.current_round and G.GAME.current_round.discards_used) or 0
    if jlist then
        for _, jc in ipairs(jlist) do
            local eff = resolve_effective_joker(jc, jlist)
            local ek = eff and joker_key(eff) or ""
            if ek == "j_ramen" then
                discard_pen[#discard_pen + 1] = "拉面弃牌掉倍率"
            elseif ek == "j_green_joker" then
                has_green_joker = true
                if not must_fish_bigger then discard_pen[#discard_pen + 1] = "绿色小丑弃牌-1倍率" end
            elseif ek == "j_delayed_grat" and discards_used == 0 then
                discard_pen[#discard_pen + 1] = "延迟满足不弃牌拿钱"
            elseif ek == "j_banner" and not must_fish_bigger then
                discard_pen[#discard_pen + 1] = "旗帜留弃牌加筹码"
            end
        end
    end
    local pen_note = (#discard_pen > 0) and ("（" .. table.concat(discard_pen, "、") .. "）") or ""
    local hands_played_cur = tonumber(G and G.GAME and G.GAME.current_round and G.GAME.current_round.hands_played) or 0
    local cons_cnt = consumables and #consumables or 0
    local cons_lim = (G and G.consumeables and G.consumeables.config and G.consumeables.config.card_limit) or 2
    local jtips, farm_safe = compute_joker_action_tips(
        jlist, best_plays, hand, remaining_need, hands, hands_played_cur,
        discards_left, discards_used, dollars, cons_cnt, cons_lim,
        blind_key, blind_disabled, most_played_hand, most_played_hand_zh, hand_levels, gctx, mods
    )
    out.joker_action_tips = jtips
    out.farm_safe = farm_safe

    -- Burnt Joker proactive free upgrade: on first discard of a non-lethal round,
    -- find the minimal discard subset matching our target hand (prefer Pair/Two Pair/Flush/Straight/High Card).
    out.burnt_discard = nil
    local deck_rem = tonumber(deck_info and deck_info.deck_total) or 0
    if jmeta.burnt_ready and discards_used == 0 and discards_left > 0 and deck_rem >= 5 and not (not blind_disabled and (blind_key == "bl_needle" or blind_key == "bl_water")) and hands >= 2 then
        local function is_val_card(c)
            return c.enhancement == "Steel Card" or c.enhancement == "Gold Card" or c.seal == "Blue" or c.seal == "Red" or c.edition == "Polychrome"
        end
        local by_rank, by_suit = {}, {}
        for _, c in ipairs(hand) do
            if not c.hidden and not is_val_card(c) and c.enhancement ~= "Stone Card" and (c.id or 0) > 0 then
                by_rank[c.id] = by_rank[c.id] or {}
                by_rank[c.id][#by_rank[c.id] + 1] = c
                if c.suit and c.suit ~= "" then
                    by_suit[c.suit] = by_suit[c.suit] or {}
                    by_suit[c.suit][#by_suit[c.suit] + 1] = c
                end
            end
        end
        local target_h = (most_played_hand ~= "" and most_played_hand) or "Pair"
        local b_idx, b_lbls, b_h = nil, nil, nil
        -- 1) Exact Flush of 5 if main is Flush
        if target_h == "Flush" then
            for _, grp in pairs(by_suit) do
                if #grp >= 5 then
                    b_idx = { grp[1].index, grp[2].index, grp[3].index, grp[4].index, grp[5].index }
                    b_lbls = { grp[1].label, grp[2].label, grp[3].label, grp[4].label, grp[5].label }
                    b_h = "Flush"
                    break
                end
            end
        end
        -- 2) Two Pair (4 cards) if main is Two Pair
        if not b_idx and target_h == "Two Pair" then
            local pairs_found = {}
            for _, grp in pairs(by_rank) do
                if #grp >= 2 then pairs_found[#pairs_found + 1] = grp end
            end
            if #pairs_found >= 2 then
                local g1, g2 = pairs_found[1], pairs_found[2]
                b_idx = { g1[1].index, g1[2].index, g2[1].index, g2[2].index }
                b_lbls = { g1[1].label, g1[2].label, g2[1].label, g2[2].label }
                b_h = "Two Pair"
            end
        end
        -- 3) Lowest Pair (2 cards) to farm Pair level safely
        if not b_idx and (target_h == "Pair" or target_h == "High Card" or target_h == "Two Pair" or target_h == "Full House") then
            local best_r, best_g = 99, nil
            for rid, grp in pairs(by_rank) do
                if #grp >= 2 and rid < best_r then best_r = rid; best_g = grp end
            end
            if best_g then
                b_idx = { best_g[1].index, best_g[2].index }
                b_lbls = { best_g[1].label, best_g[2].label }
                b_h = "Pair"
            end
        end
        -- 4) Lowest single card if main is High Card
        if not b_idx and target_h == "High Card" then
            local best_c = nil
            for _, c in ipairs(hand) do
                if not c.hidden and not is_val_card(c) and (not best_c or (c.id or 99) < (best_c.id or 99)) then
                    best_c = c
                end
            end
            if best_c then
                b_idx = { best_c.index }
                b_lbls = { best_c.label }
                b_h = "High Card"
            end
        end
        -- Only proactively trigger when not risking lethal failure.
        if b_idx and (not must_fish_bigger or (b_h == target_h and discards_left >= 2)) then
            local b_zh = HAND_ZH[b_h] or b_h
            out.burnt_discard = { hand = b_h, hand_zh = b_zh, indices = b_idx, labels = b_lbls }
            out.joker_action_tips = out.joker_action_tips or {}
            table.insert(out.joker_action_tips, 1, string.format("🔥 烧焦小丑免费升级：首弃「%s」（%s），直接把「%s」升 1 级！", table.concat(b_lbls, " "), b_zh, b_zh))
        end
    end

    local req_avg = out.pass_estimate and out.pass_estimate.required_average or 0
    local deck_rem = tonumber(deck_info and deck_info.deck_total) or 0
    local mc_cur_opt, mc_play_opt = nil, nil
    if mc and mc.options then
        for _, opt in ipairs(mc.options) do
            if opt.action == "play" and not mc_play_opt then mc_play_opt = opt end
            if opt.action ~= "play" and (not mc_cur_opt or opt.avg_total > mc_cur_opt.avg_total) then mc_cur_opt = opt end
        end
    end
    local mc_prefers_play_tie = (mc and mc.enabled and mc.best_action == "play"
        and mc_play_opt and mc_cur_opt
        and (mc_play_opt.win_prob >= mc_cur_opt.win_prob - 1e-9)
        and (mc_play_opt.avg_total >= mc_cur_opt.avg_total))
    if #best_plays == 0 then
        if discards_left > 0 and deck_rem > 0 then
            out.recommended_action = "discard"
            out.recommended_reason = "当前没有合法可出牌型，请弃牌换牌"
        else
            out.recommended_action = "play"
            out.recommended_reason = (deck_rem <= 0) and "牌库已空，无法补牌，请直接出牌" or "当前没有合法可出牌型且无弃牌"
        end
    elseif deck_rem <= 0 then
        out.recommended_action = "play"
        out.recommended_reason = "牌库已空（0 张），严禁再弃牌！直接出最佳牌抢分"
    elseif out.burnt_discard and not (remaining_need > 0 and top_score >= remaining_need and out.burnt_discard.hand ~= most_played_hand) then
        -- Even when clearing easily, taking a free Burnt Joker planet upgrade on our main hand is huge EV!
        if out.burnt_discard.hand == most_played_hand or not must_fish_bigger then
            out.recommended_action = "discard"
            out.recommended_reason = string.format("烧焦小丑就绪：先弃 %s 免费把「%s」永久升 1 级！", table.concat(out.burnt_discard.labels, " "), out.burnt_discard.hand_zh)
        end
    elseif remaining_need > 0 and top_score >= remaining_need then
        out.recommended_action = "play"
        out.recommended_reason = "本手估算可直接过关，省下弃牌" .. pen_note
    elseif must_fish_bigger and urgent then
        out.recommended_action = "use_consumable"
        out.recommended_reason = string.format("每手至少需 %d 分（当前仅 %d），先用消耗品凑大牌型/补战力！", req_avg, top_score)
    elseif must_fish_bigger and draw and deck_rem >= 1
           and not (hands >= 2 and mc_prefers_play_tie and mc_play_opt.avg_total > mc_cur_opt.avg_total * 1.15) then
        out.recommended_action = draw.action_mode == "hand_as_discard" and "hand_as_discard" or "discard"
        out.recommended_reason = draw.action_mode == "hand_as_discard"
            and string.format("每手至少需 %d 分（当前仅 %d），已无弃牌但剩 %d 手：选废牌点蓝色「出牌」过牌抢大牌型（不是点弃牌！）", req_avg, top_score, hands)
            or string.format("每手至少需 %d 分（当前仅 %d），连打小牌必死！先弃牌追%s", req_avg, top_score, draw.type or "大牌")
    elseif must_fish_bigger and discards_left > 0 and deck_rem >= 5
           and not (hands >= 2 and mc_prefers_play_tie)
           and not (hands >= 2 and top_score >= req_avg * 0.65) then
        out.recommended_action = "discard"
        out.recommended_reason = string.format("每手至少需 %d 分（当前仅 %d），牌库剩 %d 张、剩 %d 次弃牌，弃杂牌换大牌型", req_avg, top_score, deck_rem, discards_left)
    elseif (tonumber(G and G.GAME and G.GAME.round_resets and G.GAME.round_resets.ante) or 9) == 1
           and (jmeta and jmeta.combat_joker_count or 0) == 0
           and hands >= 4 and discards_left >= 2 and deck_rem >= 16 and draw
           and draw.action_mode == "discard" and (tonumber(draw.prob) or 0) >= 0.50
           and top_score < remaining_need then
        out.recommended_action = "discard"
        out.recommended_reason = string.format("底注1冲经济：有 %.0f%% 概率听成%s，弃牌搏一手秒杀多赚出牌奖金！", (tonumber(draw.prob) or 0) * 100, draw.type or "大牌")
    else
        out.recommended_action = "play"
        if must_fish_bigger and mc_prefers_play_tie then
            out.recommended_reason = string.format("无明确听牌，蒙特卡洛评估直接出牌均分更高（%d vs 弃牌 %d），保牌库先抢分", mc_play_opt.avg_total, mc_cur_opt.avg_total)
        elseif must_fish_bigger and deck_rem < 5 then
            out.recommended_reason = string.format("牌库仅剩 %d 张，避免抽干无牌可出，先直接出最佳牌抢分", deck_rem)
        else
            out.recommended_reason = "按当前手牌稳步可过，默认直接出牌省弃牌" .. pen_note
        end
    end

    -- Let multi-turn Monte-Carlo refine decisions only when it has a solid edge.
    -- When already on pace (`play` and not `must_fish_bigger`), require >=10 trials,
    -- <90% play clear rate, and >=20% win-prob gain (or >=38% with Green Joker) before overriding play -> discard.
    if mc and mc.iterations >= 8 and deck_rem > 0 and not out.burnt_discard and not (must_fish_bigger and urgent) and not (remaining_need > 0 and top_score >= remaining_need) then
        local cur_wp = nil
        local cur_avg = 0
        for _, opt in ipairs(mc.options or {}) do
            if opt.action == out.recommended_action then
                cur_wp = opt.win_prob
                cur_avg = opt.avg_total or 0
                break
            end
        end
        local switching_play_to_discard = (out.recommended_action == "play" and mc.best_action ~= "play" and not must_fish_bigger)
        local min_trials = switching_play_to_discard and 10 or 8
        local min_edge = switching_play_to_discard and (has_green_joker and 0.38 or 0.20) or 0.08
        local play_already_safe = (switching_play_to_discard and cur_wp ~= nil and cur_wp >= 0.90)
        local revert_blind_discard_to_play = (out.recommended_action ~= "play" and mc.best_action == "play"
            and hands >= 2 and cur_wp ~= nil and math.abs(mc.best_win_prob - cur_wp) <= 1e-9
            and (mc.best_avg_total or 0) > cur_avg)
        if revert_blind_discard_to_play then
            mc.overrides_heuristic = true
            out.recommended_action = "play"
            out.recommended_reason = string.format("蒙特卡洛(%d局)：无须盲弃，直接出牌均分更高（%d vs %d），保牌库先抢分",
                mc.iterations, mc.best_avg_total or 0, cur_avg)
        elseif cur_wp ~= nil and mc.iterations >= min_trials and mc.best_action ~= out.recommended_action
           and not play_already_safe
           and (mc.best_win_prob - cur_wp) >= min_edge
           and not (mc.best_action == "play" and top_is_ox) then
            mc.overrides_heuristic = true
            out.recommended_action = mc.best_action
            out.recommended_reason = string.format("蒙特卡洛(%d局)：%s 过关率 %.0f%%（比原策略高 %.0f%%）",
                mc.iterations, mc.best_label, mc.best_win_prob * 100, (mc.best_win_prob - cur_wp) * 100)
        end
    end
    return out
end

local function build_snapshot()
    if not G or not G.GAME then return nil end
    if next(STATE_MAP) == nil then init_state_map() end

    local strict_visible_only = load_prefs().strict_visible_only and true or false
    local state_name = STATE_MAP[G.STATE] or tostring(G.STATE)
    local game = G.GAME
    local gctx = collect_game_context(game)
    local ante = (game.round_resets and game.round_resets.ante) or 1
    local round = game.round or 0
    local dollars = game.dollars or 0
    local bankrupt_at = tonumber(game.bankrupt_at or 0) or 0
    local budget_limit = dollars - bankrupt_at
    local cr = game.current_round or {}
    local reroll_cost = tonumber(cr.reroll_cost or 0) or 0
    local hands_left = cr.hands_left or 0
    local hands_played = cr.hands_played or 0
    local discards_left = cr.discards_left or 0
    local discards_used = cr.discards_used or 0
    local chips_scored = game.chips or 0
    local most_played_hand = (cr.most_played_poker_hand and tostring(cr.most_played_poker_hand)) or ""
    local most_played_hand_zh = most_played_hand ~= "" and (HAND_ZH[most_played_hand] or most_played_hand) or ""

    local blind_obj = game.blind
    local blind_name = (blind_obj and blind_obj.name) or ""
    local blind_chips = (blind_obj and blind_obj.chips) or 0
    local boss_key = (blind_obj and blind_obj.config and blind_obj.config.blind and blind_obj.config.blind.key) or ""
    local blind_disabled = (blind_obj and blind_obj.disabled) and true or false
    local must_play_5 = (boss_key == "bl_psychic" and not blind_disabled)
    local flint_active = (not blind_disabled and boss_key == "bl_flint")

    local forbidden_hands, only_hand = {}, nil
    if not blind_disabled and blind_obj then
        if boss_key == "bl_eye" and type(blind_obj.hands) == "table" then
            for hname, used in pairs(blind_obj.hands) do
                if used then forbidden_hands[hname] = true end
            end
        elseif boss_key == "bl_mouth" and blind_obj.only_hand ~= nil and blind_obj.only_hand ~= "" then
            only_hand = tostring(blind_obj.only_hand)
            for hname, _ in pairs(game.hands or {}) do
                if hname ~= only_hand then forbidden_hands[hname] = true end
            end
        end
    end
    local forbidden_list, forbidden_zh = {}, {}
    for hname, used in pairs(forbidden_hands) do
        if used then
            forbidden_list[#forbidden_list + 1] = hname
            forbidden_zh[#forbidden_zh + 1] = HAND_ZH[hname] or hname
        end
    end
    table.sort(forbidden_list)
    table.sort(forbidden_zh)

    local hand_levels = {}
    if game.hands then
        for hname, h in pairs(game.hands) do
            hand_levels[hname] = {
                level = tonumber(h.level or 1) or 1,
                chips = tonumber(h.chips or 0) or 0,
                mult = tonumber(h.mult or 1) or 1,
                played = tonumber(h.played or 0) or 0,
                played_this_round = tonumber(h.played_this_round or 0) or 0,
                visible = h.visible and true or false,
            }
        end
    end

    local hand, hidden_cards = {}, 0
    if G.hand and G.hand.cards then
        for i, c in ipairs(G.hand.cards) do
            local ec = extract_card(c, i, strict_visible_only)
            if ec.facing_back then hidden_cards = hidden_cards + 1 end
            hand[#hand + 1] = ec
        end
    end

    local deck_info = collect_deck_info(strict_visible_only)
    local jokers, jmeta = collect_jokers_info(state_name, dollars, discards_used, discards_left, {
        hands_played = hands_played,
        most_played_hand = most_played_hand,
        hand_levels = hand_levels,
        ante = ante,
        deck_wilds = deck_info.deck_wilds,
        deck_total = deck_info.deck_total,
    })
    jmeta.deck_wilds = deck_info.deck_wilds
    jmeta.deck_total = deck_info.deck_total
    local consumables, consumable_limit = collect_consumables()
    local function compute_archetype_and_pivot(jokers_list, hl, dinfo, g_ctx, uboss, main_h, ante_n, j_meta)
        local suit_max = 0
        if dinfo and dinfo.deck_suits then
            for _, cnt in pairs(dinfo.deck_suits) do
                if cnt > suit_max then suit_max = cnt end
            end
        end
        local deck_n = math.max(1, (dinfo and dinfo.deck_total) or 52)
        local face_cnt, kq_cnt, low_cnt, max_rank_cnt = 0, 0, 0, 0
        if dinfo and dinfo.deck_ranks then
            for rl, cnt in pairs(dinfo.deck_ranks) do
                if cnt > max_rank_cnt then max_rank_cnt = cnt end
                if rl == "J" or rl == "Q" or rl == "K" then face_cnt = face_cnt + cnt end
                if rl == "K" or rl == "Q" then kq_cnt = kq_cnt + cnt end
                if rl == "2" or rl == "3" or rl == "4" or rl == "5" then low_cnt = low_cnt + cnt end
            end
        end
        local has_luchador = j_meta and (j_meta.joker_keys["j_luchador"] or j_meta.joker_keys["j_chicot"])
        local has_reroll_boss = false
        if g_ctx and g_ctx.used_vouchers then
            for _, v in ipairs(g_ctx.used_vouchers) do
                if v == "v_directors_cut" or v == "v_retcon" then has_reroll_boss = true; break end
            end
        end
        local jkeys = (j_meta and j_meta.joker_keys) or {}

        local scores = {}
        for aid, ainfo in pairs(ARCHETYPE_INFO) do
            local s = 0
            local matched_jokers = {}
            for _, j in ipairs(jokers_list or {}) do
                local w = ainfo.jokers[j.key]
                if w then
                    s = s + w * 4
                    matched_jokers[#matched_jokers + 1] = j.name
                end
            end
            local th = hl and hl[ainfo.target_hand]
            if th then
                s = s + math.max(0, (tonumber(th.level) or 1) - 1) * 4
                s = s + math.min(8, (tonumber(th.played) or 0)) * 0.8
            end
            if aid == "flush" then
                local ratio = suit_max / deck_n
                if ratio >= 0.40 then s = s + 10 elseif ratio >= 0.30 then s = s + 4 end
                if (dinfo and dinfo.deck_wilds or 0) >= 3 then s = s + 5 end
            elseif aid == "held_in_hand" then
                if kq_cnt / deck_n >= 0.25 then s = s + 8 end
            elseif aid == "face_retrigger" then
                if face_cnt / deck_n >= 0.32 then s = s + 6 end
            elseif aid == "low_retrigger" then
                if low_cnt / deck_n >= 0.38 then s = s + 6 end
            elseif aid == "big_rank" then
                if max_rank_cnt >= 6 then s = s + 8 elseif max_rank_cnt >= 5 then s = s + 4 end
            elseif aid == "straight" then
                if not jkeys["j_shortcut"] and not jkeys["j_four_fingers"] then s = s - 6 end
            elseif aid == "pair_hc" then
                s = s + 3
            end
            local boss_penalty = 0
            if not has_luchador and not has_reroll_boss then
                if uboss == "bl_plant" and aid == "face_retrigger" then boss_penalty = 12
                elseif (uboss == "bl_club" or uboss == "bl_goad" or uboss == "bl_window" or uboss == "bl_head") and aid == "flush" and not jkeys["j_smeared"] then
                    boss_penalty = 6
                elseif uboss == "bl_needle" and (aid == "pair_hc" or aid == "two_pair") then
                    boss_penalty = 2
                end
            end
            s = s - boss_penalty
            scores[#scores + 1] = {
                id = aid,
                name = ainfo.name,
                target_hand = ainfo.target_hand,
                target_hand_zh = HAND_ZH[ainfo.target_hand] or ainfo.target_hand,
                score = math.floor(s + 0.5),
                matched = matched_jokers,
                boss_countered = (boss_penalty >= 6),
            }
        end
        table.sort(scores, function(a, b)
            if a.score ~= b.score then return a.score > b.score end
            return a.id < b.id
        end)

        local top = scores[1]
        local cur_arch = nil
        if main_h and main_h ~= "" then
            for _, a in ipairs(scores) do
                if a.target_hand == main_h then cur_arch = a; break end
            end
        end
        local drop_candidates = {}
        local seen_drop = {}
        local function drop_keep_score(j)
            if j.eternal then return 999 end
            local ks = 0
            if CORE_KEEP_KEYS[j.key] or j.edition == "Negative" then ks = ks + 30 end
            if j.is_xmult and not j.is_dead_xmult then ks = ks + 20 end
            if j.edition == "Polychrome" then ks = ks + 15 end
            if PACK_SCALING_KEYS[j.key] and (j.stats or "") ~= "" then ks = ks + 12 end
            if top then
                local ainfo = ARCHETYPE_INFO[top.id]
                if ainfo and ainfo.jokers[j.key] then ks = ks + ainfo.jokers[j.key] * 4 end
            end
            return ks
        end
        for i = 1, #jokers_list do
            local ji = jokers_list[i]
            for k = i + 1, #jokers_list do
                local jk = jokers_list[k]
                for _, rule in ipairs(SYNERGY_RULES) do
                    if rule[3] <= -8 and ((ji.key == rule[1] and jk.key == rule[2]) or (ji.key == rule[2] and jk.key == rule[1])) then
                        local si, sk = drop_keep_score(ji), drop_keep_score(jk)
                        local victim = (si < sk) and ji or jk
                        if not victim.eternal and not seen_drop[victim.name] then
                            seen_drop[victim.name] = true
                            drop_candidates[#drop_candidates + 1] = { name = victim.name, reason = rule[4] }
                        end
                    end
                end
            end
            if not ji.eternal then
                local req = HAND_TYPE_JOKER_REQ[ji.key]
                if top and req and req ~= top.target_hand and top.score >= 14 and not seen_drop[ji.name] then
                    local ok_pair = (top.target_hand == "Two Pair" and req == "Pair")
                        or (top.target_hand == "Full House" and (req == "Pair" or req == "Two Pair" or req == "Three of a Kind"))
                    if not ok_pair then
                        seen_drop[ji.name] = true
                        drop_candidates[#drop_candidates + 1] = { name = ji.name, reason = "与目标流派「" .. top.name .. "」不搭" }
                    end
                end
            end
        end

        local should_pivot = false
        local reason = ""
        if top then
            if top.boss_countered then
                should_pivot = true
                local alt = (scores[2] and not scores[2].boss_countered) and scores[2] or scores[3]
                if alt and not alt.boss_countered and alt.score >= top.score - 14 then
                    reason = string.format("即将撞Boss克制「%s」，优先找重随/摔跤手或临时转「%s」（目标：%s）", top.name, alt.name, alt.target_hand_zh)
                    top = alt
                else
                    reason = string.format("即将撞Boss克制「%s」，强烈建议拿导演剪辑版/摔跤手或临时改打非克制牌型", top.name)
                end
            elseif cur_arch and top.id ~= cur_arch.id and top.score >= 12 and (top.score - cur_arch.score) >= 8 and ante_n <= 6 then
                should_pivot = true
                reason = string.format("小丑组合更适配「%s」（适配%d vs 原%d），建议转型改升「%s」",
                    top.name, top.score, cur_arch.score, top.target_hand_zh)
            elseif #drop_candidates > 0 and #jokers_list >= 4 then
                should_pivot = true
                reason = string.format("当前有冲突/不搭小丑「%s」（%s），建议替换强化「%s」",
                    drop_candidates[1].name, drop_candidates[1].reason, top.name)
            end
        end

        local report = {
            top_id = top and top.id or "pair_hc",
            top_name = top and top.name or "高牌/对子稳健流",
            top_score = top and top.score or 0,
            target_hand = top and top.target_hand or "Pair",
            target_hand_zh = top and top.target_hand_zh or "对子",
            rankings = { scores[1], scores[2], scores[3] },
        }
        local pivot = {
            should_pivot = should_pivot,
            target_hand = report.target_hand,
            target_hand_zh = report.target_hand_zh,
            reason = reason,
            drop_candidates = drop_candidates,
        }
        return report, pivot
    end

    local ub_pre = (game.round_resets and game.round_resets.blind_choices and game.round_resets.blind_choices.Boss) and tostring(game.round_resets.blind_choices.Boss) or ""
    local arch_report, pivot_advice = compute_archetype_and_pivot(jokers, hand_levels, deck_info, gctx, ub_pre, most_played_hand, ante, jmeta)
    local binfo = collect_blind_info(state_name, game, ante, jmeta.combat_joker_count, gctx.owned_tags, {
        used_vouchers = gctx.used_vouchers,
        joker_keys = jmeta.joker_keys,
        dollars = dollars,
        most_played_hand = most_played_hand,
        hand_levels = hand_levels,
        arch_id = arch_report and arch_report.top_id or "",
    })
    local max_suit_cnt = 0
    if deck_info and deck_info.deck_suits then
        for _, sc in pairs(deck_info.deck_suits) do
            if sc > max_suit_cnt then max_suit_cnt = sc end
        end
    end
    local suit_ratio = max_suit_cnt / math.max(1, (deck_info and deck_info.deck_total) or 52)
    local enhanced_count, steel_count = 0, 0
    if G.playing_cards then
        for _, pc in ipairs(G.playing_cards) do
            local nm = pc and pc.ability and pc.ability.name
            if nm and nm ~= "Default Base" then enhanced_count = enhanced_count + 1 end
            if nm == "Steel Card" then steel_count = steel_count + 1 end
        end
    end
    local shop, free_j, free_c = collect_shop_info(state_name, budget_limit, dollars, jokers, consumables, jmeta.joker_limit, consumable_limit, jmeta, most_played_hand, {
        ante = ante,
        is_plasma = gctx.is_plasma,
        deck_wilds = deck_info.deck_wilds,
        deck_total = deck_info.deck_total,
        upcoming_boss = binfo.upcoming_boss,
        pivot_target_hand = pivot_advice.target_hand,
        hand_levels = hand_levels,
        suit_ratio = suit_ratio,
        enhanced_count = enhanced_count,
        steel_count = steel_count,
    })
    local pack_choices, pack_size, pack_cards, pack_advice = collect_pack_info(state_name, game, jokers, jmeta, hand_levels, dollars, ante, free_j, free_c, gctx.is_plasma, most_played_hand)
    local shop_priority_tip, interest_floor, cash_overflow = build_shop_strategy(
        state_name, ante, dollars, budget_limit, jokers, jmeta, shop, free_j, most_played_hand, most_played_hand_zh, hand_levels, gctx, binfo.upcoming_boss
    )
    local hres = (state_name == "SELECTING_HAND")
        and analyze_selecting_hand(hand, hand_levels, must_play_5, forbidden_hands, boss_key, blind_disabled, blind_chips, chips_scored, hands_left, discards_left, dollars, flint_active, most_played_hand, most_played_hand_zh, jmeta, consumables, free_j, deck_info, gctx)
        or { best_plays = {}, draw_advice = nil, mc_lookahead = nil, boss_warnings = {}, card_order_tip = "", hold_tip = "", consumable_tips = {}, pass_estimate = nil, recommended_action = "play", recommended_reason = "" }

    return {
        timestamp = os.time(),
        state = state_name,
        ante = ante,
        round = round,
        deck_name = gctx.deck_name,
        deck_key = gctx.deck_key,
        is_plasma = gctx.is_plasma,
        stake = gctx.stake,
        win_ante = gctx.win_ante,
        used_vouchers = gctx.used_vouchers,
        has_observatory = gctx.has_observatory,
        owned_tags = gctx.owned_tags,
        round_targets = gctx.round_targets,
        dollars = dollars,
        bankrupt_at = bankrupt_at,
        budget_limit = budget_limit,
        reroll_cost = reroll_cost,
        cash_overflow = cash_overflow,
        hands_left = hands_left,
        hands_played = hands_played,
        discards_left = discards_left,
        discards_used = discards_used,
        burnt_ready = jmeta.burnt_ready,
        chips = chips_scored,
        blind_name = blind_name,
        blind_zh = translate_boss(boss_key),
        blind_chips = blind_chips,
        boss_key = boss_key,
        blind_disabled = blind_disabled,
        must_play_5 = must_play_5,
        forbidden_hands = forbidden_list,
        forbidden_hand_zh = forbidden_zh,
        only_hand = only_hand or "",
        only_hand_zh = only_hand and (HAND_ZH[only_hand] or only_hand) or "",
        most_played_hand = most_played_hand,
        most_played_hand_zh = most_played_hand_zh,
        boss_warnings = hres.boss_warnings,
        flint_active = flint_active,
        strict_visible_only = strict_visible_only,
        hidden_cards = hidden_cards,
        joker_limit = jmeta.joker_limit,
        consumable_limit = consumable_limit,
        free_joker_slots = free_j,
        free_consumable_slots = free_c,
        jokers = jokers,
        combat_joker_count = jmeta.combat_joker_count,
        joker_order_tip = jmeta.joker_order_tip,
        card_order_tip = hres.card_order_tip,
        hold_tip = hres.hold_tip,
        consumable_tips = hres.consumable_tips,
        joker_action_tips = hres.joker_action_tips,
        farm_safe = hres.farm_safe,
        recommended_action = hres.recommended_action,
        recommended_reason = hres.recommended_reason,
        blind_advice = binfo.blind_advice,
        boss_reroll_recommended = binfo.boss_reroll_recommended,
        boss_reroll_reason = binfo.boss_reroll_reason,
        burnt_discard = hres.burnt_discard,
        skip_risk = binfo.skip_risk,
        shop_priority_tip = shop_priority_tip,
        archetype_report = arch_report,
        pivot_advice = pivot_advice,
        interest_floor = interest_floor,
        unmodeled_jokers = jmeta.unmodeled_jokers,
        pass_estimate = hres.pass_estimate,
        consumables = consumables,
        hand = hand,
        deck_total = deck_info.deck_total,
        deck_suits = deck_info.deck_suits,
        deck_wilds = deck_info.deck_wilds,
        deck_ranks = deck_info.deck_ranks,
        upcoming_boss = binfo.upcoming_boss,
        upcoming_boss_zh = binfo.upcoming_boss_zh,
        shop = shop,
        blind_choices = binfo.blind_choices,
        active_blind = binfo.active_blind,
        hand_levels = hand_levels,
        best_plays = hres.best_plays,
        draw_advice = hres.draw_advice,
        mc_lookahead = hres.mc_lookahead,
        pack_kind = PACK_STATES[state_name] and state_name or "",
        pack_kind_zh = PACK_ZH[state_name] or "",
        pack_choices = pack_choices,
        pack_size = pack_size,
        pack_cards = pack_cards,
        pack_advice = pack_advice,
        last_verification = last_verification,
        hot_reload_error = last_reload_error,
    }
end

local function make_signature(s)
    local h_parts = {}
    for _, c in ipairs(s.hand) do
        h_parts[#h_parts + 1] = c.label .. c.enhancement .. c.edition
            .. (c.debuff and "D" or "") .. (c.hidden and "H" or "")
            .. ":" .. tostring(c.perma_bonus or 0)
    end
    local j_parts = {}
    for _, j in ipairs(s.jokers) do
        j_parts[#j_parts + 1] = tostring(j.key or "") .. ":" .. j.name .. ":" .. j.edition
            .. ":" .. tostring(j.stats or "") .. ":" .. tostring(j.sell_cost or "")
    end
    local sh_parts = {}
    for _, it in ipairs(s.shop) do sh_parts[#sh_parts + 1] = it.name .. ":" .. it.cost end
    local p_parts = {}
    for _, it in ipairs(s.pack_cards or {}) do
        p_parts[#p_parts + 1] = (it.display or it.name or "?") .. ":" .. tostring(it.index or "")
    end
    local co_parts = {}
    for _, it in ipairs(s.consumables or {}) do
        co_parts[#co_parts + 1] = tostring(it.key or "") .. ":" .. tostring(it.name or "")
    end
    local hl_parts = {}
    for hname, h in pairs(s.hand_levels or {}) do
        hl_parts[#hl_parts + 1] = hname .. ":" .. tostring(h.level or 1) .. ":" .. tostring(h.played or 0)
    end
    table.sort(hl_parts)
    local bc_parts = {}
    for _, b in ipairs(s.blind_choices or {}) do
        bc_parts[#bc_parts + 1] = tostring(b.kind or "") .. ":" .. tostring(b.blind_key or "")
            .. ":" .. tostring(b.chips or 0) .. ":" .. tostring(b.tag or "")
            .. ":" .. tostring(b.state or "") .. ":" .. tostring(b.available and 1 or 0)
    end
    local lv = s.last_verification
    local lv_key = lv and (tostring(lv.predicted) .. ":" .. tostring(lv.actual) .. ":" .. tostring(lv.at or 0)) or ""
    local rt = s.round_targets or {}
    return table.concat({
        s.state, s.ante, s.round, tostring(s.deck_key or ""), tostring(s.stake or 1),
        s.dollars, tostring(s.bankrupt_at or 0), tostring(s.reroll_cost or 0), s.hands_left, s.discards_left,
        s.chips, s.blind_name, s.blind_chips, s.deck_total,
        tostring(s.strict_visible_only and 1 or 0),
        tostring(s.has_observatory and 1 or 0),
        tostring(rt.ancient_suit or ""), tostring(rt.idol_suit or ""), tostring(rt.idol_rank or ""),
        tostring(rt.mail_rank or ""), tostring(rt.castle_suit or ""), tostring(rt.to_do_hand or ""),
        tostring(s.boss_key or ""), tostring(s.only_hand or ""),
        tostring(s.flint_active and 1 or 0),
        tostring(s.most_played_hand or ""),
        table.concat(s.forbidden_hands or {}, ","),
        tostring(s.joker_limit or 0), tostring(s.consumable_limit or 0),
        tostring(s.free_joker_slots or 0), tostring(s.free_consumable_slots or 0),
        tostring(s.hands_played or 0), tostring(s.discards_used or 0),
        tostring(s.burnt_ready and 1 or 0), tostring(s.must_play_5 and 1 or 0),
        tostring(s.upcoming_boss or ""),
        tostring(s.pack_choices or 0), tostring(s.pack_size or 0),
        table.concat(h_parts, ","),
        table.concat(j_parts, ","),
        table.concat(sh_parts, ","),
        table.concat(p_parts, ","),
        table.concat(co_parts, ","),
        table.concat(hl_parts, ","),
        table.concat(bc_parts, ","),
        tostring(s.active_blind and s.active_blind.kind or ""),
        lv_key,
    }, "|")
end

-- Predict the exact hand that is currently being scored, using the same local
-- model the HUD used before the play. This is only for post-hand verification.
local function predict_current_play()
    if not G or not G.play or not G.play.cards or #G.play.cards == 0 then return nil end
    local played = {}
    for i, c in ipairs(G.play.cards) do
        played[#played + 1] = extract_card(c, i)
    end
    if #played == 0 then return nil end
    local all = {}
    for _, c in ipairs(played) do all[#all + 1] = c end
    if G.hand and G.hand.cards then
        for i, c in ipairs(G.hand.cards) do
            all[#all + 1] = extract_card(c, 1000 + i)
        end
    end
    local hand_levels = {}
    local use_pre_play = (pre_play ~= nil)
    if G.GAME and G.GAME.hands then
        for hname, h in pairs(G.GAME.hands) do
            local ptr = tonumber(h.played_this_round or 0) or 0
            if use_pre_play and pre_play.counts and pre_play.counts[hname] ~= nil then
                ptr = pre_play.counts[hname]
            end
            hand_levels[hname] = {
                level = tonumber(h.level or 1) or 1,
                chips = tonumber(h.chips or 0) or 0,
                mult = tonumber(h.mult or 1) or 1,
                played = tonumber(h.played or 0) or 0,
                played_this_round = ptr,
                visible = h.visible and true or false,
            }
        end
    end
    local cr = (G.GAME and G.GAME.current_round) or {}
    local bid = G.GAME and G.GAME.blind
    local bkey = bid and bid.config and bid.config.blind and bid.config.blind.key or ""
    -- Detect whether G.FUNCS.evaluate_play() has already incremented played
    -- and executed context.before for this hand so we never double-count them.
    local before_done = false
    if use_pre_play and pre_play.total_played ~= nil then
        local cur_total = 0
        if G.GAME and G.GAME.hands then
            for _, h in pairs(G.GAME.hands) do
                cur_total = cur_total + (tonumber(h.played or 0) or 0)
            end
        end
        if cur_total > pre_play.total_played then before_done = true end
    end
    local obs_on = (G.GAME and type(G.GAME.used_vouchers) == "table" and G.GAME.used_vouchers["v_observatory"]) and true or false
    local obs_planets = {}
    if obs_on and G.consumeables and type(G.consumeables.cards) == "table" then
        for _, c in ipairs(G.consumeables.cards) do
            if c and not c.debuff and c.ability and c.ability.set == "Planet" then
                local ht = c.ability.consumeable and c.ability.consumeable.hand_type
                if ht and ht ~= "" then
                    local hts = tostring(ht)
                    obs_planets[hts] = (obs_planets[hts] or 0) + 1
                end
            end
        end
    end
    local result = score_combo(played, all, hand_levels, G.jokers and G.jokers.cards or nil, {
        discards_left = tonumber(cr.discards_left or 0) or 0,
        dollars = tonumber(G.GAME and G.GAME.dollars or 0) or 0,
        deck_total = (G.deck and G.deck.cards and #G.deck.cards) or 0,
        joker_limit = (G.jokers and G.jokers.config and G.jokers.config.card_limit) or 5,
        hands_left = use_pre_play and pre_play.hands_left or (tonumber(cr.hands_left or 0) or 0),
        preview = use_pre_play,
        before_done = before_done,
        has_observatory = obs_on,
        consumable_planets = obs_planets,
        flint_active = (bkey == "bl_flint" and bid and not bid.disabled) and true or false,
        is_plasma = (G.GAME and G.GAME.selected_back and ((G.GAME.selected_back.effect and G.GAME.selected_back.effect.center and G.GAME.selected_back.effect.center.key) == "b_plasma" or G.GAME.selected_back.name == "Plasma Deck")) and true or false,
        round_targets = {
            ancient_suit = (cr.ancient_card and cr.ancient_card.suit and tostring(cr.ancient_card.suit)) or "",
            idol_rank = (cr.idol_card and cr.idol_card.rank and tostring(cr.idol_card.rank)) or "",
            idol_suit = (cr.idol_card and cr.idol_card.suit and tostring(cr.idol_card.suit)) or "",
        },
        starting_deck_size = tonumber(G.GAME and G.GAME.starting_deck_size or 52) or 52,
        playing_cards_count = (G.playing_cards and #G.playing_cards) or 52,
        tarots_used = (G.GAME and G.GAME.consumeable_usage_total and tonumber(G.GAME.consumeable_usage_total.tarot)) or 0,
    })
    local labels = {}
    for _, c in ipairs(played) do labels[#labels + 1] = c.label end
    return result, labels, before_done
end

-- Runs every frame. While HAND_PLAYED, samples the game's own displayed
-- current_hand.chips/mult/chip_total (including joker/edition effects) and
-- compares the final value with the local model after the hand completes.
local function update_play_tracker()
    if not (G and G.STATES) then return end
    if G.STATE == G.STATES.MENU or (G.STATES.GAME_OVER and G.STATE == G.STATES.GAME_OVER) then
        play_tracker = nil
        last_verification = nil
        pre_play = nil
        return
    end
    -- Remember pre-play values for deterministic timing effects (Card Sharp,
    -- Dusk). The game increments played_this_round and decrements hands_left
    -- before the scoring animation, so reading them at HAND_PLAYED directly
    -- would mis-evaluate those effects.
    if G.STATES.SELECTING_HAND and G.STATE == G.STATES.SELECTING_HAND and G.GAME and G.GAME.hands then
        local counts = {}
        local total_played = 0
        for hname, h in pairs(G.GAME.hands) do
            counts[hname] = tonumber(h.played_this_round or 0) or 0
            total_played = total_played + (tonumber(h.played or 0) or 0)
        end
        local cr = G.GAME.current_round or {}
        pre_play = {
            hands_left = tonumber(cr.hands_left or 0) or 0,
            counts = counts,
            total_played = total_played,
        }
    end
    local in_hand_played = G.STATE == G.STATES.HAND_PLAYED
    if not in_hand_played then
        if play_tracker then
            local actual = tonumber(play_tracker.ui_total) or 0
            if actual <= 0 then actual = tonumber(play_tracker.live_total) or 0 end
            if play_tracker.predicted and actual > 0 then
                actual = math.floor(actual + 0.5)
                last_verification = {
                    predicted = play_tracker.predicted,
                    actual = actual,
                    diff = actual - play_tracker.predicted,
                    pred_chips = play_tracker.pred_chips or 0,
                    pred_mult = play_tracker.pred_mult or 0,
                    hand = play_tracker.hand_zh or "",
                    cards = play_tracker.cards or {},
                    chips = play_tracker.live_chips or 0,
                    mult = play_tracker.live_mult or 0,
                    jokers = play_tracker.joker_diag or {},
                    boss_key = play_tracker.boss_key or "",
                    dollars = play_tracker.dollars or 0,
                    discards_left = play_tracker.discards_left or 0,
                    deck_total = play_tracker.deck_total or 0,
                    before_done = play_tracker.before_done and true or false,
                    unmodeled = unmodeled_scoring_jokers(),
                    at = os.time(),
                }
                pcall(function()
                    local lf = io.open(VERIFY_LOG_PATH, "a")
                    if lf then
                        lf:write(to_json(last_verification) .. "\n")
                        lf:close()
                    end
                end)
            end
            play_tracker = nil
        end
        return
    end

    local function snapshot_joker_diag()
        local out = {}
        if G.jokers and G.jokers.cards then
            for _, jc in ipairs(G.jokers.cards) do
                local a = jc.ability or {}
                local ed = jc.edition and (jc.edition.polychrome and "P" or (jc.edition.holo and "H" or (jc.edition.foil and "F" or (jc.edition.negative and "N" or "")))) or ""
                out[#out + 1] = string.format("%s:%s:m%s:c%s:x%s",
                    joker_key(jc), ed,
                    tostring(a.mult or 0),
                    tostring((type(a.extra) == "table" and a.extra.chips) or a.chips or 0),
                    tostring(a.x_mult or a.Xmult or 1))
            end
        end
        return out
    end

    local play_n = (G.play and G.play.cards and #G.play.cards) or 0
    if not play_tracker then
        local result, labels, bdone = predict_current_play()
        local cr = (G.GAME and G.GAME.current_round) or {}
        local bid = G.GAME and G.GAME.blind
        local bkey = bid and bid.config and bid.config.blind and bid.config.blind.key or ""
        play_tracker = {
            predicted = result and result.score or nil,
            pred_chips = result and result.chips or 0,
            pred_mult = result and result.mult or 0,
            card_count = play_n,
            hand_zh = result and result.hand_zh or "",
            cards = labels or {},
            joker_diag = snapshot_joker_diag(),
            boss_key = bkey,
            dollars = tonumber(G.GAME and G.GAME.dollars or 0) or 0,
            discards_left = tonumber(cr.discards_left or 0) or 0,
            deck_total = (G.deck and G.deck.cards and #G.deck.cards) or 0,
            before_done = bdone and true or false,
            live_chips = 0,
            live_mult = 0,
            live_total = 0,
            ui_total = 0,
            created_at = os.time(),
        }
    elseif play_n ~= (play_tracker.tried_n or -1) and ((not play_tracker.predicted) or (play_n > (play_tracker.card_count or 0))) then
        -- G.play.cards fills incrementally via draw_card(); keep updating once
        -- per newly landed card so we never stall animations or lock a 1-card prediction.
        play_tracker.tried_n = play_n
        local result, labels, bdone = predict_current_play()
        if result then
            play_tracker.predicted = result.score
            play_tracker.pred_chips = result.chips or 0
            play_tracker.pred_mult = result.mult or 0
            play_tracker.card_count = play_n
            play_tracker.hand_zh = result.hand_zh or ""
            play_tracker.cards = labels or {}
            play_tracker.joker_diag = snapshot_joker_diag()
            play_tracker.before_done = bdone and true or false
        end
    end
    local ch = G.GAME and G.GAME.current_round and G.GAME.current_round.current_hand
    if not ch then return end
    local chips = tonumber(ch.chips) or 0
    local mult = tonumber(ch.mult) or 0
    if chips > 0 and mult > 0 then
        play_tracker.live_chips = chips
        play_tracker.live_mult = mult
        play_tracker.live_total = math.floor(chips * mult)
    end
    local ui_total = tonumber(ch.chip_total) or 0
    if ui_total > play_tracker.ui_total then
        play_tracker.ui_total = ui_total
    end
end

local function check_command()
    local f = io.open(CMD_PATH, "r")
    if not f then return end
    local raw = f:read("*a")
    f:close()
    if not raw or raw == "" then return end

    local ts = tonumber(raw:match('"ts"%s*:%s*([%d%.]+)')) or 0
    if ts <= last_cmd_ts then return end
    last_cmd_ts = ts
    _BALATRO_COACH_LAST_CMD_TS = last_cmd_ts

    local function highlight_from_arr(arr)
        if not arr or not (G and G.hand and G.hand.cards) then return 0 end
        local count = 0
        local seen = {}
        if G.hand.unhighlight_all then G.hand:unhighlight_all() end
        for num in arr:gmatch("%d+") do
            local idx = tonumber(num)
            local card = idx and G.hand.cards[idx]
            if card and not seen[idx] and count < 5 and G.hand.add_to_highlighted then
                seen[idx] = true
                G.hand:add_to_highlighted(card, true)
                count = count + 1
            end
        end
        return count
    end

    if raw:find('"action"%s*:%s*"select_cards"') and G and G.hand and G.hand.cards then
        local selecting = (not G.STATES or not G.STATES.SELECTING_HAND or G.STATE == G.STATES.SELECTING_HAND)
        local arr = selecting and raw:match('"indices"%s*:%s*%[([%d%s,]*)%]') or nil
        if arr then
            pcall(highlight_from_arr, arr)
        end
    end

    -- Direct play / discard triggered ONLY by explicit HUD action buttons.
    if raw:find('"action"%s*:%s*"play_cards"') and G and G.hand and G.hand.cards then
        local selecting = (G.STATES and G.STATES.SELECTING_HAND and G.STATE == G.STATES.SELECTING_HAND)
        local not_playing = not (G.play and G.play.cards and G.play.cards[1])
        local arr = (selecting and not_playing) and raw:match('"indices"%s*:%s*%[([%d%s,]*)%]') or nil
        if arr and G.FUNCS and type(G.FUNCS.play_cards_from_highlighted) == "function" then
            local blind = G.GAME and G.GAME.blind
            local psychic = (blind and not blind.disabled and blind.config and blind.config.blind and blind.config.blind.key == "bl_psychic")
            pcall(function()
                local n = highlight_from_arr(arr)
                if n > 0 and (not psychic or n == 5) then
                    G.FUNCS.play_cards_from_highlighted()
                end
            end)
        end
    end

    if raw:find('"action"%s*:%s*"discard_cards"') and G and G.hand and G.hand.cards then
        local selecting = (G.STATES and G.STATES.SELECTING_HAND and G.STATE == G.STATES.SELECTING_HAND)
        local d_left = tonumber(G.GAME and G.GAME.current_round and G.GAME.current_round.discards_left or 0) or 0
        local deck_n = (G.deck and G.deck.cards and #G.deck.cards) or 0
        local arr = (selecting and d_left > 0 and deck_n > 0) and raw:match('"indices"%s*:%s*%[([%d%s,]*)%]') or nil
        if arr and G.FUNCS and type(G.FUNCS.discard_cards_from_highlighted) == "function" then
            pcall(function()
                local n = highlight_from_arr(arr)
                -- Safety guard: never allow hotkey discard to empty the entire hand when deck is depleted.
                -- CRITICAL: call without hook=true (hook=true is The Hook Boss mode: it skips ease_discard(-1),
                -- skips discards_used++, and skips G.STATE = DRAW_TO_HAND so no replacement cards are ever drawn!).
                if n > 0 and (#G.hand.cards - n + deck_n) >= 1 then
                    G.FUNCS.discard_cards_from_highlighted()
                end
            end)
        end
    end

    -- Pack opening: choose one of the currently revealed cards through the same
    -- callback the in-game "选择" button uses. The HUD only sends this after the
    -- user confirms, and checks that the state still matches before sending.
    if raw:find('"action"%s*:%s*"choose_pack"') then
        local idx = tonumber(raw:match('"index"%s*:%s*(%d+)'))
        local pack_state = G and G.STATES and (
            G.STATE == G.STATES.BUFFOON_PACK
            or G.STATE == G.STATES.TAROT_PACK
            or G.STATE == G.STATES.PLANET_PACK
            or G.STATE == G.STATES.SPECTRAL_PACK
            or G.STATE == G.STATES.STANDARD_PACK
        )
        local card = idx and G.pack_cards and G.pack_cards.cards and G.pack_cards.cards[idx]
        if pack_state and card and G.FUNCS and type(G.FUNCS.use_card) == "function" then
            local can_select = true
            local set = card.ability and card.ability.set
            if set == "Joker" then
                local is_neg = card.edition and card.edition.negative
                local limit = (G.jokers and G.jokers.config and G.jokers.config.card_limit) or 5
                local count = (G.jokers and G.jokers.cards and #G.jokers.cards) or 0
                if not is_neg and count >= limit then can_select = false end
            elseif card.ability and card.ability.consumeable then
                local cons = card.ability.consumeable
                local max_hl = type(cons) == "table" and tonumber(cons.max_highlighted) or nil
                if max_hl and max_hl > 0 then
                    local min_hl = tonumber(cons.min_highlighted) or 1
                    local hl_count = (G.hand and G.hand.highlighted and #G.hand.highlighted) or 0
                    if hl_count < min_hl then can_select = false end
                elseif type(card.can_use_consumeable) == "function" then
                    local ok, res = pcall(card.can_use_consumeable, card, true, true)
                    if ok and not res then can_select = false end
                end
            end
            if can_select then
                pcall(function()
                    G.FUNCS.use_card({ config = { ref_table = card } })
                end)
            end
        end
    end
end

-- Auto-reload coach.lua when it changes. A syntax/runtime error keeps the old
-- module alive, records the error visibly (never silent), and retries next tick.
local function record_reload_error(msg)
    if msg ~= last_reload_error then
        last_reload_error = msg
        if print then print("[BalatroCoach] " .. msg) end
    end
end

local function check_hot_reload()
    local f = io.open(MOD_PATH, "r")
    if not f then return false end
    local src = f:read("*a")
    f:close()
    if not src or src == "" or src == loaded_source then return false end
    local chunk, err = loadstring(src, "@" .. MOD_PATH)
    if not chunk then
        record_reload_error("热重载语法错误: " .. tostring(err))
        return false
    end
    local ok, lib = pcall(chunk)
    if ok and type(lib) == "table" and type(lib.update) == "function" then
        last_reload_error = ""
        _BALATRO_COACH = lib
        if print then print("[BalatroCoach] hot-reloaded coach.lua (" .. tostring(#src) .. " bytes)") end
        return true
    end
    record_reload_error("热重载运行错误: " .. tostring(lib))
    return false
end

-- MARK: - In-Game love.draw() Overlay

local function ensure_overlay_font(target_px)
    local px = math.max(11, math.min(22, math.floor(tonumber(target_px) or 13)))
    if overlay_font_tried and overlay_font_size == px then return overlay_font end
    overlay_font_tried = true
    overlay_font_size = px
    if not (love and love.graphics and love.graphics.newFont) then return nil end
    for _, fpath in ipairs({ "resources/fonts/NotoSansSC-Bold.ttf", "resources/fonts/GoNotoCJKCore.ttf" }) do
        local ok, font = pcall(love.graphics.newFont, fpath, px)
        if ok and font then
            overlay_font = font
            overlay_font_is_cjk = true
            return overlay_font
        end
    end
    local ok, cur = pcall(love.graphics.getFont)
    if ok and cur then overlay_font = cur end
    overlay_font_is_cjk = false
    return overlay_font
end

local function build_overlay_data(snap)
    if not snap or snap.state == "MENU" then return nil end
    local lines = {}
    local badge = ""
    local accent = { 0.35, 0.78, 0.98, 0.92 } -- cyan default
    local highlight_indices = {}
    local highlight_kind = "play"

    local cjk = overlay_font_is_cjk or (not overlay_font_tried)
    if snap.state == "SELECTING_HAND" then
        local need = math.max(0, (tonumber(snap.blind_chips) or 0) - (tonumber(snap.chips) or 0))
        local top = snap.best_plays and snap.best_plays[1]
        local mc = snap.mc_lookahead
        if snap.recommended_action == "discard" or snap.recommended_action == "hand_as_discard" then
            accent = { 0.98, 0.56, 0.24, 0.95 }
            local is_cycle = (snap.recommended_action == "hand_as_discard")
            badge = cjk and (is_cycle and "出牌过牌" or "弃牌") or (is_cycle and "CYCLE" or "DISCARD")
            highlight_kind = is_cycle and "cycle" or "discard"
            if snap.burnt_discard and snap.burnt_discard.indices and #snap.burnt_discard.indices > 0 then
                highlight_indices = snap.burnt_discard.indices
            elseif mc and mc.enabled and (mc.best_action == "discard" or mc.best_action == "hand_as_discard") and mc.best_indices and #mc.best_indices > 0 then
                highlight_indices = mc.best_indices
            elseif snap.draw_advice and snap.draw_advice.discard_indices then
                highlight_indices = snap.draw_advice.discard_indices
            elseif mc and mc.enabled and mc.options then
                for _, opt in ipairs(mc.options) do
                    if (opt.action == "discard" or opt.action == "hand_as_discard") and opt.indices and #opt.indices > 0 then
                        highlight_indices = opt.indices
                        break
                    end
                end
            end
        elseif snap.recommended_action == "use_consumable" then
            accent = { 0.78, 0.52, 0.98, 0.95 }
            badge = cjk and "消耗品" or "ITEM"
            if top and top.indices then highlight_indices = top.indices end
        elseif top and need > 0 and (tonumber(top.score) or 0) >= need then
            accent = { 0.32, 0.88, 0.52, 0.95 }
            badge = cjk and "稳过" or "CLEAR"
            highlight_indices = top.indices or {}
        else
            badge = cjk and "出牌" or "PLAY"
            if top and top.indices then highlight_indices = top.indices end
        end
        if top then
            local clist = table.concat(top.cards or {}, " ")
            if cjk then
                lines[#lines + 1] = string.format("最佳[Opt+Q]: %s (%s %s)", clist, top.hand_zh or top.hand, tostring(top.score or 0))
            else
                lines[#lines + 1] = string.format("Best[Opt+Q]: %s (%s %s)", clist, top.hand or "", tostring(top.score or 0))
            end
        else
            lines[#lines + 1] = cjk and "无合法出牌，请弃牌换牌" or "No valid play - discard"
        end
        if (snap.recommended_action == "discard" or snap.recommended_action == "hand_as_discard") then
            local is_cycle = (snap.recommended_action == "hand_as_discard")
            local act_zh = is_cycle and "点出牌过牌[Opt+D]" or "弃[Opt+D]"
            local act_en = is_cycle and "PlayToCycle[Opt+D]" or "Disc[Opt+D]"
            if snap.burnt_discard and snap.burnt_discard.labels and #snap.burnt_discard.labels > 0 then
                lines[#lines + 1] = cjk
                    and string.format("%s: %s (烧焦升%s)", act_zh, table.concat(snap.burnt_discard.labels, " "), snap.burnt_discard.hand_zh or "")
                    or string.format("%s: %s (Burnt %s)", act_en, table.concat(snap.burnt_discard.labels, " "), snap.burnt_discard.hand or "")
            elseif mc and mc.enabled and (mc.best_action == "discard" or mc.best_action == "hand_as_discard") and mc.best_indices and #mc.best_indices > 0 then
                local lbls = {}
                for _, ix in ipairs(mc.best_indices) do
                    local hc = snap.hand and snap.hand[ix]
                    if hc then lbls[#lbls + 1] = hc.label end
                end
                if #lbls > 0 then
                    lines[#lines + 1] = cjk
                        and string.format("%s: %s (%s)", act_zh, table.concat(lbls, " "), mc.best_label or "MC")
                        or string.format("%s: %s", act_en, table.concat(lbls, " "))
                end
            elseif snap.draw_advice then
                local dcards = table.concat(snap.draw_advice.discard_labels or {}, " ")
                local pct = math.floor(((tonumber(snap.draw_advice.prob) or 0) * 100) + 0.5)
                lines[#lines + 1] = cjk
                    and string.format("%s: %s (%s %d%%)", act_zh, dcards, snap.draw_advice.type or "听牌", pct)
                    or string.format("%s: %s (%d%%)", act_en, dcards, pct)
            end
        end
        if mc and mc.enabled then
            lines[#lines + 1] = cjk
                and string.format("MC(%d): %s %.0f%% vs 出 %.0f%%", mc.iterations or 0, mc.best_label or "", (mc.best_win_prob or 0) * 100, (mc.play_win_prob or 0) * 100)
                or string.format("MC(%d): %s %.0f%% vs Play %.0f%%", mc.iterations or 0, mc.best_action or "", (mc.best_win_prob or 0) * 100, (mc.play_win_prob or 0) * 100)
        elseif need > 0 then
            local h = math.max(1, tonumber(snap.hands_left) or 1)
            lines[#lines + 1] = cjk
                and string.format("还差 %d 分 / %d 手 (均 %d)", need, h, math.ceil(need / h))
                or string.format("Need %d / %d hands", need, h)
        end
        if snap.best_plays and snap.best_plays[1] and snap.best_plays[1].reorder_note and snap.best_plays[1].reorder_note ~= "" and cjk then
            lines[#lines + 1] = "牌序: " .. snap.best_plays[1].reorder_note
        elseif snap.joker_order_tip and snap.joker_order_tip ~= "" and cjk then
            lines[#lines + 1] = "顺序: " .. snap.joker_order_tip
        elseif snap.joker_action_tips and snap.joker_action_tips[1] and cjk then
            lines[#lines + 1] = snap.joker_action_tips[1]
        elseif snap.card_order_tip and snap.card_order_tip ~= "" and cjk then
            lines[#lines + 1] = "手牌: " .. snap.card_order_tip
        elseif snap.consumable_tips and snap.consumable_tips[1] and cjk then
            lines[#lines + 1] = snap.consumable_tips[1]
        elseif snap.boss_warnings and snap.boss_warnings[1] and cjk then
            lines[#lines + 1] = snap.boss_warnings[1]
        end
    elseif snap.state == "SHOP" then
        badge = cjk and "商店" or "SHOP"
        accent = { 0.96, 0.78, 0.28, 0.95 }
        if snap.shop_priority_tip and snap.shop_priority_tip ~= "" and cjk then
            local first = snap.shop_priority_tip:match("^([^\n]+)") or snap.shop_priority_tip
            lines[#lines + 1] = first
        else
            lines[#lines + 1] = cjk
                and string.format("现金 $%d · 利息档 $%d", tonumber(snap.dollars) or 0, tonumber(snap.interest_floor) or 0)
                or string.format("$%d (interest $%d)", tonumber(snap.dollars) or 0, tonumber(snap.interest_floor) or 0)
        end
        if snap.pivot_advice and snap.pivot_advice.should_pivot and snap.pivot_advice.target_hand_zh and cjk then
            lines[#lines + 1] = "转型提示: 改升「" .. tostring(snap.pivot_advice.target_hand_zh) .. "」"
        end
        if snap.joker_order_tip and snap.joker_order_tip ~= "" and cjk then
            lines[#lines + 1] = snap.joker_order_tip
        end
    elseif snap.state == "BLIND_SELECT" then
        badge = cjk and "盲注" or "BLIND"
        accent = { 0.96, 0.78, 0.28, 0.95 }
        if snap.blind_advice and snap.blind_advice ~= "" and cjk then
            lines[#lines + 1] = snap.blind_advice
        elseif snap.active_blind then
            lines[#lines + 1] = tostring(snap.active_blind.name or snap.active_blind.kind or "")
        end
    elseif snap.pack_kind and snap.pack_kind ~= "" then
        badge = cjk and (snap.pack_kind_zh or "卡包") or "PACK"
        accent = { 0.72, 0.56, 0.98, 0.95 }
        local pa = snap.pack_advice
        local top_pick = (type(pa) == "table" and pa.picks and pa.picks[1]) or (type(pa) == "table" and pa.ranked and pa.ranked[1]) or nil
        if top_pick then
            local nm = tostring(top_pick.display or top_pick.name or "")
            local why = tostring((pa and pa.reason) or top_pick.reason or "")
            lines[#lines + 1] = cjk
                and ("1) " .. nm .. (why ~= "" and (" — " .. why) or ""))
                or ("1) " .. nm)
        elseif snap.pack_cards and snap.pack_cards[1] then
            lines[#lines + 1] = (cjk and "候选: " or "Cards: ") .. tostring(snap.pack_cards[1].display or snap.pack_cards[1].name or "")
        end
    elseif snap.state == "GAME_OVER" then
        badge = cjk and "结算" or "OVER"
        accent = { 0.95, 0.35, 0.35, 0.95 }
        lines[#lines + 1] = cjk and "本局结束，查看 HUD 复盘" or "Run over - check HUD"
    else
        return nil
    end
    if snap.hot_reload_error and snap.hot_reload_error ~= "" then
        lines[#lines + 1] = (cjk and "⚠ " or "! ") .. snap.hot_reload_error
    end

    local header = cjk
        and string.format("BalatroCoach · 底注%d · $%d", tonumber(snap.ante) or 1, tonumber(snap.dollars) or 0)
        or string.format("BalatroCoach A%d $%d", tonumber(snap.ante) or 1, tonumber(snap.dollars) or 0)
    return {
        header = header, badge = badge, accent = accent, lines = lines,
        state = snap.state, highlight_indices = highlight_indices, highlight_kind = highlight_kind,
    }
end

local function clean_overlay_text(s)
    -- Balatro's bundled NotoSansSC-Bold.ttf lacks color emojis & macOS symbols (renders ☒).
    -- Replace/strip only unsupported emojis while PRESERVING suit symbols ♠♥♣♦!
    s = tostring(s or "")
    s = s:gsub("🚨", "!")
    s = s:gsub("⚠️?", "!")
    s = s:gsub("✅", "OK ")
    s = s:gsub("♻️?", "[换]")
    s = s:gsub("⚡", "")
    s = s:gsub("⌥", "Opt+")
    s = s:gsub("\239\184\143", "")       -- U+FE0F variation selector
    s = s:gsub("[\240-\244][\128-\191][\128-\191][\128-\191]", "") -- 4-byte emojis
    s = s:gsub("^%s+", "")
    return s
end

local function utf8_clip(s, max_bytes)
    s = clean_overlay_text(s)
    if #s <= max_bytes then return s end
    local cut = max_bytes - 3
    while cut > 1 do
        local b = s:byte(cut + 1)
        if not b or b < 0x80 or b >= 0xC0 then break end
        cut = cut - 1
    end
    return s:sub(1, cut) .. "..."
end

local function draw_card_highlights(data, scale)
    if data.state ~= "SELECTING_HAND" or not data.highlight_indices or #data.highlight_indices == 0 then return end
    if not (G and G.hand and G.hand.cards and G.ROOM and G.ROOM.T and G.TILESIZE and G.TILESCALE) then return end
    -- Match Balatro's exact Node:translate_container() + draw_boundingrect() transform:
    -- screen_px = (container.T.{x,y} + card.VT.{x,y}) * G.TILESCALE * G.TILESIZE
    local tile = (tonumber(G.TILESIZE) or 0) * (tonumber(G.TILESCALE) or 0)
    if tile <= 0 then return end
    local sw = (love.graphics.getWidth and love.graphics.getWidth()) or 1280
    local sh = (love.graphics.getHeight and love.graphics.getHeight()) or 720
    local is_cycle = (data.highlight_kind == "cycle")
    local is_discard = (data.highlight_kind == "discard" or is_cycle)
    local r, g, b = is_cycle and 0.98 or (is_discard and 0.98 or 0.30),
                    is_cycle and 0.72 or (is_discard and 0.52 or 0.90),
                    is_cycle and 0.22 or (is_discard and 0.22 or 0.52)
    local marker_w = math.floor(20 * scale)
    local marker_h = math.floor(6 * scale)
    for _, ix in ipairs(data.highlight_indices) do
        local card = G.hand.cards[ix]
        local t = card and card.VT or (card and card.T)
        if t and t.x and t.y and t.w then
            local ct = (card.container and card.container.T) or G.ROOM.T
            local off_x = tonumber(ct.x) or 0
            local off_y = tonumber(ct.y) or 0
            local cx = (off_x + t.x + t.w * 0.5) * tile
            local cy = (off_y + t.y) * tile - marker_h - 6
            if cx >= 0 and cx <= sw and cy >= 0 and cy <= sh then
                love.graphics.setColor(0.05, 0.06, 0.09, 0.85)
                love.graphics.rectangle("fill", cx - marker_w * 0.5 - 1, cy - 1, marker_w + 2, marker_h + 2, 3, 3)
                love.graphics.setColor(r, g, b, 0.96)
                love.graphics.rectangle("fill", cx - marker_w * 0.5, cy, marker_w, marker_h, 2, 2)
            end
        end
    end
end

local overlay_layout_cache = nil
local last_fast_key = ""
local last_snap_obj = nil

local function build_overlay_layout(data, font, sw, sh, pos, scale)
    local box_w = math.min(math.floor(380 * scale), math.max(math.floor(250 * scale), math.floor(sw * 0.28)))
    local pad_x = math.floor(10 * scale)
    local pad_y = math.floor(8 * scale)
    local line_h = math.floor(17 * scale)
    local head_h = math.floor(20 * scale)
    local inner_w = box_w - pad_x * 2
    local visual_lines = {}
    local max_entries = math.min(5, #data.lines)
    for i = 1, max_entries do
        local txt = utf8_clip(data.lines[i] or "", 132)
        local wrapped = nil
        if font and type(font.getWrap) == "function" then
            local okw, _, wlines = pcall(font.getWrap, font, txt, inner_w)
            if okw and type(wlines) == "table" and #wlines > 0 then
                wrapped = wlines
            end
        end
        if wrapped then
            for _, wl in ipairs(wrapped) do
                if #visual_lines < 9 then
                    visual_lines[#visual_lines + 1] = tostring(wl)
                end
            end
        elseif #visual_lines < 9 then
            visual_lines[#visual_lines + 1] = txt
        end
    end
    local box_h = pad_y * 2 + head_h + #visual_lines * line_h
    local x, y
    if pos == "top_right" then
        x, y = sw - box_w - 14, 10
    elseif pos == "top_left" then
        x, y = 14, 10
    elseif pos == "bottom_left" then
        x, y = 14, math.max(10, sh - box_h - math.floor(96 * scale))
    else
        x, y = sw - box_w - 14, math.floor(sh * 0.30)
    end
    return {
        data_ref = data, sw = sw, sh = sh, pos = pos,
        x = x, y = y, box_w = box_w, box_h = box_h,
        pad_x = pad_x, pad_y = pad_y, line_h = line_h, head_h = head_h, inner_w = inner_w,
        badge_w = math.floor(66 * scale), head_trim = math.floor(62 * scale),
        header = clean_overlay_text(data.header),
        badge = (data.badge ~= "") and ("[" .. clean_overlay_text(data.badge) .. "]") or "",
        visual_lines = visual_lines,
    }
end

local function fast_state_key(prefs)
    if not G or not G.GAME then return "" end
    local game = G.GAME
    local cr = game.current_round or {}
    local blind = game.blind
    local bkey = (blind and blind.config and blind.config.blind and blind.config.blind.key) or ""
    local parts = {
        tostring(G.STATE), tostring(game.round_resets and game.round_resets.ante or 1), tostring(game.round or 0),
        tostring(game.dollars or 0), tostring(game.bankrupt_at or 0), tostring(cr.reroll_cost or 0),
        tostring(cr.hands_left or 0), tostring(cr.hands_played or 0),
        tostring(cr.discards_left or 0), tostring(cr.discards_used or 0),
        tostring(game.chips or 0), tostring(blind and blind.chips or 0), bkey, tostring(blind and blind.disabled and 1 or 0),
        tostring(cr.most_played_poker_hand or ""),
        tostring(G.deck and G.deck.cards and #G.deck.cards or 0),
        tostring(game.pack_choices or 0), tostring(game.pack_size or 0), tostring(game.last_tarot_planet or ""),
        tostring(prefs.strict_visible_only and 1 or 0), tostring(last_reload_error or ""),
        tostring(last_verification and last_verification.at or 0),
        tostring(game.tags and #game.tags or 0),
        tostring(game.used_vouchers and game.used_vouchers["v_observatory"] and 1 or 0),
        tostring(cr.ancient_card and cr.ancient_card.suit or ""),
        tostring(cr.idol_card and cr.idol_card.rank or ""), tostring(cr.idol_card and cr.idol_card.suit or ""),
        tostring(cr.mail_card and cr.mail_card.rank or ""), tostring(cr.castle_card and cr.castle_card.suit or ""),
    }
    if G.hand and G.hand.cards then
        parts[#parts + 1] = "H" .. #G.hand.cards
        for _, c in ipairs(G.hand.cards) do
            parts[#parts + 1] = tostring(c.base and c.base.suit or "") .. tostring(c.base and c.base.id or 0)
                .. tostring(c.ability and c.ability.name or "") .. tostring(c.ability and c.ability.perma_bonus or 0)
                .. tostring(c.seal or "") .. tostring(c.debuff and "D" or "") .. tostring(c.facing or "")
                .. tostring(c.edition and (c.edition.polychrome and "P" or (c.edition.holo and "H" or (c.edition.foil and "F" or ""))) or "")
        end
    end
    if G.jokers and G.jokers.cards then
        parts[#parts + 1] = "J" .. #G.jokers.cards .. "/" .. tostring(G.jokers.config and G.jokers.config.card_limit or 5)
        for _, c in ipairs(G.jokers.cards) do
            local a = c.ability
            local ex = a and a.extra
            parts[#parts + 1] = tostring(c.config and c.config.center and c.config.center.key or "")
                .. ":" .. tostring(c.sell_cost or 0) .. ":" .. tostring(c.debuff and "D" or "")
                .. ":" .. tostring(a and a.mult or 0) .. ":" .. tostring(a and (a.x_mult or a.Xmult) or 1)
                .. ":" .. tostring(a and a.perish_tally or "")
                .. ":" .. tostring(type(ex) == "table" and ((ex.mult or "") .. "," .. (ex.chips or "") .. "," .. (ex.h_size or "")) or ex or "")
                .. tostring(c.edition and (c.edition.negative and "N" or (c.edition.polychrome and "P" or (c.edition.holo and "H" or (c.edition.foil and "F" or "")))) or "")
        end
    end
    if G.consumeables and G.consumeables.cards then
        parts[#parts + 1] = "C" .. #G.consumeables.cards .. "/" .. tostring(G.consumeables.config and G.consumeables.config.card_limit or 2)
        for _, c in ipairs(G.consumeables.cards) do
            parts[#parts + 1] = tostring(c.config and c.config.center and c.config.center.key or "") .. ":" .. tostring(c.sell_cost or 0)
        end
    end
    -- Avoid ipairs({...}) which stops at the first nil area (skipping G.pack_cards when shop is closed!).
    local watch_areas = {
        { "SJ", G.shop_jokers },
        { "SV", G.shop_vouchers },
        { "SB", G.shop_booster },
        { "PK", G.pack_cards },
    }
    for _, entry in ipairs(watch_areas) do
        local area = entry[2]
        if area and type(area.cards) == "table" then
            parts[#parts + 1] = entry[1] .. #area.cards
            for _, c in ipairs(area.cards) do
                parts[#parts + 1] = tostring(c.config and c.config.center and c.config.center.key or "")
                    .. ":" .. tostring(c.cost or 0)
                    .. tostring(c.edition and c.edition.negative and "N" or "")
            end
        end
    end
    if game.hands then
        for hname, h in pairs(game.hands) do
            if (tonumber(h.level) or 1) > 1 or (tonumber(h.played) or 0) > 0 or (tonumber(h.played_this_round) or 0) > 0 then
                parts[#parts + 1] = hname .. (h.level or 1) .. ":" .. (h.played or 0) .. ":" .. (h.played_this_round or 0)
            end
        end
    end
    if game.round_resets and game.round_resets.blind_states then
        local bs = game.round_resets.blind_states
        parts[#parts + 1] = tostring(bs.Small or "") .. tostring(bs.Big or "") .. tostring(bs.Boss or "")
    end
    return table.concat(parts, "|")
end

function M.draw()
    if not cached_prefs.in_game_overlay or not overlay_state then return end
    if not (love and love.graphics and love.graphics.rectangle and love.graphics.printf) then return end
    local sw = (love.graphics.getWidth and love.graphics.getWidth()) or 1280
    local sh = (love.graphics.getHeight and love.graphics.getHeight()) or 720
    local scale = math.max(0.85, math.min(1.5, sh / 720))
    local font = ensure_overlay_font(13 * scale)
    local data = overlay_state
    local pos = cached_prefs.overlay_position or "mid_right"
    local ok = pcall(function()
        if love.graphics.push then love.graphics.push("all") end
        if font and love.graphics.setFont then love.graphics.setFont(font) end

        -- Highlight pills track live card.VT every frame (pure math, <0.01ms).
        pcall(draw_card_highlights, data, scale)

        -- Cached wrapped layout: ZERO getWrap/gsub/UTF-8 work on steady frames!
        local lay = overlay_layout_cache
        if not lay or lay.data_ref ~= data or lay.sw ~= sw or lay.sh ~= sh or lay.pos ~= pos then
            lay = build_overlay_layout(data, font, sw, sh, pos, scale)
            overlay_layout_cache = lay
        end

        love.graphics.setColor(0.07, 0.09, 0.14, 0.86)
        love.graphics.rectangle("fill", lay.x, lay.y, lay.box_w, lay.box_h, 8, 8)
        love.graphics.setColor(data.accent[1], data.accent[2], data.accent[3], data.accent[4])
        if love.graphics.setLineWidth then love.graphics.setLineWidth(1.5) end
        love.graphics.rectangle("line", lay.x, lay.y, lay.box_w, lay.box_h, 8, 8)

        love.graphics.setColor(0.98, 0.88, 0.45, 1)
        love.graphics.printf(lay.header, lay.x + lay.pad_x, lay.y + lay.pad_y, lay.inner_w - lay.head_trim, "left")
        if lay.badge ~= "" then
            love.graphics.setColor(data.accent[1], data.accent[2], data.accent[3], 1)
            love.graphics.printf(lay.badge, lay.x + lay.box_w - lay.pad_x - lay.badge_w, lay.y + lay.pad_y, lay.badge_w, "right")
        end
        love.graphics.setColor(0.94, 0.96, 1, 0.96)
        for i, vline in ipairs(lay.visual_lines) do
            love.graphics.printf(vline, lay.x + lay.pad_x, lay.y + lay.pad_y + lay.head_h + (i - 1) * lay.line_h, lay.inner_w, "left")
        end
        if love.graphics.pop then love.graphics.pop() end
    end)
    if not ok and love.graphics.pop then
        pcall(love.graphics.pop)
    end
end

function M.update(dt)
    reload_timer = reload_timer + (dt or 0)
    if reload_timer >= RELOAD_POLL then
        reload_timer = 0
        if check_hot_reload() then return end
    end
    pcall(update_play_tracker)
    cmd_timer = cmd_timer + (dt or 0)
    if cmd_timer >= CMD_POLL_INTERVAL then
        cmd_timer = 0
        pcall(check_command)
    end

    timer = timer + (dt or 0)
    if timer < POLL_INTERVAL then return end
    timer = 0

    cached_prefs = load_prefs()
    local now = os.time()
    -- Skip expensive build_snapshot() + MC lookahead completely while game state is unchanged!
    local fkey = fast_state_key(cached_prefs)
    if fkey ~= "" and fkey == last_fast_key and last_snap_obj then
        if (now - last_write_ts) < 5 then return end
        -- Heartbeat only: bump timestamp and touch state file without re-running solver/MC.
        last_write_ts = now
        last_snap_obj.timestamp = now
        local f = io.open(TMP_PATH, "w")
        if f then
            f:write(to_json(last_snap_obj))
            f:close()
            os.rename(TMP_PATH, STATE_PATH)
        end
        return
    end
    last_fast_key = fkey

    local snap = build_snapshot()
    if not snap then
        overlay_state = nil
        overlay_layout_cache = nil
        last_snap_obj = nil
        return
    end
    overlay_state = build_overlay_data(snap)
    overlay_layout_cache = nil
    local sig = make_signature(snap)
    if sig == last_sig and (now - last_write_ts) < 5 then
        last_snap_obj = snap
        snap.signature = sig
        return
    end
    last_sig = sig
    last_write_ts = now
    snap.signature = sig
    last_snap_obj = snap

    local f = io.open(TMP_PATH, "w")
    if f then
        f:write(to_json(snap))
        f:close()
        os.rename(TMP_PATH, STATE_PATH)
    end
end

return M
