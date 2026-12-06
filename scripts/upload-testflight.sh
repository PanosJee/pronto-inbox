#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT_PATH="${ROOT_DIR}/apple/PaseoPronto.xcodeproj"
SCHEME="PaseoPronto"
LOCAL_SIGNING_XCCONFIG="${ROOT_DIR}/apple/LocalSigning.xcconfig"

read_local_signing_value() {
  local key="$1"
  if [[ -f "${LOCAL_SIGNING_XCCONFIG}" ]]; then
    /usr/bin/awk -F '=' -v k="${key}" '
      $0 ~ "^[[:space:]]*" k "[[:space:]]*=" {
        sub(/^[^=]*=[[:space:]]*/, "", $0)
        gsub(/[[:space:]]+$/, "", $0)
        print $0
        exit
      }
    ' "${LOCAL_SIGNING_XCCONFIG}"
  fi
}

usage() {
  cat <<'EOF'
Usage: scripts/upload-testflight.sh [options]

Build a Release iOS archive for PaseoPronto and (unless --archive-only is set)
export and upload it directly to App Store Connect / TestFlight using an
App Store Connect API key (.p8).

Options:
  --team-id <id>          Apple Developer Team ID (or ASC_TEAM_ID / LocalSigning.xcconfig)
  --bundle-id <prefix>    App Bundle ID / PRONTO_BUNDLE_PREFIX (widgets become <prefix>.widgets)
  --bundle-prefix <id>    Alias for --bundle-id (or PRONTO_BUNDLE_PREFIX)
  --app-group <group>     App Group ID (defaults to group.<bundle-id> when --bundle-id is set)
  --key-id <id>           App Store Connect API Key ID (or ASC_KEY_ID)
  --issuer-id <uuid>      App Store Connect Issuer ID (or ASC_ISSUER_ID)
  --key-path <path>       Path to AuthKey_<KEY_ID>.p8 (or ASC_KEY_PATH)
  --apns-env <env>        production (default), sandbox, or none
  --version <semver>      Override MARKETING_VERSION
  --build-number <int>    Override CURRENT_PROJECT_VERSION
  --archive-path <path>   Archive output path (default: .build/testflight/PaseoPronto.xcarchive)
  --export-path <path>    Export output path (default: .build/testflight/export)
  --derived-data <path>   DerivedData path (default: .build/testflight/DerivedData)
  --archive-only          Build and verify .xcarchive without exporting/uploading
  --unsigned              Build unsigned Release dry-run archive (implies --archive-only)
  -h, --help              Show this help message

Examples:
  # Unsigned Release .xcarchive dry-run:
  scripts/upload-testflight.sh --unsigned

  # Signed TestFlight upload with App Store Connect API key:
  scripts/upload-testflight.sh \
    --team-id YOUR_TEAM_ID \
    --bundle-id com.yourname.pronto \
    --key-id YOUR_KEY_ID \
    --issuer-id YOUR_ISSUER_UUID \
    --key-path ~/Downloads/AuthKey_YOUR_KEY_ID.p8
EOF
}

TEAM_ID="${ASC_TEAM_ID:-${DEVELOPMENT_TEAM:-$(read_local_signing_value DEVELOPMENT_TEAM || true)}}"
BUNDLE_PREFIX="${PRONTO_BUNDLE_PREFIX:-}"
APP_GROUP="${PRONTO_APP_GROUP:-}"
KEY_ID="${ASC_KEY_ID:-}"
ISSUER_ID="${ASC_ISSUER_ID:-}"
KEY_PATH="${ASC_KEY_PATH:-}"
APNS_ENV="production"
MARKETING_VERSION_OVERRIDE=""
BUILD_NUMBER_OVERRIDE=""
ARCHIVE_PATH="${ROOT_DIR}/.build/testflight/PaseoPronto.xcarchive"
EXPORT_PATH="${ROOT_DIR}/.build/testflight/export"
DERIVED_DATA_PATH="${ROOT_DIR}/.build/testflight/DerivedData"
ARCHIVE_ONLY=0
UNSIGNED=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --team-id)
      TEAM_ID="${2:?missing value for --team-id}"
      shift 2
      ;;
    --bundle-id|--bundle-prefix)
      BUNDLE_PREFIX="${2:?missing value for $1}"
      shift 2
      ;;
    --app-group)
      APP_GROUP="${2:?missing value for --app-group}"
      shift 2
      ;;
    --key-id)
      KEY_ID="${2:?missing value for --key-id}"
      shift 2
      ;;
    --issuer-id)
      ISSUER_ID="${2:?missing value for --issuer-id}"
      shift 2
      ;;
    --key-path)
      KEY_PATH="${2:?missing value for --key-path}"
      shift 2
      ;;
    --apns-env)
      APNS_ENV="${2:?missing value for --apns-env}"
      shift 2
      ;;
    --version)
      MARKETING_VERSION_OVERRIDE="${2:?missing value for --version}"
      shift 2
      ;;
    --build-number)
      BUILD_NUMBER_OVERRIDE="${2:?missing value for --build-number}"
      shift 2
      ;;
    --archive-path)
      ARCHIVE_PATH="${2:?missing value for --archive-path}"
      shift 2
      ;;
    --export-path)
      EXPORT_PATH="${2:?missing value for --export-path}"
      shift 2
      ;;
    --derived-data)
      DERIVED_DATA_PATH="${2:?missing value for --derived-data}"
      shift 2
      ;;
    --archive-only)
      ARCHIVE_ONLY=1
      shift
      ;;
    --unsigned)
      UNSIGNED=1
      ARCHIVE_ONLY=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

case "${APNS_ENV}" in
  production)
    APNS_CONDITION="PRONTO_APNS_PRODUCTION"
    ;;
  sandbox)
    APNS_CONDITION="PRONTO_APNS_SANDBOX"
    ;;
  none)
    APNS_CONDITION=""
    ;;
  *)
    echo "Invalid --apns-env '${APNS_ENV}'. Expected: production, sandbox, or none." >&2
    exit 2
    ;;
esac

if [[ -n "${BUNDLE_PREFIX}" && -z "${APP_GROUP}" ]]; then
  APP_GROUP="group.${BUNDLE_PREFIX}"
fi

ABS_KEY_PATH=""
if [[ -n "${KEY_PATH}" ]]; then
  if [[ ! -f "${KEY_PATH}" ]]; then
    echo "App Store Connect API key not found at: ${KEY_PATH}" >&2
    exit 1
  fi
  ABS_KEY_PATH="$(cd "$(dirname "${KEY_PATH}")" && pwd)/$(basename "${KEY_PATH}")"
fi

if [[ "${UNSIGNED}" -eq 0 && -z "${TEAM_ID}" ]]; then
  echo "Missing Apple Developer Team ID (--team-id or ASC_TEAM_ID)." >&2
  exit 1
fi

if [[ "${ARCHIVE_ONLY}" -eq 0 ]]; then
  if [[ -z "${KEY_ID}" || -z "${ISSUER_ID}" || -z "${ABS_KEY_PATH}" ]]; then
    echo "Signed TestFlight upload requires --key-id, --issuer-id, and --key-path (or ASC_KEY_ID / ASC_ISSUER_ID / ASC_KEY_PATH)." >&2
    exit 1
  fi
fi

mkdir -p "$(dirname "${ARCHIVE_PATH}")" "${DERIVED_DATA_PATH}"
rm -rf "${ARCHIVE_PATH}"

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/pronto-testflight.XXXXXX")"
cleanup() {
  rm -rf "${TMP_DIR}"
}
trap cleanup EXIT

ARCHIVE_ARGS=(
  -project "${PROJECT_PATH}"
  -scheme "${SCHEME}"
  -configuration Release
  -destination "generic/platform=iOS"
  -derivedDataPath "${DERIVED_DATA_PATH}"
  -archivePath "${ARCHIVE_PATH}"
)

if [[ -n "${TEAM_ID}" ]]; then
  ARCHIVE_ARGS+=("DEVELOPMENT_TEAM=${TEAM_ID}")
fi

if [[ -n "${BUNDLE_PREFIX}" ]]; then
  ARCHIVE_ARGS+=(
    "PRONTO_BUNDLE_PREFIX=${BUNDLE_PREFIX}"
    "PRONTO_WIDGET_BUNDLE_ID=${BUNDLE_PREFIX}.widgets"
  )
fi

if [[ -n "${APP_GROUP}" ]]; then
  ARCHIVE_ARGS+=("PRONTO_APP_GROUP=${APP_GROUP}")
fi

if [[ -n "${APNS_CONDITION}" ]]; then
  ARCHIVE_ARGS+=("SWIFT_ACTIVE_COMPILATION_CONDITIONS=${APNS_CONDITION}")
fi

if [[ -n "${MARKETING_VERSION_OVERRIDE}" ]]; then
  ARCHIVE_ARGS+=("MARKETING_VERSION=${MARKETING_VERSION_OVERRIDE}")
fi

if [[ -n "${BUILD_NUMBER_OVERRIDE}" ]]; then
  ARCHIVE_ARGS+=("CURRENT_PROJECT_VERSION=${BUILD_NUMBER_OVERRIDE}")
fi

if [[ "${UNSIGNED}" -eq 1 ]]; then
  ARCHIVE_ARGS+=("CODE_SIGNING_ALLOWED=NO")
else
  ARCHIVE_ARGS+=(
    "CODE_SIGN_STYLE=Automatic"
    "REGISTER_APP_GROUPS=YES"
    "PRONTO_APP_IOS_ENTITLEMENTS=PaseoProntoApp/App/PaseoPronto.iOS.Signed.entitlements"
    "PRONTO_WIDGET_IOS_ENTITLEMENTS=PaseoProntoWidgets/PaseoProntoWidgets.iOS.entitlements"
    -allowProvisioningUpdates
  )
  if [[ -n "${ABS_KEY_PATH}" && -n "${KEY_ID}" && -n "${ISSUER_ID}" ]]; then
    ARCHIVE_ARGS+=(
      -authenticationKeyPath "${ABS_KEY_PATH}"
      -authenticationKeyID "${KEY_ID}"
      -authenticationKeyIssuerID "${ISSUER_ID}"
    )
  fi
fi

echo "==> Archiving ${SCHEME} (Release, iOS)..."
xcodebuild "${ARCHIVE_ARGS[@]}" archive

APP_PLIST="${ARCHIVE_PATH}/Products/Applications/PaseoPronto.app/Info.plist"
WIDGET_PLIST="${ARCHIVE_PATH}/Products/Applications/PaseoPronto.app/PlugIns/PaseoProntoWidgets-iOS.appex/Info.plist"

if [[ ! -f "${APP_PLIST}" ]]; then
  echo "Expected app Info.plist missing in archive: ${APP_PLIST}" >&2
  exit 1
fi

if [[ ! -f "${WIDGET_PLIST}" ]]; then
  echo "Expected widget Info.plist missing in archive: ${WIDGET_PLIST}" >&2
  exit 1
fi

echo "==> Verified archive Info.plist metadata:"
for plist in "${APP_PLIST}" "${WIDGET_PLIST}"; do
  bundle_id="$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "${plist}")"
  min_os="$(/usr/libexec/PlistBuddy -c "Print :MinimumOSVersion" "${plist}")"
  short_ver="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "${plist}")"
  build_ver="$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "${plist}")"
  app_group="$(/usr/libexec/PlistBuddy -c "Print :ProntoAppGroupIdentifier" "${plist}")"
  echo "  - ${bundle_id}: MinimumOSVersion=${min_os}, Version=${short_ver} (${build_ver}), AppGroup=${app_group}"
done

encryption_flag="$(/usr/libexec/PlistBuddy -c "Print :ITSAppUsesNonExemptEncryption" "${APP_PLIST}")"
live_activities="$(/usr/libexec/PlistBuddy -c "Print :NSSupportsLiveActivities" "${APP_PLIST}")"
icon_name="$(/usr/libexec/PlistBuddy -c "Print :CFBundleIcons:CFBundlePrimaryIcon:CFBundleIconName" "${APP_PLIST}")"
echo "  - Compliance/Capabilities: ITSAppUsesNonExemptEncryption=${encryption_flag}, NSSupportsLiveActivities=${live_activities}, CFBundleIconName=${icon_name}"

if [[ "${ARCHIVE_ONLY}" -eq 1 ]]; then
  echo "==> Archive-only run completed: ${ARCHIVE_PATH}"
  exit 0
fi

EXPORT_OPTIONS_PLIST="${TMP_DIR}/ExportOptions.plist"
/usr/libexec/PlistBuddy \
  -c "Add :method string app-store-connect" \
  -c "Add :destination string upload" \
  -c "Add :signingStyle string automatic" \
  -c "Add :teamID string ${TEAM_ID}" \
  -c "Add :manageAppVersionAndBuildNumber bool true" \
  "${EXPORT_OPTIONS_PLIST}" >/dev/null

rm -rf "${EXPORT_PATH}"
mkdir -p "${EXPORT_PATH}"

echo "==> Exporting and uploading ${ARCHIVE_PATH} to App Store Connect / TestFlight..."
xcodebuild -exportArchive \
  -archivePath "${ARCHIVE_PATH}" \
  -exportPath "${EXPORT_PATH}" \
  -exportOptionsPlist "${EXPORT_OPTIONS_PLIST}" \
  -allowProvisioningUpdates \
  -authenticationKeyPath "${ABS_KEY_PATH}" \
  -authenticationKeyID "${KEY_ID}" \
  -authenticationKeyIssuerID "${ISSUER_ID}"

echo "==> TestFlight upload finished."
