-- Headless 8-Ante Balatro Run Simulator (runs under real LuaJIT 2.1)
-- Evaluates coach.lua's real build, synergy, shop, blind, pack, pivot, and play decisions
-- Usage: HOME=/tmp/bc_sim_home luajit tests/sim_balatro.lua [mode=coach|baseline] [runs=200] [scale=white|purple]

local mode = arg[1] or "coach"
local num_runs = tonumber(arg[2] or 200) or 200
local difficulty = arg[3] or "white"
local ruleset = arg[4] or "bare" -- "bare" (no tarot/standard/blue seal) or "full" (real Balatro mechanics)

local HOME = os.getenv("HOME") or "/tmp/bc_sim_home"
assert(HOME:find("/tmp/"), "Use an isolated /tmp/ HOME for simulation")
os.execute("mkdir -p " .. HOME)
io.open(HOME .. "/.balatro-coach-prefs.json", "w"):write('{"strict_visible_only":false,"in_game_overlay":false,"overlay_position":"mid_right"}')

-- Deterministic LCG RNG
local function make_rng(seed)
    local s = seed % 2147483647
    if s <= 0 then s = 1 end
    return {
        next = function(self)
            s = (s * 48271) % 2147483647
            return s / 2147483647
        end,
        int = function(self, lo, hi)
            return lo + math.floor(self:next() * (hi - lo + 1))
        end,
        pick = function(self, arr)
            return arr[self:int(1, #arr)]
        end,
    }
end

local function shuffle(arr, rng)
    for i = #arr, 2, -1 do
        local j = rng:int(1, i)
        arr[i], arr[j] = arr[j], arr[i]
    end
end

-- Blind curves
local BLIND_CURVES = {
    white  = { 300, 800, 2000, 5000, 11000, 20000, 35000, 50000 },
    purple = { 300, 900, 2600, 8000, 20000, 36000, 60000, 100000 },
}
local CURVE = BLIND_CURVES[difficulty] or BLIND_CURVES.white

_G.get_blind_amount = function(ante)
    return CURVE[ante] or CURVE[#CURVE]
end

-- Representative Joker Pool spanning all archetypes & rarities
local JOKER_POOL = {
    -- Common (rarity 1)
    { key="j_joker", name="小丑", rarity=1, cost=2, mult=4 },
    { key="j_gros_michel", name="大麦克", rarity=1, cost=5, mult=15 },
    { key="j_abstract", name="抽象小丑", rarity=1, cost=4 },
    { key="j_half", name="半张小丑", rarity=1, cost=5, extra={mult=20, size=3} },
    { key="j_mystic_summit", name="神秘之峰", rarity=1, cost=5 },
    { key="j_popcorn", name="爆米花", rarity=1, cost=5, mult=20, extra=4 },
    { key="j_raised_fist", name="举起的拳头", rarity=1, cost=5 },
    { key="j_shoot_the_moon", name="射月", rarity=1, cost=5 },
    { key="j_banner", name="旗帜", rarity=1, cost=5 },
    { key="j_blue_joker", name="蓝色小丑", rarity=1, cost=5 },
    { key="j_ice_cream", name="冰淇淋", rarity=1, cost=5, extra={chips=100, chip_mod=5} },
    { key="j_green_joker", name="绿色小丑", rarity=1, cost=4, mult=0, extra={hand_add=1, discard_sub=1} },
    { key="j_ride_the_bus", name="乘巴士", rarity=1, cost=6, mult=0, extra=1 },
    { key="j_supernova", name="超新星", rarity=1, cost=5 },
    { key="j_runner", name="跑步者", rarity=1, cost=5, extra={chips=0, chip_mod=15} },
    { key="j_square", name="方形小丑", rarity=1, cost=4, extra={chips=0, chip_mod=4} },
    { key="j_red_card", name="红牌", rarity=1, cost=5, mult=0, extra=3 },
    { key="j_smiley", name="喜笑颜开", rarity=1, cost=4 },
    { key="j_scary_face", name="吓人面孔", rarity=1, cost=4 },
    { key="j_scholar", name="学者", rarity=1, cost=4 },
    { key="j_even_steven", name="偶数史蒂文", rarity=1, cost=4 },
    { key="j_odd_todd", name="奇数托德", rarity=1, cost=4 },
    { key="j_walkie_talkie", name="对讲机", rarity=1, cost=4, extra={chips=10, mult=4} },
    { key="j_greedy_joker", name="贪婪小丑", rarity=1, cost=5 },
    { key="j_lusty_joker", name="色欲小丑", rarity=1, cost=5 },
    { key="j_wrathful_joker", name="愤怒小丑", rarity=1, cost=5 },
    { key="j_gluttenous_joker", name="暴食小丑", rarity=1, cost=5 },
    { key="j_jolly", name="开心小丑", rarity=1, cost=3 },
    { key="j_zany", name="滑稽小丑", rarity=1, cost=4 },
    { key="j_mad", name="疯狂小丑", rarity=1, cost=4 },
    { key="j_crazy", name="癫狂小丑", rarity=1, cost=4 },
    { key="j_droll", name="古怪小丑", rarity=1, cost=4 },
    { key="j_sly", name="狡猾小丑", rarity=1, cost=3 },
    { key="j_wily", name="狡诈小丑", rarity=1, cost=4 },
    { key="j_clever", name="聪明小丑", rarity=1, cost=4 },
    { key="j_devious", name="阴险小丑", rarity=1, cost=4 },
    { key="j_crafty", name="精明小丑", rarity=1, cost=4 },
    { key="j_photograph", name="照片", rarity=1, cost=5, extra=2 },
    { key="j_hanging_chad", name="悬挂投票", rarity=1, cost=4, extra=2 },
    { key="j_splash", name="飞溅", rarity=1, cost=3 },
    { key="j_swashbuckler", name="游侠", rarity=1, cost=4 },
    { key="j_golden", name="黄金小丑", rarity=1, cost=6 },
    { key="j_egg", name="蛋", rarity=1, cost=4 },
    { key="j_mail", name="邮件回扣", rarity=1, cost=4 },
    { key="j_cavendish", name="卡文迪什", rarity=1, cost=4, x_mult=3 },
    -- Uncommon (rarity 2)
    { key="j_trousers", name="备用裤子", rarity=2, cost=6, mult=0, extra=2 },
    { key="j_blackboard", name="黑板", rarity=2, cost=6, extra=3 },
    { key="j_card_sharp", name="卡牌锐利", rarity=2, cost=6, extra={Xmult=3} },
    { key="j_acrobat", name="杂技演员", rarity=2, cost=6, extra=3 },
    { key="j_stencil", name="模板小丑", rarity=2, cost=8 },
    { key="j_hologram", name="全息影像", rarity=2, cost=7, x_mult=1, extra=0.25 },
    { key="j_constellation", name="星座", rarity=2, cost=6, x_mult=1, extra=0.1 },
    { key="j_ramen", name="拉面", rarity=2, cost=6, x_mult=2, extra=0.01 },
    { key="j_flash", name="闪卡", rarity=2, cost=5, mult=0, extra=2 },
    { key="j_bull", name="公牛", rarity=2, cost=6, extra=2 },
    { key="j_bootstraps", name="自力更生", rarity=2, cost=7, extra={mult=2, dollars=5} },
    { key="j_fibonacci", name="斐波那契", rarity=2, cost=8, extra=8 },
    { key="j_smeared", name="模糊小丑", rarity=2, cost=7 },
    { key="j_four_fingers", name="四指", rarity=2, cost=7 },
    { key="j_shortcut", name="捷径", rarity=2, cost=7 },
    { key="j_pareidolia", name="错觉", rarity=2, cost=5 },
    { key="j_sock_and_buskin", name="喜悦与悲伤", rarity=2, cost=6 },
    { key="j_hack", name="骇客", rarity=2, cost=6 },
    { key="j_dusk", name="黄昏", rarity=2, cost=5 },
    { key="j_mime", name="哑剧演员", rarity=2, cost=5 },
    { key="j_arrowhead", name="箭头", rarity=2, cost=7 },
    { key="j_onyx_agate", name="玛瑙", rarity=2, cost=7 },
    { key="j_bloodstone", name="血石", rarity=2, cost=7, extra={odds=2, Xmult=1.5} },
    { key="j_flower_pot", name="花盆", rarity=2, cost=6, extra=3 },
    { key="j_seeing_double", name="重影", rarity=2, cost=6, extra=2 },
    { key="j_rocket", name="火箭", rarity=2, cost=6, extra={dollars=1, increase=2} },
    { key="j_fortune_teller", name="占卜师", rarity=2, cost=6 },
    { key="j_steel_joker", name="钢铁小丑", rarity=2, cost=7, extra=0.2 },
    { key="j_stone", name="石头小丑", rarity=2, cost=6, extra=25 },
    -- Rare (rarity 3)
    { key="j_duo", name="二重奏", rarity=3, cost=8, x_mult=2 },
    { key="j_trio", name="三重奏", rarity=3, cost=8, x_mult=3 },
    { key="j_family", name="家族", rarity=3, cost=8, x_mult=4 },
    { key="j_order", name="秩序", rarity=3, cost=8, x_mult=3 },
    { key="j_tribe", name="部落", rarity=3, cost=8, x_mult=2 },
    { key="j_blueprint", name="蓝图", rarity=3, cost=10 },
    { key="j_brainstorm", name="头脑风暴", rarity=3, cost=10 },
    { key="j_baron", name="男爵", rarity=3, cost=8, extra=1.5 },
    { key="j_baseball", name="棒球卡", rarity=3, cost=8, extra=1.5 },
    { key="j_stuntman", name="特技演员", rarity=3, cost=7 },
    { key="j_burnt", name="烧焦小丑", rarity=3, cost=8 },
    { key="j_campfire", name="营火", rarity=3, cost=9, x_mult=1, extra=0.25 },
    { key="j_obelisk", name="方尖碑", rarity=3, cost=8, x_mult=1, extra=0.2 },
    { key="j_ancient", name="古代小丑", rarity=3, cost=8, extra=1.5 },
    { key="j_idol", name="偶像", rarity=3, cost=6, extra=2 },
    { key="j_drivers_license", name="驾照", rarity=3, cost=7, extra=3 },
    { key="j_dna", name="DNA", rarity=3, cost=8 },
    { key="j_luchador", name="摔跤手", rarity=2, cost=5 },
    { key="j_trading", name="交易卡", rarity=2, cost=6 },
    { key="j_burglar", name="窃贼", rarity=2, cost=6 },
    { key="j_cartomancer", name="卡牌术士", rarity=2, cost=6 },
    { key="j_castle", name="城堡", rarity=2, cost=6, extra={chips=0, chip_mod=3} },
    { key="j_triboulet", name="特里布莱", rarity=4, cost=20 },
    { key="j_caino", name="卡尼奥", rarity=4, cost=20 },
    { key="j_yorick", name="约里克", rarity=4, cost=20, x_mult=1 },
    { key="j_perkeo", name="帕奇欧", rarity=4, cost=20 },
    { key="j_chicot", name="希科", rarity=4, cost=20 },
}

local BY_RARITY = { [1] = {}, [2] = {}, [3] = {}, [4] = {} }
for _, j in ipairs(JOKER_POOL) do
    BY_RARITY[j.rarity][#BY_RARITY[j.rarity] + 1] = j
end

local VOUCHER_POOL = {
    { key="v_grabber", name="抓手", cost=10 },
    { key="v_wasteful", name="浪费", cost=10 },
    { key="v_overstock_norm", name="库存过剩", cost=10 },
    { key="v_clearance_sale", name="清仓特卖", cost=10 },
    { key="v_seed_money", name="种子基金", cost=10 },
    { key="v_paint_brush", name="画笔", cost=10 },
    { key="v_reroll_surplus", name="重掷盈余", cost=10 },
    { key="v_telescope", name="望远镜", cost=10 },
    { key="v_observatory", name="天文台", cost=10 },
    { key="v_blank", name="空白", cost=10 },
    { key="v_antimatter", name="反物质", cost=10 },
    { key="v_directors_cut", name="导演剪辑版", cost=10 },
    { key="v_magic_trick", name="魔术", cost=10 },
    { key="v_hieroglyph", name="象形文字", cost=10 },
}

local BOSS_POOL = {
    "bl_hook", "bl_club", "bl_goad", "bl_window", "bl_head",
    "bl_psychic", "bl_water", "bl_manacle", "bl_eye", "bl_mouth",
    "bl_plant", "bl_flint", "bl_wall", "bl_serpent", "bl_needle",
}
local TAG_POOL = {
    "tag_rare", "tag_polychrome", "tag_investment", "tag_coupon",
    "tag_skip", "tag_economy", "tag_juggle", "tag_d_six", "tag_buffoon",
    "tag_meteor", "tag_charm", "tag_negative",
}

local PLANET_HAND = {
    ["High Card"] = { 10, 1 }, ["Pair"] = { 15, 1 }, ["Two Pair"] = { 20, 1 },
    ["Three of a Kind"] = { 20, 2 }, ["Straight"] = { 30, 3 }, ["Flush"] = { 15, 2 },
    ["Full House"] = { 25, 2 }, ["Four of a Kind"] = { 30, 3 }, ["Straight Flush"] = { 40, 4 },
}
local PLANET_KEYS = {
    ["High Card"]="c_pluto", ["Pair"]="c_mercury", ["Two Pair"]="c_uranus",
    ["Three of a Kind"]="c_venus", ["Straight"]="c_saturn", ["Flush"]="c_jupiter",
    ["Full House"]="c_earth", ["Four of a Kind"]="c_mars", ["Straight Flush"]="c_neptune",
}
local PLANET_NAMES = {
    ["High Card"]="冥王星", ["Pair"]="水星", ["Two Pair"]="天王星",
    ["Three of a Kind"]="金星", ["Straight"]="土星", ["Flush"]="木星",
    ["Full House"]="地球", ["Four of a Kind"]="火星", ["Straight Flush"]="海王星",
}

local RANK_VAL = {
    [2]="2",[3]="3",[4]="4",[5]="5",[6]="6",[7]="7",[8]="8",[9]="9",[10]="10",[11]="Jack",[12]="Queen",[13]="King",[14]="Ace",
}
local SUITS = { "Spades", "Hearts", "Clubs", "Diamonds" }

local function clone_table(t)
    if type(t) ~= "table" then return t end
    local out = {}
    for k, v in pairs(t) do out[k] = clone_table(v) end
    return out
end

local function make_card(suit, id, enh, ed, seal)
    enh = enh or "Default Base"
    return {
        base = { suit = suit, id = id, value = RANK_VAL[id], nominal = (id == 14) and 11 or math.min(10, id) },
        ability = {
            name = enh, effect = enh,
            bonus = (enh == "Stone Card" and 50) or (enh == "Bonus Card" and 30) or 0,
            perma_bonus = 0,
            set = (enh == "Default Base") and "Default" or "Enhanced",
        },
        edition = ed and { [ed] = true } or nil,
        seal = seal,
        debuff = false,
        facing = "front",
        T = { x = 1, y = 1, w = 1, h = 1 },
        VT = { x = 1, y = 1, w = 1, h = 1 },
    }
end

local function make_joker(def, rng, allow_ed)
    local ed = nil
    if allow_ed then
        local roll = rng:next()
        if roll < 0.015 then ed = "negative"
        elseif roll < 0.04 then ed = "polychrome"
        elseif roll < 0.08 then ed = "holo"
        elseif roll < 0.13 then ed = "foil"
        end
    end
    local extra = clone_table(def.extra)
    local sell = math.max(1, math.floor(def.cost / 2))
    return {
        config = { center = { key = def.key, rarity = def.rarity, set = "Joker" } },
        ability = {
            name = def.name, set = "Joker",
            mult = def.mult or 0, chips = def.chips or 0,
            t_mult = 0, t_chips = 0,
            x_mult = def.x_mult or 1,
            extra = extra,
            eternal = false, perishable = false,
        },
        edition = ed and { [ed] = true } or nil,
        debuff = false,
        cost = def.cost + (ed and (ed == "negative" and 5 or (ed == "polychrome" and 5 or 3)) or 0),
        sell_cost = sell,
    }
end

local function default_hands()
    return {
        ["High Card"]       = { level = 1, chips = 5,   mult = 1,  played = 0, played_this_round = 0, visible = true },
        ["Pair"]            = { level = 1, chips = 10,  mult = 2,  played = 0, played_this_round = 0, visible = true },
        ["Two Pair"]        = { level = 1, chips = 20,  mult = 2,  played = 0, played_this_round = 0, visible = true },
        ["Three of a Kind"] = { level = 1, chips = 30,  mult = 3,  played = 0, played_this_round = 0, visible = true },
        ["Straight"]        = { level = 1, chips = 30,  mult = 4,  played = 0, played_this_round = 0, visible = true },
        ["Flush"]           = { level = 1, chips = 35,  mult = 4,  played = 0, played_this_round = 0, visible = true },
        ["Full House"]      = { level = 1, chips = 40,  mult = 4,  played = 0, played_this_round = 0, visible = true },
        ["Four of a Kind"]  = { level = 1, chips = 60,  mult = 7,  played = 0, played_this_round = 0, visible = true },
        ["Straight Flush"]  = { level = 1, chips = 100, mult = 8,  played = 0, played_this_round = 0, visible = true },
        ["Five of a Kind"]  = { level = 1, chips = 120, mult = 12, played = 0, played_this_round = 0, visible = false },
        ["Flush House"]     = { level = 1, chips = 140, mult = 14, played = 0, played_this_round = 0, visible = false },
        ["Flush Five"]      = { level = 1, chips = 160, mult = 16, played = 0, played_this_round = 0, visible = false },
    }
end

-- Helper to load coach snapshot via module
local SIM_DIR = (debug.getinfo(1, "S").source:match("^@(.+)/[^/]+$") or "tests")
local COACH = dofile(SIM_DIR .. "/../coach.lua")

-- Stub love.graphics
_G.love = { graphics = {} }

local function build_loc()
    local loc = { Joker = {}, Tarot = {}, Planet = {}, Spectral = {}, Voucher = {}, Tag = {}, Blind = {} }
    for _, j in ipairs(JOKER_POOL) do loc.Joker[j.key] = { name = j.name, text = { j.name } } end
    return { descriptions = loc }
end

local LOC = build_loc()

local function update_card_debuffs(cards, bkey, ante_played_ids)
    for _, c in ipairs(cards) do
        local d = false
        if bkey == "bl_club" and c.base.suit == "Clubs" then d = true
        elseif bkey == "bl_goad" and c.base.suit == "Spades" then d = true
        elseif bkey == "bl_window" and c.base.suit == "Diamonds" then d = true
        elseif bkey == "bl_head" and c.base.suit == "Hearts" then d = true
        elseif bkey == "bl_plant" and (c.base.id == 11 or c.base.id == 12 or c.base.id == 13) then d = true
        end
        c.debuff = d
    end
end

local function level_up(hands, hname)
    local h = hands[hname]
    local st = PLANET_HAND[hname]
    if h and st then
        h.level = h.level + 1
        h.chips = h.chips + st[1]
        h.mult = h.mult + st[2]
    end
end

local function make_planet_card(hname, cost)
    return {
        config = { center = { key = PLANET_KEYS[hname], set = "Planet", config = { hand_type = hname } } },
        ability = { name = PLANET_NAMES[hname], set = "Planet", consumeable = { hand_type = hname } },
        cost = cost or 3,
        sell_cost = 1,
    }
end

local function make_tarot_card(key, name, cost)
    return {
        config = { center = { key = key, set = "Tarot" } },
        ability = { name = name, set = "Tarot", consumeable = {} },
        cost = cost or 3,
        sell_cost = 1,
    }
end

local function random_joker_def(rng, exclude)
    for _ = 1, 20 do
        local r = rng:next()
        local rar = (r < 0.70 and 1) or (r < 0.95 and 2) or 3
        local def = rng:pick(BY_RARITY[rar])
        if not exclude[def.key] then return def end
    end
    return rng:pick(BY_RARITY[1])
end

-- Simple baseline shopper (naive: buys random affordable joker, keeps $10 interest floor, ignores synergies/pivots/vouchers)
local function baseline_shop_buy(G, rng)
    local s = G.shop_jokers.cards
    -- Naive: only buys if free slot and keeps >= $10 at ante <= 2, doesn't sell weak jokers, doesn't buy planets/vouchers intelligently
    for i = #s, 1, -1 do
        local c = s[i]
        if c.ability.set == "Joker" and #G.jokers.cards < G.jokers.config.card_limit then
            local keep_floor = (G.GAME.round_resets.ante <= 2) and 10 or 15
            if G.GAME.dollars - c.cost >= keep_floor or #G.jokers.cards == 0 then
                if G.GAME.dollars >= c.cost then
                    G.GAME.dollars = G.GAME.dollars - c.cost
                    G.jokers.cards[#G.jokers.cards + 1] = c
                    table.remove(s, i)
                end
            end
        end
    end
    -- Buy 1 random planet only if very rich
    if G.GAME.dollars >= 25 then
        local hlist = { "Flush", "Pair", "Two Pair", "Straight", "High Card" }
        level_up(G.GAME.hands, rng:pick(hlist))
        G.GAME.dollars = G.GAME.dollars - 4
    end
end

-- Smart coach shopper: uses coach.lua's real shop/synergy/pivot/voucher scoring!
local function coach_shop_buy(G, rng, stats)
    local function snapshot_now()
        local f = io.open(HOME .. "/.balatro-coach-state.json", "w")
        COACH.update(1.0)
        local rf = io.open(HOME .. "/.balatro-coach-state.json", "r")
        if not rf then return nil end
        rf:close()
        return true
    end

    -- Read live shop scoring directly by triggering coach build_snapshot via temporary export
    local function eval_shop_once()
        -- Force refresh by tweaking reroll/round timer
        G.STATE = G.STATES.SHOP
        COACH.update(1.0)
        local rf = io.open(HOME .. "/.balatro-coach-state.json", "r")
        if not rf then return nil end
        local raw = rf:read("*a")
        rf:close()
        return raw
    end

    -- Parse minimal fields we need using Lua patterns? Safer: evaluate via exported global hook or call directly through JSON.
    -- Better: we just read the live state via a tiny pure-Lua JSON decoder right below.
    return false
end

-- Minimal pure-Lua JSON decoder (fast, handles all outputs of coach.lua to_json)
local function json_decode(str)
    local pos = 1
    local len = #str
    local function skip()
        while pos <= len do
            local b = str:byte(pos)
            if b == 32 or b == 9 or b == 10 or b == 13 then pos = pos + 1 else break end
        end
    end
    local parse_val
    local function parse_str()
        pos = pos + 1 -- skip "
        local out = {}
        while pos <= len do
            local ch = str:sub(pos, pos)
            if ch == '"' then pos = pos + 1; return table.concat(out)
            elseif ch == '\\' then
                pos = pos + 1
                local esc = str:sub(pos, pos)
                if esc == 'n' then out[#out + 1] = '\n'
                elseif esc == 'r' then out[#out + 1] = '\r'
                elseif esc == 't' then out[#out + 1] = '\t'
                else out[#out + 1] = esc end
                pos = pos + 1
            else
                out[#out + 1] = ch
                pos = pos + 1
            end
        end
        return table.concat(out)
    end
    local function parse_num()
        local s = pos
        while pos <= len do
            local ch = str:sub(pos, pos)
            if ch:match("[%d%.%-+eE]") then pos = pos + 1 else break end
        end
        return tonumber(str:sub(s, pos - 1)) or 0
    end
    parse_val = function()
        skip()
        local ch = str:sub(pos, pos)
        if ch == '"' then return parse_str()
        elseif ch == '{' then
            pos = pos + 1; skip()
            local obj = {}
            if str:sub(pos, pos) == '}' then pos = pos + 1; return obj end
            while pos <= len do
                skip()
                local k = parse_str()
                skip(); pos = pos + 1 -- :
                obj[k] = parse_val()
                skip()
                local sep = str:sub(pos, pos)
                pos = pos + 1
                if sep == '}' then break end
            end
            return obj
        elseif ch == '[' then
            pos = pos + 1; skip()
            local arr = {}
            if str:sub(pos, pos) == ']' then pos = pos + 1; return arr end
            while pos <= len do
                arr[#arr + 1] = parse_val()
                skip()
                local sep = str:sub(pos, pos)
                pos = pos + 1
                if sep == ']' then break end
            end
            return arr
        elseif ch == 't' then pos = pos + 4; return true
        elseif ch == 'f' then pos = pos + 5; return false
        elseif ch == 'n' then pos = pos + 4; return nil
        else return parse_num() end
    end
    return parse_val()
end

local function get_coach_snap(G)
    -- Reset file check by deleting last state and ticking coach with dt >= POLL_INTERVAL
    COACH.update(1.0)
    local rf = io.open(HOME .. "/.balatro-coach-state.json", "r")
    if not rf then return nil end
    local raw = rf:read("*a")
    rf:close()
    local ok, obj = pcall(json_decode, raw)
    if ok then return obj end
    return nil
end

-- Update scaling jokers after a played hand in the simulator (mirrors Balatro card.lua)
local function apply_sim_planet_used(G, hname)
    level_up(G.GAME.hands, hname)
    for _, j in ipairs(G.jokers.cards) do
        if j.config.center.key == "j_constellation" then
            j.ability.x_mult = (tonumber(j.ability.x_mult) or 1) + 0.1
        end
    end
end

local function apply_sim_card_added(G)
    for _, j in ipairs(G.jokers.cards) do
        if j.config.center.key == "j_hologram" then
            j.ability.x_mult = (tonumber(j.ability.x_mult) or 1) + 0.25
        end
    end
end

local function apply_sim_sell_trigger(G)
    for _, j in ipairs(G.jokers.cards) do
        if j.config.center.key == "j_campfire" then
            j.ability.x_mult = (tonumber(j.ability.x_mult) or 1) + 0.25
        end
    end
end

local function sync_deck_scaling_jokers(G, base_deck)
    local steel_n, stone_n, enh_n = 0, 0, 0
    for _, c in ipairs(base_deck) do
        local nm = c.ability and c.ability.name or "Default Base"
        if nm ~= "Default Base" then enh_n = enh_n + 1 end
        if nm == "Steel Card" then steel_n = steel_n + 1
        elseif nm == "Stone Card" then stone_n = stone_n + 1 end
    end
    local tarot_used = (G.GAME.consumeable_usage_total and G.GAME.consumeable_usage_total.tarot) or 0
    for _, j in ipairs(G.jokers.cards) do
        local k = j.config.center.key
        if k == "j_steel_joker" then
            j.ability.steel_tally = steel_n
            j.ability.x_mult = 1 + 0.2 * steel_n
        elseif k == "j_stone" then
            j.ability.stone_tally = stone_n
            j.ability.chips = 25 * stone_n
        elseif k == "j_fortune_teller" then j.ability.mult = tarot_used
        elseif k == "j_drivers_license" then j.ability.driver_tally = enh_n
        end
    end
end

local function apply_arcana_tarot(G, base_deck, rng, main_hand, stats)
    G.GAME.consumeable_usage_total.tarot = (G.GAME.consumeable_usage_total.tarot or 0) + 1
    -- Realistic high-value Arcana selection (draw 3 tarots, pick best available)
    local roll = rng:next()
    local total_sell = 0
    for _, j in ipairs(G.jokers.cards) do total_sell = total_sell + (j.sell_cost or 0) end
    local want_suit = nil
    if main_hand == "Flush" then
        local sc = {}
        for _, c in ipairs(base_deck) do sc[c.base.suit] = (sc[c.base.suit] or 0) + 1 end
        local best = -1
        for s, n in pairs(sc) do if n > best then best = n; want_suit = s end end
    end
    if G.GAME.dollars >= 12 and roll < 0.22 then
        -- Hermit: double money up to +$20
        G.GAME.dollars = G.GAME.dollars + math.min(20, math.max(0, G.GAME.dollars))
    elseif total_sell >= 12 and roll < 0.36 then
        -- Temperance: cash equal to joker sell values
        G.GAME.dollars = G.GAME.dollars + math.min(50, total_sell)
    elseif want_suit and roll < 0.56 then
        -- Sun/Moon/Star/World: convert 3 off-suit cards to main suit
        local done = 0
        for _, c in ipairs(base_deck) do
            if c.base.suit ~= want_suit then
                c.base.suit = want_suit
                done = done + 1
                if done >= 3 then break end
            end
        end
    elseif roll < 0.68 and #base_deck > 30 then
        -- Hanged Man: remove 2 weak cards to thin deck
        table.sort(base_deck, function(a, b) return a.base.id < b.base.id end)
        table.remove(base_deck, 1)
        table.remove(base_deck, 1)
    elseif roll < 0.80 then
        -- Chariot: turn a high card into Steel Card (x1.5 held)
        for i = #base_deck, 1, -1 do
            local c = base_deck[i]
            if (c.ability.name == "Default Base") and c.base.id >= 10 then
                c.ability.name = "Steel Card"; c.ability.effect = "Steel Card"; c.ability.set = "Enhanced"
                break
            end
        end
    elseif roll < 0.90 then
        -- Justice: turn a high card into Glass Card (x2 scored)
        for i = #base_deck, 1, -1 do
            local c = base_deck[i]
            if (c.ability.name == "Default Base") and c.base.id >= 8 then
                c.ability.name = "Glass Card"; c.ability.effect = "Glass Card"; c.ability.set = "Enhanced"
                break
            end
        end
    else
        -- Wheel of Fortune (1/4): add Polychrome/Holo/Foil to an editionless Joker
        if rng:next() < 0.25 then
            for _, j in ipairs(G.jokers.cards) do
                if not j.edition then
                    local er = rng:next()
                    j.edition = (er < 0.15 and { polychrome = true }) or (er < 0.50 and { holo = true }) or { foil = true }
                    break
                end
            end
        end
    end
    sync_deck_scaling_jokers(G, base_deck)
end

local function add_standard_pack_card(G, base_deck, rng)
    local suit = rng:pick(SUITS)
    local id = rng:int(2, 14)
    local er = rng:next()
    local enh = (er < 0.25 and "Bonus Card") or (er < 0.45 and "Mult Card") or (er < 0.65 and "Glass Card") or (er < 0.85 and "Steel Card") or "Lucky Card"
    local edr = rng:next()
    local ed = (edr < 0.08 and "polychrome") or (edr < 0.20 and "holo") or (edr < 0.35 and "foil") or nil
    local sr = rng:next()
    local seal = (sr < 0.18 and "Blue") or (sr < 0.32 and "Red") or (sr < 0.42 and "Gold") or nil
    base_deck[#base_deck + 1] = make_card(suit, id, enh, ed, seal)
    apply_sim_card_added(G)
    sync_deck_scaling_jokers(G, base_deck)
end

local function apply_sim_hand_scaling(G, hname, played_cards, scoring_cards)
    local has_face = false
    for _, c in ipairs(scoring_cards or played_cards) do
        if not c.debuff and (c.base.id == 11 or c.base.id == 12 or c.base.id == 13) then has_face = true end
    end
    local played_after = G.GAME.hands[hname].played
    for i = #G.jokers.cards, 1, -1 do
        local j = G.jokers.cards[i]
        local k = j.config.center.key
        local a = j.ability
        if k == "j_green_joker" then
            a.mult = a.mult + 1
        elseif k == "j_ride_the_bus" then
            if has_face then a.mult = 0 else a.mult = a.mult + 1 end
        elseif k == "j_trousers" and (hname == "Two Pair" or hname == "Full House" or hname == "Flush House") then
            a.mult = a.mult + 2
        elseif k == "j_square" and #played_cards == 4 then
            a.extra.chips = a.extra.chips + 4
        elseif k == "j_runner" and (hname == "Straight" or hname == "Straight Flush") then
            a.extra.chips = a.extra.chips + 15
        elseif k == "j_ice_cream" then
            a.extra.chips = a.extra.chips - 5
            if a.extra.chips <= 0 then table.remove(G.jokers.cards, i) end
        elseif k == "j_popcorn" then
            -- popcorn drops at end of round, not per hand
        elseif k == "j_wee" then
            for _, c in ipairs(scoring_cards or {}) do
                if not c.debuff and c.base.id == 2 then a.extra.chips = a.extra.chips + 8 end
            end
        elseif k == "j_obelisk" then
            local reset = true
            for hk, hv in pairs(G.GAME.hands) do
                if hk ~= hname and hv.played >= played_after and hv.visible then reset = false; break end
            end
            if reset then a.x_mult = 1 else a.x_mult = a.x_mult + 0.2 end
        elseif k == "j_hologram" then
            -- updated when cards added
        end
    end
end

local function apply_sim_discard_scaling(G, discarded)
    local hname = nil
    -- Exact Burnt Joker trigger on first discard (incl. Blueprint/Brainstorm copies!)
    if G.GAME.current_round.discards_used == 1 then
        local burnt_n = 0
        local has_burnt = false
        for _, j in ipairs(G.jokers.cards) do
            local k = j.config.center.key
            if k == "j_burnt" then has_burnt = true; burnt_n = burnt_n + 1 end
        end
        if has_burnt then
            for i, j in ipairs(G.jokers.cards) do
                local k = j.config.center.key
                if k == "j_blueprint" and G.jokers.cards[i + 1] and G.jokers.cards[i + 1].config.center.key == "j_burnt" then
                    burnt_n = burnt_n + 1
                elseif k == "j_brainstorm" and G.jokers.cards[1] and G.jokers.cards[1].config.center.key == "j_burnt" then
                    burnt_n = burnt_n + 1
                end
            end
            local rc, sc = {}, {}
            for _, c in ipairs(discarded) do
                rc[c.base.id] = (rc[c.base.id] or 0) + 1
                sc[c.base.suit] = (sc[c.base.suit] or 0) + 1
            end
            local top_r, top_s, pairs_n = 0, 0, 0
            for _, v in pairs(rc) do
                if v > top_r then top_r = v end
                if v >= 2 then pairs_n = pairs_n + 1 end
            end
            for _, v in pairs(sc) do if v > top_s then top_s = v end end
            if #discarded == 5 and top_s == 5 then hname = "Flush"
            elseif pairs_n >= 2 and top_r == 2 then hname = "Two Pair"
            elseif top_r >= 3 and pairs_n >= 2 then hname = "Full House"
            elseif top_r >= 4 then hname = "Four of a Kind"
            elseif top_r == 3 then hname = "Three of a Kind"
            elseif top_r == 2 then hname = "Pair"
            else hname = "High Card" end
            for _ = 1, burnt_n do apply_sim_planet_used(G, hname) end
        end
    end
    for _, j in ipairs(G.jokers.cards) do
        local k = j.config.center.key
        if k == "j_green_joker" then
            j.ability.mult = math.max(0, j.ability.mult - 1)
        elseif k == "j_ramen" then
            j.ability.x_mult = math.max(1, j.ability.x_mult - 0.01 * #discarded)
        end
    end
end

-- Run a single full 8-ante game
local function run_one_game(seed, mode_name, stats)
    local rng = make_rng(seed)
    local base_deck = {}
    for _, s in ipairs(SUITS) do
        for r = 2, 14 do
            base_deck[#base_deck + 1] = make_card(s, r)
        end
    end

    local states = {
        MENU=0, SELECTING_HAND=1, HAND_PLAYED=2, SHOP=3, BLIND_SELECT=4,
        BUFFOON_PACK=5, TAROT_PACK=6, PLANET_PACK=7, SPECTRAL_PACK=8, STANDARD_PACK=9,
        ROUND_EVAL=10, GAME_OVER=11,
    }
    local boss_order = clone_table(BOSS_POOL)
    shuffle(boss_order, rng)
    local shop_jokers_area = { cards = {} }
    local shop_vouchers_area = { cards = {} }
    local shop_booster_area = { cards = {} }

    local G = {
        STATES = states,
        STATE = states.SELECTING_HAND,
        P_CENTERS = {},
        P_BLINDS = { bl_small={mult=1}, bl_big={mult=1.5}, bl_wall={mult=4} },
        localization = LOC,
        GAME = {
            round_resets = {
                ante = 1, blind_ante = 1,
                blind_choices = { Small="bl_small", Big="bl_big", Boss=boss_order[1] },
                blind_states = { Small="Select", Big="Upcoming", Boss="Upcoming" },
                blind_tags = { Small=rng:pick(TAG_POOL), Big=rng:pick(TAG_POOL) },
            },
            round = 0,
            dollars = 4,
            bankrupt_at = 0,
            interest_cap = 25,
            chips = 0,
            stake = (difficulty == "purple" and 6 or 1),
            win_ante = 8,
            starting_deck_size = 52,
            used_vouchers = {},
            tags = {},
            hands = default_hands(),
            selected_back = { name="Red Deck", key="b_red", effect={center={key="b_red"}} },
            blind = { name="Small Blind", chips=300, disabled=false, config={blind={key="bl_small"}}, hands={} },
            current_round = {
                hands_left=4, hands_played=0, discards_left=3, discards_used=0,
                reroll_cost=5, most_played_poker_hand="High Card",
                current_hand={chips=0, mult=0, chip_total=0},
                ancient_card={suit=rng:pick(SUITS)},
                idol_card={rank="Ace", suit="Spades"},
            },
            consumeable_usage_total = { tarot = 0 },
        },
        hand = { cards = {} },
        play = { cards = {} },
        deck = { cards = {} },
        playing_cards = base_deck,
        jokers = { cards = {}, config = { card_limit = 5 } },
        consumeables = { cards = {}, config = { card_limit = 2 } },
        shop_jokers = shop_jokers_area,
        shop_vouchers = shop_vouchers_area,
        shop_booster = shop_booster_area,
    }
    _G.G = G
    local base_hands = 4
    local base_discards = 3
    local base_hand_size = 8
    local shop_discount = 1.0
    local shop_slots = 2
    local reroll_base = 5
    local pivots_taken = 0
    local last_main_hand = ""
    local voucher_seen = {}

    local function most_played()
        local best_h, best_p = "High Card", -1
        for hk, hv in pairs(G.GAME.hands) do
            if hv.played > best_p then best_p = hv.played; best_h = hk end
        end
        return best_h
    end

    local function populate_shop()
        shop_jokers_area.cards = {}
        shop_vouchers_area.cards = {}
        shop_booster_area.cards = {}
        local owned = {}
        for _, j in ipairs(G.jokers.cards) do owned[j.config.center.key] = true end
        for _ = 1, shop_slots do
            local def = random_joker_def(rng, owned)
            owned[def.key] = true
            local c = make_joker(def, rng, true)
            c.cost = math.max(1, math.floor(c.cost * shop_discount))
            shop_jokers_area.cards[#shop_jokers_area.cards + 1] = c
        end
        -- 1 Voucher
        for _ = 1, 10 do
            local v = rng:pick(VOUCHER_POOL)
            if not G.GAME.used_vouchers[v.key] and not voucher_seen[v.key] then
                if v.key ~= "v_antimatter" or G.GAME.used_vouchers["v_blank"] then
                    voucher_seen[v.key] = true
                    shop_vouchers_area.cards[#shop_vouchers_area.cards + 1] = {
                        config = { center = { key = v.key, set = "Voucher" } },
                        ability = { name = v.name, set = "Voucher" },
                        cost = math.max(1, math.floor(v.cost * shop_discount)),
                        sell_cost = 0,
                    }
                    break
                end
            end
        end
        -- 2 boosters: Planet pack & Buffoon/Arcana/Standard pack
        shop_booster_area.cards[#shop_booster_area.cards + 1] = {
            config = { center = { key = "p_celestial_normal_1", set = "Booster" } },
            ability = { name = "Celestial Pack", set = "Booster" },
            cost = math.max(1, math.floor(4 * shop_discount)),
            _pack_kind = "planet",
        }
        local p2 = (ruleset == "full")
            and ((rng:next() < 0.38 and "buffoon") or (rng:next() < 0.68 and "arcana") or "standard")
            or "buffoon"
        shop_booster_area.cards[#shop_booster_area.cards + 1] = {
            config = { center = { key = (p2 == "buffoon" and "p_buffoon_normal_1") or (p2 == "arcana" and "p_arcana_normal_1") or "p_standard_normal_1", set = "Booster" } },
            ability = { name = (p2 == "buffoon" and "Buffoon Pack") or (p2 == "arcana" and "Arcana Pack") or "Standard Pack", set = "Booster" },
            cost = math.max(1, math.floor(4 * shop_discount)),
            _pack_kind = p2,
        }
    end

    local function apply_voucher(vkey)
        G.GAME.used_vouchers[vkey] = true
        if vkey == "v_grabber" then base_hands = base_hands + 1
        elseif vkey == "v_wasteful" then base_discards = base_discards + 1
        elseif vkey == "v_overstock_norm" then shop_slots = shop_slots + 1
        elseif vkey == "v_clearance_sale" then shop_discount = 0.75
        elseif vkey == "v_seed_money" then G.GAME.interest_cap = 50
        elseif vkey == "v_paint_brush" then base_hand_size = base_hand_size + 1
        elseif vkey == "v_reroll_surplus" then reroll_base = math.max(1, reroll_base - 2)
        elseif vkey == "v_antimatter" then G.jokers.config.card_limit = G.jokers.config.card_limit + 1
        end
    end

    for ante = 1, 8 do
        G.GAME.round_resets.ante = ante
        G.GAME.round_resets.blind_ante = ante
        G.GAME._dc_used_ante = false
        local bkey_boss = boss_order[((ante - 1) % #boss_order) + 1]
        if ante == 8 and difficulty == "purple" then bkey_boss = "bl_wall" end
        G.GAME.round_resets.blind_choices = { Small="bl_small", Big="bl_big", Boss=bkey_boss }
        G.GAME.round_resets.blind_states = { Small="Select", Big="Upcoming", Boss="Upcoming" }
        G.GAME.round_resets.blind_tags = { Small=rng:pick(TAG_POOL), Big=rng:pick(TAG_POOL) }

        for _, kind in ipairs({ "Small", "Big", "Boss" }) do
            local bkey = G.GAME.round_resets.blind_choices[kind]
            local mult = (kind == "Small" and 1) or (kind == "Big" and 1.5) or (bkey == "bl_wall" and 4 or 2)
            local target = math.floor(CURVE[ante] * mult)

            -- Optimal joker order for coach mode: +Mult/Chips left, ×Mult right, Blueprint directly left of strongest ×Mult, Brainstorm rightmost!
            local function arrange_coach_jokers(cards)
                if #cards < 2 then return end
                local bp_card, bs_card = nil, nil
                local others = {}
                local function xval(j)
                    local k = j.config.center.key
                    if (j.ability.x_mult or 1) > 1 then return tonumber(j.ability.x_mult) or 1 end
                    if k == "j_duo" or k == "j_tribe" then return 2 end
                    if k == "j_trio" or k == "j_order" or k == "j_card_sharp" or k == "j_blackboard" or k == "j_acrobat" then return 3 end
                    if k == "j_family" then return 4 end
                    if j.edition and j.edition.polychrome then return 1.5 end
                    return 1
                end
                for _, j in ipairs(cards) do
                    local k = j.config.center.key
                    if k == "j_blueprint" and not bp_card then bp_card = j
                    elseif k == "j_brainstorm" and not bs_card then bs_card = j
                    else others[#others + 1] = j end
                end
                table.sort(others, function(a, b)
                    local xa, xb = xval(a), xval(b)
                    if xa ~= xb then return xa < xb end
                    return a.config.center.key < b.config.center.key
                end)
                local arranged = {}
                if bs_card and #others > 0 then
                    -- Place strongest ×Mult at slot 1 so Brainstorm copies it!
                    -- If Blueprint is also owned, put Blueprint at slot 1 and strongest ×Mult at slot 2
                    -- so BP copies ×Mult and BS copies BP -> 3x triggers!
                    local best_x = table.remove(others, #others)
                    if bp_card then
                        arranged[#arranged + 1] = bp_card
                        arranged[#arranged + 1] = best_x
                    else
                        arranged[#arranged + 1] = best_x
                    end
                    for _, o in ipairs(others) do arranged[#arranged + 1] = o end
                    arranged[#arranged + 1] = bs_card
                elseif bp_card and #others > 0 then
                    local best_x = table.remove(others, #others)
                    for _, o in ipairs(others) do arranged[#arranged + 1] = o end
                    arranged[#arranged + 1] = bp_card
                    arranged[#arranged + 1] = best_x
                else
                    for _, o in ipairs(others) do arranged[#arranged + 1] = o end
                    if bp_card then arranged[#arranged + 1] = bp_card end
                    if bs_card then arranged[#arranged + 1] = bs_card end
                end
                for i = 1, #arranged do cards[i] = arranged[i] end
            end

            -- Blind select: decide boss reroll (directors_cut/retcon) and skip?
            if mode_name == "coach" and kind == "Boss" then
                local can_rr = G.GAME.used_vouchers["v_retcon"] or (G.GAME.used_vouchers["v_directors_cut"] and not G.GAME._dc_used_ante)
                if can_rr and G.GAME.dollars >= 10 then
                    G.STATE = states.BLIND_SELECT
                    G.GAME.round_resets.blind_states[kind] = "Select"
                    local bsnap = get_coach_snap(G)
                    if bsnap and bsnap.boss_reroll_recommended then
                        G.GAME.dollars = G.GAME.dollars - 10
                        G.GAME._dc_used_ante = true
                        local new_b = rng:pick(BOSS_POOL)
                        for _ = 1, 5 do
                            if new_b ~= bkey then break end
                            new_b = rng:pick(BOSS_POOL)
                        end
                        bkey = new_b
                        G.GAME.round_resets.blind_choices.Boss = bkey
                        mult = (bkey == "bl_wall" and 4 or 2)
                        target = math.floor(CURVE[ante] * mult)
                    end
                end
            end
            local skipped = false
            if mode_name == "coach" and kind ~= "Boss" then
                G.STATE = states.BLIND_SELECT
                G.GAME.round_resets.blind_states[kind] = "Select"
                local tag = G.GAME.round_resets.blind_tags[kind]
                if ante >= 2 and #G.jokers.cards >= 2 and (tag == "tag_investment" or tag == "tag_coupon" or (ruleset == "full" and (tag == "tag_negative" or tag == "tag_polychrome" or tag == "tag_rare"))) then
                    skipped = true
                    if tag == "tag_investment" then G.GAME.dollars = G.GAME.dollars + 15
                    elseif tag == "tag_coupon" then shop_discount = math.min(shop_discount, 0.5)
                    elseif tag == "tag_rare" and #G.jokers.cards < G.jokers.config.card_limit then
                        local def = rng:pick(BY_RARITY[3])
                        G.jokers.cards[#G.jokers.cards + 1] = make_joker(def, rng, false)
                    elseif tag == "tag_negative" then
                        local def = rng:pick(BY_RARITY[rng:next() < 0.5 and 1 or 2])
                        local nj = make_joker(def, rng, false)
                        nj.edition = { negative = true }
                        G.jokers.cards[#G.jokers.cards + 1] = nj
                    elseif tag == "tag_polychrome" and #G.jokers.cards < G.jokers.config.card_limit then
                        local def = rng:pick(BY_RARITY[rng:next() < 0.6 and 1 or 2])
                        local pj = make_joker(def, rng, false)
                        pj.edition = { polychrome = true }
                        G.jokers.cards[#G.jokers.cards + 1] = pj
                    end
                end
            end
            if skipped then
                G.GAME.round_resets.blind_states[kind] = "Skipped"
                goto next_blind
            end

            G.GAME.round_resets.blind_states[kind] = "Current"
            G.GAME.round = G.GAME.round + 1
            G.GAME.chips = 0
            -- Sync dynamic deck scalers and honor Luchador against lethal Boss
            sync_deck_scaling_jokers(G, base_deck)
            local boss_disabled_now = false
            if mode_name == "coach" and kind == "Boss" and (bkey == "bl_plant" or bkey == "bl_needle" or bkey == "bl_eye" or bkey == "bl_wall" or bkey == "bl_water") then
                for ji = #G.jokers.cards, 1, -1 do
                    if G.jokers.cards[ji].config.center.key == "j_luchador" then
                        table.remove(G.jokers.cards, ji)
                        apply_sim_sell_trigger(G)
                        boss_disabled_now = true
                        if bkey == "bl_wall" then target = math.floor(CURVE[ante] * 2) end
                        break
                    end
                end
            end
            G.GAME.blind = {
                name = kind, chips = target, disabled = boss_disabled_now,
                config = { blind = { key = bkey } }, hands = {}, only_hand = nil,
            }
            local h_left = (bkey == "bl_needle" and not boss_disabled_now) and 1 or base_hands
            local d_left = (bkey == "bl_water" and not boss_disabled_now) and 0 or base_discards
            local h_size = (bkey == "bl_manacle" and not boss_disabled_now) and math.max(5, base_hand_size - 1) or base_hand_size
            G.GAME.current_round.hands_left = h_left
            G.GAME.current_round.hands_played = 0
            G.GAME.current_round.discards_left = d_left
            G.GAME.current_round.discards_used = 0
            G.GAME.current_round.ancient_card = { suit = rng:pick(SUITS) }
            G.GAME.current_round.most_played_poker_hand = most_played()
            for _, hv in pairs(G.GAME.hands) do hv.played_this_round = 0 end

            -- Build fresh round deck
            local deck = {}
            for _, c in ipairs(base_deck) do deck[#deck + 1] = c end
            shuffle(deck, rng)
            update_card_debuffs(deck, bkey)
            G.deck.cards = deck
            G.hand.cards = {}
            for _ = 1, h_size do
                if #G.deck.cards > 0 then G.hand.cards[#G.hand.cards + 1] = table.remove(G.deck.cards) end
            end

            -- Play blind
            G.STATE = states.SELECTING_HAND
            local guard = 0
            while G.GAME.chips < target and G.GAME.current_round.hands_left > 0 and guard < 20 do
                guard = guard + 1
                G.GAME.current_round.most_played_poker_hand = most_played()
                -- Optimal joker order for coach mode (simple xMult right, Blueprint left of best xMult)
                if mode_name == "coach" and #G.jokers.cards >= 2 then
                    arrange_coach_jokers(G.jokers.cards)
                end

                local snap = get_coach_snap(G)
                local bp = snap and snap.best_plays and snap.best_plays[1]
                local rec = snap and snap.recommended_action or "play"

                local did_discard = false
                if (mode_name == "coach" or mode_name == "casual") and (rec == "discard" or rec == "hand_as_discard") then
                    local d_idx = nil
                    if mode_name == "coach" and snap.burnt_discard and snap.burnt_discard.indices and #snap.burnt_discard.indices > 0 then
                        d_idx = snap.burnt_discard.indices
                    elseif snap.mc_lookahead and snap.mc_lookahead.best_action == rec and snap.mc_lookahead.best_indices and #snap.mc_lookahead.best_indices > 0 then
                        d_idx = snap.mc_lookahead.best_indices
                    elseif snap.draw_advice and snap.draw_advice.discard_indices and #snap.draw_advice.discard_indices > 0 then
                        d_idx = snap.draw_advice.discard_indices
                    end
                    if d_idx and #d_idx > 0 then
                        local drop = {}
                        for _, ix in ipairs(d_idx) do drop[ix] = true end
                        local kept, dropped = {}, {}
                        for i, c in ipairs(G.hand.cards) do
                            if drop[i] then dropped[#dropped + 1] = c else kept[#kept + 1] = c end
                        end
                        G.hand.cards = kept
                        if rec == "discard" and G.GAME.current_round.discards_left > 0 then
                            G.GAME.current_round.discards_left = G.GAME.current_round.discards_left - 1
                            G.GAME.current_round.discards_used = G.GAME.current_round.discards_used + 1
                            apply_sim_discard_scaling(G, dropped)
                            did_discard = true
                        elseif G.GAME.current_round.hands_left > 1 then
                            G.GAME.current_round.hands_left = G.GAME.current_round.hands_left - 1
                            G.GAME.current_round.hands_played = G.GAME.current_round.hands_played + 1
                            did_discard = true
                        end
                        local draw_n = (bkey == "bl_serpent") and 3 or (h_size - #G.hand.cards)
                        for _ = 1, math.max(0, draw_n) do
                            if #G.deck.cards > 0 and #G.hand.cards < h_size then
                                G.hand.cards[#G.hand.cards + 1] = table.remove(G.deck.cards)
                            end
                        end
                    end
                end

                if not did_discard then
                    if not bp then
                        -- No valid play due to Eye/Mouth/Psychic: discard or lose hand
                        if G.GAME.current_round.discards_left > 0 then
                            local drop_n = math.min(5, #G.hand.cards)
                            local dropped = {}
                            for _ = 1, drop_n do dropped[#dropped + 1] = table.remove(G.hand.cards, 1) end
                            G.GAME.current_round.discards_left = G.GAME.current_round.discards_left - 1
                            G.GAME.current_round.discards_used = G.GAME.current_round.discards_used + 1
                            apply_sim_discard_scaling(G, dropped)
                        else
                            G.GAME.current_round.hands_left = G.GAME.current_round.hands_left - 1
                        end
                        local draw_n = (bkey == "bl_serpent") and 3 or (h_size - #G.hand.cards)
                        for _ = 1, math.max(0, draw_n) do
                            if #G.deck.cards > 0 and #G.hand.cards < h_size then
                                G.hand.cards[#G.hand.cards + 1] = table.remove(G.deck.cards)
                            end
                        end
                    else
                        local hname = bp.hand
                        local sc = tonumber(bp.score) or 0
                        local pset = {}
                        for _, ix in ipairs(bp.indices or {}) do pset[ix] = true end
                        local played, kept = {}, {}
                        for i, c in ipairs(G.hand.cards) do
                            if pset[i] then played[#played + 1] = c else kept[#kept + 1] = c end
                        end
                        local sc_set = {}
                        for _, ix in ipairs(bp.scoring_indices or bp.indices or {}) do sc_set[ix] = true end
                        local scoring = {}
                        for i, c in ipairs(G.hand.cards) do
                            if sc_set[i] then scoring[#scoring + 1] = c end
                        end
                        G.hand.cards = kept
                        G.GAME.chips = G.GAME.chips + sc
                        G.GAME.current_round.hands_left = G.GAME.current_round.hands_left - 1
                        G.GAME.current_round.hands_played = G.GAME.current_round.hands_played + 1
                        G.GAME.hands[hname].played = G.GAME.hands[hname].played + 1
                        G.GAME.hands[hname].played_this_round = G.GAME.hands[hname].played_this_round + 1
                        if bkey == "bl_eye" then G.GAME.blind.hands[hname] = true end
                        if bkey == "bl_mouth" and not G.GAME.blind.only_hand then G.GAME.blind.only_hand = hname end
                        if bkey == "bl_tooth" then G.GAME.dollars = G.GAME.dollars - #played end
                        if bkey == "bl_arm" and G.GAME.hands[hname].level > 1 then
                            local st = PLANET_HAND[hname]
                            G.GAME.hands[hname].level = G.GAME.hands[hname].level - 1
                            G.GAME.hands[hname].chips = G.GAME.hands[hname].chips - st[1]
                            G.GAME.hands[hname].mult = G.GAME.hands[hname].mult - st[2]
                        end
                        apply_sim_hand_scaling(G, hname, played, scoring)
                        local draw_n = (bkey == "bl_serpent") and 3 or (h_size - #G.hand.cards)
                        for _ = 1, math.max(0, draw_n) do
                            if #G.deck.cards > 0 and #G.hand.cards < h_size then
                                G.hand.cards[#G.hand.cards + 1] = table.remove(G.deck.cards)
                            end
                        end
                    end
                end
            end

            if G.GAME.chips < target then
                stats.losses = stats.losses + 1
                stats.death_ante[ante] = (stats.death_ante[ante] or 0) + 1
                stats.death_boss[bkey] = (stats.death_boss[bkey] or 0) + 1
                stats.sum_ante = stats.sum_ante + ante
                return false, ante
            end

            -- Round payout (incl. real Blue Seal held-in-hand Planet & Campfire Boss reset!)
            G.GAME.round_resets.blind_states[kind] = "Defeated"
            if ruleset == "full" then
                for _, hc in ipairs(G.hand.cards) do
                    if hc.seal == "Blue" then
                        apply_sim_planet_used(G, most_played())
                    end
                end
            end
            if kind == "Boss" then
                for _, j in ipairs(G.jokers.cards) do
                    if j.config.center.key == "j_campfire" then j.ability.x_mult = 1 end
                end
            end
            local base_reward = (kind == "Small" and 3) or (kind == "Big" and 4) or 5
            local interest = math.min(math.floor(G.GAME.interest_cap / 5), math.floor(math.max(0, G.GAME.dollars) / 5))
            local econ_bonus = 0
            for i = #G.jokers.cards, 1, -1 do
                local j = G.jokers.cards[i]
                local k = j.config.center.key
                if k == "j_golden" then econ_bonus = econ_bonus + 4
                elseif k == "j_egg" then j.sell_cost = j.sell_cost + 3
                elseif k == "j_rocket" then
                    econ_bonus = econ_bonus + (j.ability.extra.dollars or 1)
                    if kind == "Boss" then j.ability.extra.dollars = (j.ability.extra.dollars or 1) + 2 end
                elseif k == "j_popcorn" then
                    j.ability.mult = j.ability.mult - 4
                    if j.ability.mult <= 0 then table.remove(G.jokers.cards, i) end
                end
            end
            G.GAME.dollars = G.GAME.dollars + base_reward + G.GAME.current_round.hands_left + interest + econ_bonus

            -- Shop phase (skip shop after Ante 8 Boss win)
            if not (ante == 8 and kind == "Boss") then
                G.STATE = states.SHOP
                G.GAME.current_round.reroll_cost = reroll_base
                G.GAME.current_round.most_played_poker_hand = most_played()
                populate_shop()
                if mode_name == "baseline" or mode_name == "casual" then
                    baseline_shop_buy(G, rng)
                else
                    -- Coach-driven shop loop using live coach.lua shop_score / vouchers / sell_plan / archetype pivot!
                    local just_bought = {}
                    local function run_shop_pass(snap_in)
                        if not snap_in or not snap_in.shop then return end
                        -- 1. Buy high-value affordable vouchers strictly via coach.lua's VOUCHER_META shop_score!
                        for _, it in ipairs(snap_in.shop) do
                            if it.kind == "voucher" and (tonumber(it.shop_score) or 0) >= 28 and G.GAME.dollars >= (tonumber(it.cost) or 99) and (#G.jokers.cards >= 2 or G.GAME.dollars >= (tonumber(it.cost) or 99) + 6) then
                                for i = #shop_vouchers_area.cards, 1, -1 do
                                    local vc = shop_vouchers_area.cards[i]
                                    if vc.config.center.key == it.key then
                                        G.GAME.dollars = G.GAME.dollars - vc.cost
                                        apply_voucher(it.key)
                                        table.remove(shop_vouchers_area.cards, i)
                                        break
                                    end
                                end
                            end
                        end
                        -- 2. Buy best shop jokers per coach shop_score (avoiding anti-synergy & protecting tier>=2 cores!)
                        for _ = 1, 3 do
                            local s2 = get_coach_snap(G)
                            if not s2 or not s2.shop then break end
                            local best_it, best_score = nil, 20
                            for _, it in ipairs(s2.shop) do
                                if it.slot == "joker" and (it.ready or it.can_buy_after_selling) and not it.hard_cond then
                                    local sc = tonumber(it.shop_score) or 0
                                    local syn = tonumber(it.synergy_bonus) or 0
                                    local cost = tonumber(it.cost) or 99
                                    local cur_interest = math.min(G.GAME.interest_cap, math.floor(math.max(0, G.GAME.dollars) / 5) * 5)
                                    local breaks_interest = (G.GAME.dollars - cost) < cur_interest
                                    local combat_n = tonumber(s2.combat_joker_count) or 0
                                    -- Pro interest discipline: at Ante 1-3 once we have >=1 live combat joker,
                                    -- only break an interest bracket for genuinely strong/core jokers (sc >= 34)!
                                    local interest_ok = (ante >= 4) or (combat_n == 0) or (not breaks_interest) or (sc >= 34)
                                    if syn > -8 and sc > best_score and interest_ok then
                                        -- Never resell a joker bought inside this exact shop!
                                        local sells_fresh = false
                                        if not it.ready and it.sell_plan then
                                            for _, sp in ipairs(it.sell_plan) do
                                                if just_bought[sp.name] then sells_fresh = true; break end
                                            end
                                        end
                                        if not sells_fresh and (it.ready or (not it.sell_plan_risky and sc >= 34)) then
                                            best_score = sc
                                            best_it = it
                                        end
                                    end
                                end
                            end
                            if not best_it then break end
                            if not best_it.ready and best_it.sell_plan then
                                local to_sell = {}
                                for _, sp in ipairs(best_it.sell_plan) do to_sell[sp.name] = true end
                                for ji = #G.jokers.cards, 1, -1 do
                                    local j = G.jokers.cards[ji]
                                    if to_sell[j.ability.name] then
                                        G.GAME.dollars = G.GAME.dollars + j.sell_cost
                                        table.remove(G.jokers.cards, ji)
                                        apply_sim_sell_trigger(G)
                                        to_sell[j.ability.name] = nil
                                        pivots_taken = pivots_taken + 1
                                        if #stats.pivot_examples < 5 and s2.pivot_advice and s2.pivot_advice.should_pivot then
                                            stats.pivot_examples[#stats.pivot_examples + 1] = string.format(
                                                "seed=%d A%d: 卖「%s」换「%s」(%s)",
                                                seed, ante, j.ability.name, best_it.name or best_it.key,
                                                s2.pivot_advice.reason or ""
                                            )
                                        end
                                    end
                                end
                            end
                            for si, sc_card in ipairs(shop_jokers_area.cards) do
                                if sc_card.config.center.key == best_it.key and G.GAME.dollars >= sc_card.cost then
                                    local is_neg = sc_card.edition and sc_card.edition.negative
                                    if is_neg or #G.jokers.cards < G.jokers.config.card_limit then
                                        G.GAME.dollars = G.GAME.dollars - sc_card.cost
                                        G.jokers.cards[#G.jokers.cards + 1] = sc_card
                                        just_bought[sc_card.ability.name] = true
                                        table.remove(shop_jokers_area.cards, si)
                                        break
                                    end
                                end
                            end
                        end
                    end

                    local snap = get_coach_snap(G)
                    run_shop_pass(snap)
                    -- 2.5. If coach flags cash overflow, reroll aggressively to turn idle cash into ×Mult / engines
                    -- (up to 3x at Ante 3-6 keeping modest floor, up to 6x spending down at Ante 7-8!).
                    local max_rr = (ante >= 7) and 6 or 3
                    local keep_rr = (ante >= 7) and 0 or 8
                    for _ = 1, max_rr do
                        local rs = get_coach_snap(G)
                        local rcost = G.GAME.current_round.reroll_cost
                        if rs and rs.cash_overflow and G.GAME.dollars >= rcost + keep_rr and ante >= 3 then
                            G.GAME.dollars = G.GAME.dollars - rcost
                            G.GAME.current_round.reroll_cost = rcost + 1
                            for _, j in ipairs(G.jokers.cards) do
                                if j.config.center.key == "j_flash" then j.ability.mult = (j.ability.mult or 0) + 2 end
                            end
                            shop_jokers_area.cards = {}
                            local owned = {}
                            for _, j in ipairs(G.jokers.cards) do owned[j.config.center.key] = true end
                            for _ = 1, shop_slots do
                                local def = random_joker_def(rng, owned)
                                owned[def.key] = true
                                local c = make_joker(def, rng, true)
                                c.cost = math.max(1, math.floor(c.cost * shop_discount))
                                shop_jokers_area.cards[#shop_jokers_area.cards + 1] = c
                            end
                            run_shop_pass(get_coach_snap(G))
                        else
                            break
                        end
                    end
                    snap = get_coach_snap(G)
                    if snap and snap.shop then
                        -- 3. Buy Celestial / Buffoon pack (levels pivot_advice.target_hand!)
                        for bi = #shop_booster_area.cards, 1, -1 do
                            local bc = shop_booster_area.cards[bi]
                            if G.GAME.dollars >= bc.cost then
                                if bc._pack_kind == "planet" and (G.GAME.dollars >= 8 or ante >= 2) then
                                    G.GAME.dollars = G.GAME.dollars - bc.cost
                                    local target_h = (snap and snap.pivot_advice and snap.pivot_advice.target_hand and snap.pivot_advice.target_hand ~= "")
                                        and snap.pivot_advice.target_hand or most_played()
                                    if not PLANET_HAND[target_h] then target_h = "Flush" end
                                    apply_sim_planet_used(G, target_h)
                                    table.remove(shop_booster_area.cards, bi)
                                elseif bc._pack_kind == "arcana" and ruleset == "full" and G.GAME.dollars >= bc.cost + 2 and (ante >= 3 or G.GAME.dollars >= 14) then
                                    G.GAME.dollars = G.GAME.dollars - bc.cost
                                    apply_arcana_tarot(G, base_deck, rng, most_played(), stats)
                                    table.remove(shop_booster_area.cards, bi)
                                elseif bc._pack_kind == "standard" and ruleset == "full" and G.GAME.dollars >= bc.cost + 3 then
                                    local has_holo = false
                                    for _, j in ipairs(G.jokers.cards) do
                                        if j.config.center.key == "j_hologram" then has_holo = true; break end
                                    end
                                    if has_holo or (ante >= 3 and G.GAME.dollars >= 20) then
                                        G.GAME.dollars = G.GAME.dollars - bc.cost
                                        add_standard_pack_card(G, base_deck, rng)
                                        table.remove(shop_booster_area.cards, bi)
                                    end
                                elseif bc._pack_kind == "buffoon" and G.GAME.dollars >= bc.cost + 1 then
                                    if #G.jokers.cards < G.jokers.config.card_limit then
                                        G.GAME.dollars = G.GAME.dollars - bc.cost
                                        local owned = {}
                                        for _, j in ipairs(G.jokers.cards) do owned[j.config.center.key] = true end
                                        local d1 = random_joker_def(rng, owned)
                                        local d2 = random_joker_def(rng, owned)
                                        local c1 = make_joker(d1, rng, true)
                                        local c2 = make_joker(d2, rng, true)
                                        G.STATE = states.BUFFOON_PACK
                                        G.pack_cards = { cards = { c1, c2 } }
                                        G.GAME.pack_choices = 1
                                        G.GAME.pack_size = 2
                                        local psnap = get_coach_snap(G)
                                        local pick_idx = 1
                                        if psnap and psnap.pack_advice and psnap.pack_advice.picks and psnap.pack_advice.picks[1] then
                                            pick_idx = psnap.pack_advice.picks[1].index or 1
                                        end
                                        local chosen = G.pack_cards.cards[pick_idx] or c1
                                        G.jokers.cards[#G.jokers.cards + 1] = chosen
                                        G.pack_cards = nil
                                        G.STATE = states.SHOP
                                        table.remove(shop_booster_area.cards, bi)
                                    else
                                        -- Skip buffoon pack to grow Red Card (+3 mult)!
                                        for _, j in ipairs(G.jokers.cards) do
                                            if j.config.center.key == "j_red_card" then
                                                G.GAME.dollars = G.GAME.dollars - bc.cost
                                                j.ability.mult = (j.ability.mult or 0) + 3
                                                table.remove(shop_booster_area.cards, bi)
                                                break
                                            end
                                        end
                                    end
                                end
                            end
                        end
                    end
                end
            end

            ::next_blind::
        end
    end

    stats.wins = stats.wins + 1
    stats.sum_ante = stats.sum_ante + 8
    stats.total_pivots = stats.total_pivots + pivots_taken
    local mh = most_played()
    stats.win_hands[mh] = (stats.win_hands[mh] or 0) + 1
    return true, 8
end

local stats = {
    wins = 0, losses = 0, sum_ante = 0, total_pivots = 0,
    death_ante = {}, death_boss = {}, win_hands = {}, pivot_examples = {},
}
local t0 = os.clock()
for r = 1, num_runs do
    run_one_game(10000 + r * 7919, mode, stats)
end
local elapsed = os.clock() - t0

print(string.format("=== SIM [%s | %s | %s | %d runs | %.2fs] ===", mode, difficulty, ruleset, num_runs, elapsed))
print(string.format("Win rate: %d/%d (%.1f%%) | Avg ante: %.2f | Avg sell/pivots per win: %.2f",
    stats.wins, num_runs, stats.wins * 100.0 / num_runs,
    stats.sum_ante / num_runs, stats.wins > 0 and (stats.total_pivots / stats.wins) or 0))
print("Death by Ante:")
for a = 1, 8 do
    if stats.death_ante[a] then
        print(string.format("  Ante %d: %d (%.1f%%)", a, stats.death_ante[a], stats.death_ante[a] * 100.0 / num_runs))
    end
end
print("Top Death Blinds:")
local db = {}
for k, v in pairs(stats.death_boss) do db[#db + 1] = { k, v } end
table.sort(db, function(a, b) return a[2] > b[2] end)
for i = 1, math.min(6, #db) do
    print(string.format("  %s: %d", db[i][1], db[i][2]))
end
print("Winning Archetypes (Most Played Hand):")
local wh = {}
for k, v in pairs(stats.win_hands) do wh[#wh + 1] = { k, v } end
table.sort(wh, function(a, b) return a[2] > b[2] end)
for i = 1, math.min(6, #wh) do
    print(string.format("  %s: %d", wh[i][1], wh[i][2]))
end
if #stats.pivot_examples > 0 then
    print("Pivot Examples:")
    for _, ex in ipairs(stats.pivot_examples) do
        print("  " .. ex)
    end
end
