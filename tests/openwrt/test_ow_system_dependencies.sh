#!/bin/sh
. "$(dirname "$0")/helper.sh"
. "$(dirname "$0")/luci_fixture.sh"
_t_plan "ow-system-dependencies"
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/z2k-ow-system-dependencies.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT INT TERM
SYS="$T/sys"
export Z2K_OW_SYSROOT="$SYS" Z2K_TEST_DEP_STATE="$T"
mkdir -p "$SYS/etc/init.d"
luci_fixture_seed "$SYS" || exit 1
_luci_before="$(luci_fixture_state "$SYS")" || exit 1

cat > "$T/lighttpd-init" <<'INIT'
#!/bin/sh
printf '%s\n' "$1" >> "$Z2K_TEST_DEP_STATE/lighttpd.log"
case "$1" in
    running) test -f "$Z2K_TEST_DEP_STATE/lighttpd-running" ;;
    stop|disable)
        case "$1" in stop) state=running ;; disable) state=enabled ;; esac
        rm -f "$Z2K_TEST_DEP_STATE/lighttpd-$state"
        ;;
    *) exit 2 ;;
esac
INIT
chmod 0755 "$T/lighttpd-init"

. "$REPO/platform/openwrt/release.sh"
curl() { [ "$1" = --version ] && [ -f "$T/curl-works" ]; }
wget() { return 0; }

apk() {
    case "$1" in
        info) [ "$3" = tcpdump ] && [ "$TCPDUMP_INSTALLED" = 1 ]; return $? ;;
        add|fix) printf '%s\n' "$*" >> "$T/packages.log" ;;
        *) return 2 ;;
    esac
    if [ "$*" = "fix --reinstall curl" ] && [ "$CURL_REPAIR" = 1 ]; then
        touch "$T/curl-works"
    fi
}

opkg() {
    case "$1 ${2:-}" in
        'list-installed curl') printf 'curl - 8.19.0-r2\n'; return 0 ;;
        'list-upgradable ')
            printf 'libcurl4 - 8.12.1-r1 - %s\n' "${LIBCURL_CANDIDATE:-8.18.0-r1}"
            return 0 ;;
        'upgrade libcurl4')
            printf '%s\n' "$*" >> "$T/packages.log"
            [ "${LIBCURL_REPAIR:-0}" != 1 ] || touch "$T/curl-works"
            return 0 ;;
        'status tcpdump')
            [ "$TCPDUMP_INSTALLED" = 1 ] && printf 'Status: install ok installed\n'
            return 0
            ;;
        'status lighttpd')
            [ ! -f "$T/lighttpd-installed" ] || printf 'Status: install ok installed\n'
            return 0
            ;;
        '--force-reinstall install')
            printf '%s\n' "$*" >> "$T/packages.log"
            [ "$CURL_REPAIR" != 1 ] || touch "$T/curl-works"
            return 0
            ;;
        install\ *) printf '%s\n' "$*" >> "$T/packages.log" ;;
        *) return 2 ;;
    esac
    if [ ! -e "$SYS/etc/init.d/lighttpd" ]; then
        cp "$T/lighttpd-init" "$SYS/etc/init.d/lighttpd" || return 2
        touch "$T/lighttpd-installed" "$T/lighttpd-enabled" "$T/lighttpd-running"
    fi
    return "${OPKG_INSTALL_STATUS:-0}"
}

for Z2K_PACKAGE_MANAGER in apk opkg; do
    TCPDUMP_INSTALLED=1 CURL_REPAIR=0
    : > "$T/packages.log"
    rm -f "$T/curl-works"
    if (set -e; z2k_ow_system_dependencies) > "$T/deps.out" 2>&1; then
        _t_bad "$Z2K_PACKAGE_MANAGER принял нерабочий curl при наличии wget"
    else
        assert_contains "$Z2K_PACKAGE_MANAGER сообщает об ошибке curl" "$T/deps.out" 'curl не работает'
    fi
    assert_contains "$Z2K_PACKAGE_MANAGER включает curl в зависимости runtime" "$T/packages.log" ' curl'
    assert_not_contains "$Z2K_PACKAGE_MANAGER исключает конфликтующий tcpdump-mini" "$T/packages.log" '(^|[[:space:]])tcpdump-mini([[:space:]]|$)'

    TCPDUMP_INSTALLED=0 CURL_REPAIR=1
    : > "$T/packages.log"
    if (set -e; z2k_ow_system_dependencies) && curl --version; then
        _t_ok
    else
        _t_bad "$Z2K_PACKAGE_MANAGER не починил curl при повторной установке"
    fi
    assert_contains "$Z2K_PACKAGE_MANAGER ставит tcpdump-mini при отсутствии tcpdump" "$T/packages.log" 'tcpdump-mini'
    case "$Z2K_PACKAGE_MANAGER" in
        apk)
            assert_contains "apk переустанавливает неисправный curl" "$T/packages.log" 'fix --reinstall curl'
            assert_contains "apk ставит lighttpd без автозапуска" "$T/packages.log" 'add --no-scripts lighttpd'
            ;;
        opkg)
            assert_contains "opkg переустанавливает неисправный curl" "$T/packages.log" '--force-reinstall install curl'
            ;;
    esac
done

# RouteRich может сохранить старую libcurl4 после установки нового клиента.
LIBCURL_CANDIDATE=8.19.0-r2 LIBCURL_REPAIR=1
rm -f "$T/curl-works"
: > "$T/packages.log"
(set -eu; z2k_ow_system_dependencies) && curl --version && _t_ok || _t_bad "обновление libcurl4 не восстановило curl"
assert_contains "подбирается версия библиотеки установленного клиента" "$T/packages.log" 'upgrade libcurl4'
assert_not_contains "исправный клиент не переустанавливается" "$T/packages.log" '--force-reinstall'
: > "$T/packages.log"
(set -eu; z2k_ow_system_dependencies) || _t_bad "повторная установка с исправным curl"
assert_not_contains "исправный curl не требует обновления библиотеки" "$T/packages.log" 'upgrade libcurl4'
LIBCURL_REPAIR=0
rm -f "$T/curl-works"
: > "$T/packages.log"
(set -eu; z2k_ow_system_dependencies) || _t_bad "не сработала переустановка после обновления библиотеки"
assert_contains "после безрезультатного обновления переустанавливается curl" "$T/packages.log" '--force-reinstall install curl'
LIBCURL_CANDIDATE=8.20.0-r1
rm -f "$T/curl-works"
: > "$T/packages.log"
(set -eu; z2k_ow_system_dependencies) || _t_bad "не сработала переустановка при несовпадении версий"
assert_not_contains "чужая версия библиотеки не устанавливается" "$T/packages.log" 'upgrade libcurl4'
assert_contains "при несовпадении версий переустанавливается клиент" "$T/packages.log" '--force-reinstall install curl'

# opkg завершает настройку успешно распакованных пакетов даже при общем отказе.
rm -f "$SYS/etc/init.d/lighttpd" "$T/lighttpd-installed" "$T/lighttpd.log"
(set -e; OPKG_INSTALL_STATUS=37 z2k_ow_system_dependencies) > "$T/deps.out" 2>&1
assert_eq "частичная ошибка opkg сохраняет код отказа" 37 "$?"
assert_eq "частичная установка выключает только новый системный lighttpd" "disable
stop" "$(cat "$T/lighttpd.log" 2>/dev/null)"
[ ! -e "$T/lighttpd-running" ] && [ ! -e "$T/lighttpd-enabled" ] \
    && _t_ok || _t_bad "после ошибки lighttpd запущен или остался в автозапуске"

if (set -e; z2k_ow_system_dependencies); then
    _t_ok
else
    _t_bad "повтор после частичной установки opkg завершился ошибкой"
fi
[ ! -e "$T/lighttpd-running" ] && [ ! -e "$T/lighttpd-enabled" ] \
    && _t_ok || _t_bad "повтор установки оставил lighttpd запущенным или в автозапуске"

# Ранее существовавший пакет или пользовательский init-скрипт оставляем в покое.
touch "$T/lighttpd-running" "$T/lighttpd-enabled"
: > "$T/lighttpd.log"
OPKG_INSTALL_STATUS=37 z2k_ow_system_dependencies > "$T/deps.out" 2>&1
assert_eq "ошибка opkg при уже установленном lighttpd" 37 "$?"
rm -f "$T/lighttpd-installed"
OPKG_INSTALL_STATUS=37 z2k_ow_system_dependencies > "$T/deps.out" 2>&1
[ -f "$T/lighttpd-running" ] && [ -f "$T/lighttpd-enabled" ] && [ ! -s "$T/lighttpd.log" ] \
    && _t_ok || _t_bad "изменилось состояние пользовательского lighttpd"
luci_fixture_assert_unchanged "$SYS" "$_luci_before" "LuCI и настройки uhttpd сохранены"

_t_done
