#!/bin/bash
# Выпустить новую версию «VPN Бюро» в GitHub Releases — у всех она поставится сама (проверка раз в 6 часов).
#
#   bash publish.sh "что нового"                 — собрать, подписать и выложить релиз
#   bash publish.sh --local ПАПКА "что нового"   — ничего не выкладывать, сложить в папку (для проверки)
#
# В релиз уходят: VPN-Buro.zip (для людей), VPN-Buro-app-<версия>.zip (для самообновления),
# файлы движка (update.sh, xray, geoip.dat, geosite.dat — у людей скачиваются только изменившиеся),
# latest.json и его подпись latest.json.sig. Приложение читает
#   https://github.com/<REPO>/releases/latest/download/latest.json
# Номер сборки сам становится больше, чем в последнем релизе (src/Info.plist). Версию для людей
# (1.0 → 1.1) меняйте в src/Info.plist руками.
# Подписывает ключом tools/hubsign (см. там, где лежит) — без него приложение обновление не примет.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="${REPO:-iuhenio123-cloud/vpn-buro}"
B="$HOME/Library/Caches/vpn-buro-build"
TOOLS="$HOME/Library/Caches/vpn-buro-tools"
LOCAL=""
while [ $# -gt 0 ]; do
  case "$1" in
    --local) LOCAL="$2"; shift 2 ;;
    *) break ;;
  esac
done
NOTES="${1:-}"

mkdir -p "$TOOLS"
[ -x "$TOOLS/hubsign" ] || swiftc -O -o "$TOOLS/hubsign" "$HERE/tools/hubsign.swift"
PUB=$("$TOOLS/hubsign" pub)
grep -q "$PUB" "$HERE/src/updatekey.swift" || { echo "Ключ подписи не совпадает с тем, что вшит в приложение (src/updatekey.swift)"; exit 1; }
grep -q "github.com/$REPO/" "$HERE/src/updater.swift" || { echo "В src/updater.swift другой адрес обновлений, не $REPO"; exit 1; }

# 1. Номер сборки больше, чем в последнем релизе
PL="$HERE/src/Info.plist"
VER=$(plutil -extract CFBundleShortVersionString raw "$PL")
BUILD=$(plutil -extract CFBundleVersion raw "$PL")
RB=0
if [ -z "$LOCAL" ]; then
  RB=$(curl -sfL -m 25 "https://github.com/$REPO/releases/latest/download/latest.json" | python3 -c 'import sys,json; print(json.load(sys.stdin)["build"])' 2>/dev/null || echo 0)
fi
if [ "$BUILD" -le "$RB" ]; then
  BUILD=$((RB + 1))
  plutil -replace CFBundleVersion -string "$BUILD" "$PL"
fi
TAG="v$VER-b$BUILD"
echo "1/4 Сборка $VER ($BUILD), в последнем релизе сборка $RB"
OUTB=$(bash "$HERE/build.sh") || { echo "$OUTB"; echo "сборка не прошла"; exit 1; }
echo "$OUTB" | grep -E "движок|подпись|готово"
EN="$B/VPN Бюро.app/Contents/Resources/engine"

# 2. Что выкладываем
ST="$B/publish"; rm -rf "$ST"; mkdir -p "$ST"
DL="https://github.com/$REPO/releases/download/$TAG"
AZ="VPN-Buro-app-$VER-b$BUILD.zip"
(cd "$B" && ditto -c -k --norsrc --noextattr --noacl --keepParent "VPN Бюро.app" "$ST/$AZ")
cp "$HERE/dist/VPN-Buro.zip" "$ST/VPN-Buro.zip"
: > "$ST/engine.list"
for f in update.sh tun-helper.sh xray geoip.dat geosite.dat; do
  h=$(shasum -a 256 "$EN/$f" | cut -c1-64)
  n="engine-$f-${h:0:12}"
  cp "$EN/$f" "$ST/$n"
  echo "$f $DL/$n $h" >> "$ST/engine.list"
done
python3 - "$ST" "$AZ" "$VER" "$BUILD" "$NOTES" "$DL" <<'PY'
import sys, json, hashlib, os, datetime
st, z, ver, build, notes, dl = sys.argv[1:7]
h = hashlib.sha256(open(os.path.join(st, z), 'rb').read()).hexdigest()
eng = []
for line in open(os.path.join(st, 'engine.list')):
    n, u, s = line.split()
    eng.append({"name": n, "url": u, "sha256": s})
m = {"version": ver, "build": int(build), "date": datetime.datetime.now().strftime("%Y-%m-%d %H:%M"),
     "notes": notes, "app": {"url": dl + "/" + z, "sha256": h, "size": os.path.getsize(os.path.join(st, z))}, "engine": eng}
open(os.path.join(st, 'latest.json'), 'w').write(json.dumps(m, ensure_ascii=False, indent=1) + "\n")
PY
rm "$ST/engine.list"
"$TOOLS/hubsign" sign "$ST/latest.json" > "$ST/latest.json.sig"
"$TOOLS/hubsign" verify "$PUB" "$ST/latest.json" "$(cat "$ST/latest.json.sig")" > /dev/null
echo "2/4 Подписано: $AZ ($(du -h "$ST/$AZ" | cut -f1)), всего файлов: $(ls "$ST" | wc -l | tr -d ' ')"

if [ -n "$LOCAL" ]; then
  mkdir -p "$LOCAL"; cp "$ST"/* "$LOCAL/"
  echo "Сложено в $LOCAL (в GitHub не выкладывал)"; exit 0
fi

# 3. Релиз: сначала черновик со всеми файлами, потом публикация — никто не скачает половину.
gh release create "$TAG" --repo "$REPO" --draft --title "VPN Бюро $VER" \
  --notes "${NOTES:-Новая версия.}

Скачать: **VPN-Buro.zip** ниже. Как поставить — в README." "$ST"/*
gh release edit "$TAG" --repo "$REPO" --draft=false --latest
echo "3/4 Выложено: https://github.com/$REPO/releases/tag/$TAG"

# 4. Проверка снаружи: то, что отдаёт GitHub, и подпись сходится
CK=$(mktemp -d)
for i in 1 2 3 4 5 6; do
  curl -sfL -m 30 "https://github.com/$REPO/releases/latest/download/latest.json" -o "$CK/latest.json" && \
    grep -q "\"build\": $BUILD" "$CK/latest.json" && break
  sleep 5
done
curl -sfL -m 30 "https://github.com/$REPO/releases/latest/download/latest.json.sig" -o "$CK/sig"
"$TOOLS/hubsign" verify "$PUB" "$CK/latest.json" "$(cat "$CK/sig")"
curl -sfL -m 120 "$DL/$AZ" -o "$CK/app.zip"
[ "$(shasum -a 256 "$CK/app.zip" | cut -c1-64)" = "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["app"]["sha256"])' "$CK/latest.json")" ] \
  && echo "4/4 С GitHub скачивается, сумма сходится. У всех встанет $VER ($BUILD) в ближайшие 6 часов (или сразу — «Проверить сейчас»)."
rm -rf "$CK"
