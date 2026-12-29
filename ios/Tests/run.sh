#!/bin/sh
# Compiles the app's logic and runs the tests (macOS with Xcode)
set -e
cd "$(dirname "$0")/.."
swiftc -swift-version 5 -o "${TMPDIR:-/tmp}/jarvis-tests" RayBanClaude/Core/*.swift Tests/main.swift
"${TMPDIR:-/tmp}/jarvis-tests"
