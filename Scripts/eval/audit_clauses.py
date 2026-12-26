#!/usr/bin/env python3
"""ClauseSegmenter の文節分割診断 JSON を集計・目視サンプル出力するスクリプト。"""
from __future__ import annotations

import argparse
import json
import math
from pathlib import Path

DEFAULT_AUDIT_JSON = (
    Path(__file__).resolve().parent
    / "outputs"
    / "step3_clause_audit_wiki300"
    / "clause_audit.json"
)
PUNCTUATION_CHARS = ("、", "。")


def nearest_rank_percentile(sorted_values: list[int], p: float) -> int:
    """EvalDatasetExporter.percentile と同一の nearest-rank（ceil(p * n) - 1）。"""
    if not sorted_values:
        return 0
    raw_idx = math.ceil(p * len(sorted_values)) - 1
    clamped_idx = min(max(0, raw_idx), len(sorted_values) - 1)
    return sorted_values[clamped_idx]


def summarize_distribution(values: list[int]) -> dict[str, float | int]:
    if not values:
        return {"count": 0, "min": 0, "mean": 0.0, "p50": 0, "p95": 0, "max": 0}
    sorted_vals = sorted(values)
    return {
        "count": len(sorted_vals),
        "min": sorted_vals[0],
        "mean": sum(sorted_vals) / len(sorted_vals),
        "p50": nearest_rank_percentile(sorted_vals, 0.50),
        "p95": nearest_rank_percentile(sorted_vals, 0.95),
        "max": sorted_vals[-1],
    }


def format_pct(numerator: int, denominator: int) -> str:
    if denominator == 0:
        return "0.00%"
    return f"{(numerator / denominator) * 100.0:.2f}%"


def pipe_join(clauses: list[dict], key: str) -> str:
    return " | ".join(c[key] for c in clauses)


def select_evenly_spaced_indices(total: int, count: int) -> list[int]:
    if total <= 0 or count <= 0:
        return []
    if total <= count:
        return list(range(total))
    # 300 件・20 サンプルのとき 0, 15, 30, ..., 285 となる整数ステップ優先
    if total % count == 0:
        step = total // count
        return [i * step for i in range(count)]
    return [int(i * total / count) for i in range(count)]


def analyze_punctuation(cases: list[dict]) -> tuple[dict[str, dict], list[dict]]:
    """句読点（、 / 。）の出現位置を 3 分類（文節末尾／独立文節／文節途中）で集計する。"""
    stats: dict[str, dict] = {}
    for key in (*PUNCTUATION_CHARS, "合計"):
        stats[key] = {
            "occurrences": 0,
            "suffix": 0,
            "standalone": 0,
            "internal": 0,
            "internal_leading": 0,
            "internal_middle": 0,
            "sentences_with_char": 0,
            "sentences_with_suffix": 0,
            "sentences_with_standalone": 0,
            "sentences_with_internal": 0,
        }

    internal_examples: list[dict] = []

    for case in cases:
        seen_char: set[str] = set()
        seen_suffix: set[str] = set()
        seen_standalone: set[str] = set()
        seen_internal: set[str] = set()

        clauses = case["clauses"]
        for clause_idx, clause in enumerate(clauses):
            reading = clause["reading"]
            reading_len = len(reading)
            for pos, ch in enumerate(reading):
                if ch not in PUNCTUATION_CHARS:
                    continue
                seen_char.add(ch)
                for bucket in (ch, "合計"):
                    stats[bucket]["occurrences"] += 1

                if reading_len == 1:
                    seen_standalone.add(ch)
                    for bucket in (ch, "合計"):
                        stats[bucket]["standalone"] += 1
                elif pos == reading_len - 1:
                    seen_suffix.add(ch)
                    for bucket in (ch, "合計"):
                        stats[bucket]["suffix"] += 1
                else:
                    seen_internal.add(ch)
                    for bucket in (ch, "合計"):
                        stats[bucket]["internal"] += 1
                        if pos == 0:
                            stats[bucket]["internal_leading"] += 1
                        else:
                            stats[bucket]["internal_middle"] += 1
                    internal_examples.append(
                        {
                            "id": case["id"],
                            "char": ch,
                            "clause_index": clause_idx,
                            "clause_reading": reading,
                            "clause_surface": clause["surface"],
                            "position": "先頭付着" if pos == 0 else "中間",
                            "surface_joined": pipe_join(clauses, "surface"),
                        }
                    )

        for ch in seen_char:
            stats[ch]["sentences_with_char"] += 1
        if seen_char:
            stats["合計"]["sentences_with_char"] += 1
        for ch in seen_suffix:
            stats[ch]["sentences_with_suffix"] += 1
        if seen_suffix:
            stats["合計"]["sentences_with_suffix"] += 1
        for ch in seen_standalone:
            stats[ch]["sentences_with_standalone"] += 1
        if seen_standalone:
            stats["合計"]["sentences_with_standalone"] += 1
        for ch in seen_internal:
            stats[ch]["sentences_with_internal"] += 1
        if seen_internal:
            stats["合計"]["sentences_with_internal"] += 1

    return stats, internal_examples


def print_report(
    report: dict,
    fallback_min_reading_len: int,
    worst_n: int,
    sample_n: int,
) -> None:
    cases: list[dict] = report["cases"]
    total = len(cases)

    print("=== 文節分割 事前診断レポート ===")
    print(
        f"Dataset: {report['datasetFileName']} ({total}問) | "
        f"Mode: {report['mode']} | "
        f"Model: {report['zenzaiModelFileName']} | "
        f"RightContext: {report['zenzaiRightSideContext']} | "
        f"InferenceLimit: {report['zenzaiInferenceLimit']} | "
        f"RichCandidates: {report['zenzaiRichCandidates']} | "
        f"CPUOnly: {report['zenzaiIsCPUOnly']}"
    )

    # 1. 不変条件チェック
    reading_matches = 0
    reading_mismatches: list[dict] = []
    surface_matches = 0
    surface_mismatches: list[dict] = []
    empty_clause_cases: list[str] = []
    empty_reading_clause_cases: list[str] = []
    surface_diff_original_cases: list[str] = []

    for case in cases:
        clauses = case["clauses"]
        joined_reading = "".join(c["reading"] for c in clauses)
        joined_surface = "".join(c["surface"] for c in clauses)
        top1 = case.get("fullCandidatesTop1")

        if not clauses:
            empty_clause_cases.append(case["id"])
        if any(not c["reading"] for c in clauses):
            empty_reading_clause_cases.append(case["id"])
        if any(c["surface"] != c["originalSurface"] for c in clauses):
            surface_diff_original_cases.append(case["id"])

        if joined_reading == case["reading"]:
            reading_matches += 1
        else:
            reading_mismatches.append(
                {
                    "id": case["id"],
                    "expected_reading": case["reading"],
                    "joined_reading": joined_reading,
                    "clauses_reading": pipe_join(clauses, "reading"),
                }
            )

        if top1 is not None and joined_surface == top1:
            surface_matches += 1
        else:
            surface_mismatches.append(
                {
                    "id": case["id"],
                    "full_top1": top1,
                    "joined_surface": joined_surface,
                    "clauses_surface": pipe_join(clauses, "surface"),
                }
            )

    print("\n## 1. 不変条件チェック（全件）")
    print(
        f"- clauses.map(\\.reading).joined() == reading: "
        f"{reading_matches}/{total} ({format_pct(reading_matches, total)})"
    )
    if reading_mismatches:
        print("  [読み不一致 詳細]")
        for item in reading_mismatches:
            print(
                f"  - {item['id']}: 元読み={item['expected_reading']} | "
                f"連結={item['joined_reading']} | 分割={item['clauses_reading']}"
            )

    print(
        f"- clauses.map(\\.surface).joined() == fullCandidates[0].text: "
        f"{surface_matches}/{total} ({format_pct(surface_matches, total)})"
    )
    if surface_mismatches:
        print("  [表記不一致 詳細]")
        for item in surface_mismatches:
            print(
                f"  - {item['id']}: fullCandidates[0]={item['full_top1']!r} | "
                f"連結={item['joined_surface']} | 分割={item['clauses_surface']}"
            )

    print(
        f"- 補助チェック: clauses空={len(empty_clause_cases)}件 / "
        f"空読み文節あり={len(empty_reading_clause_cases)}件 / "
        f"surface!=originalSurface={len(surface_diff_original_cases)}件"
    )

    # 2. 文節分割の統計
    clause_counts = [len(case["clauses"]) for case in cases]
    all_clause_reading_lens = [
        len(clause["reading"]) for case in cases for clause in case["clauses"]
    ]
    per_case_max_clause_lens = [
        max((len(clause["reading"]) for clause in case["clauses"]), default=0)
        for case in cases
    ]

    cc_dist = summarize_distribution(clause_counts)
    cl_dist = summarize_distribution(all_clause_reading_lens)
    max_cl_dist = summarize_distribution(per_case_max_clause_lens)

    total_clauses = len(all_clause_reading_lens)
    short_clause_count = sum(1 for n in all_clause_reading_lens if n <= 2)
    long_ge12_count = sum(1 for n in all_clause_reading_lens if n >= 12)
    long_ge15_count = sum(1 for n in all_clause_reading_lens if n >= 15)

    eligible_long_cases = [
        case for case in cases if len(case["reading"]) >= fallback_min_reading_len
    ]
    single_clause_suspects = [
        case for case in eligible_long_cases if len(case["clauses"]) == 1
    ]

    punct_stats, punct_internal_examples = analyze_punctuation(cases)

    print("\n## 2. 文節分割の統計（全件）")
    print(
        f"- clauses.count 分布（n={cc_dist['count']}文）: "
        f"min={cc_dist['min']} / mean={cc_dist['mean']:.2f} / "
        f"p50={cc_dist['p50']} / p95={cc_dist['p95']} / max={cc_dist['max']}"
    )
    print(
        f"- 1文節あたり読み長 clause.reading.count 分布（全展開 n={cl_dist['count']}文節）: "
        f"min={cl_dist['min']} / mean={cl_dist['mean']:.2f} / "
        f"p50={cl_dist['p50']} / p95={cl_dist['p95']} / max={cl_dist['max']}"
    )
    print(
        f"- 過細分化・長大文節監視指標（全展開 n={total_clauses}文節）: "
        f"len <= 2: {short_clause_count}件 ({format_pct(short_clause_count, total_clauses)}) / "
        f"len >= 12: {long_ge12_count}件 ({format_pct(long_ge12_count, total_clauses)}) / "
        f"len >= 15: {long_ge15_count}件 ({format_pct(long_ge15_count, total_clauses)})"
    )
    print(
        f"- （参考）文ごとの最大文節読み長 分布（n={max_cl_dist['count']}文）: "
        f"min={max_cl_dist['min']} / mean={max_cl_dist['mean']:.2f} / "
        f"p50={max_cl_dist['p50']} / p95={max_cl_dist['p95']} / max={max_cl_dist['max']}"
    )
    print(
        f"- 単一文節フォールバック疑い（読み {fallback_min_reading_len} 文字以上 かつ clauses.count == 1）: "
        f"{len(single_clause_suspects)}/{len(eligible_long_cases)} "
        f"({format_pct(len(single_clause_suspects), len(eligible_long_cases))} of 読み{fallback_min_reading_len}文字以上, "
        f"{format_pct(len(single_clause_suspects), total)} of 全{total}問)"
    )
    if single_clause_suspects:
        suspect_ids = ", ".join(c["id"] for c in single_clause_suspects)
        print(f"  該当ID一覧: {suspect_ids}")
    else:
        print("  該当ID一覧: なし（0件）")

    print("\n- 句読点（、 / 。）の分割傾向（clause.reading 基準）:")
    print(
        f"  {'記号':<4} {'総出現':>6} {'含有文数':>8} | "
        f"{'文節末尾に付く':>18} | {'独立文節になる':>18} | {'文節途中に含まれる':>18}"
    )
    print("  " + "-" * 86)
    for key in (*PUNCTUATION_CHARS, "合計"):
        s = punct_stats[key]
        occ = s["occurrences"]
        suf = f"{s['suffix']}回 ({format_pct(s['suffix'], occ)})"
        sta = f"{s['standalone']}回 ({format_pct(s['standalone'], occ)})"
        itn = f"{s['internal']}回 ({format_pct(s['internal'], occ)})"
        print(
            f"  {key:<4} {occ:>6} {s['sentences_with_char']:>8} | "
            f"{suf:>18} | {sta:>18} | {itn:>18}"
        )
    print(
        "  （文数ベース）"
        + " / ".join(
            f"{key}: 末尾={punct_stats[key]['sentences_with_suffix']}文, "
            f"独立={punct_stats[key]['sentences_with_standalone']}文, "
            f"途中={punct_stats[key]['sentences_with_internal']}文"
            for key in PUNCTUATION_CHARS
        )
    )
    if punct_internal_examples:
        print(
            f"  （文節途中 内訳: 先頭付着={punct_stats['合計']['internal_leading']}回, "
            f"中間={punct_stats['合計']['internal_middle']}回）"
        )
        print("  [句読点が文節途中に含まれた例]")
        for ex in punct_internal_examples[:20]:
            print(
                f"  - {ex['id']} ({ex['char']} / {ex['position']}): "
                f"clause={ex['clause_surface']}（{ex['clause_reading']}） | "
                f"全文={ex['surface_joined']}"
            )
        if len(punct_internal_examples) > 20:
            print(f"  ... 他 {len(punct_internal_examples) - 20} 件")

    # 3. 目視確認用サンプル出力（| 区切り）
    print("\n## 3. 目視確認用サンプル出力（| 区切り）")

    print(f"\n### 3-1. 単一文節フォールバック疑い全件（{len(single_clause_suspects)}件）")
    if not single_clause_suspects:
        print("  該当なし（0件）")
    else:
        for case in single_clause_suspects:
            clauses = case["clauses"]
            state = clauses[0]["candidatesState"] if clauses else "-"
            print(
                f"- {case['id']} (読み長={len(case['reading'])}, "
                f"fullCandidates={case['fullCandidatesCount']}, state={state})"
            )
            print(f"  表記: {pipe_join(clauses, 'surface')}")
            print(f"  読み: {pipe_join(clauses, 'reading')}")

    ranked_worst = sorted(
        cases,
        key=lambda c: (
            -max((len(cl["reading"]) for cl in c["clauses"]), default=0),
            -len(c["reading"]),
            c["id"],
        ),
    )[:worst_n]

    print(f"\n### 3-2. 最大文節長ワースト {len(ranked_worst)} 件")
    for rank, case in enumerate(ranked_worst, start=1):
        clauses = case["clauses"]
        max_len = max((len(cl["reading"]) for cl in clauses), default=0)
        longest_clauses = [
            f"{cl['surface']}({cl['reading']})"
            for cl in clauses
            if len(cl["reading"]) == max_len
        ]
        print(
            f"{rank:2d}. {case['id']} ({case['category']}) "
            f"[最大文節長={max_len}, 文節数={len(clauses)}, 総読み長={len(case['reading'])}, "
            f"最長文節={', '.join(longest_clauses)}]"
        )
        print(f"    表記: {pipe_join(clauses, 'surface')}")
        print(f"    読み: {pipe_join(clauses, 'reading')}")

    sample_indices = select_evenly_spaced_indices(total, sample_n)
    print(f"\n### 3-3. 等間隔サンプリング {len(sample_indices)} 件（index: {sample_indices[0]}..{sample_indices[-1]}）")
    for seq, idx in enumerate(sample_indices, start=1):
        case = cases[idx]
        clauses = case["clauses"]
        print(
            f"{seq:2d}. [{idx:3d}] {case['id']} ({case['category']}, 文節数={len(clauses)})"
        )
        print(f"    表記: {pipe_join(clauses, 'surface')}")
        print(f"    読み: {pipe_join(clauses, 'reading')}")


def main() -> None:
    parser = argparse.ArgumentParser(
        description="ClauseSegmenter の文節分割診断 JSON を集計・目視サンプル出力する"
    )
    parser.add_argument(
        "audit_json",
        nargs="?",
        default=str(DEFAULT_AUDIT_JSON),
        help=f"診断 JSON ファイルパス（既定: {DEFAULT_AUDIT_JSON}）",
    )
    parser.add_argument(
        "--fallback-min-reading-len",
        type=int,
        default=15,
        help="単一文節フォールバック疑いと判定する最小読み長（既定: 15）",
    )
    parser.add_argument(
        "--worst",
        type=int,
        default=15,
        help="最大文節長ワースト表示件数（既定: 15）",
    )
    parser.add_argument(
        "--samples",
        type=int,
        default=20,
        help="等間隔サンプリング表示件数（既定: 20）",
    )
    args = parser.parse_args()

    json_path = Path(args.audit_json)
    report = json.loads(json_path.read_text(encoding="utf-8"))
    print_report(
        report,
        fallback_min_reading_len=args.fallback_min_reading_len,
        worst_n=args.worst,
        sample_n=args.samples,
    )


if __name__ == "__main__":
    main()
