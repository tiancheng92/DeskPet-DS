#!/bin/sh
set -eu

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/security" <<'MOCK'
#!/bin/sh
cat "$MOCK_IDENTITIES"
MOCK
chmod +x "$tmp/security"
PATH="$tmp:$PATH"
export MOCK_IDENTITIES="$tmp/identities"
stamp="$tmp/build/signer"
first=1111111111111111111111111111111111111111
second=2222222222222222222222222222222222222222
pick() { sh Scripts/select-signing-identity.sh "$stamp" "$1"; }

: > "$MOCK_IDENTITIES"
pick auto
test "$(cat "$stamp")" = -
printf '  1) %s "Apple Development: Example A"\n' "$first" > "$MOCK_IDENTITIES"
pick auto
test "$(cat "$stamp")" = "$first"
printf '  2) %s "Apple Development: Example B"\n' "$second" >> "$MOCK_IDENTITIES"
pick auto
test "$(cat "$stamp")" = "$first"
if sh Scripts/select-signing-identity.sh "$tmp/undecided" auto 2>/dev/null; then exit 1; fi
pick "$second"
: > "$MOCK_IDENTITIES"
if pick auto 2>/dev/null; then exit 1; fi
test "$(cat "$stamp")" = "$second"
printf '  1) %s "Blue Whale DeskPet Local Signing" (CSSMERR_TP_NOT_TRUSTED)\n' "$first" > "$MOCK_IDENTITIES"
sh Scripts/select-signing-identity.sh "$tmp/local" auto
test "$(cat "$tmp/local")" = "$first"
printf '  1) %s "Blue Whale DeskPet Local Signing" (CSSMERR_TP_CERT_EXPIRED)\n' "$first" > "$MOCK_IDENTITIES"
if sh Scripts/select-signing-identity.sh "$tmp/local" auto 2>/dev/null; then exit 1; fi
echo "通过：专用自签证书、自动选证书、多证书选择、固定签名身份、证书缺失时保留原选择。"
