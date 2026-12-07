#!/bin/bash
# Системная часть VPN Бюро, версия 3. Ставится с паролем Мака (приложение спрашивает его само):
#   sudo bash proxy-guard-install.sh /Users/<имя>/.vpn-buro/mode
# 1. Сторож прокси (app.vpnburo.proxy-guard): каждые 20 секунд (и сразу, как меняется файл mode)
#    проверяет системный прокси:
#  • обычно — держит его на нашем движке (127.0.0.1:10819) и включает обратно, если кто-то сбросил;
#  • если в mode написано «quit» (из значка нажали «Выйти») — выключает наш прокси, чтобы движок
#    можно было остановить, а интернет шёл как без VPN.
#  «VPN выключить» прокси не трогает — движок тогда сам пускает всё напрямую.
# 2. «Весь трафик» (app.vpnburo.tun, tun-helper.sh): копия движка под root и служба, которая держит TUN.
set -e
[ "$(id -u)" = 0 ] || { echo "Нужно запускать через sudo"; exit 1; }
WATCH="$1"
G="/Library/Application Support/VPN-Buro"
mkdir -p "$G"
cat > "$G/proxy-guard.sh" <<'EOF'
#!/bin/bash
# Версия 2: понимает mode=quit. Если VPN Бюро удалён — ничего не делает.
H="${VB_GUARD_HOMES:-/Users}"
ls "$H"/*/.vpn-buro/xray >/dev/null 2>&1 || exit 0
QUIT=""
for m in "$H"/*/.vpn-buro/mode; do [ "$(cat "$m" 2>/dev/null)" = quit ] && QUIT=1; done
networksetup -listallnetworkservices | tail -n +2 | grep -v '^\*' | while IFS= read -r s; do
  [ -z "$s" ] && continue
  w=$(networksetup -getwebproxy "$s"); h=$(networksetup -getsecurewebproxy "$s")
  if [ -n "$QUIT" ]; then
    # Выключаем только свой прокси (порт 10819), чужие настройки не трогаем.
    if printf '%s\n%s\n' "$w" "$h" | grep -q '^Port: 10819' && printf '%s\n%s\n' "$w" "$h" | grep -q '^Enabled: Yes'; then
      networksetup -setwebproxystate "$s" off
      networksetup -setsecurewebproxystate "$s" off
      networksetup -setsocksfirewallproxystate "$s" off
      logger -t vpnburo-proxy-guard "VPN Бюро закрыт — прокси для «$s» выключен"
    fi
    continue
  fi
  if echo "$w" | grep -q '^Enabled: Yes' && echo "$w" | grep -q '^Port: 10819' \
     && echo "$h" | grep -q '^Enabled: Yes' && echo "$h" | grep -q '^Port: 10819'; then
    continue
  fi
  networksetup -setwebproxy "$s" 127.0.0.1 10819
  networksetup -setsecurewebproxy "$s" 127.0.0.1 10819
  networksetup -setsocksfirewallproxy "$s" 127.0.0.1 10818
  networksetup -setproxybypassdomains "$s" localhost 127.0.0.1 "*.local" 169.254/16 192.168/16 10/8 172.16/12
  logger -t vpnburo-proxy-guard "прокси для «$s» был сброшен — включил обратно"
done
EOF
chmod 755 "$G/proxy-guard.sh"
chown -R root:wheel "$G"
WP=""
[ -n "$WATCH" ] && WP="<key>WatchPaths</key><array><string>$WATCH</string></array>"
cat > /Library/LaunchDaemons/app.vpnburo.proxy-guard.plist <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
 <key>Label</key><string>app.vpnburo.proxy-guard</string>
 <key>ProgramArguments</key><array><string>/bin/bash</string><string>$G/proxy-guard.sh</string></array>
 <key>StartInterval</key><integer>20</integer><key>RunAtLoad</key><true/>
 <key>ThrottleInterval</key><integer>2</integer>
 $WP
</dict></plist>
EOF
chown root:wheel /Library/LaunchDaemons/app.vpnburo.proxy-guard.plist
chmod 644 /Library/LaunchDaemons/app.vpnburo.proxy-guard.plist
launchctl bootout system/app.vpnburo.proxy-guard 2>/dev/null || true
launchctl bootstrap system /Library/LaunchDaemons/app.vpnburo.proxy-guard.plist
# «Весь трафик»: копия движка, принадлежащая root (служба не запускает файлы из папки пользователя).
D=""; [ -n "$WATCH" ] && D=$(dirname "$WATCH")
if [ -n "$D" ] && [ -x "$D/xray" ] && [ -f "$D/tun-helper.sh" ]; then
  launchctl bootout system/app.vpnburo.tun 2>/dev/null || true
  mkdir -p "$G/engine"
  install -m 755 "$D/xray" "$G/engine/xray"
  install -m 644 "$D/geoip.dat" "$G/engine/geoip.dat"
  install -m 644 "$D/geosite.dat" "$G/engine/geosite.dat"
  install -m 755 "$D/tun-helper.sh" "$G/tun-helper.sh"
  echo 3 > "$G/version"
  chown -R root:wheel "$G"
  cat > /Library/LaunchDaemons/app.vpnburo.tun.plist <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
 <key>Label</key><string>app.vpnburo.tun</string>
 <key>ProgramArguments</key><array><string>/bin/bash</string><string>$G/tun-helper.sh</string><string>run</string><string>$D</string></array>
 <key>RunAtLoad</key><true/><key>KeepAlive</key><true/>
 <key>ThrottleInterval</key><integer>5</integer>
 <key>ExitTimeOut</key><integer>40</integer>
</dict></plist>
EOF
  chown root:wheel /Library/LaunchDaemons/app.vpnburo.tun.plist
  chmod 644 /Library/LaunchDaemons/app.vpnburo.tun.plist
  launchctl bootstrap system /Library/LaunchDaemons/app.vpnburo.tun.plist
  echo "✅ Служба «весь трафик» поставлена."
fi
sleep 2
scutil --proxy | grep -qE 'HTTPEnable : 1' && echo "✅ Сторож прокси работает: прокси включён и будет включаться сам." \
  || echo "⚠️ Сторож поставлен, но прокси пока выключен — подождите 20 секунд и проверьте снова."
