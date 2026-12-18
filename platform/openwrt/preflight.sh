#!/bin/sh
# NAT для повторного IPv4 SYN, который отправляет Lua-проверка Googlevideo.

Z2K_PREFLIGHT_TABLE="${Z2K_PREFLIGHT_TABLE:-z2k_preflight}"

z2k_ow_preflight_wanted() {
    # Как в z2k, правило NAT следует за собранным профилем. Смена флага
    # до пересборки не должна лишать ещё активный шаг повторного SYN.
    if [ "${NFQWS2_OPT+x}" = x ]; then
        case "$NFQWS2_OPT" in
            *--lua-desync=z2k_preflight:*) return 0 ;;
            *) return 1 ;;
        esac
    fi
    # Диагностика читает только флаги, не исполняя конфиг.
    [ "${Z2K_GV_SERVER_REPLY2:-1}" = 1 ] \
        && [ "${Z2K_CATEGORY_YOUTUBE:-1}" != 0 ]
}

# Проверяем все таблицы ip6 и inet, включая пользовательские. Не загружаем
# содержимое наборов адресов. Неполный вывод nft не доказывает отсутствие NAT.
z2k_ow_preflight_native_v6() {
    [ "${DISABLE_IPV6:-1}" = 0 ] || return 1
    { nft -t list ruleset 2>/dev/null && printf '\n%s\n' 'z2k-ruleset-complete'; } |
        awk '
            $1 == "table" {
                relevant = ($2 == "ip6" || $2 == "inet")
                if ($2 == "inet" && $3 == "fw4") has_fw4_table = 1
            }
            $1 == "z2k-ruleset-complete" {complete = 1}
            relevant {
                sub(/ comment ".*/, "")
                if (/meta nfproto ipv4[[:space:]]/) next
                if (/(^|[[:space:]])(masquerade|snat)([[:space:]]|$)/) nat = 1
            }
            END {exit !(complete && has_fw4_table && !nat)}
        '
}

z2k_ow_preflight_v6_gate() {
    case "${NFQWS2_OPT:-}" in *--lua-desync=z2k_preflight:*:v6*) ;; *) return 0 ;; esac
    z2k_ow_preflight_native_v6 && return 0
    # Меняем только аргументы текущего запуска. При смене сети решение
    # принимается заново, сохранённый профиль остаётся общим с z2k.
    NFQWS2_OPT=$(printf '%s\n' "$NFQWS2_OPT" |
        sed -E 's/(--lua-desync=z2k_preflight:[^[:space:]]*):v6([[:space:]]|$)/\1\2/g')
}

z2k_ow_preflight_remove() {
    nft delete table inet "$Z2K_PREFLIGHT_TABLE" >/dev/null 2>&1 || true
}

z2k_ow_preflight_apply() {
    local _mark="${DESYNC_MARK:-0x40000000}" _mark_hex _replace=0
    if ! z2k_ow_preflight_wanted; then
        z2k_ow_preflight_remove
        return $?
    fi
    [ "${INIT_APPLY_FW:-1}" = 1 ] || return 1
    case "$_mark" in 0x[0-9a-fA-F]*) ;; *) return 1 ;; esac
    _mark_hex=${_mark#0x}
    case "$_mark_hex" in ''|*[!0-9a-fA-F]*) return 1 ;; esac
    [ "${#_mark_hex}" -le 8 ] || return 1
    nft list table inet "$Z2K_PREFLIGHT_TABLE" >/dev/null 2>&1 && _replace=1
    {
        [ "$_replace" -eq 0 ] || printf 'delete table inet %s\n' "$Z2K_PREFLIGHT_TABLE"
        printf 'add table inet %s\n' "$Z2K_PREFLIGHT_TABLE"
        printf 'add chain inet %s postrouting { type nat hook postrouting priority srcnat - 1; policy accept; }\n' "$Z2K_PREFLIGHT_TABLE"
        printf 'add rule inet %s postrouting meta nfproto ipv4 meta mark & %s == %s tcp dport 443 masquerade comment "z2k-openwrt: googlevideo preflight"\n' \
            "$Z2K_PREFLIGHT_TABLE" "$_mark" "$_mark"
        printf 'add chain inet %s forward { type filter hook forward priority mangle; policy accept; }\n' "$Z2K_PREFLIGHT_TABLE"
        printf 'add rule inet %s forward ct direction reply tcp sport 443 tcp flags & (syn | rst) == syn tcp option maxseg size set rt mtu comment "z2k-openwrt: inbound HTTPS MSS"\n' \
            "$Z2K_PREFLIGHT_TABLE"
    } | nft -f -
}

# Проверяем обе цепочки независимо от правил основной очереди. nft может
# дополнять шестнадцатеричные значения нулями и сокращать вывод сравнения.
z2k_ow_preflight_verify() {
    z2k_ow_preflight_wanted || return 0
    nft list table inet "$Z2K_PREFLIGHT_TABLE" 2>/dev/null |
        awk -v mark="${DESYNC_MARK:-0x40000000}" '
            function hex(s) {s=tolower(s); sub(/^0x0*/, "", s); return s}
            $1=="chain" {c=$2}
            $1=="}" {c=""}
            c=="postrouting" && /type nat hook postrouting / {post=1}
            c=="forward" && /type filter hook forward / {fwd=1}
            c=="postrouting" && /meta nfproto ipv4/ && /tcp dport 443 masquerade/ &&
              /comment "z2k-openwrt: googlevideo preflight"/ {
                for (i=1; i<=NF-5; i++)
                    if ($i=="meta" && $(i+1)=="mark" && $(i+2)=="&" &&
                       hex($(i+3))==hex(mark) && $(i+4)=="==" && hex($(i+5))==hex(mark)) nat=1
            }
            c=="forward" && /ct direction reply/ && /tcp sport 443 / &&
              /tcp flags .*syn/ && /tcp option maxseg size set rt mtu/ &&
              /comment "z2k-openwrt: inbound HTTPS MSS"/ {mss=1}
            END {exit !(post && nat && fwd && mss)}
        '
}
