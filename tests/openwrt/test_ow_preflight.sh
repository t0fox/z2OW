#!/bin/sh
# Проверка OpenWrt nftables-моста для Lua-проверки Googlevideo.
. "$(dirname "$0")/helper.sh"
_t_plan "ow-preflight"
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/z2k-ow-preflight.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT INT TERM
mkdir -p "$T/bin" "$T/tmp"
cat > "$T/bin/nft" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$NFT_CALLS"
case "$*" in
    "-t list ruleset") cat "$NFT_RULESET"; exit "${NFT_RULESET_RC:-0}" ;;
    "list chain inet z2k_preflight postrouting") [ "${NFT_HAS_CHAIN:-0}" = 1 ] ;;
    "list table inet z2k_preflight") [ "${NFT_HAS_TABLE:-0}" = 1 ] ;;
    "-f -") cat > "$NFT_BATCH"; exit "${NFT_BATCH_RC:-0}" ;;
    *) exit 0 ;;
esac
EOF
chmod +x "$T/bin/nft"
export PATH="$T/bin:/usr/bin:/bin" NFT_CALLS="$T/calls" NFT_BATCH="$T/batch"
export Z2K_TMP="$T/tmp" DESYNC_MARK=0x40000000 INIT_APPLY_FW=1
. "$REPO/platform/openwrt/paths.sh"
. "$REPO/platform/openwrt/preflight.sh"

export NFT_RULESET="$T/ruleset"
_step='--lua-desync=z2k_preflight:pos=none:pieces=1:keepts:sni=www.google.com:timeout=4'
_opts="$_step:v6 --lua-desync=circular:key=gv_tcp --new
--filter-tcp=443 $_step:v6"
_v4="$_step --lua-desync=circular:key=gv_tcp --new
--filter-tcp=443 $_step"
_gated() {
    NFQWS2_OPT="$_opts" DISABLE_IPV6="$1"
    z2k_ow_preflight_v6_gate || return 1
    printf '%s' "$NFQWS2_OPT"
}
cat > "$NFT_RULESET" <<'EOF'
table ip nat {
    masquerade
}
table inet fw4 {
    meta nfproto ipv4 masquerade
    counter comment "masquerade"
}
EOF
assert_eq "IPv4 NAT не отключает проверку через обычный IPv6" "$_opts" "$(_gated 0)"
assert_eq "При отключённом IPv6 оба профиля остаются на IPv4" "$_v4" "$(_gated 1)"
assert_eq "При ошибке после частичного вывода nft остаётся IPv4" "$_v4" "$(NFT_RULESET_RC=1 _gated 0)"
printf 'table ip6 nat {\n    snat to 2001:db8::1\n}\n' >> "$NFT_RULESET"
assert_eq "SNAT в отдельной таблице ip6 отключает проверку через IPv6" "$_v4" "$(_gated 0)"
printf 'table inet fw4 {\n    meta nfproto ipv6 masquerade\n}\n' > "$NFT_RULESET"
assert_eq "Маскарадинг IPv6 в fw4 отключает проверку через IPv6" "$_v4" "$(_gated 0)"
printf 'table inet fw4 {\n    masquerade\n}\n' > "$NFT_RULESET"
assert_eq "Общее правило для двух семейств учитывается" "$_v4" "$(_gated 0)"
: > "$NFT_RULESET"
assert_eq "До загрузки fw4 остаётся IPv4" "$_v4" "$(_gated 0)"
NFQWS2_OPT="$_opts" Z2K_GV_SERVER_REPLY2=0 z2k_ow_preflight_wanted \
    && _t_ok || _t_bad "Смена флага без пересборки сняла NAT при активном шаге"
NFQWS2_OPT='--filter-tcp=443' Z2K_GV_SERVER_REPLY2=1 z2k_ow_preflight_wanted \
    && _t_bad "Без шага в профиле правило NAT не требуется" || _t_ok

unset Z2K_GV_SERVER_REPLY2 Z2K_CATEGORY_YOUTUBE
z2k_ow_preflight_wanted && _t_ok || _t_bad "Без заданных ключей preflight должен работать"
Z2K_CATEGORY_YOUTUBE=0 z2k_ow_preflight_wanted && _t_bad "Без категории YouTube preflight должен отключаться" || _t_ok
Z2K_GV_SERVER_REPLY2=0 Z2K_CATEGORY_YOUTUBE=1
export Z2K_GV_SERVER_REPLY2 Z2K_CATEGORY_YOUTUBE
z2k_ow_preflight_apply && _t_ok || _t_bad "выключенная проверка удаляет свою таблицу"
assert_contains "отключение чистит только таблицу preflight" "$NFT_CALLS" \
    'delete table inet z2k_preflight'
assert_not_contains "отключение не меняет fw4 таблицу" "$NFT_CALLS" 'inet fw4'

: > "$NFT_CALLS"; rm -f "$NFT_BATCH"
Z2K_GV_SERVER_REPLY2=1; export Z2K_GV_SERVER_REPLY2
z2k_ow_preflight_apply && _t_ok || _t_bad "создание таблицы preflight"
assert_contains "таблица создаётся под собственным именем" "$NFT_BATCH" \
    'add table inet z2k_preflight'
assert_contains "hook выполняется перед NAT fw4" "$NFT_BATCH" \
    'priority srcnat - 1'
assert_contains "NAT ограничен mark движка и TCP 443" "$NFT_BATCH" \
    'meta nfproto ipv4 meta mark & 0x40000000 == 0x40000000 tcp dport 443 masquerade'
assert_contains "NAT помечен владельцем OpenWrt" "$NFT_BATCH" \
    'comment "z2k-openwrt: googlevideo preflight"'

NFT_HAS_CHAIN=1; NFT_HAS_TABLE=1; export NFT_HAS_CHAIN NFT_HAS_TABLE
: > "$NFT_CALLS"; rm -f "$NFT_BATCH"
z2k_ow_preflight_apply && _t_ok || _t_bad "обновление существующей таблицы"
assert_contains "повторная настройка атомарно заменяет только свою таблицу" "$NFT_BATCH" \
    'delete table inet z2k_preflight'
assert_contains "при замене восстанавливается входное ограничение MSS" "$NFT_BATCH" \
    'inbound HTTPS MSS'
assert_not_contains "повторная настройка не создаёт чужую цепь" "$NFT_BATCH" 'add chain inet fw4'

DESYNC_MARK='0x40000000; add rule inet fw4 input accept'
export DESYNC_MARK
: > "$NFT_CALLS"; rm -f "$NFT_BATCH"
z2k_ow_preflight_apply && _t_bad "недоверенная метка принята" || _t_ok
assert_not_contains "невалидная метка не попадает в nft batch" "$NFT_CALLS" '"-f -"'

DESYNC_MARK=0x40000000; Z2K_CATEGORY_YOUTUBE=0
export DESYNC_MARK Z2K_CATEGORY_YOUTUBE
: > "$NFT_CALLS"
z2k_ow_preflight_apply && _t_ok || _t_bad "категория YouTube снимает preflight"
assert_contains "выключенная категория удаляет только свою таблицу" "$NFT_CALLS" \
    'delete table inet z2k_preflight'

assert_contains "Lua-модуль загружается из OpenWrt payload" \
    "$REPO/platform/openwrt/optbase.sh" 'z2k-preflight'
assert_contains "основная служба подключает nft adapter" \
    "$REPO/platform/openwrt/files/etc/init.d/z2k" 'preflight.sh'
assert_contains "firewall apply восстанавливает NAT-правило" \
    "$REPO/platform/openwrt/firewall.sh" 'z2k_ow_preflight_apply'

_t_done
