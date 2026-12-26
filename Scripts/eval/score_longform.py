#!/usr/bin/env python3
"""
連続長文ベンチマーク（longform_results.json）の集計・詳細レポート出力スクリプト。
汎用スキーマ（documents -> sentences）で計測された任意の連続長文結果 JSON を入力に取れる。
"""
from __future__ import annotations

import argparse
import json
import math
from collections import Counter, defaultdict
from pathlib import Path

DEFAULT_RESULTS_PATH = (
    Path(__file__).resolve().parent / "outputs" / "longform_v1" / "longform_results.json"
)
DEFAULT_DATASET_PATH = Path(__file__).resolve().parent / "eval_dataset_longform_v1.json"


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


def normalize_text(text: str, ignore_trailing_period: bool = True) -> str:
    if ignore_trailing_period:
        return text.rstrip("。")
    return text


def percentile(values: list[float], p: float) -> float:
    if not values:
        return 0.0
    s = sorted(values)
    idx = int(math.ceil(p * len(s))) - 1
    idx = min(max(0, idx), len(s) - 1)
    return s[idx]


def summarize_condition(sentences: list[dict], ignore_trailing_period: bool = True):
    by_genre = defaultdict(
        lambda: {"total": 0, "exact": 0, "dist": 0, "chars": 0, "latencies": [], "triggered_sents": 0, "triggered_clauses": 0, "total_clauses": 0}
    )
    genres = []
    for s in sentences:
        g = s["genre"]
        if g not in genres:
            genres.append(g)
        exp = normalize_text(s["expected"], ignore_trailing_period)
        pred = normalize_text(s["prediction"], ignore_trailing_period)
        dist = levenshtein(exp, pred)
        is_exact = exp == pred
        trig_clauses = sum(1 for c in s["clauses"] if c["was_auto_reranked"])
        for key in (g, "ALL"):
            st = by_genre[key]
            st["total"] += 1
            st["exact"] += 1 if is_exact else 0
            st["dist"] += dist
            st["chars"] += max(len(exp), 1)
            st["latencies"].append(float(s["latency_ms"]))
            st["total_clauses"] += len(s["clauses"])
            if trig_clauses > 0:
                st["triggered_sents"] += 1
                st["triggered_clauses"] += trig_clauses
    genres.append("ALL")
    return genres, by_genre


def compare_pair(base_sents: list[dict], target_sents: list[dict], ignore_trailing_period: bool = True):
    by_genre = defaultdict(
        lambda: {"total": 0, "win": 0, "loss": 0, "tie_correct": 0, "tie_wrong_same": 0, "tie_wrong_diff": 0}
    )
    wins = []
    losses = []
    bw_diffs = []

    for b, t in zip(base_sents, target_sents):
        assert b["id"] == t["id"]
        g = b["genre"]
        exp = normalize_text(b["expected"], ignore_trailing_period)
        bp = normalize_text(b["prediction"], ignore_trailing_period)
        tp = normalize_text(t["prediction"], ignore_trailing_period)
        b_ok = bp == exp
        t_ok = tp == exp
        b_dist = levenshtein(exp, bp)
        t_dist = levenshtein(exp, tp)

        rec = {
            "id": b["id"],
            "genre": g,
            "sentence_index": b["sentence_index"],
            "preceding_length": t["preceding_length"],
            "reading": b["reading"],
            "expected": b["expected"],
            "base": b["prediction"],
            "target": t["prediction"],
            "base_dist": b_dist,
            "target_dist": t_dist,
            "target_triggered_clauses": [
                (c["reading"], c["original_surface"], c["surface"])
                for c in t["clauses"]
                if c["was_auto_reranked"]
            ],
        }

        for key in (g, "ALL"):
            st = by_genre[key]
            st["total"] += 1
            if (not b_ok) and t_ok:
                st["win"] += 1
            elif b_ok and (not t_ok):
                st["loss"] += 1
            elif b_ok and t_ok:
                st["tie_correct"] += 1
            else:
                if bp == tp:
                    st["tie_wrong_same"] += 1
                else:
                    st["tie_wrong_diff"] += 1

        if (not b_ok) and t_ok:
            wins.append(rec)
        elif b_ok and (not t_ok):
            losses.append(rec)
        elif (not b_ok) and (not t_ok) and bp != tp:
            bw_diffs.append(rec)

    return by_genre, wins, losses, bw_diffs


def evaluate_target_terms(dataset: dict, cond_map: dict[str, list[dict]]):
    """
    ドキュメント内で target_terms の初出（本文内初出）vs 2回目以降（本文内既出）の正答率を集計する。
    さらに本文内初出については、タイトルに含まれているかも併せて確認する。
    """
    pred_lookup = {
        cid: {s["id"]: s["prediction"] for s in sents}
        for cid, sents in cond_map.items()
    }

    # stats[genre_or_ALL][bucket][cid] = [correct, total]
    stats = defaultdict(lambda: defaultdict(lambda: defaultdict(lambda: [0, 0])))
    details = []

    for doc in dataset["documents"]:
        genre = doc["genre"]
        title = doc["title"]
        prior_expected_concat = ""
        for idx, sent in enumerate(doc["sentences"]):
            sid = sent["id"]
            for term in sent.get("target_terms") or []:
                seen_in_prior_body = term in prior_expected_concat
                in_title = term in title
                bucket = "subsequent" if seen_in_prior_body else "first"
                sub_bucket = (
                    "subsequent"
                    if seen_in_prior_body
                    else ("first_in_title" if in_title else "first_not_in_title")
                )
                hit_map = {}
                for cid, pmap in pred_lookup.items():
                    pred = pmap[sid]
                    ok = term in pred
                    hit_map[cid] = ok
                    bkeys = (bucket,) if bucket == sub_bucket else (bucket, sub_bucket)
                    for gkey in (genre, "ALL"):
                        for bkey in bkeys:
                            stats[gkey][bkey][cid][1] += 1
                            if ok:
                                stats[gkey][bkey][cid][0] += 1
                details.append(
                    {
                        "id": sid,
                        "genre": genre,
                        "sentence_index": idx,
                        "term": term,
                        "bucket": bucket,
                        "in_title": in_title,
                        "hits": hit_map,
                    }
                )
            prior_expected_concat += sent["expected"]

    return stats, details


def main():
    parser = argparse.ArgumentParser(description="連続長文ベンチマーク集計・レポートスクリプト")
    parser.add_argument("--results", default=str(DEFAULT_RESULTS_PATH), help="longform_results.json のパス")
    parser.add_argument("--dataset", default=str(DEFAULT_DATASET_PATH), help="データセット JSON のパス")
    parser.add_argument("--strict-period", action="store_true", help="末尾句点も厳密に採点する")
    args = parser.parse_args()

    ignore_trailing_period = not args.strict_period
    results = json.loads(Path(args.results).read_text(encoding="utf-8"))
    dataset = json.loads(Path(args.dataset).read_text(encoding="utf-8"))

    cond_map = {c["condition_id"]: c["sentences"] for c in results["conditions"]}
    cond_meta = {c["condition_id"]: c for c in results["conditions"]}

    print("=== Longform Benchmark Summary ===")
    print(
        f"Dataset: {results['dataset_file_name']} ({results['document_count']} docs, {results['total_sentence_count']} sentences)"
    )
    print(
        f"Model: {results['zenzai_model_file_name']} | "
        f"rightContext={results['zenzai_right_side_context']} | "
        f"inferenceLimit={results['zenzai_inference_limit']} | "
        f"richCandidates={results['zenzai_rich_candidates']} | "
        f"historyMax={results['history_window_max_characters']} | "
        f"zenzaiLeftMax={results['zenzai_max_left_context_length']}"
    )

    # 1. 全体・ジャンル別比較表
    cond_order = ["cond_a_no_context", "cond_b_context_off", "cond_c_context_on"]
    labels = {
        "cond_a_no_context": "A (文脈なし/OFF)",
        "cond_b_context_off": "B (連続文脈/OFF)",
        "cond_c_context_on": "C (連続文脈/ON)",
    }

    summaries = {}
    genres = []
    for cid in cond_order:
        genres, summaries[cid] = summarize_condition(cond_map[cid], ignore_trailing_period)

    print("\n--- 1. 全体・ジャンル別スコア & レイテンシ ---")
    print(
        f"{'Genre':<8} {'Condition':<18} {'Exact':<16} {'CER':>8} {'Mean(ms)':>10} {'p50(ms)':>10} {'p95(ms)':>10} {'Trig(s/c)':>12}"
    )
    print("-" * 100)
    for g in genres:
        for cid in cond_order:
            st = summaries[cid][g]
            acc = (st["exact"] / st["total"] * 100.0) if st["total"] else 0.0
            cer = (st["dist"] / st["chars"] * 100.0) if st["chars"] else 0.0
            mean_ms = sum(st["latencies"]) / len(st["latencies"]) if st["latencies"] else 0.0
            p50_ms = percentile(st["latencies"], 0.50)
            p95_ms = percentile(st["latencies"], 0.95)
            exact_s = f"{st['exact']}/{st['total']} ({acc:.1f}%)"
            trig_s = f"{st['triggered_sents']}s/{st['triggered_clauses']}c"
            print(
                f"{g:<8} {labels[cid]:<18} {exact_s:<16} {cer:>7.2f}% {mean_ms:>10.2f} {p50_ms:>10.2f} {p95_ms:>10.2f} {trig_s:>12}"
            )
        print("-" * 100)

    # 2. A -> B と B -> C の Win / Loss / Tie
    for title, base_id, target_id in [
        ("A -> B（連続文脈の純粋な効果）", "cond_a_no_context", "cond_b_context_off"),
        ("B -> C（連続文脈下での自動リランカー効果）", "cond_b_context_off", "cond_c_context_on"),
    ]:
        cmp_g, wins, losses, bw_diffs = compare_pair(
            cond_map[base_id], cond_map[target_id], ignore_trailing_period
        )
        print(f"\n--- 2. {title} ---")
        for g in genres:
            s = cmp_g[g]
            tie_total = s["tie_correct"] + s["tie_wrong_same"] + s["tie_wrong_diff"]
            net = s["win"] - s["loss"]
            print(
                f"  {g:<6}: Win={s['win']:>2}, Loss={s['loss']:>2}, Net={net:>+3} | "
                f"Tie={tie_total:>2} (BothOK={s['tie_correct']}, BW_same={s['tie_wrong_same']}, BW_diff={s['tie_wrong_diff']})"
            )

        if target_id == "cond_c_context_on":
            m = cond_meta[target_id]
            print(
                f"  [Cond C 発火/不変条件] 発火文={m['triggered_sentence_count']}/{m['total_sentences']}, "
                f"発火文節={m['triggered_clause_count']}/{m['total_clauses']}, "
                f"読み連結不変={m['reading_invariant_pass_count']}/{m['total_sentences']}, "
                f"第2候補元1位保持={m['second_candidate_original_pass_count']}/{m['triggered_clause_count']}"
            )

        print(f"\n  [Win 一覧: {len(wins)}件]")
        for w in wins:
            print(f"    - {w['id']} ({w['genre']}, prec={w['preceding_length']}ch)")
            print(f"        expected: {w['expected']}")
            print(f"        base:     {w['base']}")
            print(f"        target:   {w['target']}")
            if w["target_triggered_clauses"]:
                print(f"        reranked: {w['target_triggered_clauses']}")

        print(f"\n  [Loss 一覧: {len(losses)}件]")
        for l in losses:
            print(f"    - {l['id']} ({l['genre']}, prec={l['preceding_length']}ch)")
            print(f"        expected: {l['expected']}")
            print(f"        base:     {l['base']}")
            print(f"        target:   {l['target']}")
            if l["target_triggered_clauses"]:
                print(f"        reranked: {l['target_triggered_clauses']}")

        print(f"\n  [Both Wrong 出力差異あり: {len(bw_diffs)}件]")
        for d in bw_diffs:
            delta = d["target_dist"] - d["base_dist"]
            tag = "改善" if delta < 0 else ("悪化" if delta > 0 else "同等")
            print(f"    - {d['id']} ({d['genre']}, CER距離 {d['base_dist']}->{d['target_dist']} [{tag}])")
            print(f"        expected: {d['expected']}")
            print(f"        base:     {d['base']}")
            print(f"        target:   {d['target']}")
            if d["target_triggered_clauses"]:
                print(f"        reranked: {d['target_triggered_clauses']}")

    # 3. target_terms 初出 vs 2回目以降の正答率
    term_stats, term_details = evaluate_target_terms(dataset, cond_map)
    print("\n--- 3. target_terms 初出 vs 2回目以降の正答率 ---")
    for g in genres:
        print(f"  [{g}]")
        for bkey, blabel in [
            ("first", "本文内初出（計）"),
            ("first_in_title", "  うちタイトル含有"),
            ("first_not_in_title", "  うちタイトル非含有"),
            ("subsequent", "2回目以降（本文既出）"),
        ]:
            parts = []
            for cid in cond_order:
                ok, tot = term_stats[g][bkey][cid]
                rate = (ok / tot * 100.0) if tot else 0.0
                parts.append(f"{cid[5].upper()}={ok}/{tot} ({rate:.1f}%)")
            print(f"    {blabel:<20}: " + " | ".join(parts))

    print("\n  [target_terms 誤答・条件差の詳細]")
    for d in term_details:
        h = d["hits"]
        if not (h["cond_a_no_context"] and h["cond_b_context_off"] and h["cond_c_context_on"]):
            print(
                f"    - {d['id']} ({d['genre']}, {d['bucket']}, in_title={d['in_title']}): "
                f"term={d['term']} | A={'OK' if h['cond_a_no_context'] else 'NG'} "
                f"B={'OK' if h['cond_b_context_off'] else 'NG'} "
                f"C={'OK' if h['cond_c_context_on'] else 'NG'}"
            )

    # 4. 条件 C で発火した全ケース詳細
    print("\n--- 4. 条件 C 自動リランカー発火文節 全一覧 ---")
    any_trig = False
    for sb, sc in zip(cond_map["cond_b_context_off"], cond_map["cond_c_context_on"]):
        trigs = [c for c in sc["clauses"] if c["was_auto_reranked"]]
        if trigs:
            any_trig = True
            print(f"  - {sc['id']} ({sc['genre']}): exp={sc['expected']}")
            print(f"      B: {sb['prediction']}")
            print(f"      C: {sc['prediction']}")
            for c in trigs:
                print(
                    f"      clause: reading={c['reading']} | orig={c['original_surface']} -> new={c['surface']} "
                    f"| 2ndOrigOK={c['second_candidate_matches_original']}"
                )
    if not any_trig:
        print("  (発火なし)")

    # 5. 条件 B 誤答文節の Oracle 診断
    oracle = results["oracle_cond_b"]
    print("\n--- 5. 条件 B 誤答文節の軽量辞書 Oracle 診断 ---")
    print(
        f"  Cond B 正解={oracle['cond_b_correct_count']}/{oracle['total_sentences']}, "
        f"誤答={oracle['cond_b_wrong_count']} "
        f"(単一文節修正可={oracle['single_clause_fixable_count']}, "
        f"複数独立={oracle['multi_independent_clause_fixable_count']}, "
        f"連続/境界ズレ={oracle['multi_adjacent_or_boundary_mismatch_count']})"
    )
    ev = oracle["evaluated_wrong_clause_count"]
    t5 = oracle["in_top5_count"]
    t20 = oracle["in_top20_count"]
    r5 = (t5 / ev * 100.0) if ev else 0.0
    r20 = (t20 / ev * 100.0) if ev else 0.0
    print(f"  個別評価誤答文節={ev}件: 軽量辞書 Top-5 ヒット={t5}/{ev} ({r5:.1f}%), Top-20 ヒット={t20}/{ev} ({r20:.1f}%)")
    drop_counts = Counter(w["primary_drop_reason"] for w in oracle["wrong_clauses"])
    print(f"  主脱落理由内訳: {dict(drop_counts)}")
    for w in oracle["wrong_clauses"]:
        print(
            f"    - {w['sentence_id']} [{w['genre']}] clause#{w['clause_index']}/{w['total_clauses']}: "
            f"reading={w['clause_reading']} | B={w['original_surface']} | exp={w['expected_surface']} | "
            f"rank={w.get('dictionary_rank')} (top5={w['dictionary_top5']}) | "
            f"origBoost={w['original_boost']:.2f}, expBoost={w['expected_boost']:.2f}, cov={w['expected_coverage']:.2f} | "
            f"drop={w['primary_drop_reason']} | guards={w['all_failed_guards']}"
        )

    # 6. 文節長分布サマリー（条件 B 基準・audit_clauses.py 相当の簡易集計）
    print("\n--- 6. 文節長分布サマリー（条件 B 基準） ---")
    b_clause_lens = [len(c["reading"]) for s in cond_map["cond_b_context_off"] for c in s["clauses"]]
    if b_clause_lens:
        total_c = len(b_clause_lens)
        mean_c = sum(b_clause_lens) / total_c
        p50_c = int(percentile([float(x) for x in b_clause_lens], 0.50))
        p95_c = int(percentile([float(x) for x in b_clause_lens], 0.95))
        max_c = max(b_clause_lens)
        ge12 = sum(1 for x in b_clause_lens if x >= 12)
        ge15 = sum(1 for x in b_clause_lens if x >= 15)
        le2 = sum(1 for x in b_clause_lens if x <= 2)
        print(
            f"  総文節数={total_c} | 読み長 mean={mean_c:.2f}, p50={p50_c}, p95={p95_c}, max={max_c} | "
            f"len>=12: {ge12} ({ge12/total_c*100:.2f}%), len>=15: {ge15} ({ge15/total_c*100:.2f}%), "
            f"len<=2: {le2} ({le2/total_c*100:.2f}%)"
        )


if __name__ == "__main__":
    main()
