# Balatro 军师（Balatro Coach for macOS）

混合式 **Balatro（小丑牌）** 实时辅助工具：通过 **Lovely Injector** 游戏内插件直读真实牌局状态（零截图、零 OCR 误差），结合本地毫秒级算分/蒙特卡洛前瞻引擎与可选大模型（Gemini / OpenAI 兼容接口）给出出牌、弃牌、商店买牌/卖牌转型、开包与盲注决策建议。

## 核心特性

- **100% 精确状态读取 & 本地算分**（`coach.lua`）
  - 覆盖完整原版图鉴：**150 张小丑牌、22 张塔罗、12 张星球、18 张幻灵、32 张优惠券、24 个标签、30 个盲注**
  - 对齐 `Balatro.love` 原版结算逻辑（向下取整、`High Card` + 石头牌从左到右计分顺序、`context.before` 预成长与蓝图/头脑风暴双倍读取、天文台 `v_observatory` 计分、黑板 vs 削弱万能牌）
  - 实机对账日志最近 15 手全部 `diff = 0`（精确命中）
- **流派评估、协同/反协同守护与动态转型**
  - 内置 8 大流派画像、正向联动与负面反协同拦截（如窃贼 vs 烧焦/约里克/旗帜/邮件/城堡/延迟满足/交易卡/上路吧杰克、幻视 vs 乘巴士、拉面 vs 约里克、特技演员 vs 男爵/顺子/同花）
  - 结合当前牌组分布、牌型等级与即将面对的 Boss（如植物死克人头流）自动导出 `archetype_report` 与 `pivot_advice`
  - 32 张优惠券上下文分级估值（例如魔术/幻觉默认陷阱、配全息影像升 T1；导演剪辑版撞植物/针 Boss 推荐花 `$10` 重随）
  - 分级 `sell_plan` 保护核心与成长小丑，严防买进垃圾或卖 ≥2 张献祭战力
- **高手级对局微操 & 蒙特卡洛前瞻**
  - 有界多回合蒙特卡洛模拟（含 `bl_needle` 单手牌后续弃牌模拟、留同花/对子/三条追大牌候选）
  - 烧焦小丑首弃自动推荐免费升级主力牌型（`burnt_discard`）
  - 乘巴士防人头清零、方尖碑防最常出牌型清零、嘴巴 Boss 首手锁定保护、方形小丑同分自动凑 4 张、黑板同分优先甩红牌
  - 全局牌库防空阀（`deck_total <= 0` 强制出牌，弃牌数不超过牌库剩余量）及 `Opt+D` 原版弃牌调用（正确扣弃牌次数并自动摸牌补满手牌）
- **原生 macOS 非激活置顶浮窗 HUD**（`BalatroCoach.swift`）
  - AppKit + Carbon 全局热键 + CoreGraphics，不抢游戏焦点
  - 预算/槽位/动作/盲注多重防幻觉守卫，支持 Gemini 与 OpenAI 兼容流式接口（可选配置，纯本地模式零 API 也能用）

## 项目结构

```text
.
├── coach.lua            # 游戏内 Lovely 插件（状态导出、算分、MC前瞻、流派与转型、浮窗高亮、热键执行）
├── lovely.toml          # Lovely Injector 补丁入口
├── BalatroCoach.swift   # 原生 macOS 菜单栏 + 置顶浮窗 HUD（Swift / AppKit）
├── install_mod.sh       # 一键安装 coach.lua + lovely.toml 到 Balatro Mods 目录
├── run.sh               # 自动编译（swiftc -O）并启动浮窗
├── start_modded.sh      # 一键重启浮窗并通过 Lovely 启动 Balatro
├── run_tests.sh         # 全量回归脚本（LuaJIT + Python + Swift + 同步检查）
├── analyze_verify.py    # 实机对账日志（~/.balatro-coach-verify.jsonl）分析工具
└── tests/
    ├── test_coach.lua   # 106 条 LuaJIT 单元与集成测试
    ├── test_swift.swift # 41 条 Swift 单元测试（含本地 Mock HTTP 流式/错误测试）
    ├── sim_balatro.lua  # 无头 8 底注 Balatro 模拟器（bare / full 双模式）
    └── catalog_zh.json  # 从游戏本地化提取的完整中文图鉴键名表
```

## 环境要求

- macOS（Apple Silicon / Intel）
- Xcode Command Line Tools（提供 `swiftc`）
- [Lovely Injector](https://github.com/ethangreen-dev/lovely-injector) 已安装到 Balatro 目录
- 测试与模拟需要：`luajit`（可通过 `brew install luajit` 安装）、`python3`

## 快速开始

### 1. 安装游戏内插件

```bash
chmod +x install_mod.sh run.sh start_modded.sh run_tests.sh
./install_mod.sh
```

脚本会将 `lovely.toml` 和 `coach.lua` 复制到：
`~/Library/Application Support/Balatro/Mods/BalatroCoach/`

### 2. 编译并启动浮窗 + 游戏

```bash
# 仅编译并启动浮窗（纯本地模式无需填写 API Key）
./run.sh

# 或一键重启浮窗并用 Lovely 启动 Balatro
./start_modded.sh
```

> 说明：Steam 直接点击 Play 不会加载 Lovely 插件，请使用 `run_lovely_macos.sh` 或 `./start_modded.sh` 启动游戏。

### 3. 可选：配置 AI 深度建议

点浮窗右上角设置按钮填入 API Key 与模型，配置保存在本机 `~/.balatro-coach.json`（不会进入仓库）：

```json
{
  "provider": "gemini",
  "apiKey": "YOUR_API_KEY",
  "baseURL": "",
  "model": "gemini-2.5-flash"
}
```

也支持任何 OpenAI 兼容接口（`provider: "openaiCompatible"` + 自定义 `baseURL` 与 `model`），或通过环境变量 `GEMINI_API_KEY` / `OPENAI_API_KEY` 提供密钥。若使用本地兼容中转服务，可通过环境变量 `BALATRO_COACH_RELAY_SCRIPT` 指定启动脚本路径。

## 默认快捷键

- `⌥Q`：在游戏内选中推荐出牌（开包阶段带确认）
- `⌥D`：按推荐执行弃牌（走原版流程正常扣弃牌并自动摸牌）
- `⌥W`：向 AI 请求当前局面的深度建议（商店 / 盲注 / 复杂残局）
- `⌥E`：显示 / 隐藏浮窗

快捷键可在浮窗设置中自定义调整。

## 测试与无头模拟数据

运行一键全量回归：

```bash
./run_tests.sh
```

当前版本结果：
- `tests/test_coach.lua`：**106 passed, 0 failed**
- `tests/test_swift.swift`：**41 passed, 0 failed**
- 双向文件同步检查与 `analyze_verify.py` 语法检查：**通过**

无头 8 底注模拟（`HOME=/tmp/bc_sim_home luajit tests/sim_balatro.lua coach 100 white bare`）：

| 模式 / 版本 | 难度 | 胜率 | 平均底注 |
| --- | --- | ---: | ---: |
| naive baseline（不弃牌） | 白注 | 1.0% (100局) | 1.72 |
| casual 对照（会弃牌） | 白注 | 2.0% (100局) | 3.54 |
| coach 早期版本 | 白注 | 21.0% (100局) | 5.18 |
| **coach 当前版本** | **白注** | **50.0% (50/100)** | **6.33** |
| casual 对照（会弃牌） | 紫注 | 1.0% (100局) | 3.18 |
| coach 早期版本 | 紫注 | 4.0% (100局) | 4.36 |
| **coach 当前版本** | **紫注** | **16.0% (16/100)** | **5.24** |

> 模拟使用纯随机裸牌库（不含主动垫废手叠层和定向塔罗改牌），用于量化对比策略迭代收益；实机对账可使用 `python3 analyze_verify.py` 查看每手预测误差。

## 声明与许可

- 本项目仅供个人单机学习与策略分析研究，与 Balatro 官方及其发行方无隶属关系。
- 仓库不包含任何游戏本体资源、图标、编译二进制或个人密钥配置。
- 采用 [MIT License](LICENSE) 许可开源。
