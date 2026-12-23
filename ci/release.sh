#!/bin/bash
set +x
set -euo pipefail
umask 077

fail() {
    echo "::error::$1" >&2
    exit 1
}

[[ "$GITHUB_REPOSITORY" == "zihnicankabukcu/Integral-Nutrition" && "$GITHUB_REF" == refs/heads/main ]] ||
    fail "Releases are restricted to Integral Nutrition main."

# Keep secrets in shell variables only. In particular, xcodebuild archive must
# not inherit the P12, its password, the profile or the App Store Connect key.
for var in IOS_DISTRIBUTION_P12 IOS_P12_PASSWORD IOS_APPSTORE_PROFILE ASC_KEY_ID ASC_ISSUER_ID ASC_PRIVATE_KEY; do
    [[ -n "${!var:-}" ]] || fail "Missing protected testflight environment secret: $var."
    export -n "$var"
done

check_revision() {
    local head_sha
    head_sha=$(git ls-remote --exit-code "https://github.com/$GITHUB_REPOSITORY.git" refs/heads/main | cut -f1)
    [[ "$head_sha" == "$GITHUB_SHA" && "$(git rev-parse HEAD)" == "$GITHUB_SHA" ]] ||
        fail "This revision is no longer the current main. Upload skipped."
}
check_revision

team=Q67D2ZZ94B
bundle=com.zihnicankabukcu.integralnutrition
dir=$(mktemp -d "$RUNNER_TEMP/integral-release.XXXXXX")
keychain="$dir/integral.keychain-db"
installed_profile=
changed_search_list=false
original_keychains=()
cleanup() {
    set +e
    [[ -z "$installed_profile" ]] || rm -f "$installed_profile"
    if [[ "$changed_search_list" == true ]]; then
        security list-keychains -d user -s "${original_keychains[@]}"
    fi
    security delete-keychain "$keychain" >/dev/null 2>&1 || true
    rm -rf "$dir"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

printf '%s' "$IOS_DISTRIBUTION_P12" | base64 -D > "$dir/distribution.p12"
printf '%s' "$IOS_APPSTORE_PROFILE" | base64 -D > "$dir/app.mobileprovision"
unset IOS_DISTRIBUTION_P12 IOS_APPSTORE_PROFILE
security cms -D -i "$dir/app.mobileprovision" -o "$dir/profile.plist"

# Restrict signing to the temporary keychain and restore the original search
# list even if archive/export fails. Never grant universal private-key access.
security list-keychains -d user > "$dir/keychains"
while IFS= read -r item; do
    item=${item#*\"}
    item=${item%\"*}
    [[ -z "$item" ]] || original_keychains+=("$item")
done < "$dir/keychains"
[[ ${#original_keychains[@]} -gt 0 ]] || fail "Could not determine the original keychain search list."
kc_password=$(openssl rand -hex 32)
security create-keychain -p "$kc_password" "$keychain"
changed_search_list=true
security set-keychain-settings -lut 3600 "$keychain"
security unlock-keychain -p "$kc_password" "$keychain"
security import "$dir/distribution.p12" -k "$keychain" -f pkcs12 -P "$IOS_P12_PASSWORD" \
    -T /usr/bin/codesign -T /usr/bin/security >/dev/null
unset IOS_P12_PASSWORD
rm -f "$dir/distribution.p12"
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$kc_password" "$keychain" >/dev/null
unset kc_password
security list-keychains -d user -s "$keychain"
security find-identity -v -p codesigning "$keychain" > "$dir/identities"

# Match a currently valid Apple Distribution identity (including its private
# key) to the DER certificate embedded in the exact App Store profile.
selection=$(python3 - "$dir" "$team" "$bundle" <<'PY'
import datetime
import hashlib
import pathlib
import plistlib
import re
import sys
import uuid

directory, team, bundle = sys.argv[1:]
root = pathlib.Path(directory)
profile = plistlib.loads((root / "profile.plist").read_bytes())
options = plistlib.loads(pathlib.Path("ci/ExportOptions.plist").read_bytes())
entitlements = profile.get("Entitlements", {})
name = "Integral Nutrition TestFlight"
now = datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)

def require(valid, message):
    if not valid:
        sys.exit("::error::" + message)

require(profile.get("Name") == name and "iOS" in profile.get("Platform", []),
        "Expected the Integral Nutrition TestFlight iOS profile.")
require(profile.get("TeamIdentifier") == [team]
        and entitlements.get("com.apple.developer.team-identifier") == team
        and entitlements.get("application-identifier") == team + "." + bundle,
        "Profile team or application identifier mismatch.")
require(profile["CreationDate"] <= now < profile["ExpirationDate"],
        "The provisioning profile is not currently valid.")
require(not profile.get("ProvisionedDevices") and not profile.get("ProvisionsAllDevices")
        and entitlements.get("get-task-allow") is False
        and entitlements.get("beta-reports-active") is True,
        "An App Store Connect distribution profile is required.")
require(entitlements.get("com.apple.developer.healthkit") is True, "HealthKit permission missing.")
container = "iCloud." + bundle
for capability in ["icloud-container-identifiers", "ubiquity-container-identifiers"]:
    require(entitlements.get("com.apple.developer." + capability) == [container],
            "The installed profile must cover the Integral iCloud container.")
services = entitlements.get("com.apple.developer.icloud-services", [])
require(services == "*" or "CloudDocuments" in services,
        "The installed profile must enable iCloud Drive documents.")
profile_id = profile["UUID"]
require(str(uuid.UUID(profile_id)).upper() == profile_id.upper(), "Invalid profile UUID.")
identities = (root / "identities").read_text()
valid_ids = set(re.findall(r'\b([0-9A-Fa-f]{40})\s+"Apple Distribution:[^"]*\('
                           + re.escape(team) + r'\)"', identities))
profile_ids = {hashlib.sha1(cert).hexdigest().upper() for cert in profile["DeveloperCertificates"]}
matches = {s.upper() for s in valid_ids} & profile_ids
require(len(matches) == 1, "Expected one valid Apple Distribution identity matching this profile.")
identity = matches.pop()
require(options.get("method") == "app-store-connect" and options.get("destination") == "upload"
        and options.get("teamID") == team and options.get("signingStyle") == "manual"
        and options.get("testFlightInternalTestingOnly") is True
        and options.get("signingCertificate") == "Apple Distribution"
        and options.get("provisioningProfiles") == {bundle: name},
        "Refusing export outside the manual internal-only configuration.")
options["signingCertificate"] = identity
options["provisioningProfiles"][bundle] = profile_id
(root / "ExportOptions.plist").write_bytes(plistlib.dumps(options))
print(profile_id, identity)
PY
)
read -r profile_id identity <<< "$selection"
profiles="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
mkdir -p "$profiles"
profile_path="$profiles/$profile_id.mobileprovision"
[[ ! -e "$profile_path" && ! -L "$profile_path" ]] || fail "Refusing to overwrite an installed profile."
installed_profile="$profile_path"
cp "$dir/app.mobileprovision" "$installed_profile"

number="$((GITHUB_RUN_NUMBER * 100 + GITHUB_RUN_ATTEMPT))"
archive="$dir/IntegralNutrition.xcarchive"
xcodebuild -quiet -project IntegralNutrition.xcodeproj -scheme IntegralNutrition -configuration Release \
    -destination 'generic/platform=iOS' -archivePath "$archive" CURRENT_PROJECT_VERSION="$number" \
    DEVELOPMENT_TEAM="$team" CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$identity" \
    PROVISIONING_PROFILE_SPECIFIER="$profile_id" archive
app="$archive/Products/Applications/IntegralNutrition.app"
codesign --verify --strict "$app"
codesign --display --entitlements - --xml "$app" | plutil -convert xml1 -o - - > "$dir/signed.plist"
python3 - "$dir/signed.plist" <<'END'
import plistlib,sys
signed = plistlib.load(open(sys.argv[1],'rb'))
for key,value in plistlib.load(open('Config/Integral.entitlements','rb')).items():
    assert signed.get(key) == value, key
print("PASS: Integral signed HealthKit and iCloud Drive permissions")
END
[[ "$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")" == "$bundle" ]] || fail "Archived app identifier mismatch."
[[ "$(plutil -extract CFBundleVersion raw "$app/Info.plist")" == "$number" ]] || fail "Unexpected build number."
security cms -D -i "$app/embedded.mobileprovision" -o "$dir/embedded.plist"
[[ "$(plutil -extract UUID raw "$dir/embedded.plist")" == "$profile_id" ]] || fail "Archive used a different profile."
[[ "$(plutil -extract testFlightInternalTestingOnly raw "$dir/ExportOptions.plist")" == true ]] || fail "Internal-only export required."
check_revision

# App Store Connect authentication is needed only for the final upload.
key="$dir/AuthKey.p8"
if [[ "$ASC_PRIVATE_KEY" == *'BEGIN PRIVATE KEY'* ]]; then
    printf '%s\n' "$ASC_PRIVATE_KEY" > "$key"
else
    printf '%s' "$ASC_PRIVATE_KEY" | base64 -D > "$key"
fi
unset ASC_PRIVATE_KEY
grep -q 'BEGIN PRIVATE KEY' "$key" || fail "Invalid App Store Connect private key format."
xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$dir/ExportOptions.plist" \
    -exportPath "$dir/upload" -allowProvisioningUpdates -authenticationKeyIssuerID "$ASC_ISSUER_ID" \
    -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyPath "$key"
echo "Internal TestFlight upload accepted for build $number. Verify processing in App Store Connect." >> "$GITHUB_STEP_SUMMARY"
