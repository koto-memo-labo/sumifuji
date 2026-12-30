#!/usr/bin/env bash
set -euo pipefail

# SumiFuji.app を SwiftPM でビルド・バンドル組み立て・コード署名し、
# ~/Library/Input Methods/SumiFuji.app へ配置して再起動するスクリプト。
#
# コード署名の解決優先順位:
#   1. 環境変数 SUMIFUJI_CODESIGN_IDENTITY（明示指定・未検出時はエラー終了、"-" で明示アドホック）
#   2. キーチェーン上のデフォルト証明書 "SumiFuji Local Dev" の自動検出
#   3. 未検出時は従来のアドホック署名 ("-") へフォールバック

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
APP_DIR="${REPO_ROOT}/App"
APP_NAME="SumiFuji"
BUNDLE_NAME="${APP_NAME}.app"
INFO_PLIST_SRC="${APP_DIR}/Resources/Info.plist"
ENTITLEMENTS_SRC="${APP_DIR}/Resources/SumiFuji.entitlements"
ICON_GENERATOR="${SCRIPT_DIR}/generate_icons.sh"
ICON_MASTER_SRC="${APP_DIR}/Resources/sumifuji.png"
ICON_BUILD_DIR="${APP_DIR}/.build/icons"
SETTINGS_APP_NAME="SumiFujiSettings"
SETTINGS_BUNDLE_NAME="${SETTINGS_APP_NAME}.app"
SETTINGS_INFO_PLIST_SRC="${APP_DIR}/SettingsResources/Info.plist"
SETTINGS_ENTITLEMENTS_SRC="${APP_DIR}/SettingsResources/SumiFujiSettings.entitlements"
INSTALL_DIR="${HOME}/Library/Input Methods"
INSTALL_APP="${INSTALL_DIR}/${BUNDLE_NAME}"
INSTALL_STAGING_DIR="${INSTALL_DIR}/.${APP_NAME}.staging"
DEFAULT_CODESIGN_IDENTITY="SumiFuji Local Dev"

CONFIGURATION="release"
FORCE_REGISTER=0
NO_RELOAD=0

for arg in "$@"; do
    case "${arg}" in
        --debug)
            CONFIGURATION="debug"
            ;;
        --release)
            CONFIGURATION="release"
            ;;
        --register)
            FORCE_REGISTER=1
            ;;
        --no-reload)
            NO_RELOAD=1
            ;;
        -h|--help)
            echo "使い方: $0 [--release | --debug] [--register] [--no-reload]"
            echo ""
            echo "オプション:"
            echo "  --release    Release 構成でビルド（デフォルト）"
            echo "  --debug      Debug 構成でビルド"
            echo "  --register   既存登録がある場合も lsregister / TISRegisterInputSource を強制再実行"
            echo "  --no-reload  配置後の入力ソース自動リロード（TISSelectInputSource）をスキップ"
            echo ""
            echo "環境変数:"
            echo "  SUMIFUJI_CODESIGN_IDENTITY  使用するコード署名証明書名または SHA-1 ハッシュ（\"-\" でアドホック署名）"
            echo "                              未指定時は \"${DEFAULT_CODESIGN_IDENTITY}\" を自動検出し、なければアドホック署名へフォールバック"
            exit 0
            ;;
        *)
            echo "不明なオプションです: ${arg}" >&2
            echo "使い方: $0 [--release | --debug] [--register] [--no-reload]" >&2
            exit 1
            ;;
    esac
done

# キーチェーンの有効なコード署名証明書一覧から、証明書名の完全一致または SHA-1 ハッシュ一致を抽出する。
# 出力形式: "<40桁SHA-1>\t<証明書名>"（1件1行）
match_codesign_identities() {
    local target="$1"
    local identities_raw="$2"
    TARGET_IDENTITY="${target}" awk '
        /^[[:space:]]*[0-9]+\)[[:space:]]+[0-9A-Fa-f]{40}[[:space:]]+"/ {
            hash = toupper($2)
            name = $0
            sub(/^[^"]*"/, "", name)
            sub(/"[^"]*$/, "", name)
            target = ENVIRON["TARGET_IDENTITY"]
            if (name == target || hash == toupper(target)) {
                print hash "\t" name
            }
        }
    ' <<< "${identities_raw}"
}

resolve_codesign_identity() {
    local requested="${SUMIFUJI_CODESIGN_IDENTITY:-}"

    # 明示的に "-" が指定された場合はキーチェーン参照を省略してアドホック署名を行う。
    if [[ "${requested}" == "-" ]]; then
        SIGN_IDENTITY="-"
        SIGN_MODE="adhoc"
        SIGN_LABEL="アドホック署名 (-) [SUMIFUJI_CODESIGN_IDENTITY で明示指定]"
        SIGN_FALLBACK_NOTICE=""
        return 0
    fi

    local identities_raw=""
    local find_status=0
    identities_raw="$(security find-identity -v -p codesigning 2>&1)" || find_status=$?

    if [[ ${find_status} -ne 0 ]]; then
        if [[ -n "${requested}" ]]; then
            echo "エラー: コード署名証明書の検索（security find-identity）に失敗しました。" >&2
            echo "${identities_raw}" >&2
            exit 1
        fi
        SIGN_IDENTITY="-"
        SIGN_MODE="adhoc"
        SIGN_LABEL="アドホック署名 (-)"
        SIGN_FALLBACK_NOTICE="キーチェーン参照に失敗したためアドホック署名へフォールバックしました。キーチェーンアクセスでローカルのコード署名証明書 \"${DEFAULT_CODESIGN_IDENTITY}\" を作成すると再ビルド後もアクセシビリティ権限（TCC）が維持されます。"
        return 0
    fi

    local search_target=""
    local is_explicit=0
    if [[ -n "${requested}" ]]; then
        search_target="${requested}"
        is_explicit=1
    else
        search_target="${DEFAULT_CODESIGN_IDENTITY}"
        is_explicit=0
    fi

    local matched_output=""
    matched_output="$(match_codesign_identities "${search_target}" "${identities_raw}")"

    local matched_hashes=()
    local matched_names=()
    while IFS=$'\t' read -r hash name; do
        [[ -z "${hash}" ]] && continue
        matched_hashes+=("${hash}")
        matched_names+=("${name}")
    done <<< "${matched_output}"

    local match_count=${#matched_hashes[@]}

    if [[ ${match_count} -eq 1 ]]; then
        SIGN_IDENTITY="${matched_hashes[0]}"
        SIGN_MODE="fixed"
        if [[ ${is_explicit} -eq 1 ]]; then
            SIGN_LABEL="固定証明書 (\"${matched_names[0]}\", ${matched_hashes[0]}) [環境変数指定]"
        else
            SIGN_LABEL="固定証明書 (\"${matched_names[0]}\", ${matched_hashes[0]}) [自動検出]"
        fi
        SIGN_FALLBACK_NOTICE=""
        return 0
    fi

    if [[ ${match_count} -gt 1 ]]; then
        echo "エラー: コード署名証明書 \"${search_target}\" がキーチェーンに ${match_count} 件重複しています。" >&2
        echo "重複証明書を整理するか、以下のいずれかの SHA-1 ハッシュを SUMIFUJI_CODESIGN_IDENTITY に指定してください:" >&2
        local i=0
        while [[ ${i} -lt ${match_count} ]]; do
            echo "  - ${matched_hashes[${i}]} \"${matched_names[${i}]}\"" >&2
            i=$((i + 1))
        done
        exit 1
    fi

    if [[ ${is_explicit} -eq 1 ]]; then
        echo "エラー: 指定されたコード署名証明書 \"${requested}\" がキーチェーンに見つかりません。" >&2
        echo "有効な証明書一覧は \`security find-identity -v -p codesigning\` で確認できます。" >&2
        exit 1
    fi

    SIGN_IDENTITY="-"
    SIGN_MODE="adhoc"
    SIGN_LABEL="アドホック署名 (-) [フォールバック]"
    SIGN_FALLBACK_NOTICE="ローカル証明書 \"${DEFAULT_CODESIGN_IDENTITY}\" が見つからないためアドホック署名を使用します。キーチェーンアクセスで \"${DEFAULT_CODESIGN_IDENTITY}\"（コード署名用）を作成すると、再ビルド後もアクセシビリティ権限（TCC）が維持されます。"
}

SIGN_IDENTITY=""
SIGN_MODE=""
SIGN_LABEL=""
SIGN_FALLBACK_NOTICE=""
resolve_codesign_identity

echo "==> SumiFuji をビルド中 (${CONFIGURATION}, swiftbuild)..."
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

SETTINGS_EXECUTABLE_SRC="${BIN_DIR}/${SETTINGS_APP_NAME}"
if [[ ! -f "${SETTINGS_EXECUTABLE_SRC}" ]]; then
    echo "エラー: 設定アプリ実行バイナリが見つかりません: ${SETTINGS_EXECUTABLE_SRC}" >&2
    exit 1
fi

STAGING_APP="${APP_DIR}/.build/${BUNDLE_NAME}"
CONTENTS_DIR="${STAGING_APP}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
FRAMEWORKS_DIR="${CONTENTS_DIR}/Frameworks"
HELPERS_DIR="${CONTENTS_DIR}/Helpers"
SETTINGS_STAGING_APP="${HELPERS_DIR}/${SETTINGS_BUNDLE_NAME}"
SETTINGS_CONTENTS_DIR="${SETTINGS_STAGING_APP}/Contents"
SETTINGS_MACOS_DIR="${SETTINGS_CONTENTS_DIR}/MacOS"
SETTINGS_RESOURCES_DIR="${SETTINGS_CONTENTS_DIR}/Resources"

echo "==> ${BUNDLE_NAME} および ${SETTINGS_BUNDLE_NAME} バンドルを組み立て中..."
rm -rf "${STAGING_APP}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}" "${FRAMEWORKS_DIR}" "${SETTINGS_MACOS_DIR}" "${SETTINGS_RESOURCES_DIR}"

# 実行バイナリと Info.plist を配置
cp "${EXECUTABLE_SRC}" "${MACOS_DIR}/${APP_NAME}"
chmod +x "${MACOS_DIR}/${APP_NAME}"
cp "${INFO_PLIST_SRC}" "${CONTENTS_DIR}/Info.plist"

# 別プロセス設定アプリ（Contents/Helpers/SumiFujiSettings.app）を配置
cp "${SETTINGS_EXECUTABLE_SRC}" "${SETTINGS_MACOS_DIR}/${SETTINGS_APP_NAME}"
chmod +x "${SETTINGS_MACOS_DIR}/${SETTINGS_APP_NAME}"
cp "${SETTINGS_INFO_PLIST_SRC}" "${SETTINGS_CONTENTS_DIR}/Info.plist"

# アプリアイコン・メニューバーアイコンを生成して両バンドルへ配置（署名前に完了させる）
echo "==> アプリアイコン・メニューバーアイコンを生成中..."
"${ICON_GENERATOR}" "${ICON_MASTER_SRC}" "${ICON_BUILD_DIR}"
cp "${ICON_BUILD_DIR}/AppIcon.icns" "${RESOURCES_DIR}/AppIcon.icns"
cp "${ICON_BUILD_DIR}/MenuIcon.tiff" "${RESOURCES_DIR}/MenuIcon.tiff"
cp "${ICON_BUILD_DIR}/AppIcon.icns" "${SETTINGS_RESOURCES_DIR}/AppIcon.icns"

# SumiFujiSettings が ZenzBackend.framework をリンクしていないことを otool -L で検証
SETTINGS_LINKED_DEPS="$(otool -L "${SETTINGS_MACOS_DIR}/${SETTINGS_APP_NAME}")"
if echo "${SETTINGS_LINKED_DEPS}" | grep -q "ZenzBackend"; then
    echo "エラー: ${SETTINGS_APP_NAME} が ZenzBackend.framework をリンクしています。" >&2
    echo "${SETTINGS_LINKED_DEPS}" >&2
    exit 1
fi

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

# ビルド出力直下（swiftbuild）および PackageFrameworks 配下の動的フレームワークを同梱
COPIED_FRAMEWORKS=()
for fw in "${BIN_DIR}/"*.framework; do
    if [[ -d "${fw}" ]]; then
        fw_base="$(basename "${fw}")"
        ditto "${fw}" "${FRAMEWORKS_DIR}/${fw_base}"
        COPIED_FRAMEWORKS+=("${fw_base}")
    fi
done

if [[ -d "${BIN_DIR}/PackageFrameworks" ]]; then
    for fw in "${BIN_DIR}/PackageFrameworks/"*.framework; do
        if [[ -d "${fw}" ]]; then
            fw_base="$(basename "${fw}")"
            if [[ ! -d "${FRAMEWORKS_DIR}/${fw_base}" ]]; then
                ditto "${fw}" "${FRAMEWORKS_DIR}/${fw_base}"
                COPIED_FRAMEWORKS+=("${fw_base}")
            fi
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
        COPIED_FRAMEWORKS+=("ZenzBackend.framework")
    fi
    if [[ ! -f "${FRAMEWORKS_DIR}/ZenzBackend.framework/Versions/A/ZenzBackend" ]]; then
        echo "エラー: ZenzBackend.framework の実体バイナリが同梱されていません。" >&2
        exit 1
    fi
fi

while IFS= read -r dylib_name; do
    [[ -z "${dylib_name}" ]] && continue
    if [[ -f "${BIN_DIR}/${dylib_name}" && ! -f "${FRAMEWORKS_DIR}/${dylib_name}" ]]; then
        cp "${BIN_DIR}/${dylib_name}" "${FRAMEWORKS_DIR}/${dylib_name}"
        COPIED_FRAMEWORKS+=("${dylib_name}")
    fi
done < <(echo "${LINKED_DEPS}" | awk '/@rpath\/[^ ]+\.dylib/ { sub(/^@rpath\//, "", $1); print $1 }')

# Frameworks ディレクトリが空なら削除してバンドルを簡潔に保つ
if [[ -z "$(ls -A "${FRAMEWORKS_DIR}")" ]]; then
    rmdir "${FRAMEWORKS_DIR}"
fi

# LC_RPATH に @executable_path/../Frameworks が含まれることを保証
has_frameworks_rpath() {
    local binary="$1"
    otool -l "${binary}" | awk '
        /cmd LC_RPATH/ { in_rpath = 1; next }
        in_rpath && $1 == "path" { print $2; in_rpath = 0 }
    ' | grep -Fxq "@executable_path/../Frameworks"
}

if ! has_frameworks_rpath "${MACOS_DIR}/${APP_NAME}"; then
    install_name_tool -add_rpath "@executable_path/../Frameworks" "${MACOS_DIR}/${APP_NAME}"
fi

echo "==> コード署名を適用中 (${SIGN_LABEL})..."
if [[ -n "${SIGN_FALLBACK_NOTICE}" ]]; then
    echo "    案内: ${SIGN_FALLBACK_NOTICE}"
fi

# 1. 内側（Contents/Frameworks 配下の dylib / framework）をアプリ用 entitlements なしで先に署名する
if [[ -d "${FRAMEWORKS_DIR}" ]]; then
    for dylib in "${FRAMEWORKS_DIR}/"*.dylib; do
        if [[ -f "${dylib}" ]]; then
            codesign --force --sign "${SIGN_IDENTITY}" --timestamp=none "${dylib}"
        fi
    done
    for fw in "${FRAMEWORKS_DIR}/"*.framework; do
        if [[ -d "${fw}" ]]; then
            codesign --force --sign "${SIGN_IDENTITY}" --timestamp=none "${fw}"
        fi
    done
fi

# 2. 同梱ヘルパー設定アプリ（Contents/Helpers/SumiFujiSettings.app）を無通信 entitlements 付きで署名する
codesign --force --sign "${SIGN_IDENTITY}" --timestamp=none --entitlements "${SETTINGS_ENTITLEMENTS_SRC}" "${SETTINGS_STAGING_APP}"

# 3. 外側（SumiFuji.app 本体）を --deep なしで署名し、内側への entitlements 誤付与を防ぐ
codesign --force --sign "${SIGN_IDENTITY}" --timestamp=none --entitlements "${ENTITLEMENTS_SRC}" "${STAGING_APP}"

if [[ -d "${FRAMEWORKS_DIR}" ]]; then
    for fw in "${FRAMEWORKS_DIR}/"*.framework; do
        if [[ -d "${fw}" ]]; then
            codesign --verify --strict "${fw}"
        fi
    done
fi
codesign --verify --deep --strict "${SETTINGS_STAGING_APP}"
codesign --verify --deep --strict "${STAGING_APP}"

# Carbon / TextInputSources API を扱うインライン Swift ヘルパー
# サブコマンド:
#   prepare <bundle_id>
#   sync <app_path> <force_register:0|1> <lsregister_path>
#   reload <bundle_id> <previous_source_id> <was_sumifuji:true|false>
run_tis_helper() {
    swift - "$@" <<'EOF'
import Carbon
import Foundation

func readProperty(_ source: TISInputSource, _ key: CFString) -> Any? {
    guard let ptr = TISGetInputSourceProperty(source, key) else { return nil }
    return Unmanaged<AnyObject>.fromOpaque(ptr).takeUnretainedValue()
}

func sourceID(of source: TISInputSource) -> String {
    (readProperty(source, kTISPropertyInputSourceID) as? String) ?? ""
}

func isBoolProperty(_ source: TISInputSource, _ key: CFString) -> Bool {
    if let flag = readProperty(source, key) as? Bool {
        return flag
    }
    if let number = readProperty(source, key) as? NSNumber {
        return number.boolValue
    }
    return false
}

func isSumiFujiSourceID(_ id: String, bundleID: String) -> Bool {
    !bundleID.isEmpty && (id == bundleID || id.hasPrefix(bundleID + "."))
}

func allInputSources() -> [TISInputSource] {
    (TISCreateInputSourceList(nil, true)?.takeRetainedValue() as? [TISInputSource]) ?? []
}

func sumiFujiSources(bundleID: String) -> [TISInputSource] {
    let matched = allInputSources().filter { isSumiFujiSourceID(sourceID(of: $0), bundleID: bundleID) }
    // 親入力メソッド（bundleID）を先頭、その後に子入力モード（bundleID.*）の順に並べる。
    return matched.sorted { lhs, rhs in
        let lID = sourceID(of: lhs)
        let rID = sourceID(of: rhs)
        if lID == bundleID && rID != bundleID { return true }
        if rID == bundleID && lID != bundleID { return false }
        return lID < rID
    }
}

func pumpRunLoop(seconds: TimeInterval) {
    RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds))
}

func findFallbackEscapeSource(excluding bundleID: String) -> TISInputSource? {
    let preferredIDs = [
        "com.apple.keylayout.ABC",
        "com.apple.keylayout.US",
    ]
    let candidates = allInputSources().filter { source in
        let id = sourceID(of: source)
        guard !id.isEmpty, !isSumiFujiSourceID(id, bundleID: bundleID) else { return false }
        let category = (readProperty(source, kTISPropertyInputSourceCategory) as? String) ?? ""
        return category == (kTISCategoryKeyboardInputSource as String)
            && isBoolProperty(source, kTISPropertyInputSourceIsEnabled)
            && isBoolProperty(source, kTISPropertyInputSourceIsSelectCapable)
    }

    for preferred in preferredIDs {
        if let found = candidates.first(where: { sourceID(of: $0) == preferred }) {
            return found
        }
    }

    if let ascii = TISCopyCurrentASCIICapableKeyboardInputSource()?.takeRetainedValue() {
        let id = sourceID(of: ascii)
        if !id.isEmpty,
           !isSumiFujiSourceID(id, bundleID: bundleID),
           isBoolProperty(ascii, kTISPropertyInputSourceIsSelectCapable) {
            return ascii
        }
    }

    return candidates.first
}

let args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else {
    fputs("エラー: TIS ヘルパーのサブコマンドが指定されていません。\n", stderr)
    exit(1)
}

switch command {
case "prepare":
    let bundleID = args.count > 1 ? args[1] : ""
    var previousID = ""
    if let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() {
        previousID = sourceID(of: current)
    }
    let wasSumiFuji = isSumiFujiSourceID(previousID, bundleID: bundleID)
    var switchedAway = false
    var fallbackID = ""
    var warning = ""

    if wasSumiFuji {
        if let fallback = findFallbackEscapeSource(excluding: bundleID) {
            fallbackID = sourceID(of: fallback)
            let status = TISSelectInputSource(fallback)
            if status == noErr {
                switchedAway = true
                pumpRunLoop(seconds: 0.25)
            } else {
                warning = "一時退避に失敗しました (OSStatus=\(status))"
            }
        } else {
            warning = "一時退避用の別入力ソースが見つかりませんでした"
        }
    }

    print("PREVIOUS_SOURCE_ID=\(previousID)")
    print("WAS_SUMIFUJI=\(wasSumiFuji ? "true" : "false")")
    print("SWITCHED_AWAY=\(switchedAway ? "true" : "false")")
    print("FALLBACK_SOURCE_ID=\(fallbackID)")
    print("PREPARE_WARNING=\(warning)")

case "sync":
    guard args.count >= 4 else {
        fputs("エラー: sync の引数が不足しています。\n", stderr)
        exit(1)
    }
    let appPath = args[1]
    let forceRegister = (args[2] == "1")
    let lsregisterPath = args[3]
    let appURL = URL(fileURLWithPath: appPath)
    let bundleID = Bundle(url: appURL)?.bundleIdentifier ?? ""

    var sources = sumiFujiSources(bundleID: bundleID)
    let needsRegister = forceRegister || sources.isEmpty
    var registerAction = "既存登録を維持（TISRegisterInputSource スキップ）"

    if needsRegister {
        if FileManager.default.isExecutableFile(atPath: lsregisterPath) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: lsregisterPath)
            process.arguments = ["-f", appPath]
            try? process.run()
            process.waitUntilExit()
        }

        let regStatus = TISRegisterInputSource(appURL as CFURL)
        if regStatus != noErr {
            fputs("警告: TISRegisterInputSource がエラーを返しました (OSStatus=\(regStatus))\n", stderr)
        }
        pumpRunLoop(seconds: 0.25)
        sources = sumiFujiSources(bundleID: bundleID)
        registerAction = forceRegister
            ? "--register 指定により再登録を実行"
            : "未登録のため初回登録を実行"
    }

    // 親バンドル → 子モードの順で、無効なエントリがあれば明示的に有効化する。
    var enabledCount = 0
    for source in sources {
        let id = sourceID(of: source)
        let enableCapable = isBoolProperty(source, kTISPropertyInputSourceIsEnableCapable)
        let isEnabled = isBoolProperty(source, kTISPropertyInputSourceIsEnabled)
        if enableCapable && !isEnabled {
            let status = TISEnableInputSource(source)
            if status == noErr {
                enabledCount += 1
            } else {
                fputs("警告: TISEnableInputSource(\(id)) がエラーを返しました (OSStatus=\(status))\n", stderr)
            }
        }
    }

    if enabledCount > 0 {
        pumpRunLoop(seconds: 0.2)
        sources = sumiFujiSources(bundleID: bundleID)
    }

    if sources.isEmpty {
        print("TIS 認識状況: 未検出（\(registerAction)／初回はログアウト・再ログインが必要な場合があります）")
    } else {
        let enableNote = enabledCount > 0 ? "／\(enabledCount)件を明示的に有効化" : ""
        print("TIS 認識状況: 登録済み (\(sources.count)件, \(registerAction)\(enableNote))")
        for source in sources {
            let id = sourceID(of: source)
            let name = (readProperty(source, kTISPropertyLocalizedName) as? String) ?? ""
            let langs = (readProperty(source, kTISPropertyInputSourceLanguages) as? [String]) ?? []
            let enabled = isBoolProperty(source, kTISPropertyInputSourceIsEnabled)
            let selected = isBoolProperty(source, kTISPropertyInputSourceIsSelected)
            print("    - \(id) (\(name), langs=\(langs.joined(separator: ",")), enabled=\(enabled), selected=\(selected))")
        }
    }

case "reload":
    guard args.count >= 4 else {
        fputs("エラー: reload の引数が不足しています。\n", stderr)
        exit(1)
    }
    let bundleID = args[1]
    let previousID = args[2]
    let wasSumiFuji = (args[3] == "true")

    let sources = sumiFujiSources(bundleID: bundleID)
    let selectableMode = sources.first(where: {
        let id = sourceID(of: $0)
        return id.hasPrefix(bundleID + ".")
            && isBoolProperty($0, kTISPropertyInputSourceIsSelectCapable)
            && isBoolProperty($0, kTISPropertyInputSourceIsEnabled)
    }) ?? sources.first(where: {
        isBoolProperty($0, kTISPropertyInputSourceIsSelectCapable)
            && isBoolProperty($0, kTISPropertyInputSourceIsEnabled)
    })

    guard let targetMode = selectableMode else {
        print("自動リロード: スキップ（選択可能な有効 SumiFuji モードが見つかりません。メニューバーから手動で SumiFuji を選択してください）")
        exit(0)
    }

    pumpRunLoop(seconds: 0.3)
    let selectStatus = TISSelectInputSource(targetMode)
    if selectStatus != noErr {
        print("自動リロード: 未完了 (OSStatus=\(selectStatus))。メニューバーから別入力ソースへ切り替えた後、SumiFuji を選び直してください。")
        exit(0)
    }

    // 新しい SumiFuji プロセスが起動・接続確立するまで短時間待機する。
    pumpRunLoop(seconds: 0.5)

    if !wasSumiFuji && !previousID.isEmpty && !isSumiFujiSourceID(previousID, bundleID: bundleID) {
        if let previousSource = allInputSources().first(where: {
            sourceID(of: $0) == previousID
                && isBoolProperty($0, kTISPropertyInputSourceIsEnabled)
                && isBoolProperty($0, kTISPropertyInputSourceIsSelectCapable)
        }) {
            let restoreStatus = TISSelectInputSource(previousSource)
            pumpRunLoop(seconds: 0.2)
            if restoreStatus == noErr {
                print("自動リロード: OK（\(sourceID(of: targetMode)) を再読込後に元の入力ソース \"\(previousID)\" へ復元）")
            } else {
                print("自動リロード: SumiFuji へ切替済み（元の入力ソース \"\(previousID)\" への復元に失敗: OSStatus=\(restoreStatus)）")
            }
        } else {
            print("自動リロード: OK（\(sourceID(of: targetMode)) を再読込）")
        }
    } else {
        print("自動リロード: OK（\(sourceID(of: targetMode)) へ復帰）")
    }

default:
    fputs("エラー: 不明な TIS ヘルパーサブコマンドです: \(command)\n", stderr)
    exit(1)
}
EOF
}

stop_process() {
    local proc_name="$1"
    if ! pgrep -x "${proc_name}" >/dev/null 2>&1; then
        echo "    既存の ${proc_name} プロセスは起動していません。"
        return 0
    fi

    killall "${proc_name}" 2>/dev/null || true

    local waited=0
    while [[ ${waited} -lt 30 ]]; do
        if ! pgrep -x "${proc_name}" >/dev/null 2>&1; then
            echo "    既存の ${proc_name} プロセスを停止しました。"
            return 0
        fi
        sleep 0.1
        waited=$((waited + 1))
    done

    killall -9 "${proc_name}" 2>/dev/null || true
    waited=0
    while [[ ${waited} -lt 10 ]]; do
        if ! pgrep -x "${proc_name}" >/dev/null 2>&1; then
            echo "    既存の ${proc_name} プロセスを強制停止しました。"
            return 0
        fi
        sleep 0.1
        waited=$((waited + 1))
    done

    echo "    警告: 既存の ${proc_name} プロセスの終了を確認できませんでした。" >&2
}

BUNDLE_ID="$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "${STAGING_APP}/Contents/Info.plist" 2>/dev/null || echo "io.github.koto-memo-labo.inputmethod.SumiFuji")"

PREVIOUS_SOURCE_ID=""
WAS_SUMIFUJI="false"
SWITCHED_AWAY="false"
FALLBACK_SOURCE_ID=""
PREPARE_WARNING=""

if [[ ${NO_RELOAD} -eq 0 ]]; then
    echo "==> 配置前に入力ソース状態を確認・退避中..."
    PREPARE_OUTPUT="$(run_tis_helper prepare "${BUNDLE_ID}" 2>/dev/null || true)"
    while IFS='=' read -r key value; do
        case "${key}" in
            PREVIOUS_SOURCE_ID) PREVIOUS_SOURCE_ID="${value}" ;;
            WAS_SUMIFUJI) WAS_SUMIFUJI="${value}" ;;
            SWITCHED_AWAY) SWITCHED_AWAY="${value}" ;;
            FALLBACK_SOURCE_ID) FALLBACK_SOURCE_ID="${value}" ;;
            PREPARE_WARNING) PREPARE_WARNING="${value}" ;;
        esac
    done <<< "${PREPARE_OUTPUT}"

    if [[ "${SWITCHED_AWAY}" == "true" ]]; then
        echo "    SumiFuji が選択中のため一時的に \"${FALLBACK_SOURCE_ID}\" へ退避しました。"
    elif [[ -n "${PREPARE_WARNING}" ]]; then
        echo "    警告: ${PREPARE_WARNING}"
    fi
fi

echo "==> 配置前に既存の ${SETTINGS_APP_NAME} / ${APP_NAME} プロセスを停止中..."
stop_process "${SETTINGS_APP_NAME}"
stop_process "${APP_NAME}"

echo "==> ${INSTALL_APP} へ配置中（インプレース同期）..."
mkdir -p "${INSTALL_APP}"
rm -rf "${INSTALL_STAGING_DIR}"
rsync -a --delete "${STAGING_APP}/" "${INSTALL_APP}/"

# 配置後の署名・動的リンク（@rpath）健全性を検証
INSTALLED_EXECUTABLE="${INSTALL_APP}/Contents/MacOS/${APP_NAME}"
INSTALLED_FRAMEWORKS_DIR="${INSTALL_APP}/Contents/Frameworks"
INSTALLED_SETTINGS_APP="${INSTALL_APP}/Contents/Helpers/${SETTINGS_BUNDLE_NAME}"
INSTALLED_SETTINGS_EXECUTABLE="${INSTALLED_SETTINGS_APP}/Contents/MacOS/${SETTINGS_APP_NAME}"

if [[ -d "${INSTALLED_FRAMEWORKS_DIR}" ]]; then
    for fw in "${INSTALLED_FRAMEWORKS_DIR}/"*.framework; do
        if [[ -d "${fw}" ]]; then
            codesign --verify --strict "${fw}"
        fi
    done
fi
codesign --verify --deep --strict "${INSTALLED_SETTINGS_APP}"
codesign --verify --deep --strict "${INSTALL_APP}"

INSTALLED_SETTINGS_DEPS="$(otool -L "${INSTALLED_SETTINGS_EXECUTABLE}")"
if echo "${INSTALLED_SETTINGS_DEPS}" | grep -q "ZenzBackend"; then
    echo "エラー: 配置済み ${SETTINGS_APP_NAME} に ZenzBackend.framework がリンクされています。" >&2
    exit 1
fi
SETTINGS_LINK_STATUS="OK (ZenzBackend.framework 非リンク確認済み)"

if ! has_frameworks_rpath "${INSTALLED_EXECUTABLE}"; then
    echo "エラー: 配置済みバイナリの LC_RPATH に @executable_path/../Frameworks が含まれていません。" >&2
    exit 1
fi

INSTALLED_RPATH_DIRS="$(otool -l "${INSTALLED_EXECUTABLE}" | awk '
    /cmd LC_RPATH/ { in_rpath = 1; next }
    in_rpath && $1 == "path" { print $2; in_rpath = 0 }
')"

INSTALLED_RPATH_DEPS="$(otool -L "${INSTALLED_EXECUTABLE}" | awk '/@rpath\// { sub(/^@rpath\//, "", $1); print $1 }')"
while IFS= read -r rel_dep; do
    [[ -z "${rel_dep}" ]] && continue
    if [[ -e "${INSTALLED_FRAMEWORKS_DIR}/${rel_dep}" ]]; then
        continue
    fi
    # `/usr/lib/swift` 等のシステム LC_RPATH で解決される Swift 標準互換ライブラリ（libswift*.dylib）を許容
    resolved_via_system_rpath=0
    while IFS= read -r rpath_dir; do
        [[ -z "${rpath_dir}" ]] && continue
        case "${rpath_dir}" in
            /usr/lib/*|/System/Library/*)
                # dyld shared cache 上のシステムライブラリは実体のないシンボリックリンクとして存在するため -L も許容する
                if [[ -e "${rpath_dir}/${rel_dep}" || -L "${rpath_dir}/${rel_dep}" ]]; then
                    resolved_via_system_rpath=1
                    break
                fi
                ;;
        esac
    done <<< "${INSTALLED_RPATH_DIRS}"
    if [[ ${resolved_via_system_rpath} -eq 0 ]]; then
        echo "エラー: 実行バイナリの @rpath 依存が解決できません: @rpath/${rel_dep}" >&2
        exit 1
    fi
done <<< "${INSTALLED_RPATH_DEPS}"

if ! echo "${INSTALLED_RPATH_DEPS}" | grep -q "^ZenzBackend.framework/"; then
    echo "エラー: SumiFuji バイナリに @rpath/ZenzBackend.framework がリンクされていません。" >&2
    exit 1
fi
if [[ ! -f "${INSTALLED_FRAMEWORKS_DIR}/ZenzBackend.framework/Versions/A/ZenzBackend" ]]; then
    echo "エラー: 配置先に ZenzBackend.framework が同梱されていません。" >&2
    exit 1
fi
ZENZ_LINK_STATUS="OK (@rpath/ZenzBackend.framework → Contents/Frameworks/ZenzBackend.framework)"

DESIGNATED_REQ_RAW="$(codesign -dr - "${INSTALL_APP}" 2>&1 || true)"
DESIGNATED_REQ_LINE="$(printf '%s\n' "${DESIGNATED_REQ_RAW}" | awk '/^designated =>/ { print; exit }')"
if [[ -z "${DESIGNATED_REQ_LINE}" ]]; then
    DESIGNATED_REQ_LINE="(取得不可)"
fi

if [[ "${DESIGNATED_REQ_LINE}" == *"cdhash"* ]]; then
    CDHASH_STATUS="CDHash 依存（再ビルドで TCC 権限が失効する可能性あり）"
else
    CDHASH_STATUS="CDHash 非依存（再ビルド後も TCC 権限を維持可能）"
fi

echo "==> macOS 入力ソース（TIS）の登録・有効化を確認中..."
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
REGISTER_OUTPUT="$(run_tis_helper sync "${INSTALL_APP}" "${FORCE_REGISTER}" "${LSREGISTER}")"

RELOAD_OUTPUT="自動リロード: スキップ（--no-reload 指定）"
if [[ ${NO_RELOAD} -eq 0 ]]; then
    echo "==> 入力ソースを自動リロード中..."
    RELOAD_OUTPUT="$(run_tis_helper reload "${BUNDLE_ID}" "${PREVIOUS_SOURCE_ID}" "${WAS_SUMIFUJI}" || echo "自動リロード: スキップ（手動で SumiFuji を選択してください）")"
fi

NEW_PIDS=""
WAIT_PROC=0
while [[ ${WAIT_PROC} -lt 10 ]]; do
    NEW_PIDS="$(pgrep -x "${APP_NAME}" 2>/dev/null | tr '\n' ' ' | sed 's/[[:space:]]*$//' || true)"
    if [[ -n "${NEW_PIDS}" ]]; then
        break
    fi
    sleep 0.1
    WAIT_PROC=$((WAIT_PROC + 1))
done

if [[ -n "${NEW_PIDS}" ]]; then
    PROCESS_STATUS="起動済み (PID: ${NEW_PIDS})"
else
    PROCESS_STATUS="未起動（次に SumiFuji を選択したタイミングで自動起動します）"
fi

echo ""
echo "完了しました:"
echo "  配置先: ${INSTALL_APP}"
echo "  同梱リソースバンドル:"
for b in "${COPIED_BUNDLES[@]}"; do
    echo "    - ${b}"
done
if [[ ${#COPIED_FRAMEWORKS[@]} -gt 0 ]]; then
    echo "  同梱フレームワーク/ライブラリ:"
    for fw in "${COPIED_FRAMEWORKS[@]}"; do
        echo "    - ${fw}"
    done
fi
echo "  同梱ヘルパーアプリ: Contents/Helpers/${SETTINGS_BUNDLE_NAME}"
echo "  同梱アイコン: Contents/Resources/AppIcon.icns, Contents/Resources/MenuIcon.tiff, Contents/Helpers/${SETTINGS_BUNDLE_NAME}/Contents/Resources/AppIcon.icns"
echo "  動的リンク検証 (SumiFuji): ${ZENZ_LINK_STATUS}"
echo "  動的リンク検証 (SumiFujiSettings): ${SETTINGS_LINK_STATUS}"
echo "  LC_RPATH 検証: OK (@executable_path/../Frameworks)"
echo "  署名方式: ${SIGN_LABEL}"
echo "  署名検証: OK (codesign --verify --strict [Frameworks] + --deep --strict [SumiFujiSettings.app / SumiFuji.app])"
echo "  Designated Requirement: ${DESIGNATED_REQ_LINE}"
echo "  TCC 安定性: ${CDHASH_STATUS}"
if [[ -n "${SIGN_FALLBACK_NOTICE}" ]]; then
    echo "  案内: ${SIGN_FALLBACK_NOTICE}"
fi
echo "  ${REGISTER_OUTPUT}"
echo "  ${RELOAD_OUTPUT}"
echo "  プロセス稼働: ${PROCESS_STATUS}"
