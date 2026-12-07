#!/bin/bash
# Скачивает свежие настройки VPN по подписке и перезапускает движок («VPN Бюро»).
#  • в sub-url.txt по строке: адреса подписки (https://…, можно с портом, можно http://) и/или сами ключи
#    vless://, vmess://, trojan://, ss://, hysteria2://;
#  • подписка — готовые настройки Xray (JSON) или список ключей (обычным текстом или base64);
#    ключи переводятся в настройки Xray здесь же;
#  • из нескольких серверов собирается профиль «⚡ Авто» — сам выбирает самый быстрый из живых;
#  • подписку целиком кладёт в sub.json (из неё приложение берёт список профилей);
#  • профиль берёт из файла profile (точное имя); нет файла или имени — «Авто» или первый;
#  • в «Авто» включает справочную службу движка на 127.0.0.1:10817 — по ней видно, какой сервер выбран;
#  • --offline: не качать, взять последнюю скачанную sub.json (выбор профиля без интернета).
# Адрес подписки ищем через публичный DNS напрямую: роутер может сутки помнить старый адрес.
D="${VB_D:-$HOME/.vpn-buro}"
LABEL="${VB_LABEL:-app.vpnburo.engine}"
NORESTART=""; OFFLINE=""
for a in "$@"; do
  case "$a" in --no-restart) NORESTART=1 ;; --offline) OFFLINE=1 ;; esac
done
# Журнал обновлений короткий: только последние записи (в нём даты и имена профилей, сайтов нет).
L="$D/update.log"
if [ -f "$L" ] && [ "$(wc -c < "$L")" -gt 20000 ]; then tail -n 60 "$L" > "$L.tmp" && cat "$L.tmp" > "$L"; rm -f "$L.tmp"; fi
echo "[$(date '+%d.%m %H:%M')] обновление"
TMP=$(mktemp)
LINKS=$(mktemp)
GOT=""
if [ -n "$OFFLINE" ] && [ -s "$D/sub.json" ]; then
  cp "$D/sub.json" "$TMP"; GOT=1; echo "  беру сохранённую подписку"
else
  # В sub-url.txt по строке: адреса подписки (берём первый, что ответил) и/или сами ключи.
  TRIED=""
  while IFS= read -r URL || [ -n "$URL" ]; do
    URL=$(printf '%s' "$URL" | tr -d '\r' | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')
    [ -z "$URL" ] && continue
    case "$URL" in
      vless://*|vmess://*|trojan://*|ss://*|hysteria2://*|hy2://*) echo "$URL" >> "$LINKS"; continue ;;
      https://*|http://*) ;;
      *) continue ;;
    esac
    [ -n "$GOT" ] && continue
    TRIED=1
    HOSTPORT=$(echo "$URL" | sed -E 's|^https?://([^/?#]+).*|\1|; s|^.*@||')
    HOST=${HOSTPORT%%:*}
    PORT=443; case "$URL" in http://*) PORT=80 ;; esac
    case "$HOSTPORT" in *:*) PORT=${HOSTPORT##*:} ;; esac
    IP=""
    if echo "$HOST" | grep -qE '^[0-9.]+$'; then
      IP="$HOST"
    else
      for ns in 77.88.8.8 1.1.1.1 8.8.8.8; do
        IP=$(dig +short +time=3 +tries=1 A "$HOST" @$ns | grep -E '^[0-9.]+$' | tail -1)
        [ -n "$IP" ] && break
      done
    fi
    if [ -n "$IP" ] && curl -sf -m 25 -A "Happ/1.0.2" --resolve "$HOST:$PORT:$IP" "$URL" -o "$TMP"; then
      GOT=1; echo "  скачал с $HOST"; continue
    fi
    # Запасной путь: обычный запрос (если свой DNS не ответил или сервер не любит подмену адреса).
    if curl -sf -m 25 -A "Happ/1.0.2" "$URL" -o "$TMP"; then
      GOT=1; echo "  скачал с $HOST"; continue
    fi
    echo "  $HOST не ответил (${IP:-адрес не нашёлся})"
  done < "$D/sub-url.txt"
  # Только ключи, без адреса подписки — тоже годится.
  [ -z "$GOT" ] && [ -s "$LINKS" ] && { : > "$TMP"; GOT=1; [ -n "$TRIED" ] && echo "  беру только ключи из списка"; }
fi
[ -z "$GOT" ] && { echo "  подписка не скачалась"; rm -f "$TMP" "$LINKS"; exit 0; }
# Из подписки берём выбранный профиль (или «Авто»), переносим порты на 10818/10819 (не мешать другим VPN-программам).
# Заодно сохраняем подписку целиком (sub.json) — только если она разобралась.
osascript -l JavaScript - "$TMP" "$D/config-new.json" "$D/profile" "$D/sub.json" "$D/profile-new" "$LINKS" <<'EOF' || { echo "  не разобрал подписку"; rm -f "$TMP" "$LINKS"; exit 0; }
ObjC.import('Foundation');
function rd(p) { var s = $.NSString.stringWithContentsOfFileEncodingError(p, 4, null); return s.isNil() ? '' : s.js; }
function wr(p, t) { $(t).writeToFileAtomicallyEncodingError(p, true, 4, null); }
function say(t) { $.NSFileHandle.fileHandleWithStandardError.writeData($(t + '\n').dataUsingEncoding(4)); }

// ——— Перевод ключей (vless://, vmess://, trojan://, ss://, hysteria2://) в настройки Xray ———
function b64(s) {
  s = String(s).replace(/\s/g, '').replace(/-/g, '+').replace(/_/g, '/');
  while (s.length % 4) s += '=';
  var d = $.NSData.alloc.initWithBase64EncodedStringOptions(s, 0);
  if (d.isNil()) return null;
  var t = $.NSString.alloc.initWithDataEncoding(d, 4);
  return t.isNil() ? null : t.js;
}
function dec(s) { try { return decodeURIComponent(String(s).replace(/\+/g, '%20')); } catch (e) { return String(s); } }
function isIP(h) { return /^[0-9.]+$/.test(h) || h.indexOf(':') >= 0; }
// «схема://кто@адрес:порт/?параметры#имя» → части
function parts(link) {
  var m = /^([a-z0-9]+):\/\/(.*)$/i.exec(link.trim()); if (!m) return null;
  var rest = m[2], name = '', query = '';
  var h = rest.indexOf('#'); if (h >= 0) { name = dec(rest.slice(h + 1)); rest = rest.slice(0, h); }
  var q = rest.indexOf('?'); if (q >= 0) { query = rest.slice(q + 1); rest = rest.slice(0, q); }
  rest = rest.replace(/\/+$/, '');
  var at = rest.lastIndexOf('@'), user = '', hp = rest;
  if (at >= 0) { user = rest.slice(0, at); hp = rest.slice(at + 1); }
  var host = hp, port = 0, pm;
  if ((pm = /^\[([^\]]+)\]:(\d+)$/.exec(hp))) { host = pm[1]; port = +pm[2]; }
  else if ((pm = /^(.*):(\d+)$/.exec(hp))) { host = pm[1]; port = +pm[2]; }
  var p = {};
  query.split('&').forEach(function (kv) {
    if (!kv) return; var i = kv.indexOf('=');
    var k = i >= 0 ? kv.slice(0, i) : kv, v = i >= 0 ? dec(kv.slice(i + 1)) : '';
    p[k] = v;
  });
  return { scheme: m[1].toLowerCase(), user: user, host: host, port: port, q: p, name: name };
}
function list(v) { return v ? String(v).split(',').map(function (x) { return x.trim(); }).filter(String) : undefined; }
// Транспорт и шифрование — общие для vless/vmess/trojan
function stream(q, host, defSec) {
  var net = (q.type || q.net || 'tcp').toLowerCase();
  if (net === 'raw') net = 'tcp';
  if (net === 'splithttp') net = 'xhttp';
  if (net === 'http' || net === 'h2' || net === 'quic') throw 'транспорт ' + net + ' Xray больше не поддерживает';
  var sec = (q.security || defSec || 'none').toLowerCase();
  if (sec === '') sec = 'none';
  var s = { network: net, security: sec };
  var sni = q.sni || q.peer || q.serverName || (isIP(host) ? '' : (q.host || host));
  if (sec === 'tls') {
    s.tlsSettings = { serverName: sni, fingerprint: q.fp || 'chrome' };
    if (q.alpn) s.tlsSettings.alpn = list(q.alpn);
    if (q.allowInsecure === '1' || q.allowInsecure === 'true' || q.insecure === '1') s.tlsSettings.allowInsecure = true;
  } else if (sec === 'reality') {
    if (!q.pbk) throw 'у ключа Reality нет pbk';
    s.realitySettings = { serverName: q.sni || '', fingerprint: q.fp || 'chrome', publicKey: q.pbk,
                          shortId: q.sid || '', spiderX: q.spx || '' };
    if (q.pqv) s.realitySettings.mldsa65Verify = q.pqv;
  } else if (sec !== 'none') throw 'шифрование ' + sec + ' не знаю';
  var path = q.path || '';
  if (net === 'tcp' && q.headerType === 'http') {
    s.tcpSettings = { header: { type: 'http', request: { path: [path || '/'], headers: q.host ? { Host: list(q.host) } : {} } } };
  } else if (net === 'ws') {
    s.wsSettings = { path: path || '/' }; if (q.host) s.wsSettings.host = q.host;
  } else if (net === 'httpupgrade') {
    s.httpupgradeSettings = { path: path || '/' }; if (q.host) s.httpupgradeSettings.host = q.host;
  } else if (net === 'grpc') {
    s.grpcSettings = { serviceName: q.serviceName || path || '', multiMode: q.mode === 'multi' };
    if (q.authority) s.grpcSettings.authority = q.authority;
  } else if (net === 'xhttp') {
    s.xhttpSettings = { path: path || '/', mode: q.mode || 'auto' }; if (q.host) s.xhttpSettings.host = q.host;
    if (q.extra) { try { s.xhttpSettings.extra = JSON.parse(q.extra); } catch (e) {} }
  } else if (net === 'kcp' || net === 'mkcp') {
    s.network = 'kcp'; s.kcpSettings = { header: { type: q.headerType || 'none' } }; if (q.seed) s.kcpSettings.seed = q.seed;
  } else if (net !== 'tcp') throw 'транспорт ' + net + ' не знаю';
  return s;
}
function outbound(link) {
  var P, o, name;
  if (/^vmess:\/\//i.test(link)) {
    var j = JSON.parse(b64(link.slice(8).split('#')[0]) || 'null');
    if (!j || !j.add || !j.id) throw 'vmess без адреса';
    var q = { type: j.net, security: j.tls, sni: j.sni, host: j.host, path: j.path, headerType: j.type,
              fp: j.fp, alpn: j.alpn, serviceName: j.net === 'grpc' ? j.path : '', mode: j.type === 'multi' ? 'multi' : '' };
    o = { protocol: 'vmess', settings: { vnext: [{ address: j.add, port: +j.port,
          users: [{ id: j.id, alterId: +(j.aid || 0), security: j.scy || 'auto' }] }] },
          streamSettings: stream(q, j.add, 'none') };
    return { name: j.ps || (j.add + ':' + j.port), o: o };
  }
  P = parts(link);
  if (P && P.scheme === 'ss' && !P.user) {   // старый вид: ss://base64(метод:пароль@адрес:порт)#имя
    var whole = b64(link.slice(5).split('#')[0].split('?')[0]) || '', nm = P.name;
    P = parts('ss://' + whole); if (P) P.name = nm;
  }
  if (!P || !P.host || !P.port) throw 'не похоже на ключ';
  name = P.name || (P.host + ':' + P.port);
  if (P.scheme === 'vless') {
    var u = { id: dec(P.user), encryption: P.q.encryption || 'none' };
    if (P.q.flow) u.flow = P.q.flow;
    o = { protocol: 'vless', settings: { vnext: [{ address: P.host, port: P.port, users: [u] }] },
          streamSettings: stream(P.q, P.host, 'none') };
  } else if (P.scheme === 'trojan') {
    o = { protocol: 'trojan', settings: { servers: [{ address: P.host, port: P.port, password: dec(P.user) }] },
          streamSettings: stream(P.q, P.host, 'tls') };
  } else if (P.scheme === 'ss') {
    if (P.q.plugin) throw 'Shadowsocks с плагином (' + P.q.plugin.split(';')[0] + ') не поддерживается';
    var cred = P.user, mp;
    var plain = cred.indexOf(':') >= 0 ? dec(cred) : b64(dec(cred));
    if (!plain || (mp = plain.indexOf(':')) < 0) throw 'ss без пароля';
    o = { protocol: 'shadowsocks', settings: { servers: [{ address: P.host, port: P.port,
          method: plain.slice(0, mp), password: plain.slice(mp + 1) }] },
          streamSettings: { network: 'tcp', security: 'none' } };
  } else if (P.scheme === 'hysteria2' || P.scheme === 'hy2') {
    var hs = { serverName: P.q.sni || (isIP(P.host) ? '' : P.host), alpn: ['h3'] };
    if (P.q.insecure === '1') hs.allowInsecure = true;
    if (P.q.obfs) throw 'Hysteria2 с obfs не поддерживается';
    o = { protocol: 'hysteria', settings: { version: 2, address: P.host, port: P.port },
          streamSettings: { network: 'hysteria', security: 'tls', tlsSettings: hs,
                            hysteriaSettings: { version: 2, auth: dec(P.user) } } };
  } else throw 'вид ключа ' + P.scheme + ' не знаю';
  return { name: name, o: o };
}
// Россия и домашняя сеть — напрямую, QUIC — закрыт (браузер уйдёт на TCP).
var RU = ['domain:ru', 'domain:xn--p1ai', 'domain:su', 'domain:moscow', 'domain:tatar', 'domain:yandex.net',
          'domain:yandex.com', 'domain:yastatic.net', 'domain:vk.com', 'domain:userapi.com', 'domain:mycdn.me'];
function profile(remarks, outs, balancer) {
  var sniff = { enabled: true, routeOnly: false, destOverride: ['http', 'tls', 'quic'] };
  var last = balancer ? { type: 'field', network: 'tcp,udp', balancerTag: 'auto' }
                      : { type: 'field', network: 'tcp,udp', outboundTag: 'proxy' };
  var c = {
    remarks: remarks,
    log: { loglevel: 'none' },
    inbounds: [
      { tag: 'socks', port: 10808, listen: '127.0.0.1', protocol: 'socks', settings: { udp: true, auth: 'noauth' }, sniffing: sniff },
      { tag: 'http', port: 10809, listen: '127.0.0.1', protocol: 'http', settings: { allowTransparent: false }, sniffing: sniff }],
    outbounds: outs.concat([{ tag: 'direct', protocol: 'freedom' }, { tag: 'block', protocol: 'blackhole' }]),
    routing: { domainStrategy: 'IPIfNonMatch', rules: [
      { type: 'field', protocol: ['bittorrent'], outboundTag: 'direct' },
      { type: 'field', ip: ['geoip:private'], outboundTag: 'direct' },
      { type: 'field', domain: RU, outboundTag: 'direct' },
      { type: 'field', ip: ['geoip:ru'], outboundTag: 'direct' },
      { type: 'field', network: 'udp', port: '443', outboundTag: 'block' },
      last] }
  };
  if (balancer) {
    var tags = outs.map(function (x) { return x.tag; });
    c.routing.balancers = [{ tag: 'auto', selector: tags, fallbackTag: tags[0],
      strategy: { type: 'leastLoad', settings: { expected: 1, tolerance: 0.5, baselines: ['600ms', '1500ms'] } } }];
    c.burstObservatory = { subjectSelector: tags, pingConfig: { destination: 'https://www.gstatic.com/generate_204',
      interval: '1m', sampling: 3, timeout: '5s' } };
  }
  return c;
}
function fromLinks(text) {
  var lines = text.split(/[\r\n]+/).map(function (x) { return x.trim(); }).filter(function (x) { return /^[a-z0-9]+:\/\//i.test(x); });
  var servers = [], seen = {};
  lines.forEach(function (l) {
    try {
      var r = outbound(l), n = r.name.trim() || 'Сервер', k = 2;
      while (seen[n]) n = r.name + ' ' + (k++);
      seen[n] = 1; r.name = n; servers.push(r);
    } catch (e) { say('  пропускаю ключ: ' + e); }
  });
  if (!servers.length) return [];
  var out = [];
  if (servers.length > 1) {
    out.push(profile('⚡ Авто', servers.map(function (s, i) {
      var o = JSON.parse(JSON.stringify(s.o)); o.tag = 's' + (i + 1); return o; }), true));
  }
  servers.forEach(function (s) { var o = JSON.parse(JSON.stringify(s.o)); o.tag = 'proxy'; out.push(profile(s.name, [o], false)); });
  return out;
}

function run(a) {
  var s = rd(a[0]);
  var j = null, keep = s;
  try { j = JSON.parse(s); if (!Array.isArray(j)) j = [j]; if (!j.length || !j[0].inbounds) j = null; } catch (e) { j = null; }
  var extra = rd(a[5]);
  if (!j) {
    // Не настройки Xray — значит список ключей: обычным текстом или base64.
    var text = s.indexOf('://') >= 0 ? s : (b64(s) || '');
    j = fromLinks(text + '\n' + extra);
    if (!j.length) throw 'пустая подписка';
    keep = JSON.stringify(j, null, 1);
  } else if (extra.trim()) {
    var add = fromLinks(extra).filter(function (x) { return !(x.routing && x.routing.balancers); });
    if (add.length) { j = j.concat(add); keep = JSON.stringify(j, null, 1); }
  }
  wr(a[3], keep);
  var want = rd(a[2]).trim();
  var c = (want ? j.filter(function (x) { return x.remarks === want; })[0] : null)
       || j.filter(function (x) { return (x.remarks || '').indexOf('Авто') >= 0; })[0] || j[0];
  wr(a[4], c.remarks || '');
  delete c.remarks;
  c.inbounds.forEach(function (i) { if (i.port == 10808) i.port = 10818; if (i.port == 10809) i.port = 10819; });
  // Журнал движка не ведём: в нём могли бы оказаться адреса сайтов. Ошибки смотрим, только если включить вручную.
  c.log = { loglevel: 'none', access: 'none', dnsLog: false };
  // «Авто»: справочная служба движка — приложение спрашивает у неё, какой вход сейчас выбран.
  if (c.routing && c.routing.balancers && c.routing.balancers.length)
    c.api = { tag: 'api', listen: '127.0.0.1:10817', services: ['RoutingService'] };
  wr(a[1], JSON.stringify(c, null, 1));
}
EOF
rm -f "$TMP" "$LINKS"
chmod 600 "$D/sub.json" "$D/config-new.json" 2>/dev/null  # внутри ключи
if [ -n "$(cat "$D/profile" 2>/dev/null)" ] && [ "$(cat "$D/profile")" != "$(cat "$D/profile-new" 2>/dev/null)" ]; then
  echo "  профиля «$(cat "$D/profile")» нет в подписке — беру «$(cat "$D/profile-new")»"
fi
if ! XRAY_LOCATION_ASSET="$D" "$D/xray" run -test -c "$D/config-new.json" >/dev/null 2>&1; then
  echo "  новые настройки не прошли проверку — оставляю старые"; rm -f "$D/config-new.json" "$D/profile-new"; exit 0
fi
if cmp -s "$D/config-new.json" "$D/config-on.json"; then
  echo "  без изменений"; rm -f "$D/config-new.json"; mv -f "$D/profile-new" "$D/profile-used"; exit 0
fi
mv "$D/config-new.json" "$D/config-on.json"
mv -f "$D/profile-new" "$D/profile-used"
echo "  настройки обновлены: $(cat "$D/profile-used" 2>/dev/null)"
[ -n "$NORESTART" ] && exit 0
[ "$(cat "$D/mode" 2>/dev/null)" = "on" ] && launchctl kickstart -k gui/$(id -u)/$LABEL
exit 0
