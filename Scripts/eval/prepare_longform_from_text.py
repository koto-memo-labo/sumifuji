#!/usr/bin/env python3
"""
ローカルの日本語長文プレーンテキスト（小説・記事等）から、
連続長文ベンチマーク（LongformEvalBenchmarkTests.swift / score_longform.py）と
完全互換の JSON データセットを生成するローカル専用ツール。

特徴:
- 完全ローカル動作（外部通信・スクレイピング機能なし）
- なろう／青空文庫形式のルビ表記（｜漢字《ルビ》・漢字《ルビ》・｜漢字（ルビ））に対応
- macOS 標準 CoreFoundation (CFStringTokenizer + CFStringTransform) を ctypes 経由で利用し、
  追加パッケージ不要で高精度なひらがな読みを自動付与
"""
from __future__ import annotations

import argparse
import ctypes
import json
import re
import sys
import unicodedata
from collections import Counter
from ctypes import Structure, c_bool, c_long, c_uint32, c_void_p
from dataclasses import dataclass
from pathlib import Path

# ---------------------------------------------------------------------------
# macOS CoreFoundation (CFStringTokenizer) によるローカル日本語読み付与
# ---------------------------------------------------------------------------

KANJI_RE = re.compile(r"[\u3400-\u4DBF\u4E00-\u9FFF\uF900-\uFAFF々〆ヵヶ〇\U00020000-\U0002A6DF]")
COMBINING_DIACRITIC_RE = re.compile(r"[\u0300-\u036F]")
CONTENT_CHAR_RE = re.compile(r"[ぁ-ゖァ-ヶ一-龥々〆ヵヶA-Za-z0-9]")
BOUTEN_ONLY_RE = re.compile(r"^[・、。丶●○▲△◆◇＊*\s　]+$")
AOZORA_NOTE_RE = re.compile(r"［＃[^］]*］")
DECORATIVE_LINE_RE = re.compile(r"^[\s　\-―─━=*＊・･…‥~〜_＿#＃■□◆◇★☆○●]+$")

# ルビ構文パターン（優先度順）:
# 1) 明示親文字: ｜漢字《ルビ》 / |漢字《ルビ》
# 2) 明示親文字（括弧形式）: ｜漢字（ルビ） / ｜漢字(ルビ) ※ルビ部がかな・長音・中黒のみ
# 3) 暗黙親文字（青空・なろう）: 漢字連続《ルビ》
RUBY_PATTERN = re.compile(
    r"(?:"
    r"[｜|]([^｜|《》\n]+)《([^《》\n]+)》"
    r"|"
    r"[｜|]([^｜|《》（）()\n]+)[（(]([ぁ-ゖァ-ヶー・\s　]+)[）)]"
    r"|"
    r"([一-龥々〆ヵヶ]+)《([^《》\n]+)》"
    r")"
)
BOUTEN_DOUBLE_ANGLE_RE = re.compile(r"《《([^《》\n]+)》》")


class _CFRange(Structure):
    _fields_ = [("location", c_long), ("length", c_long)]


class MacOSJapaneseReadingAnnotator:
    """macOS 標準 CoreFoundation の CFStringTokenizer を用いたローカル読み付与器。"""

    _kCFStringEncodingUTF8 = 0x08000100
    _kCFStringTokenizerUnitWord = 0
    _kCFStringTokenizerAttributeLatinTranscription = 1 << 16

    def __init__(self) -> None:
        if sys.platform != "darwin":
            raise RuntimeError("このスクリプトの標準読み付与は macOS (CoreFoundation) が必要です。")

        cf = ctypes.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
        cf.CFStringCreateWithCString.argtypes = [c_void_p, ctypes.c_char_p, c_uint32]
        cf.CFStringCreateWithCString.restype = c_void_p
        cf.CFStringGetLength.argtypes = [c_void_p]
        cf.CFStringGetLength.restype = c_long
        cf.CFStringGetMaximumSizeForEncoding.argtypes = [c_long, c_uint32]
        cf.CFStringGetMaximumSizeForEncoding.restype = c_long
        cf.CFStringGetCString.argtypes = [c_void_p, ctypes.c_char_p, c_long, c_uint32]
        cf.CFStringGetCString.restype = c_bool
        cf.CFStringCreateWithSubstring.argtypes = [c_void_p, c_void_p, _CFRange]
        cf.CFStringCreateWithSubstring.restype = c_void_p
        cf.CFStringCreateMutableCopy.argtypes = [c_void_p, c_long, c_void_p]
        cf.CFStringCreateMutableCopy.restype = c_void_p
        cf.CFStringTransform.argtypes = [c_void_p, ctypes.POINTER(_CFRange), c_void_p, c_bool]
        cf.CFStringTransform.restype = c_bool
        cf.CFLocaleCreate.argtypes = [c_void_p, c_void_p]
        cf.CFLocaleCreate.restype = c_void_p
        cf.CFStringTokenizerCreate.argtypes = [c_void_p, c_void_p, _CFRange, c_uint32, c_void_p]
        cf.CFStringTokenizerCreate.restype = c_void_p
        cf.CFStringTokenizerAdvanceToNextToken.argtypes = [c_void_p]
        cf.CFStringTokenizerAdvanceToNextToken.restype = c_uint32
        cf.CFStringTokenizerGetCurrentTokenRange.argtypes = [c_void_p]
        cf.CFStringTokenizerGetCurrentTokenRange.restype = _CFRange
        cf.CFStringTokenizerCopyCurrentTokenAttribute.argtypes = [c_void_p, c_uint32]
        cf.CFStringTokenizerCopyCurrentTokenAttribute.restype = c_void_p
        cf.CFRelease.argtypes = [c_void_p]

        self._cf = cf
        self._ja_id = self._cfstr("ja_JP")
        self._locale = cf.CFLocaleCreate(None, self._ja_id)
        self._latin_to_hiragana = self._cfstr("Latin-Hiragana")

    def close(self) -> None:
        if getattr(self, "_cf", None) is None:
            return
        for handle_name in ("_latin_to_hiragana", "_locale", "_ja_id"):
            handle = getattr(self, handle_name, None)
            if handle:
                self._cf.CFRelease(handle)
                setattr(self, handle_name, None)

    def __del__(self) -> None:
        try:
            self.close()
        except Exception:
            pass

    def _cfstr(self, text: str) -> c_void_p:
        return self._cf.CFStringCreateWithCString(
            None, text.encode("utf-8"), self._kCFStringEncodingUTF8
        )

    def _pystr(self, cfs: c_void_p) -> str:
        if not cfs:
            return ""
        length = self._cf.CFStringGetLength(cfs)
        max_sz = self._cf.CFStringGetMaximumSizeForEncoding(
            length, self._kCFStringEncodingUTF8
        ) + 1
        buf = ctypes.create_string_buffer(max_sz)
        if self._cf.CFStringGetCString(cfs, buf, max_sz, self._kCFStringEncodingUTF8):
            return buf.value.decode("utf-8")
        return ""

    def to_reading(self, text: str) -> tuple[str, list[str]]:
        """
        テキストをひらがな読みへ変換する。
        Returns:
            (reading, issues): 読み文字列と、読み付与に失敗したトークン理由一覧。
        """
        if not text:
            return "", []

        cf = self._cf
        s = self._cfstr(text)
        total_u16 = cf.CFStringGetLength(s)
        tok = cf.CFStringTokenizerCreate(
            None,
            s,
            _CFRange(0, total_u16),
            self._kCFStringTokenizerUnitWord,
            self._locale,
        )

        out: list[str] = []
        issues: list[str] = []
        prev_end = 0

        try:
            while cf.CFStringTokenizerAdvanceToNextToken(tok) != 0:
                r = cf.CFStringTokenizerGetCurrentTokenRange(tok)
                if r.location > prev_end:
                    gap_sub = cf.CFStringCreateWithSubstring(
                        None, s, _CFRange(prev_end, r.location - prev_end)
                    )
                    gap_text = self._pystr(gap_sub)
                    cf.CFRelease(gap_sub)
                    out.append(katakana_to_hiragana(gap_text))

                sub = cf.CFStringCreateWithSubstring(None, s, r)
                surf = self._pystr(sub)
                cf.CFRelease(sub)

                if not KANJI_RE.search(surf):
                    # 漢字を含まない語（ひらがな・カタカナ・数字・記号）はそのままかな正規化
                    # （カタカナ長音「ー」が macron 化されて「え」「い」へ崩れるのを防ぐ）
                    out.append(katakana_to_hiragana(surf))
                else:
                    attr = cf.CFStringTokenizerCopyCurrentTokenAttribute(
                        tok, self._kCFStringTokenizerAttributeLatinTranscription
                    )
                    if not attr:
                        out.append(surf)
                        issues.append(f"読み未取得:{surf}")
                    else:
                        latin = self._pystr(attr)
                        mut = cf.CFStringCreateMutableCopy(None, 0, attr)
                        cf.CFStringTransform(mut, None, self._latin_to_hiragana, False)
                        hira = katakana_to_hiragana(self._pystr(mut))
                        cf.CFRelease(mut)
                        cf.CFRelease(attr)

                        # 中国語ピンインフォールバック（声調記号や空白混入）や漢字残存を検出
                        latin_nfd = unicodedata.normalize("NFD", latin)
                        if (
                            not hira
                            or KANJI_RE.search(hira)
                            or COMBINING_DIACRITIC_RE.search(latin_nfd)
                            or COMBINING_DIACRITIC_RE.search(unicodedata.normalize("NFD", hira))
                            or (" " in latin and " " not in surf)
                        ):
                            out.append(surf)
                            issues.append(f"非日本語読みフォールバック:{surf}({latin})")
                        else:
                            out.append(hira)

                prev_end = r.location + r.length

            if prev_end < total_u16:
                tail_sub = cf.CFStringCreateWithSubstring(
                    None, s, _CFRange(prev_end, total_u16 - prev_end)
                )
                tail_text = self._pystr(tail_sub)
                cf.CFRelease(tail_sub)
                out.append(katakana_to_hiragana(tail_text))
        finally:
            cf.CFRelease(tok)
            cf.CFRelease(s)

        return "".join(out), issues


# ---------------------------------------------------------------------------
# テキスト正規化・ルビ解析・文分割
# ---------------------------------------------------------------------------


def katakana_to_hiragana(text: str) -> str:
    """全角カタカナ（ァ〜ヶ）をひらがなへ変換する。長音符「ー」は維持する。"""
    out: list[str] = []
    for ch in text:
        cp = ord(ch)
        if 0x30A1 <= cp <= 0x30F6:
            out.append(chr(cp - 0x60))
        elif ch == "ヵ":
            out.append("か")
        elif ch == "ヶ":
            out.append("け")
        else:
            out.append(ch)
    return "".join(out)


def normalize_fullwidth_alnum(text: str) -> str:
    """全角英数字（０-９Ａ-Ｚａ-ｚ）を半角へ統一する。"""
    out: list[str] = []
    for ch in text:
        cp = ord(ch)
        if 0xFF10 <= cp <= 0xFF19 or 0xFF21 <= cp <= 0xFF3A or 0xFF41 <= cp <= 0xFF5A:
            out.append(chr(cp - 0xFEE0))
        else:
            out.append(ch)
    return "".join(out)


def preprocess_raw_text(raw_text: str) -> str:
    """BOM・改行・制御文字・青空文庫注記・傍点記号を前処理する。"""
    text = raw_text.lstrip("\ufeff")
    text = text.replace("\r\n", "\n").replace("\r", "\n")
    # ゼロ幅スペース・不可視制御文字を除去（改行・タブは保持）
    text = re.sub(r"[\u200B-\u200F\u202A-\u202E\u2060\uFEFF]", "", text)
    # 青空文庫の編集注記 ［＃...］ を除去
    text = AOZORA_NOTE_RE.sub("", text)
    # なろう傍点 《《語》》 を通常表記へ展開
    text = BOUTEN_DOUBLE_ANGLE_RE.sub(r"\1", text)
    return text


def split_paragraph_into_sentences(paragraph: str) -> list[str]:
    """
    1 段落（ルビ記号付きのまま）を自然な 1 文単位へ分割する。
    - ルビタグ《...》の内部では分割しない。
    - 会話文（「...」/『...』）は基本的に 1 まとまりを保ち、閉じ括弧の直後に
      「と」「、」等が続く場合は地の文と結合する。
    - 地の文では「。」「！」「？」（連続する！？や閉じ括弧を含む）で分割する。
    """
    sentences: list[str] = []
    buf: list[str] = []
    quote_stack: list[str] = []
    in_ruby = False

    n = len(paragraph)
    i = 0

    def flush() -> None:
        chunk = "".join(buf).strip(" \t　")
        buf.clear()
        if chunk:
            sentences.append(chunk)

    while i < n:
        ch = paragraph[i]
        buf.append(ch)

        if ch == "《":
            in_ruby = True
            i += 1
            continue
        if ch == "》":
            in_ruby = False
            i += 1
            continue
        if in_ruby:
            i += 1
            continue

        if ch in ("「", "『"):
            quote_stack.append("」" if ch == "「" else "』")
            i += 1
            continue

        if quote_stack and ch == quote_stack[-1]:
            quote_stack.pop()
            if not quote_stack:
                # 閉じ括弧直後の空白を飛ばして後続文字を確認
                j = i + 1
                while j < n and paragraph[j] in (" ", "\t", "　"):
                    j += 1
                if j >= n:
                    flush()
                    i = j
                    continue
                next_ch = paragraph[j]
                # 別の会話文が始まる場合はここで分割。「と」「、」等が続く場合は地の文と繋げる
                if next_ch in ("「", "『"):
                    flush()
                    i = j
                    continue
            i += 1
            continue

        if not quote_stack and ch in ("。", "！", "？"):
            # 連続する「！」「？」や直後の閉じ括弧をまとめる
            while i + 1 < n and paragraph[i + 1] in ("。", "！", "？", "」", "』", "）", ")"):
                i += 1
                buf.append(paragraph[i])
            flush()
            i += 1
            continue

        i += 1

    flush()
    return sentences


@dataclass
class TextSegment:
    base: str
    ruby: str | None  # None の場合は自動読み付与対象


def parse_ruby_segments(sentence: str) -> list[TextSegment]:
    """
    ルビ記法を含む文を (base, ruby) セグメント列へ分解する。
    エスケープされた「｜《」はリテラル「《」として扱う。
    """
    escaped_placeholder = "\uE000"
    work = sentence.replace("｜《", escaped_placeholder).replace("|《", escaped_placeholder)

    segments: list[TextSegment] = []
    pos = 0
    for m in RUBY_PATTERN.finditer(work):
        if m.start() > pos:
            plain = work[pos : m.start()].replace(escaped_placeholder, "《")
            segments.append(TextSegment(base=plain, ruby=None))

        if m.group(1) is not None:
            base, ruby = m.group(1), m.group(2)
        elif m.group(3) is not None:
            base, ruby = m.group(3), m.group(4)
        else:
            base, ruby = m.group(5), m.group(6)

        base = base.replace(escaped_placeholder, "《")
        ruby_clean = re.sub(r"[\s　]+", "", ruby)
        if not ruby_clean or BOUTEN_ONLY_RE.match(ruby_clean):
            # 傍点ルビ（《・・・》等）は読みとして採用せず自動読み付与へ委ねる
            segments.append(TextSegment(base=base, ruby=None))
        else:
            segments.append(TextSegment(base=base, ruby=ruby_clean))
        pos = m.end()

    if pos < len(work):
        tail = work[pos:].replace(escaped_placeholder, "《")
        segments.append(TextSegment(base=tail, ruby=None))

    return segments


def normalize_sentence_surface(text: str) -> str:
    """AzooKeyConverter 入力・評価比較向けに文面の空白・全角英数を安全に正規化する。"""
    s = normalize_fullwidth_alnum(text)
    # 日本語小説特有の「！　」「？　」の全角スペースを整理
    s = re.sub(r"([！？])　+", r"\1", s)
    # 段落頭・末尾の空白および連続空白を整理
    s = s.strip(" \t　")
    s = re.sub(r"[ \t　]+", " ", s)
    # 日本語文字間の孤立全角/半角スペースは不要ノイズになりやすいため、感嘆符等直後は除去済み
    return s


def build_sentence_pair(
    raw_sentence: str,
    annotator: MacOSJapaneseReadingAnnotator,
) -> tuple[str, str, list[str], list[str]]:
    """
    1 文から (reading, expected, ruby_bases, issues) を生成する。
    """
    segments = parse_ruby_segments(raw_sentence)
    expected_parts: list[str] = []
    reading_parts: list[str] = []
    ruby_bases: list[str] = []
    all_issues: list[str] = []

    for seg in segments:
        base_clean = normalize_fullwidth_alnum(seg.base)
        base_clean = re.sub(r"([！？])　+", r"\1", base_clean)
        expected_parts.append(base_clean)

        if seg.ruby is not None:
            ruby_hira = katakana_to_hiragana(normalize_fullwidth_alnum(seg.ruby))
            reading_parts.append(ruby_hira)
            if len(base_clean) >= 2 and KANJI_RE.search(base_clean):
                ruby_bases.append(base_clean)
        else:
            r_text, issues = annotator.to_reading(base_clean)
            reading_parts.append(r_text)
            all_issues.extend(issues)

    expected = normalize_sentence_surface("".join(expected_parts))
    reading = normalize_sentence_surface("".join(reading_parts))
    # 読み側で残存した全角スペースや連続空白を統一
    reading = reading.replace("　", "")
    expected = expected.replace("　", "")

    # 最終チェック: 読みに漢字や声調記号が残っていないか
    leftover_kanji = KANJI_RE.findall(reading)
    if leftover_kanji:
        all_issues.append(f"読みに漢字残存:{''.join(dict.fromkeys(leftover_kanji))}")
    if COMBINING_DIACRITIC_RE.search(unicodedata.normalize("NFD", reading)):
        all_issues.append("読みに結合発音記号残存")

    return reading, expected, ruby_bases, all_issues


def sanitize_doc_id(stem: str) -> str:
    cleaned = re.sub(r"[^a-zA-Z0-9_-]+", "_", stem).strip("_").lower()
    if not cleaned:
        cleaned = "local_text"
    return f"doc_{cleaned}"


def convert_text_to_longform_dataset(
    raw_text: str,
    title: str,
    genre: str,
    doc_id: str,
    dataset_name: str,
    min_chars: int = 5,
    max_sentences: int | None = None,
    keep_failed: bool = False,
) -> tuple[dict, dict]:
    annotator = MacOSJapaneseReadingAnnotator()
    try:
        preprocessed = preprocess_raw_text(raw_text)
        raw_lines = preprocessed.split("\n")

        skip_counts: Counter[str] = Counter()
        failed_warnings: list[dict] = []
        accepted: list[dict] = []
        ruby_term_sentence_counts: Counter[str] = Counter()
        sentence_ruby_bases: list[list[str]] = []

        raw_sentence_index = 0
        for raw_line in raw_lines:
            line = raw_line.strip(" \t　")
            if not line:
                continue
            if DECORATIVE_LINE_RE.match(line):
                skip_counts["decorative_or_symbol_only"] += 1
                continue

            for raw_sent in split_paragraph_into_sentences(line):
                raw_sentence_index += 1
                if max_sentences is not None and len(accepted) >= max_sentences:
                    skip_counts["truncated_by_max_sentences"] += 1
                    continue

                reading, expected, ruby_bases, issues = build_sentence_pair(
                    raw_sent, annotator
                )

                if not expected or not CONTENT_CHAR_RE.search(expected):
                    skip_counts["symbol_only"] += 1
                    continue

                if len(expected) < min_chars:
                    skip_counts["too_short"] += 1
                    continue

                # 読みが空、または日本語かな/英数字を全く含まない場合を除外
                if not reading or not CONTENT_CHAR_RE.search(reading):
                    skip_counts["empty_or_invalid_reading"] += 1
                    continue

                if issues:
                    failed_warnings.append(
                        {
                            "raw_index": raw_sentence_index,
                            "expected": expected,
                            "reading": reading,
                            "issues": issues,
                        }
                    )
                    if not keep_failed:
                        skip_counts["reading_failed"] += 1
                        continue

                sid = f"{genre}_{len(accepted) + 1:03d}"
                accepted.append(
                    {
                        "id": sid,
                        "reading": reading,
                        "expected": expected,
                        "target_terms": [],
                    }
                )
                unique_bases = list(dict.fromkeys(ruby_bases))
                sentence_ruby_bases.append(unique_bases)
                for b in unique_bases:
                    ruby_term_sentence_counts[b] += 1

        # 同一ドキュメント内で 2 文以上に登場するルビ付き語（固有名詞・専門語）を target_terms へ自動付与
        recurring_ruby_terms = {
            term for term, cnt in ruby_term_sentence_counts.items() if cnt >= 2
        }
        if recurring_ruby_terms:
            for item in accepted:
                exp = item["expected"]
                matched = [t for t in sorted(recurring_ruby_terms) if t in exp]
                if matched:
                    item["target_terms"] = matched

        dataset = {
            "schema_version": 1,
            "name": dataset_name,
            "description": f"ローカルテキストから生成した連続長文評価データセット（genre={genre}, sentences={len(accepted)}）",
            "documents": [
                {
                    "id": doc_id,
                    "genre": genre,
                    "title": title,
                    "sentences": accepted,
                }
            ],
        }

        total_chars = sum(len(s["expected"]) for s in accepted)
        avg_len = (total_chars / len(accepted)) if accepted else 0.0
        stats = {
            "total_sentences": len(accepted),
            "total_chars": total_chars,
            "avg_sentence_len": avg_len,
            "skip_counts": dict(skip_counts),
            "total_skipped": sum(skip_counts.values()),
            "failed_warnings": failed_warnings,
            "auto_ruby_target_terms": sorted(recurring_ruby_terms),
        }
        return dataset, stats
    finally:
        annotator.close()


def main() -> None:
    parser = argparse.ArgumentParser(
        description="ローカルの日本語長文テキストから連続長文ベンチマーク JSON を生成するツール"
    )
    parser.add_argument(
        "--input",
        required=True,
        help="入力の UTF-8 プレーンテキストファイルパス（例: Scripts/eval/local_corpora/novel.txt）",
    )
    parser.add_argument(
        "--output",
        required=True,
        help="出力するベンチマーク JSON ファイルパス（例: Scripts/eval/local_corpora/novel.json）",
    )
    parser.add_argument(
        "--title",
        required=True,
        help="ドキュメントタイトル（InputContext.windowTitle として渡される文字列）",
    )
    parser.add_argument(
        "--genre",
        default="novel",
        help="ジャンル名（novel / news / tech 等、デフォルト: novel）",
    )
    parser.add_argument(
        "--max-sentences",
        type=int,
        default=None,
        help="出力する上限文数（任意・未指定時は全文出力）",
    )
    parser.add_argument(
        "--min-chars",
        type=int,
        default=5,
        help="スキップ対象とする最小文字数（デフォルト: 5 文字未満をスキップ）",
    )
    parser.add_argument(
        "--doc-id",
        default=None,
        help="ドキュメント ID（未指定時は入力ファイル名から自動生成）",
    )
    parser.add_argument(
        "--keep-failed",
        action="store_true",
        help="読み付与失敗（漢字残存等）の文を除外せず警告のみ表示して出力へ残す",
    )
    args = parser.parse_args()

    if args.max_sentences is not None and args.max_sentences <= 0:
        parser.error("--max-sentences は 1 以上の整数を指定してください。")
    if args.min_chars < 1:
        parser.error("--min-chars は 1 以上の整数を指定してください。")

    input_path = Path(args.input)
    if not input_path.is_file():
        parser.error(f"入力ファイルが見つかりません: {input_path}")

    output_path = Path(args.output)
    raw_text = input_path.read_text(encoding="utf-8")

    doc_id = args.doc_id or sanitize_doc_id(input_path.stem)
    dataset_name = f"local_{input_path.stem}"

    dataset, stats = convert_text_to_longform_dataset(
        raw_text=raw_text,
        title=args.title,
        genre=args.genre,
        doc_id=doc_id,
        dataset_name=dataset_name,
        min_chars=args.min_chars,
        max_sentences=args.max_sentences,
        keep_failed=args.keep_failed,
    )

    output_path.parent.mkdir(parents=True, exist_ok=True)
    output_path.write_text(
        json.dumps(dataset, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )

    # 統計サマリー・警告・先頭 5 文プレビューを出力
    print("=== Longform Dataset Prepared ===")
    print(f"Input:  {input_path}")
    print(f"Output: {output_path}")
    print(f"Title:  {args.title} | Genre: {args.genre} | DocID: {doc_id}")
    print(
        f"Stats:  総文数={stats['total_sentences']}文 | "
        f"総文字数={stats['total_chars']}文字 | "
        f"平均文長={stats['avg_sentence_len']:.1f}文字 | "
        f"スキップ={stats['total_skipped']}件"
    )
    if stats["skip_counts"]:
        breakdown = ", ".join(f"{k}={v}" for k, v in sorted(stats["skip_counts"].items()))
        print(f"Skip内訳: {breakdown}")
    if stats["auto_ruby_target_terms"]:
        print(f"自動検出 target_terms（ルビ再登場語）: {stats['auto_ruby_target_terms']}")

    warnings = stats["failed_warnings"]
    if warnings:
        action = "残存（--keep-failed）" if args.keep_failed else "自動除外"
        print(f"\n[警告] 読み付与失敗の文が {len(warnings)} 件ありました（{action}）:")
        for w in warnings[:10]:
            print(f"  - raw#{w['raw_index']}: {', '.join(w['issues'])}")
            print(f"      expected: {w['expected']}")
            print(f"      reading:  {w['reading']}")
        if len(warnings) > 10:
            print(f"  ... 他 {len(warnings) - 10} 件")

    sentences = dataset["documents"][0]["sentences"]
    preview_count = min(5, len(sentences))
    print(f"\n[先頭 {preview_count} 文プレビュー (reading -> expected)]")
    for s in sentences[:preview_count]:
        terms_note = f"  [target_terms={s['target_terms']}]" if s["target_terms"] else ""
        print(f"  - {s['id']} ({len(s['expected'])}文字){terms_note}")
        print(f"      reading:  {s['reading']}")
        print(f"      expected: {s['expected']}")


if __name__ == "__main__":
    main()
