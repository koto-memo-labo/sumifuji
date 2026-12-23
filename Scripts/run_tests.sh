#!/usr/bin/env bash
set -euo pipefail

# IMECore パッケージの単体テストを実行するスクリプト。
# Command Line Tools 環境では TestingMacros プラグインパスを自動付与する。

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
PACKAGE_DIR="${REPO_ROOT}/Packages/IMECore"

EXTRA_ARGS=()

DEVELOPER_DIR_PATH="$(xcode-select -p 2>/dev/null || true)"
CLT_TESTING_PLUGIN_DIR="/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"

if [[ "${DEVELOPER_DIR_PATH}" == "/Library/Developer/CommandLineTools" && -d "${CLT_TESTING_PLUGIN_DIR}" ]]; then
    EXTRA_ARGS+=(-Xswiftc -plugin-path -Xswiftc "${CLT_TESTING_PLUGIN_DIR}")
fi

exec swift test --package-path "${PACKAGE_DIR}" ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"} "$@"
