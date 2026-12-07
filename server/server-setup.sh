#!/bin/bash
# «VPN Бюро» — настройка своего сервера (запускает приложение по SSH, вручную тоже можно).
#
#   bash server-setup.sh exit                      — сервер-выход: VLESS + Reality, интернет отсюда
#   bash server-setup.sh entry 'ВЫХОД'             — сервер-вход (например, в России): всё, что пришло,
#                                                   пересылает на сервер-выход. ВЫХОД — строка
#                                                   «адрес порт uuid pbk sid sni», её печатает exit
#   bash server-setup.sh remove                    — убрать всё, что поставил этот скрипт
#
# Ставит своё и только своё: /usr/local/bin/vpnburo-xray, /usr/local/etc/vpnburo-xray/, служба vpnburo-xray.
# Чужое не трогает: если порт 443 занят — берёт другой. Повторный запуск — те же ключи (клиенты не отвалятся).
# Xray качается с GitHub (официальные сборки XTLS) со сверкой суммы SHA-256.
# В конце печатает строку «VB_RESULT адрес порт uuid pbk sid sni» — из неё приложение собирает ключ.
set -u
ROLE="${1:-}"; TO="${2:-}"
DIR=/usr/local/etc/vpnburo-xray
BIN=/usr/local/bin/vpnburo-xray
UNIT=/etc/systemd/system/vpnburo-xray.service
say() { echo "VB_STEP $*"; }
die() { echo "VB_ERROR $*"; exit 1; }

[ "$(id -u)" = 0 ] || die "нужен пароль от главного пользователя сервера (root) — он в письме хостинга"
command -v systemctl >/dev/null || die "на сервере непривычная система — нужен Ubuntu или Debian (выбирается при покупке)"

if [ "$ROLE" = remove ]; then
  systemctl disable --now vpnburo-xray 2>/dev/null
  rm -f "$UNIT" "$BIN"; rm -rf "$DIR"; systemctl daemon-reload
  echo "VB_RESULT removed"; exit 0
fi
[ "$ROLE" = exit ] || [ "$ROLE" = entry ] || die "роль: exit, entry или remove"
if [ "$ROLE" = entry ]; then
  read -r X_ADDR X_PORT X_UUID X_PBK X_SID X_SNI <<< "$TO"
  [ -n "${X_SNI:-}" ] || die "для входа нужны данные сервера-выхода"
fi

# 1. Xray
case "$(uname -m)" in
  x86_64|amd64) ZIP=Xray-linux-64.zip ;;
  aarch64|arm64) ZIP=Xray-linux-arm64-v8a.zip ;;
  *) die "процессор $(uname -m) не поддерживается" ;;
esac
fetch() { curl -fsSL --retry 2 -m 120 "$1" -o "$2" 2>/dev/null || wget -q -T 120 "$1" -O "$2" 2>/dev/null; }
if [ -x "$BIN" ] && "$BIN" version >/dev/null 2>&1; then
  say "Xray уже стоит: $("$BIN" version | head -1 | cut -d' ' -f1-2)"
elif [ -n "${VB_XRAY_UPLOADED:-}" ] && [ -f /tmp/vpnburo-xray.upload ]; then
  install -m 755 /tmp/vpnburo-xray.upload "$BIN"; rm -f /tmp/vpnburo-xray.upload
  "$BIN" version >/dev/null 2>&1 || { rm -f "$BIN"; die "присланный Xray не запускается"; }
  say "Xray перенесён с сервера-выхода"
else
  say "Скачиваю Xray"
  command -v curl >/dev/null || command -v wget >/dev/null || { apt-get update -qq && apt-get install -y -qq curl >/dev/null; } \
    || die "нет curl и не получилось поставить"
  T=$(mktemp -d)
  U=https://github.com/XTLS/Xray-core/releases/latest/download
  if ! fetch "$U/$ZIP" "$T/x.zip" || ! fetch "$U/$ZIP.dgst" "$T/x.dgst"; then
    rm -rf "$T"; echo "VB_NEED_XRAY"; die "сервер не может скачать программу для VPN (закрыт GitHub) — для выхода нужен сервер за границей"
  fi
  WANT=$(grep -i 'SHA2-256' "$T/x.dgst" | head -1 | awk -F'= *' '{print $2}' | tr -d ' \r')
  GOT=$(sha256sum "$T/x.zip" | cut -d' ' -f1)
  [ -n "$WANT" ] && [ "$WANT" = "$GOT" ] || { rm -rf "$T"; die "сумма архива Xray не сошлась — не ставлю"; }
  if command -v unzip >/dev/null; then unzip -qo "$T/x.zip" xray -d "$T"
  elif command -v python3 >/dev/null; then python3 -c "import zipfile,sys; zipfile.ZipFile(sys.argv[1]).extract('xray', sys.argv[2])" "$T/x.zip" "$T"
  else apt-get install -y -qq unzip >/dev/null 2>&1 && unzip -qo "$T/x.zip" xray -d "$T"; fi
  [ -f "$T/xray" ] || { rm -rf "$T"; die "не распаковался Xray"; }
  install -m 755 "$T/xray" "$BIN"; rm -rf "$T"
  "$BIN" version >/dev/null 2>&1 || die "Xray не запускается на этом сервере"
  say "Xray поставлен: $("$BIN" version | head -1 | cut -d' ' -f1-2)"
fi

# 2. Ключи: прежние, если уже настраивали (клиенты продолжат работать), иначе новые
mkdir -p "$DIR"; chmod 700 "$DIR"
if [ -f "$DIR/state" ]; then
  . "$DIR/state"; say "Беру прежние ключи"
else
  UUID=$("$BIN" uuid)
  KP=$("$BIN" x25519)
  PRIV=$(echo "$KP" | grep -iE '^private' | awk -F': *' '{print $2}' | tr -d ' ')
  PUB=$(echo "$KP" | grep -iE '^(public|password)' | head -1 | awk -F': *' '{print $2}' | tr -d ' ')
  SID=$(head -c 8 /dev/urandom | od -An -tx1 | tr -d ' \n')
  [ -n "$UUID" ] && [ -n "$PRIV" ] && [ -n "$PUB" ] || die "не получились ключи"
  # Под какой сайт маскироваться: первый, до которого сервер достаёт по TLS 1.3
  SNI=""
  for s in www.microsoft.com www.apple.com dl.google.com www.amazon.com; do
    if curl -s -o /dev/null -m 8 --tlsv1.3 "https://$s" 2>/dev/null; then SNI=$s; break; fi
  done
  SNI=${SNI:-www.microsoft.com}
  # Порт: 443, если свободен; иначе 8443, 2053, 2083
  PORT=""
  for p in 443 8443 2053 2083 2096; do
    if ! ss -ltnH 2>/dev/null | awk '{print $4}' | grep -qE "[:.]$p\$"; then PORT=$p; break; fi
  done
  [ -n "$PORT" ] || die "на сервере уже работает что-то другое и заняло все нужные порты — лучше взять свежий сервер"
  umask 077
  printf 'UUID=%s\nPRIV=%s\nPUB=%s\nSID=%s\nSNI=%s\nPORT=%s\n' "$UUID" "$PRIV" "$PUB" "$SID" "$SNI" "$PORT" > "$DIR/state"
  say "Порт $PORT, маскировка под $SNI"
fi

# 3. Настройки
if [ "$ROLE" = exit ]; then
  OUT='{"tag":"direct","protocol":"freedom"}'
  NOTE="выход"
else
  OUT=$(printf '{"tag":"next","protocol":"vless","settings":{"vnext":[{"address":"%s","port":%s,"users":[{"id":"%s","encryption":"none","flow":"xtls-rprx-vision"}]}]},"streamSettings":{"network":"tcp","security":"reality","realitySettings":{"serverName":"%s","fingerprint":"chrome","publicKey":"%s","shortId":"%s"}}}' \
    "$X_ADDR" "$X_PORT" "$X_UUID" "$X_SNI" "$X_PBK" "$X_SID")
  NOTE="вход → $X_ADDR"
  echo "$TO" > "$DIR/next"
fi
cat > "$DIR/config.next.json" <<EOF
{"log":{"loglevel":"warning","access":"none"},
 "inbounds":[{"tag":"in","listen":"0.0.0.0","port":$PORT,"protocol":"vless",
   "settings":{"clients":[{"id":"$UUID","flow":"xtls-rprx-vision"}],"decryption":"none"},
   "streamSettings":{"network":"tcp","security":"reality",
     "realitySettings":{"target":"$SNI:443","serverNames":["$SNI"],"privateKey":"$PRIV","shortIds":["$SID"]}},
   "sniffing":{"enabled":true,"destOverride":["http","tls","quic"]}}],
 "outbounds":[$OUT,{"tag":"block","protocol":"blackhole"}],
 "routing":{"rules":[{"type":"field","ip":["10.0.0.0/8","172.16.0.0/12","192.168.0.0/16","127.0.0.0/8","169.254.0.0/16"],"outboundTag":"block"},
                     {"type":"field","protocol":["bittorrent"],"outboundTag":"block"}]}}
EOF
chmod 600 "$DIR/config.next.json"
"$BIN" run -test -c "$DIR/config.next.json" >/dev/null 2>&1 || { "$BIN" run -test -c "$DIR/config.next.json" 2>&1 | tail -3; die "Xray не принял настройки"; }
mv -f "$DIR/config.next.json" "$DIR/config.json"

# 4. Служба
cat > "$UNIT" <<EOF
[Unit]
Description=VPN Buro (Xray, $NOTE)
After=network-online.target
Wants=network-online.target

[Service]
ExecStart=$BIN run -c $DIR/config.json
Restart=always
RestartSec=3
LimitNOFILE=65535
NoNewPrivileges=true

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable vpnburo-xray >/dev/null 2>&1
systemctl restart vpnburo-xray
sleep 2
systemctl is-active --quiet vpnburo-xray || { journalctl -u vpnburo-xray -n 5 --no-pager 2>/dev/null | tail -5; die "служба не запустилась"; }
ss -ltnH 2>/dev/null | awk '{print $4}' | grep -qE "[:.]$PORT\$" || die "Xray не слушает порт $PORT"
# Файервол Ubuntu, если включён
if command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q '^Status: active'; then
  ufw allow "$PORT"/tcp >/dev/null && say "Открыл порт $PORT в ufw"
fi
# Вход: проверить, что до выхода достаём
if [ "$ROLE" = entry ]; then
  if timeout 6 bash -c "exec 3<>/dev/tcp/$X_ADDR/$X_PORT" 2>/dev/null; then say "До сервера-выхода достаю"
  else die "российский сервер не достаёт до заграничного ($X_ADDR) — возможно, хостинг закрывает такие соединения"; fi
fi
IP=$(curl -s -4 -m 8 https://api.ipify.org 2>/dev/null || curl -s -4 -m 8 https://ifconfig.me 2>/dev/null)
say "Готово: $NOTE"
echo "VB_RESULT ${IP:--} $PORT $UUID $PUB $SID $SNI"
