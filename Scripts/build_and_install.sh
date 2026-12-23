#!/usr/bin/env bash
set -euo pipefail

# KotoType.app を SwiftPM でビルド・バンドル組み立て・アドホック署名し、
# ~/Library/Input Methods/KotoType.app へ配置して再起動するスクリプト。

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
APP_DIR="${REPO_ROOT}/App"
APP_NAME="KotoType"
BUNDLE_NAME="${APP_NAME}.app"
INFO_PLIST_SRC="${APP_DIR}/Resources/Info.plist"
ENTITLEMENTS_SRC="${APP_DIR}/Resources/KotoType.entitlements"
INSTALL_DIR="${HOME}/Library/Input Methods"
INSTALL_APP="${INSTALL_DIR}/${BUNDLE_NAME}"

CONFIGURATION="release"

for arg in "$@"; do
    case "${arg}" in
        --debug)
            CONFIGURATION="debug"
            ;;
        --release)
            CONFIGURATION="release"
            ;;
        -h|--help)
            echo "使い方: $0 [--release | --debug]"
            exit 0
            ;;
        *)
            echo "不明なオプションです: ${arg}" >&2
            echo "使い方: $0 [--release | --debug]" >&2
            exit 1
            ;;
    esac
done

echo "==> KotoType をビルド中 (${CONFIGURATION}, swiftbuild)..."
swift build \
    --package-path "${APP_DIR}" \
    --build-system swiftbuild \
    -c "${CONFIGURATION}"

BIN_DIR="$(swift build \
    --package-path "${APP_DIR}" \
    --build-system swiftbuild \
    -c "${CONFIGURATION}" \
    --show-bin-path)"

EXECUTABLE_SRC="${BIN_DIR}/${APP_NAME}"
if [[ ! -f "${EXECUTABLE_SRC}" ]]; then
    echo "エラー: 実行バイナリが見つかりません: ${EXECUTABLE_SRC}" >&2
    exit 1
fi

STAGING_APP="${APP_DIR}/.build/${BUNDLE_NAME}"
CONTENTS_DIR="${STAGING_APP}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
FRAMEWORKS_DIR="${CONTENTS_DIR}/Frameworks"

echo "==> ${BUNDLE_NAME} バンドルを組み立て中..."
rm -rf "${STAGING_APP}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}" "${FRAMEWORKS_DIR}"

# 実行バイナリと Info.plist を配置
cp "${EXECUTABLE_SRC}" "${MACOS_DIR}/${APP_NAME}"
chmod +x "${MACOS_DIR}/${APP_NAME}"
cp "${INFO_PLIST_SRC}" "${CONTENTS_DIR}/Info.plist"

# ローカライズ済み InfoPlist.strings (*.lproj) を配置
for lproj in "${APP_DIR}/Resources/"*.lproj; do
    if [[ -d "${lproj}" ]]; then
        ditto "${lproj}" "${RESOURCES_DIR}/$(basename "${lproj}")"
    fi
done

# SwiftPM が生成したリソースバンドル（AzooKey 辞書等）を Contents/Resources へ同梱
COPIED_BUNDLES=()
for bundle in "${BIN_DIR}/"*.bundle; do
    if [[ -d "${bundle}" ]]; then
        bundle_base="$(basename "${bundle}")"
        ditto "${bundle}" "${RESOURCES_DIR}/${bundle_base}"
        COPIED_BUNDLES+=("${bundle_base}")
    fi
done

if [[ ${#COPIED_BUNDLES[@]} -eq 0 ]]; then
    echo "エラー: 辞書リソースバンドル (*.bundle) がビルド出力に見つかりません: ${BIN_DIR}" >&2
    exit 1
fi

# PackageFrameworks 配下の動的フレームワークを同梱
if [[ -d "${BIN_DIR}/PackageFrameworks" ]]; then
    for fw in "${BIN_DIR}/PackageFrameworks/"*.framework; do
        if [[ -d "${fw}" ]]; then
            ditto "${fw}" "${FRAMEWORKS_DIR}/$(basename "${fw}")"
        fi
    done
fi

# 実行バイナリが参照する @rpath 依存（ZenzBackend.framework / *.dylib）を検査して同梱
LINKED_DEPS="$(otool -L "${MACOS_DIR}/${APP_NAME}")"

if echo "${LINKED_DEPS}" | grep -q "@rpath/ZenzBackend.framework"; then
    if [[ ! -d "${FRAMEWORKS_DIR}/ZenzBackend.framework" ]]; then
        ZENZ_FW="$(find "${APP_DIR}/.build/artifacts" "${REPO_ROOT}/Packages/IMECore/.build/artifacts" \
            -path "*/ZenzBackend.xcframework/macos-*/ZenzBackend.framework" -type d 2>/dev/null | head -n 1 || true)"
        if [[ -z "${ZENZ_FW}" ]]; then
            echo "エラー: ZenzBackend.framework がリンクされていますが xcframework 内に見つかりません。" >&2
            exit 1
        fi
        ditto "${ZENZ_FW}" "${FRAMEWORKS_DIR}/ZenzBackend.framework"
    fi
fi

while IFS= read -r dylib_name; do
    [[ -z "${dylib_name}" ]] && continue
    if [[ -f "${BIN_DIR}/${dylib_name}" && ! -f "${FRAMEWORKS_DIR}/${dylib_name}" ]]; then
        cp "${BIN_DIR}/${dylib_name}" "${FRAMEWORKS_DIR}/${dylib_name}"
    fi
done < <(echo "${LINKED_DEPS}" | awk '/@rpath\/[^ ]+\.dylib/ { sub(/^@rpath\//, "", $1); print $1 }')

# Frameworks ディレクトリが空なら削除してバンドルを簡潔に保つ
if [[ -z "$(ls -A "${FRAMEWORKS_DIR}")" ]]; then
    rmdir "${FRAMEWORKS_DIR}"
fi

# LC_RPATH に @executable_path/../Frameworks が含まれることを保証
if ! otool -l "${MACOS_DIR}/${APP_NAME}" | grep -q "@executable_path/../Frameworks"; then
    install_name_tool -add_rpath "@executable_path/../Frameworks" "${MACOS_DIR}/${APP_NAME}"
fi

echo "==> アドホック署名を適用中..."
codesign --force --deep --sign - --entitlements "${ENTITLEMENTS_SRC}" "${STAGING_APP}"
codesign --verify --deep --strict "${STAGING_APP}"

echo "==> ${INSTALL_APP} へ配置中..."
mkdir -p "${INSTALL_DIR}"
rm -rf "${INSTALL_APP}"
ditto "${STAGING_APP}" "${INSTALL_APP}"
codesign --verify --deep --strict "${INSTALL_APP}"

echo "==> macOS へ入力ソースを登録中..."
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [[ -x "${LSREGISTER}" ]]; then
    "${LSREGISTER}" -f "${INSTALL_APP}"
fi

REGISTER_OUTPUT="$(swift - "${INSTALL_APP}" <<'EOF'
import Carbon
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("エラー: バンドルパスが指定されていません。\n", stderr)
    exit(1)
}

let appURL = URL(fileURLWithPath: CommandLine.arguments[1])
let status = TISRegisterInputSource(appURL as CFURL)
if status != noErr {
    fputs("警告: TISRegisterInputSource がエラーを返しました (OSStatus=\(status))\n", stderr)
}

let bundleID = Bundle(url: appURL)?.bundleIdentifier ?? ""
var registeredEntries: [String] = []

if !bundleID.isEmpty,
   let list = TISCreateInputSourceList(nil, true)?.takeRetainedValue() as? [TISInputSource] {
    for source in list {
        func readProperty(_ key: CFString) -> Any? {
            guard let ptr = TISGetInputSourceProperty(source, key) else { return nil }
            return Unmanaged<AnyObject>.fromOpaque(ptr).takeUnretainedValue()
        }
        let sourceID = readProperty(kTISPropertyInputSourceID) as? String ?? ""
        if sourceID == bundleID || sourceID.hasPrefix(bundleID + ".") {
            let name = readProperty(kTISPropertyLocalizedName) as? String ?? ""
            let languages = readProperty(kTISPropertyInputSourceLanguages) as? [String] ?? []
            registeredEntries.append("\(sourceID) (\(name), langs=\(languages.joined(separator: ",")))")
        }
    }
}

if registeredEntries.isEmpty {
    print("TIS 認識状況: 未検出（初回はログアウト／再ログインが必要な場合があります）")
} else {
    print("TIS 認識状況: 登録済み (\(registeredEntries.count)件)")
    for entry in registeredEntries {
        print("    - \(entry)")
    }
}
EOF
)"

echo "==> 既存の KotoType プロセスを再起動中..."
killall "${APP_NAME}" 2>/dev/null || true

echo ""
echo "完了しました:"
echo "  配置先: ${INSTALL_APP}"
echo "  同梱リソースバンドル:"
for b in "${COPIED_BUNDLES[@]}"; do
    echo "    - ${b}"
done
echo "  署名検証: OK"
echo "  ${REGISTER_OUTPUT}"
