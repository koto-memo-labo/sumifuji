#!/usr/bin/env python3
import argparse
import json
import sys
from collections import defaultdict
from pathlib import Path


def levenshtein(a: str, b: str) -> int:
    if a == b:
        return 0
    if not a:
        return len(b)
    if not b:
        return len(a)
    prev = list(range(len(b) + 1))
    for i, ca in enumerate(a, start=1):
        curr = [i]
        for j, cb in enumerate(b, start=1):
            cost = 0 if ca == cb else 1
            curr.append(min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost))
        prev = curr
    return prev[-1]


def normalize_text(text: str, ignore_trailing_period: bool) -> str:
    if ignore_trailing_period:
        return text.rstrip("。")
    return text


def score_predictions(dataset, preds, ignore_trailing_period: bool = True):
    if len(preds) != len(dataset):
        raise ValueError(
            f"行数が一致しません: dataset={len(dataset)}件, predictions={len(preds)}行"
        )

    by_cat = defaultdict(lambda: {"total": 0, "exact": 0, "dist": 0, "chars": 0})
    mismatches = []

    for item, pred in zip(dataset, preds):
        exp = item["expected"]
        norm_exp = normalize_text(exp, ignore_trailing_period)
        norm_pred = normalize_text(pred, ignore_trailing_period)
        cat = item["category"]
        dist = levenshtein(norm_exp, norm_pred)
        is_exact = norm_pred == norm_exp

        for key in (cat, "ALL"):
            by_cat[key]["total"] += 1
            by_cat[key]["exact"] += 1 if is_exact else 0
            by_cat[key]["dist"] += dist
            by_cat[key]["chars"] += max(len(norm_exp), 1)

        if not is_exact:
            mismatches.append((item["id"], cat, item["reading"], exp, pred))

    return by_cat, mismatches


def main():
    parser = argparse.ArgumentParser(description="IME 変換結果の採点スクリプト")
    parser.add_argument("dataset", help="評価データセット JSON のパス")
    parser.add_argument("predictions", nargs="+", help="予測結果テキストファイルのパス")
    parser.add_argument(
        "--strict-period",
        action="store_true",
        help="末尾の「。」の有無も厳密に採点する（デフォルトは無視）",
    )
    args = parser.parse_args()

    ignore_trailing_period = not args.strict_period
    dataset = json.loads(Path(args.dataset).read_text(encoding="utf-8"))
    categories = ["no_context", "preceding_context", "title_or_following_context", "ALL"]

    for pred_path_str in args.predictions:
        pred_path = Path(pred_path_str)
        preds = [line.rstrip("\n") for line in pred_path.read_text(encoding="utf-8").splitlines()]
        by_cat, mismatches = score_predictions(
            dataset, preds, ignore_trailing_period=ignore_trailing_period
        )

        print(f"\n=== {pred_path.name} ===")
        print(f"{'Category':<28} {'Exact':>12} {'CER':>10}")
        print("-" * 52)
        for cat in categories:
            s = by_cat[cat]
            if s["total"] == 0:
                continue
            acc = (s["exact"] / s["total"]) * 100.0
            cer = (s["dist"] / s["chars"]) * 100.0
            print(f"{cat:<28} {s['exact']:>2}/{s['total']:<2} ({acc:>5.1f}%) {cer:>7.2f}%")

        if mismatches:
            print("\n[不一致一覧]")
            for item_id, cat, reading, exp, pred in mismatches:
                print(f"  - {item_id} ({cat}): 読み={reading} | 正解={exp} | 出力={pred}")


if __name__ == "__main__":
    main()
