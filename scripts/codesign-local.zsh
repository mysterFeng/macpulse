#!/bin/zsh
set -euo pipefail

if [[ $# -ne 2 ]]; then
  print -u2 -r -- "Usage: $0 <target> <identifier>"
  exit 2
fi

TARGET="$1"
IDENT="$2"

if [[ -n "${MACPULSE_SIGN_IDENTITY:-}" ]]; then
  IDENTITY="$MACPULSE_SIGN_IDENTITY"
else
  IDENTITY="-"
fi

codesign -f -s "$IDENTITY" --identifier "$IDENT" "$TARGET"
