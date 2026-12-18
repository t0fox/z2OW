#!/bin/sh
# OpenWrt: обновление записей Meta после релиза и повтор после ошибок.
Z2K_ROOT="${Z2K_ROOT:-/usr/lib/z2k}"
# shellcheck disable=SC1091
. "$Z2K_ROOT/platform/openwrt/paths.sh" || exit 1
. "$Z2K_ROOT/platform/openwrt/insta-ip.sh" || exit 1
. "$Z2K_ROOT/platform/openwrt/release_state.sh" || exit 1

meta_enabled() {
    [ -r "$Z2K_CONFIG" ] || return 1
    awk -F= '/^Z2K_INSTA_(DNS|IP_REFRESH)=/ {gsub(/[" ]/, "", $2); flag[$1]=$2}
        END {exit (flag["Z2K_INSTA_DNS"]=="0" || flag["Z2K_INSTA_IP_REFRESH"]=="0")}' "$Z2K_CONFIG"
}

refresh() {
    mkdir -p "$Z2K_LOG" || return 1
    Z2K_PLATFORM=openwrt ZAPRET2_DIR="$Z2K_ROOT" CONFIG_FILE="$Z2K_CONFIG" \
        LOG_FILE="$Z2K_LOG/z2k-insta-refresh.log" sh "$Z2K_ROOT/z2k-insta-ip-refresh.sh" "$1"
}

check() {
    local tag checked last delay now pending_at next marker="$Z2K_STATE/meta-dns-release" retry="$Z2K_RUN/meta-dns-retry"
    tag=$(z2k_ow_release_state_payload_tag) || return 0
    [ ! -e "${Z2K_OW_INSTALL_LOCK:-/usr/lib/.z2k-install.lock}" ] || return 0
    mkdir -p "$Z2K_RUN" || return 1
    checked=$(cat "$marker" 2>/dev/null)
    if [ "$tag" != "$checked" ]; then
        refresh refresh || return 1
        printf '%s\n' "$tag" > "$marker.new" && mv -f "$marker.new" "$marker" || return 1
        rm -f "$retry"
        return 0
    fi
    [ -s "$Z2K_META_PENDING" ] || { rm -f "$retry"; return 0; }
    now=$(date +%s) || return 1
    pending_at=$(date -r "$Z2K_META_PENDING" +%s 2>/dev/null) || return 1
    last=0 delay=1800
    if [ -r "$retry" ]; then read -r last delay < "$retry"; fi
    case "$last" in ''|*[!0-9]*) last=0 ;; esac
    case "$delay" in 1800|3600|7200|14400|28800|57600|86400) ;; *) delay=1800 ;; esac
    if [ "$last" -lt "$pending_at" ]; then last=$pending_at; delay=1800; fi
    [ "$((now - last))" -ge "$delay" ] || return 0
    next=$((delay * 2))
    [ "$next" -le 86400 ] || next=86400
    refresh retry || return 1
    printf '%s %s\n' "$(date +%s)" "$next" > "$retry.new" && mv -f "$retry.new" "$retry"
}

case "${1:-check}" in
    check)
        [ ! -e "${Z2K_OW_INSTALL_LOCK:-/usr/lib/.z2k-install.lock}" ] || exit 0
        ledger="${Z2K_AGH_STATE_DIR:-$Z2K_STATE/agh-sync}/owned"
        if [ -s "$ledger" ] && awk '$1 ~ /(^|[.])whatsapp[.](com|net)$/ {found=1} END {exit !found}' "$ledger"; then
            sh "$Z2K_ROOT/z2k-agh-sync.sh" retire-whatsapp || echo 'Не удалось снять привязки WhatsApp в AdGuard Home' >&2
        fi
        if meta_enabled; then
            check
        elif [ -s "$Z2K_INSTA_HOSTS_FILE" ]; then
            z2k_ow_meta_refresh_lock || exit 1
            trap z2k_ow_meta_refresh_unlock EXIT
            z2k_ow_insta_retire_wa || exit 1
        fi ;;
    *) exit 2 ;;
esac
