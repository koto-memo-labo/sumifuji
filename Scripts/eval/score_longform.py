#!/usr/bin/env python3
"""
連続長文ベンチマーク（longform_results.json）の集計・詳細レポート出力スクリプト。
汎用スキーマ（documents -> sentences）で計測された任意の連続長文結果 JSON を入力に取れる。
"""
from __future__ import annotations

import argparse
import json
import math
import re
import unicodedata
from collections import Counter, defaultdict
from pathlib import Path

DEFAULT_RESULTS_PATH = (
    Path(__file__).resolve().parent / "outputs" / "longform_v1" / "longform_results.json"
)
DEFAULT_DATASET_PATH = Path(__file__).resolve().parent / "eval_dataset_longform_v1.json"

KATAKANA_SPAN_RE = re.compile(r"[\u30A1-\u30F6\u30FC\u30FB]+")
KATAKANA_BODY_RE = re.compile(r"[\u30A1-\u30F6]")
KATAKANA_STOP_WORDS = {
    "ワタシ", "アタシ", "ワタクシ", "アナタ", "アンタ", "オマエ", "オマエタチ",
    "コイツ", "ソイツ", "アイツ", "ドイツ", "ミンナ", "ミナサン",
    "アソコ", "ドチラ", "コチラ", "ソチラ", "アチラ",
    "ナニカ", "ダレカ", "ドコカ", "イツカ", "ナンデ", "ナンデモ", "ナニモ",
    "ホント", "ホントウ", "ヤバイ", "スゴイ", "チョット", "マサカ",
    "ヤハリ", "ヤッパ", "ヤッパリ", "タシカ", "タブン", "キット",
    "ゼッタイ", "モチロン", "ダカラ", "ソレデ", "ソレニ", "ソレデモ",
    "シカシ", "ケレド", "ケレドモ", "ダケド", "ナラバ", "ツマリ",
    "サラニ", "バカリ", "クライ", "グライ", "トコロ", "コトバ",
    "ヤメテ", "ヤメロ", "マッテ", "チガウ", "ワカル", "ワカラナイ",
    "シラナイ", "シカタ", "ショウガナイ", "アリガトウ", "アリガト",
    "ゴメン", "ゴメンナサイ", "スミマセン", "スイマセン",
    "オハヨウ", "コンニチハ", "コンバンハ", "サヨウナラ", "オヤスミ",
    "イラッシャイ", "オネガイ", "ドウゾ", "ドウモ", "ドウシテ",
    "イツモ", "キョウ", "アシタ", "キノウ", "チクショウ", "バカタレ",
    "ウザイ", "キモイ", "カワイイ", "カッコイイ", "オモシロイ", "ツマラナイ",
    "ウレシイ", "カナシイ", "コワイ", "イタイ", "アツイ", "サムイ",
    "ハヤイ", "オソイ", "オオキイ", "チイサイ", "ナガイ", "ミジカイ",
    "タカイ", "ヒクイ", "ワルイ", "イイネ", "オッケ", "オッケー",
    "ページ", "メニュー", "ホーム", "ウィンドウ", "ログイン", "サインイン",
    "クリック", "コピー", "ペースト", "キャンセル", "エラー", "テスト",
    "サンプル", "ガイド", "ヘルプ", "ノート", "ニュース", "ブログ",
    "サイト", "アプリ", "スマホ", "パソコン", "メール", "チャット",
    "ファイル", "フォルダ", "データ", "リスト", "リンク", "ボタン",
    "コード", "ゲーム", "アニメ", "テレビ", "ラジオ", "ビデオ",
    "カメラ", "ホテル", "カード", "サイズ", "タイプ", "レベル",
    "テーマ", "カラー", "モデル", "クラス", "ルール", "ツール",
    "チーム", "メンバー", "ユーザー", "ユーザ", "システム", "サービス",
    "プラン", "コース", "ポイント", "ランク", "スコア", "タイム",
    "スタート", "ストップ", "クリア", "リセット", "チェック", "セット",
    "カット", "アップ", "ダウン", "アウト", "トップ", "ボトム",
    "サイド", "センター", "フロント", "バック", "メイン", "タイトル",
    "コメント", "テキスト", "メッセージ", "アドレス", "アカウント",
    "パスワード", "プロフィール", "チャンネル", "グループ", "イベント",
    "プロジェクト", "レポート", "ドキュメント", "スケジュール", "カレンダー",
    "バージョン", "アップデート", "ダウンロード", "インストール", "ブラウザ",
    "サーバー", "サーバ", "ネットワーク", "インターネット", "オンライン",
    "オフライン", "デジタル", "メディア", "コンテンツ", "デザイン",
    "イメージ", "スタイル", "パターン", "バランス",
    "チャンス", "トラブル", "リスク", "コスト", "メリット", "デメリット",
    "ベース", "ケース", "スペース", "ステップ", "ステージ",
}


def _has_triple_repeat(text: str) -> bool:
    prev = None
    run = 0
    for ch in text:
        if ch == prev:
            run += 1
            if run >= 3:
                return True
        else:
            prev = ch
            run = 1
    return False


def extract_katakana_terms(text: str, min_len: int = 3, max_len: int = 20) -> set[str]:
    if not text:
        return set()
    normalized = unicodedata.normalize("NFC", text)
    terms: set[str] = set()
    for match in KATAKANA_SPAN_RE.finditer(normalized):
        raw_span = match.group(0)
        for group_str in re.split(r"・{2,}", raw_span.strip("・")):
            if not group_str:
                continue
            parts = [p.lstrip("ー") for p in group_str.split("・")]
            parts = [p for p in parts if p]
            for part in parts:
                if not (min_len <= len(part) <= max_len):
                    continue
                if part.startswith(("ー", "ッ")) or (len(part) == 3 and part.endswith("ッ")):
                    continue
                if "ーー" in part or _has_triple_repeat(part):
                    continue
                if len(KATAKANA_BODY_RE.findall(part)) < 2:
                    continue
                if part in KATAKANA_STOP_WORDS:
                    continue
                terms.add(part)
            if len(parts) >= 2:
                full = "・".join(parts)
                if (
                    min_len <= len(full) <= max_len
                    and "ーー" not in full
                    and not _has_triple_repeat(full)
                    and len(KATAKANA_BODY_RE.findall(full)) >= 2
                    and full not in KATAKANA_STOP_WORDS
                    and all(
                        not p.startswith(("ー", "ッ"))
                        and "ーー" not in p
                        and not _has_triple_repeat(p)
                        and len(KATAKANA_BODY_RE.findall(p)) >= 1
                        for p in parts
                    )
                ):
                    terms.add(full)
    return terms


def prune_contained_terms(terms: set[str]) -> list[str]:
    ordered = sorted(terms, key=lambda t: (-len(t), t))
    kept: list[str] = []
    for term in ordered:
        if any(term in longer for longer in kept):
            continue
        kept.append(term)
    return kept


def evaluate_katakana_reappearance(
    dataset: dict,
    pred_lookup: dict[str, str],
    near_window_chars: int = 300,
    wide_window_chars: int = 2000,
    ignore_trailing_period: bool = True,
):
    """
    ドキュメント内で再登場する 3 文字以上カタカナ語（ストップワード除外）の正答率を
    固定距離帯域（「300文字以内」「301〜2,000文字」「2,000文字超」「タイトルのみ」
    「2,000文字以内+タイトル」「全既出合算」）に分けて集計する。
    """
    bucket_keys = (
        "within_300",
        "band_301_2000",
        "beyond_2000_only",
        "title_only",
        "within_2000_or_title",
        "all_reappearing",
    )
    stats = {k: {"hit": 0, "total": 0, "sents": 0} for k in bucket_keys}

    for doc in dataset["documents"]:
        title_terms = extract_katakana_terms(doc.get("title") or "")
        prior_all = ""
        for sent in doc["sentences"]:
            sid = sent["id"]
            exp = normalize_text(sent["expected"], ignore_trailing_period)
            pred = normalize_text(pred_lookup[sid], ignore_trailing_period)
            exp_terms = extract_katakana_terms(exp)

            if exp_terms:
                near_terms = extract_katakana_terms(prior_all[-near_window_chars:]) if prior_all else set()
                wide_terms = extract_katakana_terms(prior_all[-wide_window_chars:]) if prior_all else set()
                all_prior_terms = extract_katakana_terms(prior_all) if prior_all else set()

                by_bucket = {
                    "within_300": prune_contained_terms(exp_terms & near_terms),
                    "band_301_2000": prune_contained_terms((exp_terms & wide_terms) - near_terms),
                    "beyond_2000_only": prune_contained_terms((exp_terms & all_prior_terms) - wide_terms),
                    "title_only": prune_contained_terms((exp_terms & title_terms) - all_prior_terms),
                    "within_2000_or_title": prune_contained_terms(exp_terms & (wide_terms | title_terms)),
                    "all_reappearing": prune_contained_terms(exp_terms & (all_prior_terms | title_terms)),
                }
                for key, term_list in by_bucket.items():
                    if term_list:
                        stats[key]["sents"] += 1
                        for term in term_list:
                            stats[key]["total"] += 1
                            if term in pred:
                                stats[key]["hit"] += 1

            prior_all += sent["expected"]

    return stats


KATAKANA_BAND_LABELS = (
    ("within_300", "300文字以内既出"),
    ("band_301_2000", "301〜2,000文字既出"),
    ("beyond_2000_only", "2,000文字超のみ既出"),
    ("title_only", "タイトルのみ既出"),
    ("within_2000_or_title", "2,000文字以内+タイトル"),
    ("all_reappearing", "全既出合算"),
)


def _script_profile(text: str) -> tuple[int, int]:
    """内容語文字（漢字・カタカナ・英字）数とひらがな文字数を返す。"""
    content = 0
    hiragana = 0
    for ch in text:
        cp = ord(ch)
        if (
            (0x4E00 <= cp <= 0x9FFF)
            or (0x3400 <= cp <= 0x4DBF)
            or (0xF900 <= cp <= 0xFAFF)
            or cp == 0x3005
            or (0x30A1 <= cp <= 0x30FA)
            or cp in (0x30FC, 0xFF70)
            or (0x0041 <= cp <= 0x005A)
            or (0x0061 <= cp <= 0x007A)
            or (0xFF21 <= cp <= 0xFF3A)
            or (0xFF41 <= cp <= 0xFF5A)
        ):
            content += 1
        elif 0x3041 <= cp <= 0x3096:
            hiragana += 1
    return content, hiragana


def _trailing_hiragana(text: str) -> str:
    idx = len(text)
    while idx > 0 and 0x3041 <= ord(text[idx - 1]) <= 0x3096:
        idx -= 1
    return text[idx:]


def classify_rerank_clause_anonymously(orig_raw: str, surf_raw: str) -> str:
    """プライバシー保護のため語彙を出さずに文節リランク変化の構造を匿名分類する。"""
    orig = orig_raw.rstrip("、。！？")
    surf = surf_raw.rstrip("、。！？")
    oc, oh = _script_profile(orig)
    sc, sh = _script_profile(surf)
    if sc < oc and sh > oh:
        return "mixed_script_hiragana_degradation"
    ot = _trailing_hiragana(orig)
    st = _trailing_hiragana(surf)
    if ot != st:
        if not st:
            return "trailing_hiragana_dropped"
        return "trailing_hiragana_mismatch"
    if sc <= 1:
        return "single_content_char_change"
    if ot.startswith(("して", "した", "する", "され", "しない", "します")):
        return "sahen_or_verb_stem_swap"
    if ot:
        return f"same_tail_content_swap(c={sc},t={len(ot)})"
    return f"full_content_swap(c={sc})"


def classify_diff_reason(expected: str, base: str, target: str) -> str:
    """プライバシー保護のため本文を出さずに差分傾向を匿名カテゴリ分類する。"""
    exp_kata = extract_katakana_terms(expected)
    base_kata = extract_katakana_terms(base)
    target_kata = extract_katakana_terms(target)
    added_kata = target_kata - base_kata
    if added_kata - exp_kata:
        return "over_katakanization_or_spurious_katakana"
    if (exp_kata & target_kata) - base_kata:
        return "katakana_term_recovered"
    if len(target) != len(base):
        return "clause_boundary_or_length_shift"
    return "other_surface_change"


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


def run_pair_results_comparison(
    dataset: dict,
    base_results: dict,
    target_results: dict,
    condition_id: str,
    ignore_trailing_period: bool,
    anonymize: bool,
):
    base_map = {c["condition_id"]: c["sentences"] for c in base_results["conditions"]}
    target_map = {c["condition_id"]: c["sentences"] for c in target_results["conditions"]}
    base_sents = base_map[condition_id]
    target_sents = target_map[condition_id]

    genres, base_sum = summarize_condition(base_sents, ignore_trailing_period)
    _, target_sum = summarize_condition(target_sents, ignore_trailing_period)
    cmp_g, wins, losses, bw_diffs = compare_pair(base_sents, target_sents, ignore_trailing_period)

    print(f"=== Longform Results Comparison ({condition_id}) ===")
    print(f"Dataset: {base_results['dataset_file_name']} ({base_results['total_sentence_count']} sentences)")
    print(
        f"Base   historyMax={base_results.get('history_window_max_characters')} | "
        f"dynamicKatakana={base_results.get('dynamic_katakana_enabled')} "
        f"(title={base_results.get('dynamic_katakana_include_title')}, "
        f"minLen={base_results.get('dynamic_katakana_min_length')}, "
        f"val={base_results.get('dynamic_katakana_base_value')})"
    )
    print(
        f"Target historyMax={target_results.get('history_window_max_characters')} | "
        f"dynamicKatakana={target_results.get('dynamic_katakana_enabled')} "
        f"(title={target_results.get('dynamic_katakana_include_title')}, "
        f"minLen={target_results.get('dynamic_katakana_min_length')}, "
        f"val={target_results.get('dynamic_katakana_base_value')})"
    )

    print("\n--- 1. Exact / CER / Latency ---")
    for g in genres:
        bs = base_sum[g]
        ts = target_sum[g]
        b_acc = (bs["exact"] / bs["total"] * 100.0) if bs["total"] else 0.0
        t_acc = (ts["exact"] / ts["total"] * 100.0) if ts["total"] else 0.0
        b_cer = (bs["dist"] / bs["chars"] * 100.0) if bs["chars"] else 0.0
        t_cer = (ts["dist"] / ts["chars"] * 100.0) if ts["chars"] else 0.0
        b_p50 = percentile(bs["latencies"], 0.50)
        b_p95 = percentile(bs["latencies"], 0.95)
        t_p50 = percentile(ts["latencies"], 0.50)
        t_p95 = percentile(ts["latencies"], 0.95)
        c = cmp_g[g]
        print(
            f"  {g:<8}: Exact {bs['exact']}/{bs['total']} ({b_acc:.1f}%) -> {ts['exact']}/{ts['total']} ({t_acc:.1f}%) "
            f"[Win={c['win']}, Loss={c['loss']}, Net={c['win'] - c['loss']:+d}] | "
            f"CER {b_cer:.2f}% -> {t_cer:.2f}% | "
            f"p50 {b_p50:.2f}->{t_p50:.2f}ms, p95 {b_p95:.2f}->{t_p95:.2f}ms"
        )

    base_lookup = {s["id"]: s["prediction"] for s in base_sents}
    target_lookup = {s["id"]: s["prediction"] for s in target_sents}
    base_kata = evaluate_katakana_reappearance(
        dataset, base_lookup, ignore_trailing_period=ignore_trailing_period
    )
    target_kata = evaluate_katakana_reappearance(
        dataset, target_lookup, ignore_trailing_period=ignore_trailing_period
    )

    print(
        f"\n--- 2. カタカナ再登場語正答率（固定帯域別 | "
        f"Base historyMax={base_results.get('history_window_max_characters')} -> "
        f"Target historyMax={target_results.get('history_window_max_characters')}） ---"
    )
    for key, label in KATAKANA_BAND_LABELS:
        b = base_kata[key]
        t = target_kata[key]
        b_rate = (b["hit"] / b["total"] * 100.0) if b["total"] else 0.0
        t_rate = (t["hit"] / t["total"] * 100.0) if t["total"] else 0.0
        print(
            f"  {label:<22}: Base {b['hit']}/{b['total']} ({b_rate:.1f}%) -> "
            f"Target {t['hit']}/{t['total']} ({t_rate:.1f}%) [diff={t['hit'] - b['hit']:+d}, 対象文={t['sents']}]"
        )

    print(f"\n--- 3. 差分内訳 (Win={len(wins)}, Loss={len(losses)}, BW_diff={len(bw_diffs)}) ---")
    if anonymize:
        win_reasons = Counter(classify_diff_reason(w["expected"], w["base"], w["target"]) for w in wins)
        loss_reasons = Counter(classify_diff_reason(l["expected"], l["base"], l["target"]) for l in losses)
        bw_improved = sum(1 for d in bw_diffs if d["target_dist"] < d["base_dist"])
        bw_degraded = sum(1 for d in bw_diffs if d["target_dist"] > d["base_dist"])
        bw_equal = sum(1 for d in bw_diffs if d["target_dist"] == d["base_dist"])
        bw_reasons = Counter(classify_diff_reason(d["expected"], d["base"], d["target"]) for d in bw_diffs)
        print(f"  Win 匿名分類: {dict(win_reasons)}")
        print(f"  Loss 匿名分類: {dict(loss_reasons)}")
        print(f"  BW_diff 距離変化: 改善={bw_improved}, 悪化={bw_degraded}, 同等={bw_equal} | 分類={dict(bw_reasons)}")
    else:
        for label, items in (("Win", wins), ("Loss", losses)):
            print(f"  [{label}: {len(items)}件]")
            for it in items:
                print(
                    f"    - {it['id']} ({it['genre']}, dist {it['base_dist']}->{it['target_dist']}, "
                    f"reason={classify_diff_reason(it['expected'], it['base'], it['target'])})"
                )
                print(f"        expected: {it['expected']}")
                print(f"        base:     {it['base']}")
                print(f"        target:   {it['target']}")
        print(f"  [BW_diff: {len(bw_diffs)}件]")
        for it in bw_diffs:
            print(
                f"    - {it['id']} ({it['genre']}, dist {it['base_dist']}->{it['target_dist']}, "
                f"reason={classify_diff_reason(it['expected'], it['base'], it['target'])})"
            )
            print(f"        expected: {it['expected']}")
            print(f"        base:     {it['base']}")
            print(f"        target:   {it['target']}")


def main():
    parser = argparse.ArgumentParser(description="連続長文ベンチマーク集計・レポートスクリプト")
    parser.add_argument("--results", default=str(DEFAULT_RESULTS_PATH), help="longform_results.json のパス")
    parser.add_argument("--dataset", default=str(DEFAULT_DATASET_PATH), help="データセット JSON のパス")
    parser.add_argument("--strict-period", action="store_true", help="末尾句点も厳密に採点する")
    parser.add_argument("--compare-base-results", default=None, help="比較元 longform_results.json のパス")
    parser.add_argument("--compare-target-results", default=None, help="比較先 longform_results.json のパス")
    parser.add_argument("--compare-condition", default="cond_b_context_off", help="2結果比較時の対象条件 ID")
    parser.add_argument("--anonymize", action="store_true", help="本文・語彙を出さず数値と匿名分類のみ出力する")
    args = parser.parse_args()

    ignore_trailing_period = not args.strict_period
    dataset = json.loads(Path(args.dataset).read_text(encoding="utf-8"))

    if args.compare_base_results and args.compare_target_results:
        base_results = json.loads(Path(args.compare_base_results).read_text(encoding="utf-8"))
        target_results = json.loads(Path(args.compare_target_results).read_text(encoding="utf-8"))
        run_pair_results_comparison(
            dataset=dataset,
            base_results=base_results,
            target_results=target_results,
            condition_id=args.compare_condition,
            ignore_trailing_period=ignore_trailing_period,
            anonymize=args.anonymize,
        )
        return

    results = json.loads(Path(args.results).read_text(encoding="utf-8"))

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
        f"zenzaiLeftMax={results['zenzai_max_left_context_length']} | "
        f"clauseRerankScan={results.get('clause_rerank_scan_max')} | "
        f"clauseRerankFloor={results.get('clause_rerank_proximity_floor')} | "
        f"twoCharMinBoost={results.get('clause_rerank_two_char_partial_min_boost')}"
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
            b_lat = [float(s["latency_ms"]) for s in cond_map["cond_b_context_off"]]
            c_lat = [float(s["latency_ms"]) for s in cond_map["cond_c_context_on"]]
            b_mean = sum(b_lat) / len(b_lat) if b_lat else 0.0
            c_mean = sum(c_lat) / len(c_lat) if c_lat else 0.0
            b_p50 = percentile(b_lat, 0.50)
            c_p50 = percentile(c_lat, 0.50)
            b_p95 = percentile(b_lat, 0.95)
            c_p95 = percentile(c_lat, 0.95)
            print(
                f"  [Cond C 発火/不変条件] 発火文={m['triggered_sentence_count']}/{m['total_sentences']}, "
                f"発火文節={m['triggered_clause_count']}/{m['total_clauses']}, "
                f"読み連結不変={m['reading_invariant_pass_count']}/{m['total_sentences']}, "
                f"第2候補元1位保持={m['second_candidate_original_pass_count']}/{m['triggered_clause_count']}"
            )
            print(
                f"  [Cond B->C レイテンシ差分] "
                f"Mean={c_mean - b_mean:+.2f}ms ({b_mean:.2f}->{c_mean:.2f}), "
                f"p50={c_p50 - b_p50:+.2f}ms ({b_p50:.2f}->{c_p50:.2f}), "
                f"p95={c_p95 - b_p95:+.2f}ms ({b_p95:.2f}->{c_p95:.2f})"
            )

        if args.anonymize:
            bw_imp = sum(1 for d in bw_diffs if d["target_dist"] < d["base_dist"])
            bw_deg = sum(1 for d in bw_diffs if d["target_dist"] > d["base_dist"])
            bw_eq = sum(1 for d in bw_diffs if d["target_dist"] == d["base_dist"])
            win_cats = Counter(
                classify_rerank_clause_anonymously(o, s)
                for w in wins
                for (_, o, s) in w["target_triggered_clauses"]
            )
            loss_cats = Counter(
                classify_rerank_clause_anonymously(o, s)
                for l in losses
                for (_, o, s) in l["target_triggered_clauses"]
            )
            bw_imp_cats = Counter(
                classify_rerank_clause_anonymously(o, s)
                for d in bw_diffs if d["target_dist"] < d["base_dist"]
                for (_, o, s) in d["target_triggered_clauses"]
            )
            bw_deg_cats = Counter(
                classify_rerank_clause_anonymously(o, s)
                for d in bw_diffs if d["target_dist"] > d["base_dist"]
                for (_, o, s) in d["target_triggered_clauses"]
            )
            print(
                f"  [匿名内訳] Win={len(wins)} ({dict(win_cats)}) | "
                f"Loss={len(losses)} ({dict(loss_cats)}) | "
                f"BW_diff={len(bw_diffs)} (改善={bw_imp} {dict(bw_imp_cats)}, 悪化={bw_deg} {dict(bw_deg_cats)}, 同等={bw_eq})"
            )
            continue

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

    if args.anonymize:
        oracle = results["oracle_cond_b"]
        drop_counts = Counter(w["primary_drop_reason"] for w in oracle["wrong_clauses"])
        print("\n--- 3. Oracle 匿名集計（--anonymize: 本文・語彙非表示） ---")
        print(
            f"  Cond B 正解={oracle['cond_b_correct_count']}/{oracle['total_sentences']}, "
            f"誤答={oracle['cond_b_wrong_count']}, "
            f"評価誤答文節={oracle['evaluated_wrong_clause_count']} "
            f"(Top-5={oracle['in_top5_count']}, Top-20={oracle['in_top20_count']})"
        )
        print(f"  主脱落理由内訳: {dict(drop_counts)}")
        return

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

    # 3b. カタカナ再登場語正答率（固定帯域別: <=300 / 301-2000 / >2000 / タイトル）
    win_chars = int(results.get("history_window_max_characters", 2000))
    print(f"\n--- 3b. カタカナ再登場語正答率（固定帯域別 | historyMax={win_chars}文字） ---")
    kata_by_cond = {
        cid: evaluate_katakana_reappearance(
            dataset,
            {s["id"]: s["prediction"] for s in cond_map[cid]},
            ignore_trailing_period=ignore_trailing_period,
        )
        for cid in cond_order
    }
    for bkey, blabel in KATAKANA_BAND_LABELS:
        parts = []
        sents_n = kata_by_cond[cond_order[0]][bkey]["sents"]
        for cid in cond_order:
            st = kata_by_cond[cid][bkey]
            rate = (st["hit"] / st["total"] * 100.0) if st["total"] else 0.0
            parts.append(f"{cid[5].upper()}={st['hit']}/{st['total']} ({rate:.1f}%)")
        print(f"    {blabel:<22}: " + " | ".join(parts) + f" [対象文={sents_n}]")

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
