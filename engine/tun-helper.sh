#!/bin/bash
# «Весь трафик через VPN» для VPN Бюро, версия 1. Работает от root (служба app.vpnburo.tun),
# ставится вместе со сторожем прокси (proxy-guard-install.sh, пароль Мака один раз).
#
#   bash tun-helper.sh run <папка движка>   — служба: раз в 2 секунды смотрит на файлы в папке движка и держит TUN
#   bash tun-helper.sh dns-restore          — вернуть DNS как было (для удаления)
#   bash tun-helper.sh build <вход> <выход> — только собрать и проверить настройки TUN
#
# TUN включён, пока в папке движка mode=on и net=tun (нет файла net — тоже tun) и есть config-on.json.
# Движок — своя копия под root: /Library/Application Support/VPN-Buro/engine. Из настроек пользователя
# берутся только серверы и правила маршрутов (config-on.json); входы — только TUN и справочная служба
# 127.0.0.1:10816 (у движка пользователя своя — 10817, они могут работать одновременно), журнал выключен.
# В папку пользователя служба ничего не пишет. Если движок не поднялся, его последние строки — в
# $R/tun-xray.log (только для root), причина — в статусе.
# Маршруты делает сам Xray (autoSystemRoutingTable): 16 кусков на IPv4 и 16 на IPv6. Они на бит уже, чем
# обычное деление «1/8, 2/7 … 128/1» у других VPN — с ними не сталкиваются (иначе macOS отвечает «маршрут
# уже есть» и движок не стартует) и главнее их. Свои соединения к серверу Xray привязывает к обычной
# сети (autoOutboundsInterface) — петли нет. Шлюз свой (169.254.199.1): у Xray по умолчанию 169.254.10.1, и если
# другой VPN на Xray уже занял этот адрес, macOS вешает наши маршруты на его интерфейс. Остановился движок — исчезает utun, а с ним и маршруты:
# интернет идёт напрямую. DNS на время работы — 1.1.1.1 и 8.8.8.8 (запросы идут через VPN), потом как было.
set -u
R="${VB_TUN_ROOT:-/Library/Application Support/VPN-Buro}"   # другая папка — только для проверки
E="$R/engine"
ST="$R/tun-status"
DNSB="$R/dns-backup"
OUR_DNS="1.1.1.1 8.8.8.8"
export PATH=/usr/bin:/bin:/usr/sbin:/sbin

status() { printf '%s\n' "$*" > "$ST.tmp" && chmod 644 "$ST.tmp" && mv -f "$ST.tmp" "$ST"; }
services() { networksetup -listallnetworkservices 2>/dev/null | tail -n +2 | grep -v '^\*'; }
dns_now() { networksetup -getdnsservers "$1" 2>/dev/null | tr '\n' ' ' | sed 's/ *$//'; }

dns_set() {
  mkdir -p "$DNSB"
  services | while IFS= read -r s; do
    [ -z "$s" ] && continue
    cur=$(dns_now "$s")
    [ "$cur" = "$OUR_DNS" ] && continue
    case "$cur" in *"aren't any"*|"") cur=Empty ;; esac
    key=$(printf '%s' "$s" | shasum | cut -c1-16)
    [ -f "$DNSB/$key" ] || printf '%s\n%s\n' "$s" "$cur" > "$DNSB/$key"
    networksetup -setdnsservers "$s" $OUR_DNS
  done
}

dns_restore() {
  [ -d "$DNSB" ] || return 0
  for f in "$DNSB"/*; do
    [ -f "$f" ] || continue
    s=$(sed -n 1p "$f"); old=$(sed -n 2p "$f")
    # Возвращаем, только если там всё ещё наш DNS — свои правки человека не трогаем.
    [ "$(dns_now "$s")" = "$OUR_DNS" ] && networksetup -setdnsservers "$s" $old
    rm -f "$f"
  done
}

# Настройки для TUN из config-on.json пользователя → $2. Переносятся только серверы (outbounds), правила (routing)
# и замеры «Авто»; журнал выключен, входы свои. Собирается встроенным plutil (без osascript: в системной службе он ненадёжен).
# Ошибка — текстом в BUILD_ERR.
BUILD_ERR=""
ROUTES='["1.0.0.0/9","1.128.0.0/9","2.0.0.0/8","3.0.0.0/8","4.0.0.0/7","6.0.0.0/7","8.0.0.0/6","12.0.0.0/6","16.0.0.0/5","24.0.0.0/5","32.0.0.0/4","48.0.0.0/4","64.0.0.0/3","96.0.0.0/3","128.0.0.0/2","192.0.0.0/2","100::/9","180::/9","200::/8","300::/8","400::/7","600::/7","800::/6","c00::/6","1000::/5","1800::/5","2000::/4","3000::/4","4000::/3","6000::/3","8000::/2","c000::/2"]'
build() {
  local in="$1" out="$2" t="$2.tmp.json" v   # Xray узнаёт формат по расширению
  BUILD_ERR=""
  rm -f "$t"
  v=$(plutil -extract outbounds json -o - "$in" 2>&1) || { BUILD_ERR="нет серверов в настройках"; return 1; }
  cat > "$t" <<'EOF'
{"log":{"loglevel":"none","access":"none","dnsLog":false},
 "inbounds":[{"tag":"tun","port":0,"protocol":"tun",
   "settings":{"name":"utun199","mtu":1500,"gateway":["169.254.199.1/30"],"autoSystemRoutingTable":ROUTES,"autoOutboundsInterface":"auto"},
   "sniffing":{"enabled":true,"routeOnly":false,"destOverride":["http","tls","quic"]}}],
 "outbounds":[],"routing":{}}
EOF
  sed -i '' "s|ROUTES|$ROUTES|" "$t"
  plutil -replace outbounds -json "$v" "$t" 2>/dev/null || { BUILD_ERR="серверы не переносятся"; return 1; }
  if v=$(plutil -extract routing json -o - "$in" 2>/dev/null); then
    plutil -replace routing -json "$v" "$t" 2>/dev/null || { BUILD_ERR="правила не переносятся"; return 1; }
  fi
  for k in burstObservatory observatory; do
    v=$(plutil -extract $k json -o - "$in" 2>/dev/null) && plutil -insert $k -json "$v" "$t" 2>/dev/null
  done
  plutil -extract api json -o - "$in" >/dev/null 2>&1 && \
    plutil -insert api -json '{"tag":"api","listen":"127.0.0.1:10816","services":["RoutingService"]}' "$t" 2>/dev/null
  plutil -convert json -r "$t" 2>/dev/null || { BUILD_ERR="не собрались настройки"; return 1; }
  v=$(XRAY_LOCATION_ASSET="$E" "$E/xray" run -test -c "$t" 2>&1) || { BUILD_ERR="Xray: $(printf '%s' "$v" | grep -v '^Xray\|Reading config' | tail -1 | cut -c1-160)"; return 1; }
  mv -f "$t" "$out"
}

PID=""; HASH=""; BAD=""; FAILS=0; STARTED=0; TICK=0; LAST=""
stop_xray() {
  if [ -n "$PID" ]; then
    kill "$PID" 2>/dev/null
    for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$PID" 2>/dev/null || break; sleep 0.3; done
    kill -9 "$PID" 2>/dev/null
    wait "$PID" 2>/dev/null
  fi
  PID=""; HASH=""
}
# Почему движок не поднялся — по его последним строкам, понятными словами.
why() {
  local l; l=$(grep -v '^Xray \|Reading config\|^$' "$R/tun-xray.log" 2>/dev/null | tail -3 | tr '\n' ' ')
  case "$l" in
    *"failed to add system route"*) echo "весь трафик уже ведёт другой VPN — выключите его" ;;
    *"address already in use"*)     echo "порт службы занят другой программой" ;;
    *"default route not found"*|*"route interface is not usable"*) echo "нет подключения к интернету" ;;
    *"operation not permitted"*|*"permission denied"*) echo "macOS не дала создать сетевой интерфейс" ;;
    "") echo "движок TUN остановился" ;;
    *) echo "движок TUN: $(printf '%s' "$l" | sed 's/.*Failed to start: //' | cut -c1-140)" ;;
  esac
}
# Пауза, которую прерывает TERM: bash выполняет trap только после обычной команды, а с «sleep & wait» — сразу.
nap() { sleep "$1" & wait $! 2>/dev/null; }
say() { [ "$*" != "$LAST" ] && { status "$@"; LAST="$*"; logger -t vpnburo-tun "$*"; }; }

run_service() {
  D="$1"
  trap 'stop_xray; dns_restore; status off; exit 0' TERM INT
  say off
  while :; do
    want=0
    m=$(cat "$D/mode" 2>/dev/null); n=$(cat "$D/net" 2>/dev/null)
    [ "$m" = on ] && [ "${n:-tun}" = tun ] && [ -s "$D/config-on.json" ] && [ -x "$E/xray" ] && want=1
    if [ $want = 1 ]; then
      h=$(shasum -a 256 < "$D/config-on.json" | cut -c1-64)
      if [ -n "$PID" ] && ! kill -0 "$PID" 2>/dev/null; then
        wait "$PID" 2>/dev/null; PID=""; HASH=""
        [ $(( $(date +%s) - STARTED )) -gt 60 ] && FAILS=0
        FAILS=$((FAILS + 1)); say "error $(why)"
        w=$((FAILS * 3)); [ $w -gt 30 ] && w=30; nap $w
      fi
      if [ -z "$PID" ] || [ "$h" != "$HASH" ]; then
        if [ "$h" = "$BAD" ]; then
          :   # эти настройки уже не подошли — ждём новых, прежний движок (если есть) работает дальше
        elif build "$D/config-on.json" "$R/tun.json.new"; then
          BAD=""
          stop_xray
          mv -f "$R/tun.json.new" "$R/tun.json"; chmod 600 "$R/tun.json"
          ( umask 077; : > "$R/tun-xray.log" )
          XRAY_LOCATION_ASSET="$E" "$E/xray" run -c "$R/tun.json" >>"$R/tun-xray.log" 2>&1 &
          PID=$!; HASH=$h; STARTED=$(date +%s)
          nap 2
          if kill -0 "$PID" 2>/dev/null; then dns_set; say "up"; else say "error $(why)"; fi   # PID остаётся — ниже перезапуск с паузой
        else
          BAD=$h
          if [ -n "$PID" ]; then say "up"; else say "error настройки не подошли для TUN ($BUILD_ERR)"; fi
        fi
      fi
      TICK=$((TICK + 1)); [ $((TICK % 15)) = 0 ] && [ -n "$PID" ] && dns_set   # новая сеть (другой Wi-Fi) — тоже на наш DNS
    else
      if [ -n "$PID" ]; then stop_xray; dns_restore; fi
      say off
    fi
    nap 2
  done
}

case "${1:-}" in
  run) [ -n "${2:-}" ] || exit 1; run_service "$2" ;;
  dns-restore) dns_restore ;;
  build) build "$2" "$3" && echo ok ;;   # проверка: собрать настройки TUN из config-on.json
  *) echo "run <папка движка> | dns-restore"; exit 1 ;;
esac
