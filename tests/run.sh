#!/bin/sh
# Build and run the tests (no iPod needed). Build the app first with ./build.sh.
set -e
cd "$(dirname "$0")/.."
OUT="$(mktemp -d)/selftest"
swiftc -O -swift-version 5 -parse-as-library -o "$OUT" Sources/ITunesDB.swift Sources/PhaseLibrary.swift Sources/Engine.swift tests/SelfTest.swift
PHASE_SYNC_HELPER="$PWD/build/Phase (iPod Game) Playlist Fixer.app/Contents/Resources/phase_analyze" "$OUT"
