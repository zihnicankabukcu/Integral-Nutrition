#!/bin/bash
set -euo pipefail
python3 ci/catalog_test.py
mkdir -p "$RUNNER_TEMP/SQLite3"
cat > "$RUNNER_TEMP/SQLite3/module.modulemap" <<'MODULE'
module SQLite3 [system] {
    header "/usr/include/sqlite3.h"
    link "sqlite3"
    export *
}
MODULE
swiftc -swift-version 5 -I "$RUNNER_TEMP/SQLite3" App/Core/*.swift Tests/main.swift -lsqlite3 -o "$RUNNER_TEMP/check"
"$RUNNER_TEMP/check" App/Resources/food_database.sqlite
