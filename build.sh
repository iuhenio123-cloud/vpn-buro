#!/bin/bash
# Сборка «VPN Бюро.app» (Intel + Apple, macOS 12+) с движком внутри и архива для людей.
# Собираем вне iCloud (~/Library/Caches): в ~/Documents iCloud выгружает файлы и ломает codesign.
# Движок — официальный Xray-core (tools/fetch-engine.sh); свой путь: ENGINE_SRC=папка bash build.sh.
# Результат: dist/VPN-Buro.zip (приложение + «Как поставить.txt» + лицензии).
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
B="$HOME/Library/Caches/vpn-buro-build"
APP="$B/VPN Бюро.app"
# Xray v26.7.28 — последний выпуск, который запускается на macOS 12 (собран на Go 1.26; с v26.9.9 нужен macOS 13).
# В нём уже есть маршруты и шлюз TUN на macOS (режим «весь трафик»). Новее ставить, только если отказаться от macOS 12.
# geoip.dat и geosite.dat — из архива более нового Xray (GEO_TAG): там они от XTLS/Xray-rules-dat (данные IPinfo,
# см. THIRD-PARTY.txt), а в архивах до v26.10 — от другого проекта, на данных MaxMind. Формат у них общий.
GEO_SRC="${GEO_SRC:-$(bash "$HERE/tools/fetch-engine.sh" "${GEO_TAG:-v26.11.9}")}"
ENGINE_SRC="${ENGINE_SRC:-$(bash "$HERE/tools/fetch-engine.sh" "${XRAY_TAG:-v26.7.28}")}"
GV=$(cat "$GEO_SRC/VERSION" 2>/dev/null || echo "?")
XV=$(cat "$ENGINE_SRC/VERSION" 2>/dev/null || echo "?")
rm -rf "$B"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# -runtime-compatibility-version none: в CommandLineTools на macOS 27 нет Intel-версий библиотек совместимости;
# они нужны только для async/await и variadic generics, которых тут нет.
for a in x86_64 arm64; do
  swiftc -O -swift-version 5 -runtime-compatibility-version none -target $a-apple-macos12.0 -o "$B/hub-$a" "$HERE/src"/*.swift
done
lipo -create "$B/hub-x86_64" "$B/hub-arm64" -output "$APP/Contents/MacOS/VPN-Buro"
strip -x "$APP/Contents/MacOS/VPN-Buro" 2>/dev/null || true
cp "$HERE/src/Info.plist" "$APP/Contents/Info.plist"
[ -f "$HERE/src/AppIcon.icns" ] && cp "$HERE/src/AppIcon.icns" "$APP/Contents/Resources/"
mkdir -p "$APP/Contents/Resources/server" && cp "$HERE/server/server-setup.sh" "$APP/Contents/Resources/server/"   # «Свой сервер»
EN="$APP/Contents/Resources/engine"; mkdir -p "$EN"
cp "$ENGINE_SRC/xray" "$GEO_SRC/geoip.dat" "$GEO_SRC/geosite.dat" "$ENGINE_SRC/LICENSE-Xray" \
   "$HERE/engine/update.sh" "$HERE/engine/proxy-guard-install.sh" "$HERE/engine/tun-helper.sh" "$EN/"
sed -e "s/{XRAY_VERSION}/$XV/g" -e "s/{GEO_VERSION}/$GV/g" "$HERE/THIRD-PARTY.txt" > "$EN/THIRD-PARTY.txt"
chmod 755 "$EN/xray" "$EN/update.sh" "$EN/tun-helper.sh"
# Обещаем macOS 12: движок, который на ней не запустится, в сборку не пускаем.
for a in x86_64 arm64; do
  m=$(vtool -arch $a -show-build "$EN/xray" | awk '/minos/{print $2}')
  [ "${m%%.*}" -le 12 ] || { echo "Xray $XV ($a) требует macOS $m, а приложение обещает 12 — возьмите XRAY_TAG не новее v26.7.28"; exit 1; }
done
echo "движок внутри: Xray $XV ($(du -sh "$EN" | cut -f1))"
codesign --force --sign - --timestamp=none "$APP"
codesign --verify --strict "$APP" && echo "подпись ок"
vtool -show-build "$APP/Contents/MacOS/VPN-Buro" | grep -E 'architecture|minos'

# Архив для людей: приложение, памятка и лицензии. Пакуем без служебных меток.
PK="$B/VPN-Buro"
mkdir -p "$PK"
ditto "$APP" "$PK/VPN Бюро.app"
cp "$HERE/КАК-ПОСТАВИТЬ.txt" "$PK/Как поставить.txt"
cp "$EN/THIRD-PARTY.txt" "$EN/LICENSE-Xray" "$PK/"
rm -rf "$HERE/dist"; mkdir -p "$HERE/dist"
(cd "$B" && ditto -c -k --norsrc --noextattr --noacl --keepParent VPN-Buro "$HERE/dist/VPN-Buro.zip")
echo "готово: $HERE/dist/VPN-Buro.zip"
