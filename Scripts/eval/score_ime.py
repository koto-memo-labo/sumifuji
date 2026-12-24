#!/usr/bin/env python3
from __future__ import annotations

import argparse
import json
from collections import defaultdict
from pathlib import Path

DEFAULT_DATASET_PATH = Path(__file__).resolve().parent / "eval_dataset.json"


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


def extract_categories(dataset) -> list[str]:
    seen = set()
    categories = []
    for item in dataset:
        cat = item["category"]
        if cat not in seen:
            seen.add(cat)
            categories.append(cat)
    categories.append("ALL")
    return categories


def load_predictions(pred_path: Path) -> list[str]:
    return [line.rstrip("\n") for line in pred_path.read_text(encoding="utf-8").splitlines()]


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


def compare_predictions(dataset, base_preds, target_preds, ignore_trailing_period: bool = True):
    if len(base_preds) != len(dataset):
        raise ValueError(
            f"base の行数が一致しません: dataset={len(dataset)}件, base={len(base_preds)}行"
        )
    if len(target_preds) != len(dataset):
        raise ValueError(
            f"target の行数が一致しません: dataset={len(dataset)}件, target={len(target_preds)}行"
        )

    by_cat = defaultdict(
        lambda: {
            "total": 0,
            "base_exact": 0,
            "target_exact": 0,
            "base_dist": 0,
            "target_dist": 0,
            "chars": 0,
            "both_correct": 0,
            "win": 0,
            "loss": 0,
            "both_wrong": 0,
            "both_wrong_diff": 0,
            "both_wrong_same": 0,
        }
    )
    wins = []
    losses = []
    both_wrong_diffs = []

    for item, base_pred, target_pred in zip(dataset, base_preds, target_preds):
        exp = item["expected"]
        norm_exp = normalize_text(exp, ignore_trailing_period)
        norm_base = normalize_text(base_pred, ignore_trailing_period)
        norm_target = normalize_text(target_pred, ignore_trailing_period)

        base_ok = norm_base == norm_exp
        target_ok = norm_target == norm_exp
        base_dist = levenshtein(norm_exp, norm_base)
        target_dist = levenshtein(norm_exp, norm_target)
        cat = item["category"]

        example = {
            "id": item["id"],
            "category": cat,
            "title": item.get("title", ""),
            "preceding": item.get("preceding", ""),
            "following": item.get("following", ""),
            "reading": item.get("reading", ""),
            "expected": exp,
            "base": base_pred,
            "target": target_pred,
        }

        for key in (cat, "ALL"):
            s = by_cat[key]
            s["total"] += 1
            s["base_exact"] += 1 if base_ok else 0
            s["target_exact"] += 1 if target_ok else 0
            s["base_dist"] += base_dist
            s["target_dist"] += target_dist
            s["chars"] += max(len(norm_exp), 1)

            if base_ok and target_ok:
                s["both_correct"] += 1
            elif (not base_ok) and target_ok:
                s["win"] += 1
            elif base_ok and (not target_ok):
                s["loss"] += 1
            else:
                s["both_wrong"] += 1
                if norm_base != norm_target:
                    s["both_wrong_diff"] += 1
                else:
                    s["both_wrong_same"] += 1

        if (not base_ok) and target_ok:
            wins.append(example)
        elif base_ok and (not target_ok):
            losses.append(example)
        elif (not base_ok) and (not target_ok) and (norm_base != norm_target):
            both_wrong_diffs.append(example)

    return by_cat, wins, losses, both_wrong_diffs


def print_score_report(title: str, by_cat, categories: list[str], mismatches, show_mismatches: bool = True):
    cat_width = max(28, max((len(c) for c in categories), default=28) + 2)
    total_digits = max(2, len(str(by_cat["ALL"]["total"])))
    exact_col_width = max(12, total_digits * 2 + 10)

    print(f"\n=== {title} ===")
    print(f"{'Category':<{cat_width}} {'Exact':>{exact_col_width}} {'CER':>10}")
    print("-" * (cat_width + exact_col_width + 12))
    for cat in categories:
        s = by_cat[cat]
        if s["total"] == 0:
            continue
        acc = (s["exact"] / s["total"]) * 100.0
        cer = (s["dist"] / s["chars"]) * 100.0
        exact_str = f"{s['exact']:>{total_digits}}/{s['total']:<{total_digits}} ({acc:>5.1f}%)"
        print(f"{cat:<{cat_width}} {exact_str:>{exact_col_width}} {cer:>9.2f}%")

    if show_mismatches and mismatches:
        print("\n[不一致一覧]")
        for item_id, cat, reading, exp, pred in mismatches:
            print(f"  - {item_id} ({cat}): 読み={reading} | 正解={exp} | 出力={pred}")


def print_diff_examples(label: str, examples: list[dict], categories: list[str], max_examples: int | None):
    print(f"\n[{label}: {len(examples)}件]")
    if not examples:
        print("  (該当なし)")
        return

    counts = defaultdict(int)
    for ex in examples:
        counts[ex["category"]] += 1
    breakdown = ", ".join(
        f"{cat}={counts[cat]}" for cat in categories if cat != "ALL" and counts[cat] > 0
    )
    if breakdown:
        print(f"  カテゴリ別内訳: {breakdown}")

    shown = examples if max_examples is None else examples[:max_examples]
    for ex in shown:
        print(f"  - {ex['id']} ({ex['category']})")
        print(f"      title:     {ex['title']}")
        print(f"      preceding: {ex['preceding']}")
        if ex["following"]:
            print(f"      following: {ex['following']}")
        print(f"      expected:  {ex['expected']}")
        print(f"      base:      {ex['base']}")
        print(f"      target:    {ex['target']}")

    if max_examples is not None and len(examples) > max_examples:
        print(f"  ... 他 {len(examples) - max_examples}件（--max-examples で上限変更可）")


def print_comparison_report(
    base_name: str,
    target_name: str,
    by_cat,
    categories: list[str],
    wins: list[dict],
    losses: list[dict],
    both_wrong_diffs: list[dict],
    max_examples: int | None = None,
    show_both_wrong_diff: bool = False,
):
    all_s = by_cat["ALL"]
    total = all_s["total"]
    base_acc = (all_s["base_exact"] / total) * 100.0 if total else 0.0
    target_acc = (all_s["target_exact"] / total) * 100.0 if total else 0.0
    base_cer = (all_s["base_dist"] / all_s["chars"]) * 100.0 if all_s["chars"] else 0.0
    target_cer = (all_s["target_dist"] / all_s["chars"]) * 100.0 if all_s["chars"] else 0.0
    net = all_s["win"] - all_s["loss"]

    print(f"\n=== Comparison: {base_name} (base) -> {target_name} (target) ===")
    print(
        f"Base   Exact: {all_s['base_exact']}/{total} ({base_acc:.1f}%), CER: {base_cer:.2f}%"
    )
    print(
        f"Target Exact: {all_s['target_exact']}/{total} ({target_acc:.1f}%), CER: {target_cer:.2f}%"
    )
    print(
        f"Diff   Exact: {net:+d}件 ({target_acc - base_acc:+.1f}pt), CER: {target_cer - base_cer:+.2f}pt"
    )
    print(
        f"Breakdown: Both Correct={all_s['both_correct']}件 | "
        f"Win(target only)={all_s['win']}件 | "
        f"Loss(base only)={all_s['loss']}件 | "
        f"Both Wrong={all_s['both_wrong']}件 "
        f"(出力差異あり={all_s['both_wrong_diff']}件 / 同一={all_s['both_wrong_same']}件)"
    )

    cat_width = max(24, max((len(c) for c in categories), default=24) + 2)
    header = (
        f"{'Category':<{cat_width}} {'Total':>5} {'Base':>6} {'Target':>6} "
        f"{'Win':>5} {'Loss':>5} {'Net':>5} {'BW(Diff)':>9}"
    )
    print("\n" + header)
    print("-" * len(header))
    for cat in categories:
        s = by_cat[cat]
        if s["total"] == 0:
            continue
        cat_net = s["win"] - s["loss"]
        print(
            f"{cat:<{cat_width}} {s['total']:>5} {s['base_exact']:>6} {s['target_exact']:>6} "
            f"{s['win']:>5} {s['loss']:>5} {cat_net:>+5} {s['both_wrong_diff']:>9}"
        )

    print_diff_examples("Win (target のみ正解)", wins, categories, max_examples=max_examples)
    print_diff_examples("Loss (base のみ正解)", losses, categories, max_examples=max_examples)
    if show_both_wrong_diff:
        print_diff_examples(
            "Both Wrong (出力差異あり)",
            both_wrong_diffs,
            categories,
            max_examples=max_examples,
        )


def resolve_cli_inputs(args, parser: argparse.ArgumentParser) -> tuple[Path, list[Path]]:
    if bool(args.compare_base) != bool(args.compare_target):
        parser.error("--compare-base と --compare-target は両方セットで指定してください。")

    if args.dataset is not None:
        dataset_path = Path(args.dataset)
        prediction_paths = [Path(p) for p in args.inputs]
    elif args.inputs and args.inputs[0].lower().endswith(".json"):
        dataset_path = Path(args.inputs[0])
        prediction_paths = [Path(p) for p in args.inputs[1:]]
    else:
        dataset_path = DEFAULT_DATASET_PATH
        prediction_paths = [Path(p) for p in args.inputs]

    if not prediction_paths and not args.compare_base:
        parser.error("予測結果テキストファイル、または --compare-base / --compare-target を指定してください。")

    return dataset_path, prediction_paths


def main():
    parser = argparse.ArgumentParser(description="IME 変換結果の採点・2構成比較スクリプト")
    parser.add_argument(
        "inputs",
        nargs="*",
        help="予測結果テキストファイルのパス（後方互換: 先頭にデータセット JSON も指定可）",
    )
    parser.add_argument(
        "--dataset",
        default=None,
        help="評価データセット JSON のパス（未指定時は Scripts/eval/eval_dataset.json）",
    )
    parser.add_argument(
        "--compare-base",
        default=None,
        help="比較元の予測結果テキストファイル（例: Zenzai 単体）",
    )
    parser.add_argument(
        "--compare-target",
        default=None,
        help="比較先の予測結果テキストファイル（例: Hybrid）",
    )
    parser.add_argument(
        "--strict-period",
        action="store_true",
        help="末尾の「。」の有無も厳密に採点する（デフォルトは無視）",
    )
    parser.add_argument(
        "--no-mismatches",
        action="store_true",
        help="単体採点時の不一致一覧を省略する",
    )
    parser.add_argument(
        "--max-examples",
        type=int,
        default=None,
        help="比較時の Win / Loss 具体例の最大表示件数（未指定時は全件表示）",
    )
    parser.add_argument(
        "--show-both-wrong-diff",
        action="store_true",
        help="Both Wrong で出力が異なるケースの具体例も表示する",
    )
    args = parser.parse_args()

    dataset_path, prediction_paths = resolve_cli_inputs(args, parser)
    ignore_trailing_period = not args.strict_period
    dataset = json.loads(dataset_path.read_text(encoding="utf-8"))
    categories = extract_categories(dataset)

    for pred_path in prediction_paths:
        preds = load_predictions(pred_path)
        by_cat, mismatches = score_predictions(
            dataset, preds, ignore_trailing_period=ignore_trailing_period
        )
        print_score_report(
            pred_path.name,
            by_cat,
            categories,
            mismatches,
            show_mismatches=not args.no_mismatches,
        )

    if args.compare_base and args.compare_target:
        base_path = Path(args.compare_base)
        target_path = Path(args.compare_target)
        base_preds = load_predictions(base_path)
        target_preds = load_predictions(target_path)

        # 位置引数で個別採点が指定されていない場合は、base/target 各スコア表も先に出力する。
        if not prediction_paths:
            for path, preds in ((base_path, base_preds), (target_path, target_preds)):
                by_cat, mismatches = score_predictions(
                    dataset, preds, ignore_trailing_period=ignore_trailing_period
                )
                print_score_report(
                    path.name,
                    by_cat,
                    categories,
                    mismatches,
                    show_mismatches=False,
                )

        cmp_by_cat, wins, losses, both_wrong_diffs = compare_predictions(
            dataset,
            base_preds,
            target_preds,
            ignore_trailing_period=ignore_trailing_period,
        )
        print_comparison_report(
            base_path.name,
            target_path.name,
            cmp_by_cat,
            categories,
            wins,
            losses,
            both_wrong_diffs,
            max_examples=args.max_examples,
            show_both_wrong_diff=args.show_both_wrong_diff,
        )


if __name__ == "__main__":
    main()
