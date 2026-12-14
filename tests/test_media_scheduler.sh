#!/bin/sh
# Проверяем реальный cron и пути задания на OpenWrt без сетевых обращений.
set -eu
cd "$(dirname "$0")/.."
box=$(mktemp -d)
trap 'rm -rf "$box"' EXIT
export Z2K_ROOT="$box/root" Z2K_ETC="$box/etc" Z2K_TMP="$box/tmp" Z2K_CRON_TAB="$box/cron"
mkdir -p "$Z2K_ROOT/platform" "$Z2K_ETC/state" "$Z2K_TMP/runtime/media" "$Z2K_ROOT/webpanel/cgi" "$Z2K_ROOT/bin"
ln -s "$PWD/platform/openwrt" "$Z2K_ROOT/platform/openwrt"
cp files/z2k-media-test.sh "$Z2K_ROOT/"
cp webpanel/cgi/actions.sh "$Z2K_ROOT/webpanel/cgi/"
. platform/openwrt/paths.sh
. platform/openwrt/schedule.sh
printf 'tag=r-89.1\nseq=219\n' > "$Z2K_STATE/installed-release"
touch "$Z2K_RUN/media/receipt" "$Z2K_CORE_READY"
ln -s /bin/false "$Z2K_ROOT/bin/z2k-detect"
# В BusyBox OpenWrt нет cksum. Первые шесть цифр SHA-256 дают 1799.
mkdir "$box/bin"
printf '#!/bin/sh\nexit 127\n' > "$box/bin/cksum"
printf '#!/bin/sh\ncat >/dev/null\necho 000707abcdef\n' > "$box/bin/sha256sum"
cat > "$box/bin/sleep" <<'EOF'
#!/bin/sh
echo "$1" > "$Z2K_ETC/delay"
echo Z2K_MEDIA_NIGHTLY=0 >> "$Z2K_ETC/config"
EOF
chmod +x "$box/bin/"*
export PATH="$box/bin:$PATH"
for h in 04 05 02; do
    printf 'Z2K_AU_HOUR=%s\nZ2K_MEDIA_NIGHTLY=0\n' "$h" > "$Z2K_CONFIG"
    z2k_ow_cron_install
    hour=4
    [ "$h" != 04 ] || hour=5
    [ "$(grep -c z2k-media-night "$box/cron")" = 1 ]
    grep -Fxq "30 $hour * * * sh $Z2K_ROOT/z2k-media-test.sh nightly # z2k-media-night" "$box/cron"
    sh "$Z2K_ROOT/z2k-media-test.sh" nightly
    [ ! -e "$Z2K_RUN/media/pid" ]
    [ ! -e "$Z2K_ETC/delay" ]
    printf 'Z2K_AU_HOUR=%s\nZ2K_MEDIA_NIGHTLY=1\n' "$h" > "$Z2K_CONFIG"
    sh "$Z2K_ROOT/z2k-media-test.sh" nightly
    expected=599
    [ "$h" != 02 ] || expected=1799
    [ "$(cat "$Z2K_ETC/delay")" = "$expected" ]
    rm "$Z2K_ETC/delay"
done
sh platform/openwrt/z2ow.sh media stop
[ "$(cat "$Z2K_RUN/media/stop")" = r-89.1 ]
z2k_ow_cron_remove
! grep -q z2k-media-night "$box/cron"
echo '[PASS] Час обновления, отключение замеров, остановка и удаление cron'
