#!/usr/bin/env bash
set -euo pipefail

# テキスト本文を1文字も出力せずに、Chrome / Gemini / パスワード入力欄で
# ContextCollector の取得成否・文字数・SecureField 判定・所要時間(ms) を実機計測するスクリプト。

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
APP_DIR="${REPO_ROOT}/App"
INSTALLED_BINARY="${HOME}/Library/Input Methods/KotoType.app/Contents/MacOS/KotoType"

CONFIGURATION="release"
USE_INSTALLED=false
SKIP_BUILD=false
PASS_ARGS=()

for arg in "$@"; do
    case "${arg}" in
        --debug)
            CONFIGURATION="debug"
            ;;
        --release)
            CONFIGURATION="release"
            ;;
        --installed)
            USE_INSTALLED=true
            ;;
        --no-build)
            SKIP_BUILD=true
            ;;
        *)
            PASS_ARGS+=("${arg}")
            ;;
    esac
done

if [[ "${USE_INSTALLED}" == "true" ]]; then
    if [[ ! -x "${INSTALLED_BINARY}" ]]; then
        echo "エラー: 配置済みバイナリが見つかりません: ${INSTALLED_BINARY}" >&2
        echo "先に ./Scripts/build_and_install.sh を実行してください。" >&2
        exit 1
    fi
    exec "${INSTALLED_BINARY}" --probe-context ${PASS_ARGS[@]+"${PASS_ARGS[@]}"}
fi

if [[ "${SKIP_BUILD}" == "false" ]]; then
    swift build \
        --package-path "${APP_DIR}" \
        --build-system swiftbuild \
        -c "${CONFIGURATION}" >&2
fi

BIN_DIR="$(swift build \
    --package-path "${APP_DIR}" \
    --build-system swiftbuild \
    -c "${CONFIGURATION}" \
    --show-bin-path)"

BINARY_PATH="${BIN_DIR}/KotoType"
if [[ ! -x "${BINARY_PATH}" ]]; then
    echo "エラー: KotoType バイナリが見つかりません: ${BINARY_PATH}" >&2
    exit 1
fi

exec "${BINARY_PATH}" --probe-context ${PASS_ARGS[@]+"${PASS_ARGS[@]}"}
