#!/bin/bash
# Движок для приложения: официальные сборки Xray-core (github.com/XTLS/Xray-core) для Intel и Apple,
# сверка SHA-256 по их файлам .dgst, склейка в один «универсальный» файл (Rosetta не нужен).
# geoip.dat и geosite.dat — из того же архива Xray; какие из них кладутся в приложение, решает build.sh (GEO_TAG).
#
#   bash tools/fetch-engine.sh [версия, например v26.11.9]   — по умолчанию последняя
# Результат: ~/Library/Caches/vpn-buro-engine/<версия>/ (xray, geoip.dat, geosite.dat, LICENSE-Xray, VERSION)
# и ссылка ~/Library/Caches/vpn-buro-engine/current на неё. Печатает путь к папке.
set -euo pipefail
ROOT="$HOME/Library/Caches/vpn-buro-engine"
TAG="${1:-$(curl -fsSL -m 30 https://api.github.com/repos/XTLS/Xray-core/releases/latest | python3 -c 'import sys,json; print(json.load(sys.stdin)["tag_name"])')}"
OUT="$ROOT/$TAG"
if [ -x "$OUT/xray" ] && [ -f "$OUT/geosite.dat" ]; then ln -sfn "$OUT" "$ROOT/current"; echo "$OUT"; exit 0; fi
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
U="https://github.com/XTLS/Xray-core/releases/download/$TAG"
for a in 64 arm64-v8a; do
  Z="Xray-macos-$a.zip"
  curl -fsSL -m 300 "$U/$Z" -o "$T/$Z"
  curl -fsSL -m 60 "$U/$Z.dgst" -o "$T/$Z.dgst"
  WANT=$(grep -i 'SHA2-256' "$T/$Z.dgst" | head -1 | awk -F'= *' '{print $2}' | tr -d ' \r')
  GOT=$(shasum -a 256 "$T/$Z" | cut -c1-64)
  [ -n "$WANT" ] && [ "$WANT" = "$GOT" ] || { echo "сумма $Z не сошлась" >&2; exit 1; }
  mkdir -p "$T/$a"; (cd "$T/$a" && unzip -q "../$Z")
done
mkdir -p "$OUT.tmp"
lipo -create "$T/64/xray" "$T/arm64-v8a/xray" -output "$OUT.tmp/xray"
chmod 755 "$OUT.tmp/xray"
cp "$T/64/geoip.dat" "$T/64/geosite.dat" "$OUT.tmp/"
cp "$T/64/LICENSE" "$OUT.tmp/LICENSE-Xray"
echo "$TAG" > "$OUT.tmp/VERSION"
lipo -archs "$OUT.tmp/xray" | grep -q x86_64 && lipo -archs "$OUT.tmp/xray" | grep -q arm64
rm -rf "$OUT"; mv "$OUT.tmp" "$OUT"
ln -sfn "$OUT" "$ROOT/current"
echo "$OUT"
