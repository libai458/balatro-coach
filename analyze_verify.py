#!/usr/bin/env python3
"""Summarize real-game prediction vs actual score logs from ~/.balatro-coach-verify.jsonl."""
import collections
import json
import pathlib
import statistics
import sys

def main():
    log_path = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else pathlib.Path.home() / ".balatro-coach-verify.jsonl"
    if not log_path.exists():
        print(f"尚未生成对账日志：{log_path}")
        print("用插件实际打完几手牌后会自动记录，届时再运行本脚本即可看到偏差排行。")
        return 0

    rows = []
    bad_lines = 0
    for line in log_path.read_text(encoding="utf-8", errors="replace").splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            r = json.loads(line)
            if "predicted" in r and "actual" in r and "diff" in r:
                rows.append(r)
        except Exception:
            bad_lines += 1

    if not rows:
        print(f"对账日志暂无有效记录（跳过 {bad_lines} 行损坏记录）。")
        return 0

    abs_errs = [abs(float(r["diff"])) for r in rows]
    exact = sum(1 for r in rows if float(r["diff"]) == 0)
    print(f"总手数: {len(rows)} | 完全命中: {exact} ({exact * 100.0 / len(rows):.1f}%) | "
          f"平均误差: {statistics.mean(abs_errs):.1f} | 中位误差: {statistics.median(abs_errs):.1f} | 最大误差: {max(abs_errs):.0f}")
    if bad_lines:
        print(f"（已跳过 {bad_lines} 行损坏记录）")

    by_unmodeled = collections.defaultdict(list)
    by_hand = collections.defaultdict(list)
    for r in rows:
        um = r.get("unmodeled") or []
        key = "、".join(sorted(str(x) for x in um)) if um else "（无未建模小丑）"
        by_unmodeled[key].append(abs(float(r["diff"])))
        by_hand[str(r.get("hand") or "未知")].append(abs(float(r["diff"])))

    print("\n按未建模小丑分组（按平均误差降序）：")
    for k, vals in sorted(by_unmodeled.items(), key=lambda kv: -statistics.mean(kv[1]))[:10]:
        print(f"  - {k}: {len(vals)} 手, 均差 {statistics.mean(vals):.1f}, 最大 {max(vals):.0f}")

    print("\n按牌型分组（按平均误差降序）：")
    for k, vals in sorted(by_hand.items(), key=lambda kv: -statistics.mean(kv[1]))[:10]:
        print(f"  - {k}: {len(vals)} 手, 均差 {statistics.mean(vals):.1f}, 最大 {max(vals):.0f}")

    print("\n偏差最大的前 10 手：")
    for r in sorted(rows, key=lambda x: -abs(float(x["diff"])))[:10]:
        cards = " ".join(str(c) for c in (r.get("cards") or []))
        um = ",".join(str(x) for x in (r.get("unmodeled") or [])) or "-"
        diag = ""
        if "pred_chips" in r or "jokers" in r:
            jks = ",".join(str(j) for j in (r.get("jokers") or []))
            diag = f" [pred={r.get('pred_chips','?')}x{r.get('pred_mult','?')} act={r.get('chips','?')}x{r.get('mult','?')} before={r.get('before_done','?')} boss={r.get('boss_key','')} j={jks}]"
        print(f"  - [{r.get('hand','?')}] {cards}: 预测 {r['predicted']} vs 实机 {r['actual']} (diff={r['diff']:+}) 未建模={um}{diag}")
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
