#!/bin/bash
set -euo pipefail
umask 077
[[ "${GITHUB_REPOSITORY}" == "zihnicankabukcu/Integral-Nutrition" && "${GITHUB_REF}" == refs/heads/main ]]
# Never release a stale commit while a newer revision is waiting for a runner.
head_sha=$(git ls-remote "https://github.com/$GITHUB_REPOSITORY.git" refs/heads/main | cut -f1)
if [[ "$head_sha" != "$GITHUB_SHA" ]]; then
    echo "::error::A newer commit is available. Upload skipped."
    exit 1
fi
if [[ -z "${ASC_ISSUER_ID:-}" || -z "${ASC_KEY_ID:-}" || -z "${ASC_PRIVATE_KEY:-}" ]]; then
    echo "::error::App Store Connect signing credentials are not configured for Integral Nutrition. Provide ASC_ISSUER_ID, ASC_KEY_ID and ASC_PRIVATE_KEY as protected Actions secrets."
    exit 1
fi
dir=$(mktemp -d "$RUNNER_TEMP/integral-release.XXXXXX")
trap 'rm -rf "$dir"' EXIT
key="$dir/signing.p8"
if [[ "$ASC_PRIVATE_KEY" == *'BEGIN PRIVATE KEY'* ]]; then
    printf '%s\n' "$ASC_PRIVATE_KEY" > "$key"
else
    printf '%s' "$ASC_PRIVATE_KEY" | base64 -D > "$key"
fi
unset ASC_PRIVATE_KEY
grep -q 'BEGIN PRIVATE KEY' "$key"
auth=(-allowProvisioningUpdates -authenticationKeyIssuerID "$ASC_ISSUER_ID" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyPath "$key")
number="$((GITHUB_RUN_NUMBER * 100 + GITHUB_RUN_ATTEMPT))"
archive="$dir/IntegralNutrition.xcarchive"
xcodebuild -quiet -project IntegralNutrition.xcodeproj -scheme IntegralNutrition -configuration Release \
    -destination 'generic/platform=iOS' -archivePath "$archive" CURRENT_PROJECT_VERSION="$number" \
    CODE_SIGNING_ALLOWED=NO archive
app="$archive/Products/Applications/IntegralNutrition.app"
test "$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")" = "com.zihnicankabukcu.integralnutrition"
test "$(plutil -extract testFlightInternalTestingOnly raw ci/ExportOptions.plist)" = true
xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist ci/ExportOptions.plist \
    -exportPath "$dir/upload" "${auth[@]}"
echo "Internal TestFlight upload accepted for build $number. Verify processing in App Store Connect." >> "$GITHUB_STEP_SUMMARY"
