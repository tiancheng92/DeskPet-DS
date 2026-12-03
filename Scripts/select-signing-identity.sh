#!/bin/sh
set -eu

stamp=$1
wanted=$2
previous=$(cat "$stamp" 2>/dev/null || true)
if [ "$wanted" = auto ] && [ -n "$previous" ] && [ "$previous" != - ]; then
    wanted=$previous
fi

if [ "$wanted" = - ]; then
    identity=-
else
    identities=$(security find-identity -p codesigning)
    matches=$(printf '%s\n' "$identities" | awk -F '"' -v wanted="$wanted" '
        NF >= 3 {
            split($1, fields, " ")
            hash = fields[2]
            local_cert = ($2 == "Blue Whale DeskPet Local Signing")
            if ($3 !~ /^[[:space:]]*$/ && !(local_cert && $3 ~ /^[[:space:]]*[(]CSSMERR_TP_NOT_TRUSTED[)][[:space:]]*$/)) next
            if ((wanted == "auto" && ($2 ~ /^Apple Development:/ || local_cert)) ||
                $2 == wanted || toupper(wanted) == hash) print hash
        }' | sort -u)
    set -- $matches
    case $# in
        1) identity=$1 ;;
        0) if [ "$wanted" != auto ]; then
               echo "蓝色大肥鱼找不到选用的签名证书。请检查本机代码签名证书，或用 SIGNING_IDENTITY 指定有效证书。" >&2
               exit 1
           fi
           identity=- ;;
        *) echo "检测到多个开发证书。请用 make SIGNING_IDENTITY=证书指纹 build 选择一次。" >&2
           exit 1 ;;
    esac
fi

if [ "$previous" != "$identity" ]; then
    mkdir -p "$(dirname "$stamp")"
    tmp=$(mktemp "${stamp}.XXXXXX")
    trap 'rm -f "$tmp"' EXIT
    printf '%s\n' "$identity" > "$tmp"
    mv -f "$tmp" "$stamp"
fi
