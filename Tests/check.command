#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -d Tests/Fixtures ]]; then
    export SHIYIN_SIGNED_FIXTURE="${SHIYIN_SIGNED_FIXTURE:-Tests/Fixtures/签名实测}"
    export SHIYIN_TITLE_FIXTURE="${SHIYIN_TITLE_FIXTURE:-Tests/Fixtures/2.1实测}"
fi
folder=$(mktemp -d)
trap 'rm -f "$folder/check"; rmdir "$folder"' EXIT
swiftc -swift-version 5 -parse-as-library Shiyin/Sources/{Document,SignerCheck,SigningKeys,Letter,Bitcoin,MainnetReview,Transport,ReceiptState}.swift Tests/Verify.swift Tests/KeyTests.swift -o "$folder/check"
"$folder/check" "$@"

