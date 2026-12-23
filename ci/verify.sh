#!/bin/bash
set -euo pipefail
tmp="${RUNNER_TEMP:-$(mktemp -d)}"
xcrun --sdk macosx swiftc -swift-version 5 App/Core/*.swift Tests/main.swift -lsqlite3 -o "$tmp/integral-tests"
catalog=App/Resources/food_database.sqlite
test -s "$catalog"
"$tmp/integral-tests" "$catalog"
xcodebuild -quiet -project IntegralNutrition.xcodeproj -scheme IntegralNutrition -configuration Release \
    -derivedDataPath "$tmp/Derived" -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
app="$tmp/Derived/Build/Products/Release-iphoneos/IntegralNutrition.app"
test -x "$app/IntegralNutrition"
test -s "$app/Assets.car"
test "$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")" = com.zihnicankabukcu.integralnutrition
for i in 0 1; do
    test "$(plutil -extract UIDeviceFamily.$i raw "$app/Info.plist")" = "$((i+1))"
done
cmp "$catalog" "$app/food_database.sqlite"
echo "PASS: iPhone + iPad Release package"
