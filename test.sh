#!/bin/zsh
# Core tests and editor tests, side by side.
cd "$(dirname "$0")" && mkdir -p build
source ./env.sh
(cd core && cargo test --lib --quiet 2>&1 | grep -E "test result|panicked|error") & CORE=$!
(cd core && cargo build --release --quiet)
swiftc -O -wmo -num-threads 4 -swift-version 5 -target arm64-apple-macosx26.0 -import-objc-header app/mica.h \
  $(ls app/Sources/*.swift | grep -v main.swift) app/Tests/main.swift core/target/release/libmica_core.a -o build/tests && build/tests
R=$?
wait $CORE && exit $R
