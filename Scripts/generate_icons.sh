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

for cmd in sips iconutil tiffutil; do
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
#   - MenuIcon 用: 中央 1448x1448（余白・シャドウを除き 16pt 縮小時の視認性を確保）
APP_CROP_SIZE=$(( (MIN_DIM * 1726 + 1024) / 2048 ))
MENU_CROP_SIZE=$(( (MIN_DIM * 1448 + 1024) / 2048 ))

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
MENU_BASE_PNG="${WORK_DIR}/menu_base.png"
MENU_16_PNG="${WORK_DIR}/MenuIcon.png"
MENU_32_PNG="${WORK_DIR}/MenuIcon@2x.png"

sips -c "${MENU_CROP_SIZE}" "${MENU_CROP_SIZE}" "${MASTER_PNG}" --out "${MENU_BASE_PNG}" >/dev/null
embed_srgb_if_available "${MENU_BASE_PNG}"

sips -z 16 16 -s dpiWidth 72 -s dpiHeight 72 "${MENU_BASE_PNG}" --out "${MENU_16_PNG}" >/dev/null
sips -z 32 32 -s dpiWidth 144 -s dpiHeight 144 "${MENU_BASE_PNG}" --out "${MENU_32_PNG}" >/dev/null

MENU_ICON_OUT="${OUTPUT_DIR}/MenuIcon.tiff"
tiffutil -cathidpicheck "${MENU_16_PNG}" "${MENU_32_PNG}" -out "${MENU_ICON_OUT}" >/dev/null

if [[ ! -s "${APP_ICON_OUT}" || ! -s "${MENU_ICON_OUT}" ]]; then
    echo "エラー: アイコンファイルの生成に失敗しました。" >&2
    exit 1
fi

echo "アイコンを生成しました:"
echo "  AppIcon:  ${APP_ICON_OUT} (crop=${APP_CROP_SIZE}x${APP_CROP_SIZE})"
echo "  MenuIcon: ${MENU_ICON_OUT} (crop=${MENU_CROP_SIZE}x${MENU_CROP_SIZE}, 16x16@72dpi + 32x32@144dpi)"
