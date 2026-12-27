-- Comprehensive unit & integration test suite for coach.lua (runs under real LuaJIT)
-- Run via: HOME=/tmp/bc_test_home luajit tests/test_coach.lua

local HOME = os.getenv("HOME") or "/tmp/bc_test_home"
assert(HOME:find("/tmp/"), "Refusing to run test without isolated /tmp/ HOME")

local SCRIPT_DIR = (debug.getinfo(1, "S").source:match("^@(.+)/[^/]+$") or "tests")
local MOD_PATH = SCRIPT_DIR .. "/../coach.lua"
local STATE_PATH = HOME .. "/.balatro-coach-state.json"
local CMD_PATH = HOME .. "/.balatro-coach-cmd.json"
local PREFS_PATH = HOME .. "/.balatro-coach-prefs.json"

local passed, failed = 0, 0
local function check(name, cond, detail)
    if cond then
        passed = passed + 1
    else
        failed = failed + 1
        print(string.format("FAIL [%s]: %s", name, tostring(detail or "")))
    end
end

local function eq(name, got, want)
    if got == want then
        passed = passed + 1
    else
        failed = failed + 1
        print(string.format("FAIL [%s]: got=%s want=%s", name, tostring(got), tostring(want)))
    end
end

local function approx(name, got, want, eps)
    eps = eps or 1e-6
    if math.abs((got or -999999) - want) <= eps then
        passed = passed + 1
    else
        failed = failed + 1
        print(string.format("FAIL [%s]: got=%s want=%s (eps=%s)", name, tostring(got), tostring(want), tostring(eps)))
    end
end

-- Simple JSON parser via Python for exact state verification
local function read_state_file()
    local f = io.open(STATE_PATH, "r")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end

local function write_file(path, content)
    local f = assert(io.open(path, "w"))
    f:write(content)
    f:close()
end

-- Minimal card / joker constructors matching Balatro's object shape
local RANK_VAL = {
    [2] = "2", [3] = "3", [4] = "4", [5] = "5", [6] = "6", [7] = "7",
    [8] = "8", [9] = "9", [10] = "10", [11] = "Jack", [12] = "Queen", [13] = "King", [14] = "Ace",
}
local function make_card(suit, id, opts)
    opts = opts or {}
    local nominal = opts.nominal or ((id == 14) and 11 or math.min(10, id))
    local enh = opts.enhancement or "Default Base"
    local bonus = opts.bonus
    if bonus == nil then
        if enh == "Stone Card" then bonus = 50
        elseif enh == "Bonus Card" then bonus = 30
        else bonus = 0 end
    end
    local ed = nil
    if opts.edition then
        ed = { [opts.edition] = true }
    end
    return {
        base = { suit = suit, id = id, value = RANK_VAL[id] or tostring(id), nominal = nominal },
        ability = {
            name = enh,
            effect = enh,
            bonus = bonus,
            perma_bonus = opts.perma_bonus or 0,
            set = (enh == "Default Base") and "Default" or "Enhanced",
        },
        edition = ed,
        seal = opts.seal,
        debuff = opts.debuff or false,
        facing = opts.facing or "front",
        T = { x = opts.x or 1, y = opts.y or 1, w = 1.4, h = 2.0 },
        VT = { x = opts.x or 1, y = opts.y or 1, w = 1.4, h = 2.0 },
    }
end

local function make_joker(key, name, opts)
    opts = opts or {}
    local ab = {
        name = name,
        set = "Joker",
        mult = opts.mult or 0,
        chips = opts.chips or 0,
        t_mult = opts.t_mult or 0,
        t_chips = opts.t_chips or 0,
        x_mult = opts.x_mult or 1,
        extra = opts.extra,
        eternal = opts.eternal or false,
        perishable = opts.perishable or false,
        perish_tally = opts.perish_tally,
        loyalty_remaining = opts.loyalty_remaining,
        driver_tally = opts.driver_tally,
        steel_tally = opts.steel_tally,
        stone_tally = opts.stone_tally,
        caino_xmult = opts.caino_xmult,
    }
    local ed = opts.edition and { [opts.edition] = true } or nil
    return {
        config = { center = { key = key, rarity = opts.rarity or 1, set = "Joker" } },
        ability = ab,
        edition = ed,
        debuff = opts.debuff or false,
        sell_cost = opts.sell_cost or 3,
        cost = opts.cost or 6,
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

local function make_full_deck()
    local deck = {}
    for _, s in ipairs({ "Spades", "Hearts", "Clubs", "Diamonds" }) do
        for r = 2, 14 do
            deck[#deck + 1] = make_card(s, r)
        end
    end
    return deck
end

local function setup_G(opts)
    opts = opts or {}
    local states = {
        MENU = 0, SELECTING_HAND = 1, HAND_PLAYED = 2, SHOP = 3,
        BLIND_SELECT = 4, BUFFOON_PACK = 5, TAROT_PACK = 6,
        PLANET_PACK = 7, SPECTRAL_PACK = 8, STANDARD_PACK = 9,
        ROUND_EVAL = 10, GAME_OVER = 11,
    }
    local highlighted = {}
    local hand_cards = opts.hand or {}
    local last_played = nil
    local last_discarded = nil
    local last_discard_hook = nil
    local last_used_pack = nil

    _G.get_blind_amount = function(ante)
        local t = { 300, 800, 2000, 5000, 11000, 20000, 35000, 50000 }
        return t[ante] or 50000
    end

    local draw_calls = {}
    _G.love = {
        graphics = {
            getWidth = function() return 1280 end,
            getHeight = function() return 720 end,
            getFont = function() return { getWrap = function(_, txt, w) return w, { txt } end } end,
            newFont = function() return { getWrap = function(_, txt, w) return w, { txt } end } end,
            push = function() end,
            pop = function() end,
            setFont = function() end,
            setColor = function() end,
            setLineWidth = function() end,
            rectangle = function(...) draw_calls[#draw_calls + 1] = { "rect", ... } end,
            printf = function(txt, ...) draw_calls[#draw_calls + 1] = { "text", txt } end,
        },
        _draw_calls = draw_calls,
    }

    local hand_area = {
        cards = hand_cards,
        highlighted = highlighted,
        unhighlight_all = function()
            for i = #highlighted, 1, -1 do highlighted[i] = nil end
        end,
        add_to_highlighted = function(_, c)
            highlighted[#highlighted + 1] = c
        end,
    }

    _G.G = {
        STATES = states,
        STATE = opts.state or states.SELECTING_HAND,
        TILESIZE = 20,
        TILESCALE = 1.5,
        ROOM = { T = { x = 0, y = 0 } },
        GAME = {
            round_resets = {
                ante = opts.ante or 1,
                blind_ante = opts.ante or 1,
                blind_choices = opts.blind_choices or { Small = "bl_small", Big = "bl_big", Boss = "bl_hook" },
                blind_states = opts.blind_states or { Small = "Select", Big = "Upcoming", Boss = "Upcoming" },
                blind_tags = opts.blind_tags or { Small = "tag_rare", Big = "tag_polychrome" },
            },
            round = opts.round or 1,
            dollars = opts.dollars or 10,
            bankrupt_at = opts.bankrupt_at or 0,
            interest_cap = opts.interest_cap or 25,
            chips = opts.chips or 0,
            stake = opts.stake or 1,
            win_ante = 8,
            starting_deck_size = 52,
            used_vouchers = opts.used_vouchers or {},
            tags = opts.tags or {},
            hands = opts.hands or default_hands(),
            selected_back = opts.selected_back or { name = "Red Deck", key = "b_red", effect = { center = { key = "b_red" } } },
            blind = {
                name = opts.blind_name or "Small Blind",
                chips = opts.blind_chips or 300,
                disabled = opts.blind_disabled or false,
                config = { blind = { key = opts.boss_key or "bl_small" } },
                hands = opts.blind_hands or {},
                only_hand = opts.only_hand,
            },
            current_round = {
                hands_left = opts.hands_left or 4,
                hands_played = opts.hands_played or 0,
                discards_left = opts.discards_left or 3,
                discards_used = opts.discards_used or 0,
                reroll_cost = opts.reroll_cost or 5,
                most_played_poker_hand = opts.most_played_poker_hand or "Flush",
                current_hand = opts.current_hand or { chips = 0, mult = 0, chip_total = 0 },
                ancient_card = opts.ancient_card,
                idol_card = opts.idol_card,
                mail_card = opts.mail_card,
                castle_card = opts.castle_card,
                to_do_hand = opts.to_do_hand,
            },
            pack_choices = opts.pack_choices or 1,
            pack_size = opts.pack_size or 2,
            consumeable_usage_total = { tarot = opts.tarots_used or 0 },
        },
        P_CENTERS = {},
        P_BLINDS = {
            bl_small = { mult = 1 },
            bl_big = { mult = 1.5 },
            bl_hook = { mult = 2 },
            bl_psychic = { mult = 2 },
            bl_wall = { mult = 4 },
        },
        localization = {
            descriptions = {
                Joker = {
                    j_dna = { name = "DNA", text = { "如果回合的第一次出牌只有{C:attention}1{}张牌", "永久复制一张到牌组" } },
                    j_matador = { name = "斗牛士", text = { "如果出牌触发了{C:attention}Boss盲注{}的限制条件", "获得{C:money}$8{}" } },
                    j_burnt = { name = "烧焦小丑", text = { "升级每回合第一次弃牌的牌型等级" } },
                    j_green_joker = { name = "绿色小丑", text = { "每次出牌{C:mult}+1{}倍率", "每次弃牌{C:mult}-1{}倍率" } },
                    j_hanging_chad = { name = "悬挂投票", text = { "重新触发第一张计分牌{C:attention}2{}次" } },
                    j_blueprint = { name = "蓝图", text = { "复制右侧小丑牌的能力" } },
                    j_custom_scoring = { name = "未知倍率小丑", text = { "每张牌获得{C:mult}+9{}倍率" } },
                },
                Tarot = {},
                Planet = {},
                Spectral = {},
                Voucher = {},
                Tag = {},
                Blind = {},
            },
        },
        hand = hand_area,
        play = { cards = opts.play_cards or {} },
        deck = { cards = opts.deck or make_full_deck() },
        playing_cards = opts.playing_cards or make_full_deck(),
        jokers = { cards = opts.jokers or {}, config = { card_limit = opts.joker_limit or 5 } },
        consumeables = { cards = opts.consumables or {}, config = { card_limit = opts.consumable_limit or 2 } },
        shop_jokers = opts.shop_jokers,
        shop_vouchers = opts.shop_vouchers,
        shop_booster = opts.shop_booster,
        pack_cards = opts.pack_cards,
        FUNCS = {
            play_cards_from_highlighted = function()
                last_played = {}
                for _, c in ipairs(highlighted) do last_played[#last_played + 1] = c end
            end,
            discard_cards_from_highlighted = function(_, hook)
                last_discard_hook = hook
                last_discarded = {}
                for _, c in ipairs(highlighted) do last_discarded[#last_discarded + 1] = c end
            end,
            use_card = function(e)
                last_used_pack = e and e.config and e.config.ref_table
            end,
        },
        _get_last = function() return last_played, last_discarded, last_used_pack, last_discard_hook end,
    }
end

-- Helper to reload a fresh coach module and tick it once
local function load_coach()
    _G._BALATRO_COACH_LAST_CMD_TS = nil
    os.remove(STATE_PATH)
    os.remove(CMD_PATH)
    local lib = dofile(MOD_PATH)
    return lib
end

-- Tiny Python bridge to inspect exported JSON accurately
local function json_query(expr)
    local cmd = string.format(
        'python3 -c "import json,sys; d=json.load(open(\'%s\')); print(%s)"',
        STATE_PATH, expr
    )
    local p = assert(io.popen(cmd, "r"))
    local out = p:read("*a")
    p:close()
    return (out:gsub("%s+$", ""))
end

-- ============================================================================
-- TEST 1: Module loads cleanly under LuaJIT 2.1
-- ============================================================================
local coach = load_coach()
check("load_coach", type(coach) == "table" and type(coach.update) == "function" and type(coach.draw) == "function")

-- ============================================================================
-- TEST 2: Exact High Card + Stone Card + Hanging Chad order (REGRESSION!)
-- Real verify.jsonl hand 1798301696 / 1798302142:
-- [♦A, Stone] with Hanging Chad must retrigger ♦A (leftmost), NOT Stone!
-- Base High Card = 5 x 1
-- ♦A (+11) retriggered 2 extra times = 33; Stone (+50) = 50 -> total chips = 88!
-- (Old buggy code put Stone first and got 11 + 150 + 5 = 166, +78 chips too high!)
-- ============================================================================
setup_G({
    hand = {
        make_card("Diamonds", 14, { x = 1 }),
        make_card("Spades", 9, { x = 2 }),
        make_card("Clubs", 6, { x = 3 }),
        make_card("Clubs", 4, { x = 4 }),
        make_card("Hearts", 2, { enhancement = "Stone Card", x = 5 }),
    },
    jokers = { make_joker("j_hanging_chad", "Hanging Chad", { extra = 2 }) },
    blind_chips = 10000,
    boss_key = "bl_psychic",
})
coach.update(0.5)
eq("hc_stone_chad_hand", json_query("d['best_plays'][0]['hand']"), "High Card")
eq("hc_stone_chad_chips", json_query("int(d['best_plays'][0]['chips'])"), "88")
eq("hc_stone_chad_score", json_query("int(d['best_plays'][0]['score'])"), "88")

-- Also verify the reverse order: [Stone, ♦A] MUST retrigger Stone (+150)!
setup_G({
    hand = {
        make_card("Hearts", 2, { enhancement = "Stone Card", x = 1 }),
        make_card("Diamonds", 14, { x = 2 }),
        make_card("Spades", 9, { x = 3 }),
        make_card("Clubs", 6, { x = 4 }),
        make_card("Clubs", 4, { x = 5 }),
    },
    jokers = { make_joker("j_hanging_chad", "Hanging Chad", { extra = 2 }) },
    blind_chips = 10000,
    boss_key = "bl_psychic",
})
coach = load_coach()
coach.update(0.5)
eq("stone_hc_chad_chips", json_query("int(d['best_plays'][0]['chips'])"), "166")

-- ============================================================================
-- TEST 3: math.floor(chips * mult) NOT round-half-up (REGRESSION for 39 hands!)
-- Single ♥A (11) with High Card (5 x 1) = 16 chips, Polychrome x1.5 = 1.5 mult -> 24
-- Pair of 5s: 10+5+5 = 20 chips, mult 2 -> Polychrome x1.5 -> 3;
-- Try exact .5 case: 171 * 79.5 = 13594.5 -> MUST be 13594, NOT 13595!
-- Construct: Pair base 151 x 53 -> Polychrome x1.5 => 151 * 79.5 = 12004.5 -> 12004!
-- ============================================================================
local hands_floor = default_hands()
hands_floor["High Card"] = { level = 10, chips = 140, mult = 53, played = 1, played_this_round = 0, visible = true }
setup_G({
    hand = { make_card("Hearts", 14, { edition = "polychrome" }) },
    hands = hands_floor,
    blind_chips = 50000,
})
coach = load_coach()
coach.update(0.5)
-- chips = 140 + 11 = 151; mult = 53 * 1.5 = 79.5; 151 * 79.5 = 12004.5 -> floor = 12004
eq("floor_half_down", json_query("int(d['best_plays'][0]['score'])"), "12004")

-- ============================================================================
-- TEST 4: context.before scaling jokers + Blueprint double-read!
-- Green Joker (+10 mult currently) + Blueprint copying Green Joker + 1 card
-- Before: Green Joker grows 10 -> 11 (Blueprint does NOT grow it again!).
-- Joker_main: Green Joker (+11) + Blueprint (+11) = +22 mult!
-- High Card base = 5 x 1, ♥A (+11) -> 16 chips, mult = 1 + 22 = 23 -> 368!
-- ============================================================================
setup_G({
    hand = { make_card("Hearts", 14) },
    jokers = {
        make_joker("j_blueprint", "Blueprint"),
        make_joker("j_green_joker", "Green Joker", { mult = 10, extra = { hand_add = 1, discard_sub = 1 } }),
    },
    blind_chips = 50000,
})
coach = load_coach()
coach.update(0.5)
eq("blueprint_green_before_mult", json_query("int(d['best_plays'][0]['mult'])"), "23")
eq("blueprint_green_before_score", json_query("int(d['best_plays'][0]['score'])"), "368")

-- Ride the Bus: grows +1 on non-face hand, resets to 0 on face hand!
setup_G({
    hand = { make_card("Hearts", 10) },
    jokers = { make_joker("j_ride_the_bus", "Ride the Bus", { mult = 10, extra = 1 }) },
    blind_chips = 50000,
})
coach = load_coach()
coach.update(0.5)
-- 10 (10+5=15 chips), mult = 1 + 11 = 12 -> 180
eq("rtb_nonface_grow", json_query("int(d['best_plays'][0]['score'])"), "180")

setup_G({
    hand = { make_card("Hearts", 13) },
    jokers = { make_joker("j_ride_the_bus", "Ride the Bus", { mult = 10, extra = 1 }) },
    blind_chips = 50000,
})
coach = load_coach()
coach.update(0.5)
-- K resets Ride the Bus to 0! 15 chips * 1 mult = 15
eq("rtb_face_reset", json_query("int(d['best_plays'][0]['score'])"), "15")

-- Square Joker: +4 chips ONLY when playing exactly 4 cards!
setup_G({
    hand = {
        make_card("Spades", 9),
        make_card("Hearts", 9),
        make_card("Clubs", 3),
        make_card("Diamonds", 2),
    },
    jokers = { make_joker("j_square", "Square Joker", { extra = { chips = 20, chip_mod = 4 } }) },
    blind_chips = 50000,
})
coach = load_coach()
coach.update(0.5)
-- With 4 cards: Pair 9s = 10+9+9 = 28 + 24 (Square) = 52 * 2 = 104
-- With 2 cards: Pair 9s = 10+9+9 = 28 + 20 = 48 * 2 = 96
eq("square_4card_grows", json_query("int(d['best_plays'][0]['score'])"), "104")
eq("square_4card_len", json_query("len(d['best_plays'][0]['cards'])"), "4")

-- Supernova: played + 1 in preview!
local hands_sn = default_hands()
hands_sn["High Card"].played = 5
setup_G({
    hand = { make_card("Hearts", 14) },
    hands = hands_sn,
    jokers = { make_joker("j_supernova", "Supernova") },
    blind_chips = 50000,
})
coach = load_coach()
coach.update(0.5)
-- mult = 1 + (5 + 1) = 7; chips = 16; score = 112
eq("supernova_played_plus1", json_query("int(d['best_plays'][0]['mult'])"), "7")
eq("supernova_score", json_query("int(d['best_plays'][0]['score'])"), "112")

-- Spare Trousers: +2 mult on Two Pair / Full House
setup_G({
    hand = {
        make_card("Spades", 8), make_card("Hearts", 8),
        make_card("Clubs", 7), make_card("Diamonds", 7),
    },
    jokers = { make_joker("j_trousers", "Spare Trousers", { mult = 10, extra = 2 }) },
    blind_chips = 50000,
})
coach = load_coach()
coach.update(0.5)
-- Two Pair 88+77: chips=20+30=50; mult=2+(10+2)=14 -> 700
eq("trousers_twopair_mult", json_query("int(d['best_plays'][0]['mult'])"), "14")
eq("trousers_twopair_score", json_query("int(d['best_plays'][0]['score'])"), "700")

-- Obelisk: +0.2 when NOT playing most played hand, reset to 1 when playing unique most played hand
local hands_ob = default_hands()
hands_ob["Pair"].played = 10
hands_ob["High Card"].played = 2
setup_G({
    hand = { make_card("Hearts", 14) },
    hands = hands_ob,
    jokers = { make_joker("j_obelisk", "Obelisk", { x_mult = 2.0, extra = 0.2 }) },
    blind_chips = 50000,
})
coach = load_coach()
coach.update(0.5)
-- High Card played_after=3 < Pair played=10 -> obelisk grows 2.0 -> 2.2 -> 16 * 2.2 = 35.2 -> floor 35
approx("obelisk_grows_mult", tonumber(json_query("d['best_plays'][0]['mult']")), 2.2, 0.01)
eq("obelisk_grows_score", json_query("int(d['best_plays'][0]['score'])"), "35")

-- ============================================================================
-- TEST 5: Observatory voucher (2 matching Planet cards = x2.25) + Plasma Deck
-- ============================================================================
setup_G({
    hand = { make_card("Hearts", 14) },
    used_vouchers = { v_observatory = true },
    consumables = {
        { ability = { set = "Planet", name = "Pluto", consumeable = { hand_type = "High Card" } }, config = { center = { key = "c_pluto" } } },
        { ability = { set = "Planet", name = "Pluto", consumeable = { hand_type = "High Card" } }, config = { center = { key = "c_pluto" } } },
        { ability = { set = "Planet", name = "Mercury", consumeable = { hand_type = "Pair" } }, config = { center = { key = "c_mercury" } } },
    },
    blind_chips = 50000,
})
coach = load_coach()
coach.update(0.5)
-- 16 chips * (1 * 1.5 * 1.5) = 16 * 2.25 = 36
eq("observatory_x225", json_query("int(d['best_plays'][0]['score'])"), "36")

-- Observatory + Plasma Deck: mult becomes 2.25 BEFORE averaging with 16 chips -> ((16+2.25)/2)^2 = 83.265 -> 83
setup_G({
    hand = { make_card("Hearts", 14) },
    used_vouchers = { v_observatory = true },
    selected_back = { name = "Plasma Deck", key = "b_plasma", effect = { center = { key = "b_plasma" } } },
    consumables = {
        { ability = { set = "Planet", name = "Pluto", consumeable = { hand_type = "High Card" } }, config = { center = { key = "c_pluto" } } },
        { ability = { set = "Planet", name = "Pluto", consumeable = { hand_type = "High Card" } }, config = { center = { key = "c_pluto" } } },
    },
    blind_chips = 50000,
})
coach = load_coach()
coach.update(0.5)
eq("observatory_plasma_floor", json_query("int(d['best_plays'][0]['score'])"), "83")

-- ============================================================================
-- TEST 6: Blackboard + debuffed Wild Card (must NOT trigger when held!)
-- Use Psychic Boss (must play 5) with 6 cards so the debuffed Wild stays in hand!
-- ============================================================================
setup_G({
    hand = {
        make_card("Spades", 14), make_card("Spades", 13), make_card("Spades", 12),
        make_card("Spades", 11), make_card("Spades", 10),
        make_card("Hearts", 2, { enhancement = "Wild Card", debuff = true }),
    },
    jokers = { make_joker("j_blackboard", "Blackboard", { extra = 3 }) },
    boss_key = "bl_psychic",
    blind_chips = 50000,
})
coach = load_coach()
coach.update(0.5)
-- Plays 5 Spades (Royal Flush), holds debuffed Wild ♥2 -> Blackboard MUST NOT trigger -> mult=8!
eq("blackboard_debuff_wild_blocks", json_query("int(d['best_plays'][0]['mult'])"), "8")

-- Blackboard with active Wild Card in hand -> MUST trigger x3 (8 * 3 = 24)!
setup_G({
    hand = {
        make_card("Spades", 14), make_card("Spades", 13), make_card("Spades", 12),
        make_card("Spades", 11), make_card("Spades", 10),
        make_card("Hearts", 2, { enhancement = "Wild Card", debuff = false }),
    },
    jokers = { make_joker("j_blackboard", "Blackboard", { extra = 3 }) },
    boss_key = "bl_psychic",
    blind_chips = 50000,
})
coach = load_coach()
coach.update(0.5)
eq("blackboard_live_wild_triggers", json_query("int(d['best_plays'][0]['mult'])"), "24")

-- ============================================================================
-- TEST 7: unmodeled_scoring_jokers skips DNA/Matador, still flags real unknown
-- ============================================================================
setup_G({
    hand = { make_card("Hearts", 14) },
    jokers = {
        make_joker("j_dna", "DNA"),
        make_joker("j_matador", "Matador"),
        make_joker("j_burnt", "Burnt Joker"),
        make_joker("j_custom_scoring", "未知倍率小丑"),
    },
    blind_chips = 50000,
})
coach = load_coach()
coach.update(0.5)
eq("unmodeled_skips_dna_matador", json_query("len(d['unmodeled_jokers'])"), "1")
eq("unmodeled_flags_real_unknown", json_query("d['unmodeled_jokers'][0]"), "未知倍率小丑")

-- ============================================================================
-- TEST 8: Flint rounding (matches blind.lua:514 math.floor(x*0.5+0.5))
-- High Card base 5 x 1 -> Flint: chips=3, mult=1; + ♥A(11) = 14 x 1 = 14
-- ============================================================================
setup_G({
    hand = { make_card("Hearts", 14) },
    boss_key = "bl_flint",
    blind_chips = 50000,
})
coach = load_coach()
coach.update(0.5)
eq("flint_base_round", json_query("int(d['best_plays'][0]['chips'])"), "14")

-- ============================================================================
-- TEST 9: Boss restrictions (Eye / Mouth / Psychic)
-- ============================================================================
setup_G({
    hand = { make_card("Spades", 9), make_card("Hearts", 9) },
    boss_key = "bl_eye",
    blind_hands = { Pair = true },
    blind_chips = 50000,
})
coach = load_coach()
coach.update(0.5)
eq("boss_eye_forbids_pair", json_query("d['best_plays'][0]['hand']"), "High Card")

setup_G({
    hand = { make_card("Spades", 9), make_card("Hearts", 9), make_card("Clubs", 3) },
    boss_key = "bl_mouth",
    only_hand = "High Card",
    blind_chips = 50000,
})
coach = load_coach()
coach.update(0.5)
eq("boss_mouth_only_hc", json_query("d['best_plays'][0]['hand']"), "High Card")

-- ============================================================================
-- TEST 10: In-game pack overlay + fast_state_key watches G.pack_cards even when shop_jokers is nil!
-- ============================================================================
write_file(PREFS_PATH, '{"strict_visible_only":false,"in_game_overlay":true,"overlay_position":"mid_right"}')
local pack_c1 = make_joker("j_gros_michel", "Gros Michel", { rarity = 1, mult = 15 })
local pack_c2 = make_joker("j_cavendish", "Cavendish", { rarity = 1, x_mult = 3 })
setup_G({
    state = 5, -- BUFFOON_PACK
    shop_jokers = nil,
    shop_vouchers = nil,
    shop_booster = nil,
    pack_cards = { cards = { pack_c1, pack_c2 } },
    pack_choices = 1,
    pack_size = 2,
})
coach = load_coach()
coach.update(0.5)
coach.draw()
local saw_pack_pick = false
for _, dc in ipairs(_G.love._draw_calls) do
    if dc[1] == "text" and tostring(dc[2]):find("Gros Michel") then saw_pack_pick = true end
end
check("pack_overlay_renders_top_pick", saw_pack_pick, "expected top pick Gros Michel in love.draw printf calls")

-- Now change G.pack_cards while shop_jokers is still nil and verify fast_state_key updates state file!
local pack_c3 = make_joker("j_blueprint", "Blueprint", { rarity = 3 })
_G.G.pack_cards.cards = { pack_c3 }
coach.update(0.5)
eq("pack_fast_key_updates_when_shop_nil", json_query("d['pack_cards'][0]['key']"), "j_blueprint")

-- ============================================================================
-- TEST 11: Strict visible-only mode hides facing-back cards
-- ============================================================================
write_file(PREFS_PATH, '{"strict_visible_only":true,"in_game_overlay":false,"overlay_position":"mid_right"}')
setup_G({
    hand = {
        make_card("Spades", 14, { facing = "back" }),
        make_card("Hearts", 10, { facing = "front" }),
    },
    blind_chips = 50000,
})
coach = load_coach()
coach.update(0.5)
eq("strict_hidden_count", json_query("int(d['hidden_cards'])"), "1")
eq("strict_hides_label", json_query("d['hand'][0]['label']"), "?")
eq("strict_keeps_front", json_query("d['hand'][1]['label']"), "♥10")

-- ============================================================================
-- TEST 12: Command handler guards (select/play/discard/choose_pack)
-- ============================================================================
write_file(PREFS_PATH, '{"strict_visible_only":false,"in_game_overlay":false,"overlay_position":"mid_right"}')
setup_G({
    hand = {
        make_card("Spades", 14), make_card("Hearts", 13), make_card("Clubs", 12),
        make_card("Diamonds", 11), make_card("Spades", 10), make_card("Hearts", 9),
    },
    boss_key = "bl_psychic",
    discards_left = 0,
})
coach = load_coach()
-- Psychic: play_cards with only 3 cards MUST be blocked
write_file(CMD_PATH, '{"action":"play_cards","indices":[1,2,3],"ts":100}')
coach.update(0.2)
local lp, ld = _G.G._get_last()
check("cmd_psychic_blocks_3_cards", lp == nil)

-- Discard with discards_left == 0 MUST be blocked
write_file(CMD_PATH, '{"action":"discard_cards","indices":[1,2],"ts":101}')
coach.update(0.2)
lp, ld = _G.G._get_last()
check("cmd_zero_discard_blocked", ld == nil)

-- select_cards caps at 5 unique indices
write_file(CMD_PATH, '{"action":"select_cards","indices":[1,1,2,3,4,5,6],"ts":102}')
coach.update(0.2)
eq("cmd_select_caps_5_unique", #_G.G.hand.highlighted, 5)

-- choose_pack blocks non-Negative Joker when slots full, allows Negative!
setup_G({
    state = 5, -- BUFFOON_PACK
    jokers = {
        make_joker("j_joker", "Joker 1"), make_joker("j_joker", "Joker 2"),
        make_joker("j_joker", "Joker 3"), make_joker("j_joker", "Joker 4"),
        make_joker("j_joker", "Joker 5"),
    },
    joker_limit = 5,
    pack_cards = { cards = {
        make_joker("j_cavendish", "Cavendish"),
        make_joker("j_blueprint", "Blueprint", { edition = "negative" }),
    } },
})
coach = load_coach()
write_file(CMD_PATH, '{"action":"choose_pack","index":1,"ts":200}')
coach.update(0.2)
local _, _, up1 = _G.G._get_last()
check("cmd_pack_blocks_full_non_neg", up1 == nil)
write_file(CMD_PATH, '{"action":"choose_pack","index":2,"ts":201}')
coach.update(0.2)
local _, _, up2 = _G.G._get_last()
check("cmd_pack_allows_negative_when_full", up2 ~= nil and up2.config.center.key == "j_blueprint")

-- ============================================================================
-- TEST 13: update_play_tracker() prevents double-counting context.before and emits diag fields!
-- ============================================================================
setup_G({
    state = 1, -- SELECTING_HAND
    hand = { make_card("Hearts", 14) },
    jokers = { make_joker("j_green_joker", "Green Joker", { mult = 10, extra = { hand_add = 1, discard_sub = 1 } }) },
    blind_chips = 50000,
})
coach = load_coach()
coach.update(0.5) -- captures pre_play with total_played = 0, hands_left = 4
-- Simulate Balatro evaluate_play() having already run played+1 and context.before (mult 10 -> 11)
_G.G.STATE = _G.G.STATES.HAND_PLAYED
_G.G.play.cards = { make_card("Hearts", 14) }
_G.G.GAME.hands["High Card"].played = 1
_G.G.GAME.hands["High Card"].played_this_round = 1
_G.G.GAME.current_round.hands_left = 3
_G.G.jokers.cards[1].ability.mult = 11
-- Score in Balatro: 16 chips * (1 + 11) = 192
_G.G.GAME.current_round.current_hand = { chips = 16, mult = 12, chip_total = 192 }
coach.update(0.01)
_G.G.STATE = _G.G.STATES.SELECTING_HAND
_G.G.play.cards = {}
coach.update(0.5)
eq("tracker_no_double_before_pred", json_query("int(d['last_verification']['predicted'])"), "192")
eq("tracker_no_double_before_diff", json_query("int(d['last_verification']['diff'])"), "0")
eq("tracker_has_diag_jokers", json_query("len(d['last_verification']['jokers'])"), "1")
check("tracker_has_before_done", json_query("d['last_verification']['before_done']") == "True")

-- ============================================================================
-- TEST 14: Draw advice (flush draw w/o straight, open straight, hand_as_discard) & MC lookahead
-- ============================================================================
setup_G({
    hand = {
        make_card("Diamonds", 14), make_card("Diamonds", 10),
        make_card("Diamonds", 7), make_card("Diamonds", 3),
        make_card("Spades", 2), make_card("Clubs", 4),
        make_card("Hearts", 8), make_card("Spades", 12),
    },
    blind_chips = 2000,
    hands_left = 2,
    discards_left = 2,
})
coach = load_coach()
coach.update(0.5)
eq("draw_advice_flush", json_query("d['draw_advice']['type']"), "同花听牌")
check("mc_enabled_and_bounded", json_query("d['mc_lookahead']['enabled']") == "True" and tonumber(json_query("d['mc_lookahead']['iterations']")) >= 6)

-- Zero discards, must fish bigger -> action_mode becomes hand_as_discard!
setup_G({
    hand = {
        make_card("Diamonds", 14), make_card("Diamonds", 10),
        make_card("Diamonds", 7), make_card("Diamonds", 3),
        make_card("Spades", 2), make_card("Clubs", 4),
        make_card("Hearts", 8), make_card("Spades", 12),
    },
    blind_chips = 2000,
    hands_left = 3,
    discards_left = 0,
})
coach = load_coach()
coach.update(0.5)
eq("draw_advice_cycle_mode", json_query("d['draw_advice']['action_mode']"), "hand_as_discard")
eq("rec_action_cycle_mode", json_query("d['recommended_action']"), "hand_as_discard")

-- TEST 14b: Shop Credit Card overdraft + eternal joker cannot be sold
setup_G({
    state = 3, -- SHOP
    dollars = 2,
    bankrupt_at = -20, -- Credit Card allows spending down to -$20 (budget_limit = 22)
    jokers = {
        make_joker("j_joker", "Eternal Joker", { eternal = true, sell_cost = 5 }),
        make_joker("j_gros_michel", "Gros Michel", { sell_cost = 3 }),
    },
    joker_limit = 2, -- full!
    shop_jokers = { cards = {
        { config = { center = { key = "j_cavendish", rarity = 1, set = "Joker" } }, ability = { name = "Cavendish", set = "Joker", x_mult = 3 }, cost = 6, sell_cost = 3 },
    } },
})
coach = load_coach()
coach.update(0.5)
eq("shop_credit_budget_limit", json_query("int(d['budget_limit'])"), "22")
eq("shop_full_can_sell_buy", json_query("str(d['shop'][0]['can_buy_after_selling'])"), "True")
eq("shop_sell_plan_skips_eternal", json_query("d['shop'][0]['sell_plan'][0]['name']"), "Gros Michel")

-- TEST 14c: Raised Fist picks rightmost tie, ignores Stone, and triggers with Red seal
setup_G({
    hand = {
        make_card("Spades", 14),
        make_card("Hearts", 2),
        make_card("Clubs", 2, { seal = "Red" }),
        make_card("Diamonds", 3, { enhancement = "Stone Card" }),
    },
    jokers = { make_joker("j_raised_fist", "Raised Fist") },
    blind_chips = 50000,
})
coach = load_coach()
coach.update(0.5)
-- Optimal play: play [♥2, ♣2(Red), Stone] (66 chips) and hold ♠A (+22 mult) => 66 * (2+22) = 1584!
eq("raised_fist_optimal_pair_hold_ace", json_query("int(d['best_plays'][0]['score'])"), "1584")
-- Second play: play [♠A, Stone] (66 chips) and hold ♥2 + ♣2(Red); rightmost 2 wins tie, Red retriggers +4+4 => 66 * (1+8) = 594!
eq("raised_fist_rightmost_red_seal", json_query("int(d['best_plays'][1]['mult'])"), "9")
eq("raised_fist_score_with_stone", json_query("int(d['best_plays'][1]['score'])"), "594")

-- TEST 14d: Photograph + Hanging Chad auto-reorder moves strongest face card to index 1
setup_G({
    hand = {
        make_card("Spades", 2),
        make_card("Hearts", 2),
        make_card("Clubs", 13),
        make_card("Diamonds", 13),
    },
    jokers = {
        make_joker("j_photograph", "Photograph"),
        make_joker("j_hanging_chad", "Hanging Chad", { extra = 2 }),
    },
    blind_chips = 50000,
})
coach = load_coach()
coach.update(0.5)
-- Two Pair 22+KK: K moved to front gets Photo x2 on all 3 triggers -> x8 mult (2 * 8 = 16)
eq("photo_chad_reorder_mult", json_query("int(d['best_plays'][0]['mult'])"), "16")

-- TEST 14e: Uncommon Joker triggers Baseball Card x1.5, Blueprint (Rare) does NOT
setup_G({
    hand = { make_card("Hearts", 14) },
    jokers = {
        make_joker("j_baseball", "Baseball Card", { rarity = 3, extra = 1.5 }),
        make_joker("j_blueprint", "Blueprint", { rarity = 3 }),
        make_joker("j_baron", "Baron", { rarity = 3 }), -- rare, not uncommon
        make_joker("j_card_sharp", "Card Sharp", { rarity = 2 }), -- uncommon! x1.5
    },
    blind_chips = 50000,
})
coach = load_coach()
coach.update(0.5)
-- Only Card Sharp (rarity=2) gets Baseball x1.5 => 16 * 1.5 = 24
eq("baseball_only_uncommon", json_query("int(d['best_plays'][0]['score'])"), "24")

-- TEST 14f: JSON escaping + NaN/Inf safety
setup_G({
    hand = { make_card("Hearts", 14) },
    blind_name = 'Test "Quote" \\ Slash\nLine',
    blind_chips = 50000,
})
coach = load_coach()
coach.update(0.5)
eq("json_escape_roundtrip", json_query("d['blind_name']"), 'Test "Quote" \\ Slash\nLine')

-- ============================================================================
-- TEST 15: Hand classification spot check (Straight Flush, Full House, Wheel, Four Fingers, Smeared, Shortcut)
-- ============================================================================
setup_G({
    hand = {
        make_card("Spades", 14), make_card("Spades", 2),
        make_card("Spades", 3), make_card("Spades", 4), make_card("Spades", 5),
    },
    blind_chips = 50000,
})
coach = load_coach()
coach.update(0.5)
eq("wheel_straight_flush", json_query("d['best_plays'][0]['hand']"), "Straight Flush")

setup_G({
    hand = {
        make_card("Spades", 9), make_card("Clubs", 8),
        make_card("Spades", 7), make_card("Clubs", 5),
    },
    jokers = {
        make_joker("j_four_fingers", "Four Fingers"),
        make_joker("j_smeared", "Smeared Joker"),
        make_joker("j_shortcut", "Shortcut"),
    },
    blind_chips = 50000,
})
coach = load_coach()
coach.update(0.5)
eq("combo_mods_straight_flush", json_query("d['best_plays'][0]['hand']"), "Straight Flush")

-- TEST 16: Blueprint + Runner (Straight +15 chips in before, double-read in joker_main!)
setup_G({
    hand = {
        make_card("Spades", 5), make_card("Hearts", 6),
        make_card("Clubs", 7), make_card("Diamonds", 8), make_card("Spades", 9),
    },
    jokers = {
        make_joker("j_blueprint", "Blueprint"),
        make_joker("j_runner", "Runner", { extra = { chips = 15, chip_mod = 15 } }),
    },
    blind_chips = 50000,
})
coach = load_coach()
coach.update(0.5)
-- Runner grows 15 -> 30 in before; Blueprint + Runner read 30 + 30 = +60 chips
-- Straight base 30 + 5+6+7+8+9(35) + 60 = 125 chips * 4 mult = 500
eq("blueprint_runner_before_chips", json_query("int(d['best_plays'][0]['chips'])"), "125")
eq("blueprint_runner_before_score", json_query("int(d['best_plays'][0]['score'])"), "500")

-- TEST 17: Blueprint + Spare Trousers (Full House grows +2 mult in before, double-read!)
setup_G({
    hand = {
        make_card("Spades", 10), make_card("Hearts", 10), make_card("Clubs", 10),
        make_card("Diamonds", 5), make_card("Spades", 5),
    },
    jokers = {
        make_joker("j_blueprint", "Blueprint"),
        make_joker("j_trousers", "Spare Trousers", { mult = 10, extra = 2 }),
    },
    blind_chips = 50000,
})
coach = load_coach()
coach.update(0.5)
-- Full House: base 40 + 40 = 80 chips; Trousers grows 10 -> 12; BP + Trousers => +24 mult + 4 base = 28 -> 2240!
eq("blueprint_trousers_fh_mult", json_query("int(d['best_plays'][0]['mult'])"), "28")
eq("blueprint_trousers_fh_score", json_query("int(d['best_plays'][0]['score'])"), "2240")

-- TEST 18: Blueprint + Obelisk (non-most-played grows +0.2 x_mult, double-read!)
local hands_ob2 = default_hands()
hands_ob2["Pair"].played = 10
hands_ob2["High Card"].played = 2
setup_G({
    hand = { make_card("Hearts", 14) },
    hands = hands_ob2,
    jokers = {
        make_joker("j_blueprint", "Blueprint"),
        make_joker("j_obelisk", "Obelisk", { x_mult = 2.0, extra = 0.2 }),
    },
    blind_chips = 50000,
})
coach = load_coach()
coach.update(0.5)
-- Obelisk grows 2.0 -> 2.2; BP + Obelisk => 1 * 2.2 * 2.2 = 4.84 mult; 16 * 4.84 = 77.44 -> floor 77!
approx("blueprint_obelisk_mult", tonumber(json_query("d['best_plays'][0]['mult']")), 4.84, 0.01)
eq("blueprint_obelisk_score", json_query("int(d['best_plays'][0]['score'])"), "77")

-- TEST 19: Ride the Bus ignores debuffed face card (matches card.lua:965 is_face!)
setup_G({
    hand = { make_card("Hearts", 13, { debuff = true }) },
    jokers = { make_joker("j_ride_the_bus", "Ride the Bus", { mult = 10, extra = 1 }) },
    blind_chips = 50000,
})
coach = load_coach()
coach.update(0.5)
-- Debuffed K is NOT a face card in scoring -> RtB grows 10 -> 11; chips=5 (debuffed K gives 0), mult=12 -> 60!
eq("rtb_debuff_face_does_not_reset", json_query("int(d['best_plays'][0]['mult'])"), "12")
eq("rtb_debuff_face_score", json_query("int(d['best_plays'][0]['score'])"), "60")

-- TEST 20: Wee Joker grows +8 per scored 2 trigger (with Red Seal = +16!) + Blueprint double-read
setup_G({
    hand = { make_card("Hearts", 2, { seal = "Red" }) },
    jokers = {
        make_joker("j_blueprint", "Blueprint"),
        make_joker("j_wee", "Wee Joker", { extra = { chips = 16, chip_mod = 8 } }),
    },
    blind_chips = 50000,
})
coach = load_coach()
coach.update(0.5)
-- Red Seal retriggers 2 twice: Wee grows 16 -> 32; Blueprint + Wee => +64 chips!
-- High Card base 5 + 2 + 2 (Red Seal) + 64 = 73 chips * 1 mult = 73!
eq("blueprint_wee_red_seal_chips", json_query("int(d['best_plays'][0]['chips'])"), "73")
eq("blueprint_wee_red_seal_score", json_query("int(d['best_plays'][0]['score'])"), "73")

-- TEST 21: Vampire strips scoring enhancement and adds +0.1 x_mult BEFORE scoring
setup_G({
    hand = { make_card("Hearts", 14, { enhancement = "Glass Card" }) },
    jokers = { make_joker("j_vampire", "Vampire", { x_mult = 2.0, extra = 0.2 }) },
    blind_chips = 50000,
})
coach = load_coach()
coach.update(0.5)
-- Vampire strips Glass (no x2 from Glass!), grows 2.0 -> 2.2 -> 16 * 2.2 = 35.2 -> floor 35!
approx("vampire_strips_and_grows_mult", tonumber(json_query("d['best_plays'][0]['mult']")), 2.2, 0.01)
eq("vampire_strips_and_grows_score", json_query("int(d['best_plays'][0]['score'])"), "35")

-- TEST 22: Vampire strips Stone Card (restores base nominal, removes +50!)
setup_G({
    hand = { make_card("Hearts", 10, { enhancement = "Stone Card" }) },
    jokers = { make_joker("j_vampire", "Vampire", { x_mult = 1.0, extra = 0.1 }) },
    blind_chips = 50000,
})
coach = load_coach()
coach.update(0.5)
-- Stone stripped back to 10 (10+5=15 chips), Vampire 1.0 -> 1.1 => 15 * 1.1 = 16.5 -> floor 16!
eq("vampire_strips_stone_chips", json_query("int(d['best_plays'][0]['chips'])"), "15")
eq("vampire_strips_stone_score", json_query("int(d['best_plays'][0]['score'])"), "16")

-- ============================================================================
-- TEST 23: VOUCHER_META contextual scoring & early-game discipline
-- ============================================================================
setup_G({
    state = 3, ante = 3, dollars = 25,
    jokers = { make_joker("j_hologram", "全息影像", { x_mult = 1.5 }), make_joker("j_photograph", "照片"), make_joker("j_perkeo", "帕奇欧") },
    blind_choices = { Small = "bl_small", Big = "bl_big", Boss = "bl_plant" },
    shop_vouchers = { cards = {
        { config = { center = { key = "v_magic_trick", set = "Voucher" } }, ability = { name = "魔术", set = "Voucher" }, cost = 10 },
        { config = { center = { key = "v_directors_cut", set = "Voucher" } }, ability = { name = "导演剪辑版", set = "Voucher" }, cost = 10 },
        { config = { center = { key = "v_observatory", set = "Voucher" } }, ability = { name = "天文台", set = "Voucher" }, cost = 10 },
    } },
})
coach = load_coach()
coach.update(0.5)
eq("voucher_magic_trick_hologram", json_query("int([x for x in d['shop'] if x['key']=='v_magic_trick'][0]['shop_score'])"), "30")
eq("voucher_directors_cut_plant", json_query("int([x for x in d['shop'] if x['key']=='v_directors_cut'][0]['shop_score'])"), "42")
eq("voucher_observatory_perkeo", json_query("int([x for x in d['shop'] if x['key']=='v_observatory'][0]['shop_score'])"), "48")

-- Without Hologram / Perkeo / Plant, Magic Trick is a trap (score 8) & slow vouchers deferred at Ante 1 broke
setup_G({
    state = 3, ante = 1, dollars = 12,
    jokers = { make_joker("j_joker", "小丑", { mult = 4 }) },
    blind_choices = { Small = "bl_small", Big = "bl_big", Boss = "bl_hook" },
    shop_vouchers = { cards = {
        { config = { center = { key = "v_magic_trick", set = "Voucher" } }, ability = { name = "魔术", set = "Voucher" }, cost = 10 },
        { config = { center = { key = "v_telescope", set = "Voucher" } }, ability = { name = "望远镜", set = "Voucher" }, cost = 10 },
    } },
})
coach = load_coach()
coach.update(0.5)
check("voucher_magic_trick_trap_low", tonumber(json_query("int([x for x in d['shop'] if x['key']=='v_magic_trick'][0]['shop_score'])")) <= 8)
check("voucher_telescope_deferred_ante1", tonumber(json_query("int([x for x in d['shop'] if x['key']=='v_telescope'][0]['shop_score'])")) < 25)

-- ============================================================================
-- TEST 24: PLANET_HAND_MAP fallback + c_heirophant key typo fix
-- ============================================================================
setup_G({
    state = 3, ante = 2, dollars = 20,
    most_played_poker_hand = "Flush",
    shop_jokers = { cards = {
        { config = { center = { key = "c_jupiter", set = "Planet" } }, ability = { name = "木星", set = "Planet" }, cost = 3 },
    } },
})
coach = load_coach()
coach.update(0.5)
eq("planet_fallback_map_flush", json_query("int([x for x in d['shop'] if x['key']=='c_jupiter'][0]['shop_score'])"), "26")

setup_G({
    hand = { make_card("Hearts", 2), make_card("Clubs", 5) },
    consumables = {
        { config = { center = { key = "c_heirophant", set = "Tarot" } }, ability = { name = "教皇", set = "Tarot" }, sell_cost = 1 },
    },
    blind_chips = 50000, hands_left = 1,
})
coach = load_coach()
coach.update(0.5)
check("heirophant_consumable_tip", json_query("any('教皇' in t for t in d.get('consumable_tips', []))") == "True")

-- ============================================================================
-- TEST 25: SYNERGY_RULES positive & anti-synergy + drop_candidates keeps higher-value card
-- ============================================================================
setup_G({
    state = 3, ante = 3, dollars = 10,
    jokers = {
        make_joker("j_burnt", "烧焦小丑", { rarity = 3 }),
        make_joker("j_burglar", "窃贼", { rarity = 2 }),
        make_joker("j_photograph", "照片", { rarity = 1 }),
        make_joker("j_joker", "小丑", { mult = 4 }),
    },
    blind_choices = { Small = "bl_small", Big = "bl_big", Boss = "bl_hook" },
    shop_jokers = { cards = {
        make_joker("j_hanging_chad", "未断选票", { cost = 4 }),
        make_joker("j_yorick", "约里克", { cost = 8, rarity = 4 }),
    } },
})
coach = load_coach()
coach.update(0.5)
eq("synergy_photo_chad_plus10", json_query("int([x for x in d['shop'] if x['key']=='j_hanging_chad'][0]['synergy_bonus'])"), "10")
eq("anti_synergy_burglar_yorick_neg12", json_query("int([x for x in d['shop'] if x['key']=='j_yorick'][0]['synergy_bonus'])"), "-12")
eq("pivot_drops_burglar_not_burnt", json_query("d['pivot_advice']['drop_candidates'][0]['name']"), "窃贼")
eq("pivot_flags_should_pivot", json_query("d['pivot_advice']['should_pivot']"), "True")

-- ============================================================================
-- TEST 26: Boss counter (bl_plant) triggers pivot_advice on face_retrigger
-- ============================================================================
setup_G({
    state = 3, ante = 4, dollars = 15,
    most_played_poker_hand = "Pair",
    jokers = {
        make_joker("j_photograph", "照片"),
        make_joker("j_hanging_chad", "未断选票"),
        make_joker("j_sock_and_buskin", "喜与悲"),
        make_joker("j_pareidolia", "幻视"),
    },
    blind_choices = { Small = "bl_small", Big = "bl_big", Boss = "bl_plant" },
})
coach = load_coach()
coach.update(0.5)
eq("boss_plant_triggers_pivot", json_query("d['pivot_advice']['should_pivot']"), "True")
check("boss_plant_mentions_counter", json_query("('克制' in d['pivot_advice']['reason'])") == "True")

-- ============================================================================
-- TEST 27: Tiered sell_plan protects j_burnt / synergy core, allows replacing flat +4 common
-- ============================================================================
setup_G({
    state = 3, ante = 5, dollars = 10, joker_limit = 4,
    jokers = {
        make_joker("j_burnt", "烧焦小丑", { rarity = 3, sell_cost = 4 }),
        make_joker("j_photograph", "照片", { sell_cost = 2 }),
        make_joker("j_joker", "小丑", { mult = 4, sell_cost = 1 }),
        make_joker("j_abstract", "抽象小丑", { mult = 12, sell_cost = 2 }),
    },
    shop_jokers = { cards = {
        make_joker("j_cavendish", "卡文迪什", { x_mult = 3, cost = 4 }),
    } },
})
coach = load_coach()
coach.update(0.5)
eq("sell_plan_picks_flat_joker", json_query("[x for x in d['shop'] if x['key']=='j_cavendish'][0]['sell_plan'][0]['name']"), "小丑")
eq("sell_plan_flat_joker_not_risky", json_query("[x for x in d['shop'] if x['key']=='j_cavendish'][0]['sell_plan_risky']"), "False")

-- Anti-synergy & burnt protection: with only burnt + burglar, sell_plan picks burglar (tier -0.5) not burnt (tier 3)
setup_G({
    state = 3, ante = 3, dollars = 10, joker_limit = 2,
    jokers = {
        make_joker("j_burnt", "烧焦小丑", { rarity = 3, sell_cost = 4 }),
        make_joker("j_burglar", "窃贼", { rarity = 2, sell_cost = 3 }),
    },
    shop_jokers = { cards = {
        make_joker("j_duo", "二重奏", { x_mult = 2, cost = 8 }),
    } },
})
coach = load_coach()
coach.update(0.5)
eq("sell_plan_drops_anti_syn_burglar", json_query("[x for x in d['shop'] if x['key']=='j_duo'][0]['sell_plan'][0]['name']"), "窃贼")
eq("sell_plan_anti_syn_not_risky", json_query("[x for x in d['shop'] if x['key']=='j_duo'][0]['sell_plan_risky']"), "False")

-- ============================================================================
-- TEST 28: bl_needle (hands_left=1, must_fish_bigger) allows breaking weak 3oK to chase Flush
-- ============================================================================
setup_G({
    hand = {
        make_card("Hearts", 2), make_card("Hearts", 5), make_card("Hearts", 7), make_card("Hearts", 9),
        make_card("Spades", 9), make_card("Clubs", 9), make_card("Diamonds", 3), make_card("Clubs", 4),
    },
    hands_left = 1, discards_left = 2, blind_chips = 50000, boss_key = "bl_needle",
})
coach = load_coach()
coach.update(0.5)
check("needle_allows_breaking_3ok_for_flush", json_query("bool(d.get('draw_advice')) and ('同花' in d['draw_advice']['type'])") == "True")

-- ============================================================================
-- TEST 29: Burnt Joker proactive first-discard upgrade + overlay label
-- ============================================================================
setup_G({
    hand = {
        make_card("Hearts", 3), make_card("Spades", 3), make_card("Clubs", 9),
        make_card("Diamonds", 10), make_card("Hearts", 11), make_card("Spades", 12),
    },
    jokers = { make_joker("j_burnt", "烧焦小丑", { rarity = 3 }) },
    most_played_poker_hand = "Pair",
    hands_left = 4, discards_left = 3, discards_used = 0, blind_chips = 300,
})
coach = load_coach()
coach.update(0.5)
eq("burnt_proactive_recommends_discard", json_query("d['recommended_action']"), "discard")
eq("burnt_proactive_targets_pair", json_query("d['burnt_discard']['hand']"), "Pair")
eq("burnt_proactive_picks_two", json_query("len(d['burnt_discard']['indices'])"), "2")

-- ============================================================================
-- TEST 30: boss_reroll_recommended on Plant (face build) & Needle (Card Sharp)
-- ============================================================================
setup_G({
    state = 4, ante = 4, dollars = 15,
    used_vouchers = { v_directors_cut = true },
    blind_choices = { Small = "bl_small", Big = "bl_big", Boss = "bl_plant" },
    blind_states = { Small = "Defeated", Big = "Defeated", Boss = "Select" },
    jokers = { make_joker("j_photograph", "照片"), make_joker("j_hanging_chad", "未断选票") },
})
coach = load_coach()
coach.update(0.5)
eq("boss_reroll_plant_face", json_query("d['boss_reroll_recommended']"), "True")

setup_G({
    state = 4, ante = 4, dollars = 12,
    used_vouchers = { v_directors_cut = true },
    blind_choices = { Small = "bl_small", Big = "bl_big", Boss = "bl_needle" },
    blind_states = { Small = "Defeated", Big = "Defeated", Boss = "Select" },
    jokers = { make_joker("j_card_sharp", "老千小丑") },
})
coach = load_coach()
coach.update(0.5)
eq("boss_reroll_needle_card_sharp", json_query("d['boss_reroll_recommended']"), "True")

-- ============================================================================
-- TEST 31: Ride the Bus & Obelisk active play-selection protection
-- ============================================================================
setup_G({
    hand = {
        make_card("Hearts", 13), make_card("Spades", 13),
        make_card("Clubs", 9), make_card("Diamonds", 9),
    },
    jokers = { make_joker("j_ride_the_bus", "乘巴士", { mult = 20, extra = 1 }) },
    hands_left = 4, blind_chips = 400,
})
coach = load_coach()
coach.update(0.5)
-- Must pick Pair of 9s (no face reset!) instead of Pair of Ks
eq("rtb_avoids_face_pair_keeps_9s", json_query("d['best_plays'][0]['cards'][0].endswith('9')"), "True")

local ob_hands = default_hands()
ob_hands["Pair"].played = 12
ob_hands["High Card"].played = 2
ob_hands["Two Pair"].played = 2
setup_G({
    hand = {
        make_card("Hearts", 8), make_card("Spades", 8), make_card("Clubs", 14),
    },
    jokers = { make_joker("j_obelisk", "方尖碑", { x_mult = 3.0, extra = 0.2 }) },
    hands = ob_hands, most_played_poker_hand = "Pair",
    hands_left = 4, blind_chips = 150,
})
coach = load_coach()
coach.update(0.5)
check("obelisk_avoids_most_played_pair", json_query("d['best_plays'][0]['hand'] != 'Pair'") == "True")

-- ============================================================================
-- TEST 32: Mouth turn-1 safety & Blueprint+Brainstorm triple-copy order tip
-- ============================================================================
setup_G({
    hand = {
        make_card("Hearts", 7), make_card("Spades", 7), make_card("Clubs", 7),
        make_card("Diamonds", 4), make_card("Hearts", 4),
    },
    boss_key = "bl_mouth", only_hand = nil, most_played_poker_hand = "Pair",
    hands_left = 4, blind_chips = 2400,
    jokers = { make_joker("j_jolly", "开心小丑", { t_mult = 8 }), make_joker("j_gros_michel", "大麦克", { mult = 15 }) },
})
coach = load_coach()
coach.update(0.5)
check("mouth_turn1_avoids_full_house", json_query("d['best_plays'][0]['hand'] != 'Full House'") == "True")

setup_G({
    jokers = {
        make_joker("j_cavendish", "卡文迪什", { x_mult = 3 }),
        make_joker("j_blueprint", "蓝图"),
        make_joker("j_brainstorm", "头脑风暴"),
    },
})
coach = load_coach()
coach.update(0.5)
check("bp_bs_triple_order_tip", json_query("'蓝图 → 卡文迪什' in d['joker_order_tip']") == "True")

-- ============================================================================
-- TEST 33: Square 4-card tie-break, Baseball 0-uncommon guard, late slow-scaler penalty
-- ============================================================================
setup_G({
    hand = {
        make_card("Hearts", 8), make_card("Spades", 8),
        make_card("Clubs", 2), make_card("Diamonds", 3), make_card("Clubs", 4),
    },
    jokers = { make_joker("j_square", "方形小丑", { extra = { chips = 20, chip_mod = 4 } }) },
    blind_chips = 50000,
})
coach = load_coach()
coach.update(0.5)
-- Tie in score between Pair (2 cards) and Pair + 2 trash cards (4 cards); Square must pick 4!
eq("square_prefers_4_cards_on_tie", json_query("len(d['best_plays'][0]['indices'])"), "4")

setup_G({
    state = 3, ante = 1, dollars = 12,
    jokers = {},
    shop_jokers = { cards = {
        make_joker("j_baseball", "棒球卡", { rarity = 3, cost = 8 }),
        make_joker("j_gros_michel", "大麦克香蕉", { rarity = 1, cost = 5, mult = 15 }),
    } },
})
coach = load_coach()
coach.update(0.5)
check("baseball_0_uncommon_much_lower_than_michel",
    tonumber(json_query("int([x for x in d['shop'] if x['key']=='j_baseball'][0]['shop_score'])"))
    < tonumber(json_query("int([x for x in d['shop'] if x['key']=='j_gros_michel'][0]['shop_score'])")) - 20)

setup_G({
    state = 3, ante = 6, dollars = 20,
    jokers = { make_joker("j_abstract", "抽象小丑", { mult = 15 }), make_joker("j_cavendish", "卡文迪什", { x_mult = 3 }) },
    shop_jokers = { cards = {
        make_joker("j_runner", "跑步者", { rarity = 1, cost = 5, extra = { chips = 0, chip_mod = 15 } }),
        make_joker("j_duo", "二重奏", { rarity = 3, cost = 8, x_mult = 2 }),
    } },
})
coach = load_coach()
coach.update(0.5)
check("late_runner_penalized_vs_duo",
    tonumber(json_query("int([x for x in d['shop'] if x['key']=='j_runner'][0]['shop_score'])")) + 25
    < tonumber(json_query("int([x for x in d['shop'] if x['key']=='j_duo'][0]['shop_score'])")))

-- ============================================================================
-- TEST 34: Deck depletion & blind-discard guards (never discard down to 0 cards!)
-- ============================================================================
-- 34a: When deck is empty (0 cards), MUST recommend play even if must_fish_bigger
setup_G({
    hand = {
        make_card("Hearts", 2), make_card("Hearts", 5), make_card("Hearts", 7), make_card("Hearts", 9),
        make_card("Clubs", 3), make_card("Spades", 4), make_card("Diamonds", 10),
    },
    deck = {}, hands_left = 2, discards_left = 3, blind_chips = 50000,
})
coach = load_coach()
coach.update(0.5)
eq("empty_deck_forces_play", json_query("d['recommended_action']"), "play")

-- 34b: When deck has only 2 cards, draw_advice caps discard count at <= 2
setup_G({
    hand = {
        make_card("Hearts", 2), make_card("Hearts", 5), make_card("Hearts", 7), make_card("Hearts", 9),
        make_card("Clubs", 3), make_card("Spades", 4), make_card("Diamonds", 10), make_card("Clubs", 12),
    },
    deck = { make_card("Hearts", 14), make_card("Spades", 6) },
    hands_left = 2, discards_left = 2, blind_chips = 50000,
})
coach = load_coach()
coach.update(0.5)
check("low_deck_caps_discard_to_deck_size", json_query("(d.get('draw_advice') is None) or (len(d['draw_advice']['discard_indices']) <= 2)") == "True")

-- 34c: Black Deck (3 hands) must NOT trigger Ante 1 economic flush-greed discard when on pace
setup_G({
    ante = 1,
    hand = {
        make_card("Hearts", 10), make_card("Hearts", 8), make_card("Hearts", 5), make_card("Hearts", 2),
        make_card("Spades", 14), make_card("Clubs", 14), make_card("Diamonds", 7), make_card("Clubs", 4),
    },
    hands_left = 3, discards_left = 3, blind_chips = 180,
})
coach = load_coach()
coach.update(0.5)
eq("black_deck_no_greed_discard", json_query("d['recommended_action']"), "play")

-- 34d: Real-game repro (no draw_advice, small low-card deck, must_fish_bigger): must NOT blindly discard when MC prefers play!
setup_G({
    ante = 1, boss_key = "bl_window", blind_chips = 600,
    hand = {
        make_card("Spades", 12), make_card("Clubs", 9),
        make_card("Hearts", 6), make_card("Diamonds", 4, { debuff = true }),
        make_card("Clubs", 3), make_card("Hearts", 2),
    },
    deck = {
        make_card("Diamonds", 2, { debuff = true }), make_card("Diamonds", 3, { debuff = true }),
        make_card("Diamonds", 5, { debuff = true }), make_card("Diamonds", 7, { debuff = true }),
        make_card("Diamonds", 8, { debuff = true }), make_card("Diamonds", 10, { debuff = true }),
    },
    jokers = { make_joker("j_photograph", "照片") },
    hands_left = 3, discards_left = 3,
})
coach = load_coach()
coach.update(0.5)
eq("repro_no_blind_discard_when_mc_prefers_play", json_query("d['recommended_action']"), "play")

-- ============================================================================
-- TEST 35: Hotkey discard MUST NOT pass hook=true (otherwise no discard cost & no DRAW_TO_HAND refill!)
-- ============================================================================
setup_G({
    hand = {
        make_card("Hearts", 2), make_card("Clubs", 5), make_card("Spades", 9),
        make_card("Diamonds", 10), make_card("Hearts", 11),
    },
    discards_left = 3, hands_left = 4,
})
coach = load_coach()
coach.update(0.5)
write_file(CMD_PATH, '{"ts": 9999999, "action": "discard_cards", "indices": [1, 2]}')
coach.update(0.5)
do
    local _, disc, _, dhook = _G.G._get_last()
    eq("discard_cmd_selected_two", disc and #disc or 0, 2)
    eq("discard_cmd_hook_must_be_nil", tostring(dhook), "nil")
end

print(string.format("\nLUA TEST SUMMARY: %d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
