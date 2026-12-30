#!/usr/bin/env bash
set -euo pipefail

# マスター PNG（App/Resources/sumifuji.png）から macOS アプリアイコン（AppIcon.icns）および
# Retina 対応メニューバー入力ソースアイコン（MenuIcon.tiff）を生成するスクリプト。
#
# 使い方:
#   ./Scripts/generate_icons.sh [master_png] [output_dir]
#
# 既定値:
#   master_png: <REPO_ROOT>/App/Resources/sumifuji.png
#   output_dir: <REPO_ROOT>/App/.build/icons

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

MASTER_PNG="${1:-${REPO_ROOT}/App/Resources/sumifuji.png}"
OUTPUT_DIR="${2:-${REPO_ROOT}/App/.build/icons}"
SRGB_PROFILE="/System/Library/ColorSync/Profiles/sRGB Profile.icc"

if [[ ! -f "${MASTER_PNG}" ]]; then
    echo "エラー: マスターアイコン画像が見つかりません: ${MASTER_PNG}" >&2
    exit 1
fi

for cmd in sips iconutil tiffutil python3; do
    if ! command -v "${cmd}" >/dev/null 2>&1; then
        echo "エラー: 必要なコマンドが見つかりません: ${cmd}" >&2
        exit 1
    fi
done

mkdir -p "${OUTPUT_DIR}"

WORK_DIR="$(mktemp -d "${OUTPUT_DIR}/.icon_work.XXXXXX")"
cleanup() {
    rm -rf "${WORK_DIR}"
}
trap cleanup EXIT

# 入力画像の解像度を取得（2048x2048 基準の比率で中央クロップサイズを算出）
SRC_WIDTH="$(sips -g pixelWidth "${MASTER_PNG}" | awk '/pixelWidth:/ { print $2 }')"
SRC_HEIGHT="$(sips -g pixelHeight "${MASTER_PNG}" | awk '/pixelHeight:/ { print $2 }')"

if [[ -z "${SRC_WIDTH}" || -z "${SRC_HEIGHT}" || "${SRC_WIDTH}" -le 0 || "${SRC_HEIGHT}" -le 0 ]]; then
    echo "エラー: マスター画像の解像度を取得できません: ${MASTER_PNG}" >&2
    exit 1
fi

MIN_DIM="${SRC_WIDTH}"
if [[ "${SRC_HEIGHT}" -lt "${MIN_DIM}" ]]; then
    MIN_DIM="${SRC_HEIGHT}"
fi

# 2048x2048 に対して:
#   - AppIcon 用: 中央 1726x1726（キーキャップ本体が HIG 基準の約 80.5% を占有、シャドウも保持）
#   - MenuIcon 用: 中央 940x940（キーキャップ天面内側で切り出し、16pt で「あ」を Google 同等に拡大）
APP_CROP_SIZE=$(( (MIN_DIM * 1726 + 1024) / 2048 ))
MENU_CROP_SIZE=$(( (MIN_DIM * 940 + 1024) / 2048 ))

if [[ "${APP_CROP_SIZE}" -gt "${MIN_DIM}" ]]; then
    APP_CROP_SIZE="${MIN_DIM}"
fi
if [[ "${MENU_CROP_SIZE}" -gt "${MIN_DIM}" ]]; then
    MENU_CROP_SIZE="${MIN_DIM}"
fi

embed_srgb_if_available() {
    local image_path="$1"
    if [[ -f "${SRGB_PROFILE}" ]]; then
        sips -E "${SRGB_PROFILE}" "${image_path}" >/dev/null
    fi
}

# 1. AppIcon.icns 生成
APP_BASE_PNG="${WORK_DIR}/app_base.png"
ICONSET_DIR="${WORK_DIR}/AppIcon.iconset"
mkdir -p "${ICONSET_DIR}"

sips -c "${APP_CROP_SIZE}" "${APP_CROP_SIZE}" "${MASTER_PNG}" --out "${APP_BASE_PNG}" >/dev/null
embed_srgb_if_available "${APP_BASE_PNG}"

ICONSET_SPECS=(
    "icon_16x16.png:16"
    "icon_16x16@2x.png:32"
    "icon_32x32.png:32"
    "icon_32x32@2x.png:64"
    "icon_128x128.png:128"
    "icon_128x128@2x.png:256"
    "icon_256x256.png:256"
    "icon_256x256@2x.png:512"
    "icon_512x512.png:512"
    "icon_512x512@2x.png:1024"
)

for spec in "${ICONSET_SPECS[@]}"; do
    filename="${spec%%:*}"
    size="${spec##*:}"
    sips -z "${size}" "${size}" "${APP_BASE_PNG}" --out "${ICONSET_DIR}/${filename}" >/dev/null
done

APP_ICON_OUT="${OUTPUT_DIR}/AppIcon.icns"
iconutil -c icns "${ICONSET_DIR}" -o "${APP_ICON_OUT}"

# 2. MenuIcon.tiff（16x16 @72DPI + 32x32 @144DPI マルチページ TIFF）生成
#    キーキャップ天面を全面に拡大したうえで、macOS 入力ソースアイコンに馴染む角丸（2.5pt）と
#    ダーク背景でも沈みにくい控えめな明度・コントラスト補正を適用する。
MENU_BASE_PNG="${WORK_DIR}/menu_base.png"
MENU_16_RAW="${WORK_DIR}/MenuIcon_raw.png"
MENU_32_RAW="${WORK_DIR}/MenuIcon@2x_raw.png"
MENU_16_PNG="${WORK_DIR}/MenuIcon.png"
MENU_32_PNG="${WORK_DIR}/MenuIcon@2x.png"

sips -c "${MENU_CROP_SIZE}" "${MENU_CROP_SIZE}" "${MASTER_PNG}" --out "${MENU_BASE_PNG}" >/dev/null
embed_srgb_if_available "${MENU_BASE_PNG}"

sips -z 16 16 "${MENU_BASE_PNG}" --out "${MENU_16_RAW}" >/dev/null
sips -z 32 32 "${MENU_BASE_PNG}" --out "${MENU_32_RAW}" >/dev/null

python3 - "${MENU_16_RAW}" "${MENU_16_PNG}" "2.5" "${MENU_32_RAW}" "${MENU_32_PNG}" "5.0" <<'PYEOF'
import math
import struct
import sys
import zlib


def read_rgba_png(path):
    with open(path, "rb") as f:
        if f.read(8) != b"\x89PNG\r\n\x1a\n":
            raise ValueError(f"Not a PNG file: {path}")
        idat = bytearray()
        w = h = bit_depth = color_type = 0
        while True:
            hdr = f.read(8)
            if not hdr:
                break
            length, ctype = struct.unpack(">I4s", hdr)
            data = f.read(length)
            f.read(4)
            if ctype == b"IHDR":
                w, h, bit_depth, color_type, _, _, _ = struct.unpack(">IIBBBBB", data)
            elif ctype == b"IDAT":
                idat.extend(data)
    if bit_depth != 8 or color_type not in (2, 6):
        raise ValueError(f"Unsupported PNG format: depth={bit_depth}, type={color_type}")
    bpp = 4 if color_type == 6 else 3
    raw = zlib.decompress(bytes(idat))
    stride = w * bpp

    def paeth(a, b, c):
        p = a + b - c
        pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
        return a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)

    prev = bytearray(stride)
    pos = 0
    pixels = []
    for _ in range(h):
        ftype = raw[pos]
        pos += 1
        row = bytearray(raw[pos : pos + stride])
        pos += stride
        if ftype == 1:
            for i in range(bpp, stride):
                row[i] = (row[i] + row[i - bpp]) & 0xFF
        elif ftype == 2:
            for i in range(stride):
                row[i] = (row[i] + prev[i]) & 0xFF
        elif ftype == 3:
            for i in range(stride):
                a = row[i - bpp] if i >= bpp else 0
                row[i] = (row[i] + ((a + prev[i]) >> 1)) & 0xFF
        elif ftype == 4:
            for i in range(stride):
                a = row[i - bpp] if i >= bpp else 0
                c = prev[i - bpp] if i >= bpp else 0
                row[i] = (row[i] + paeth(a, prev[i], c)) & 0xFF
        prev = row
        if bpp == 4:
            pixels.append(row)
        else:
            rgba = bytearray(w * 4)
            for x in range(w):
                rgba[x * 4] = row[x * 3]
                rgba[x * 4 + 1] = row[x * 3 + 1]
                rgba[x * 4 + 2] = row[x * 3 + 2]
                rgba[x * 4 + 3] = 255
            pixels.append(rgba)
    return w, h, pixels


def write_rgba_png(path, w, h, rows):
    raw = bytearray()
    for row in rows:
        raw.append(0)
        raw.extend(row)

    def chunk(ctype, data):
        return (
            struct.pack(">I4s", len(data), ctype)
            + data
            + struct.pack(">I", zlib.crc32(ctype + data) & 0xFFFFFFFF)
        )

    ihdr = struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0)
    out = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(bytes(raw), 9)) + chunk(b"IEND", b"")
    with open(path, "wb") as f:
        f.write(out)


def rounded_rect_coverage(x, y, w, h, radius):
    # 4x4 サブピクセルサンプリングで滑らかなアンチエイリアス角丸マスクを計算
    inner_x = w * 0.5 - radius
    inner_y = h * 0.5 - radius
    cx = w * 0.5
    cy = h * 0.5
    hits = 0
    for sy in range(4):
        py = y + (sy + 0.5) * 0.25
        dy = abs(py - cy) - inner_y
        for sx in range(4):
            px = x + (sx + 0.5) * 0.25
            dx = abs(px - cx) - inner_x
            qx = dx if dx > 0.0 else 0.0
            qy = dy if dy > 0.0 else 0.0
            if qx * qx + qy * qy <= radius * radius:
                hits += 1
    return hits / 16.0


def tone_adjust(c):
    # 落ち着いた藤紫の色相を保ちつつ、ダーク背景での視認性と白「あ」のコントラストを微調整
    v = c / 255.0
    v = (v ** 0.84) * 1.06
    if v > 1.0:
        v = 1.0
    return int(round(v * 255.0))


def process_icon(src_path, dst_path, radius):
    w, h, rows = read_rgba_png(src_path)
    out_rows = []
    for y in range(h):
        src = rows[y]
        dst = bytearray(w * 4)
        for x in range(w):
            i = x * 4
            r, g, b, a = src[i], src[i + 1], src[i + 2], src[i + 3]
            cov = rounded_rect_coverage(x, y, w, h, radius)
            new_a = int(round(a * cov))
            if new_a == 0:
                dst[i] = dst[i + 1] = dst[i + 2] = dst[i + 3] = 0
            else:
                dst[i] = tone_adjust(r)
                dst[i + 1] = tone_adjust(g)
                dst[i + 2] = tone_adjust(b)
                dst[i + 3] = new_a
        out_rows.append(dst)
    write_rgba_png(dst_path, w, h, out_rows)


args = sys.argv[1:]
for idx in range(0, len(args), 3):
    process_icon(args[idx], args[idx + 1], float(args[idx + 2]))
PYEOF

embed_srgb_if_available "${MENU_16_PNG}"
embed_srgb_if_available "${MENU_32_PNG}"
sips -s dpiWidth 72 -s dpiHeight 72 "${MENU_16_PNG}" >/dev/null
sips -s dpiWidth 144 -s dpiHeight 144 "${MENU_32_PNG}" >/dev/null

MENU_ICON_OUT="${OUTPUT_DIR}/MenuIcon.tiff"
tiffutil -cathidpicheck "${MENU_16_PNG}" "${MENU_32_PNG}" -out "${MENU_ICON_OUT}" >/dev/null

if [[ ! -s "${APP_ICON_OUT}" || ! -s "${MENU_ICON_OUT}" ]]; then
    echo "エラー: アイコンファイルの生成に失敗しました。" >&2
    exit 1
fi

echo "アイコンを生成しました:"
echo "  AppIcon:  ${APP_ICON_OUT} (crop=${APP_CROP_SIZE}x${APP_CROP_SIZE})"
echo "  MenuIcon: ${MENU_ICON_OUT} (crop=${MENU_CROP_SIZE}x${MENU_CROP_SIZE}, 16x16@72dpi + 32x32@144dpi)"
