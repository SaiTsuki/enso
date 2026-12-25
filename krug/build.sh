#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
# Сборка «Круга»: APK для Android (arm64) и бинарник для Linux.
# Без Gradle и без скачиваний: нужны редактор Godot с шаблонами экспорта, JDK и Android SDK;
# плагин фонового звука встраивается в готовый APK скриптом android/inject.py.
# Инструменты и их настройка — в build_env.sh. Аргумент: all (по умолчанию) | linux | android
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$PWD"
. ./build_env.sh
ONLY="${1:-all}"
case "$ONLY" in all|linux|android) ;; *) echo "неизвестная цель: $ONLY (all | linux | android)" >&2; exit 2 ;; esac
VERSION="$(sed -n 's/^config\/version="\(.*\)"$/\1/p' project.godot)"
# код версии из трёх чисел: 0.1.4 → 104, 1.2.0 → 10200
CODE="$(echo "$VERSION" | awk -F. '{ printf "%d", ($1 * 10000) + ($2 * 100) + $3 }')"
BR="$KRUG_BUILD_ROOT"
OUT="${KRUG_OUT:-$ROOT/out}"

env_godot
env_templates
# ключ подписи нужен только Android; linux собирается без Android SDK
KS="${KRUG_KEYSTORE:-}"
KS_USER=""
KS_PASS=""
if [ "$ONLY" != linux ]; then
	env_android
	env_keystore
	KS="$KRUG_KEYSTORE"
	KS_USER="androiddebugkey"
	KS_PASS="android"
fi

mkdir -p "$OUT" "$BR/xdg/data" "$BR/xdg/config/godot" "$BR/xdg/cache"
# Шаблоны экспорта — символическими ссылками в XDG-каталог рабочего каталога, туда смотрит копия редактора.
TPL="$BR/xdg/data/godot/export_templates/$KRUG_VER.stable"
mkdir -p "$TPL"
for f in version.txt linux_release.x86_64 android_debug.apk android_release.apk; do
	ln -sfn "$KRUG_TEMPLATES/$f" "$TPL/$f"
done
if [ "$ONLY" != linux ]; then
	# Настройки редактора — текстовый ресурс Godot, а не ini-файл.
	cat > "$BR/xdg/config/godot/editor_settings-$KRUG_VER.tres" <<EOF
[gd_resource type="EditorSettings" format=3]

[resource]

export/android/android_sdk_path = "$KRUG_SDK"
export/android/java_sdk_path = "$KRUG_JAVA_HOME"
EOF
fi
export XDG_DATA_HOME="$BR/xdg/data" XDG_CONFIG_HOME="$BR/xdg/config" XDG_CACHE_HOME="$BR/xdg/cache"
G="$KRUG_G"

# Пресеты экспорта собираются здесь: в них путь к ключу подписи, поэтому в проекте лежит шаблон
# без ключа. На время сборки он подменяется и возвращается на место при любом выходе.
PRESET="export_presets.cfg"
KEEP="$BR/export_presets.keep"
HAD=0
if [ -f "$PRESET" ]; then
	cp -p "$PRESET" "$KEEP"
	HAD=1
fi
restore_presets() {
	if [ "$HAD" = 1 ]; then
		cp -p "$KEEP" "$PRESET"
	else
		rm -f "$PRESET"
	fi
}
trap restore_presets EXIT

cat > "$PRESET" <<EOF
[preset.0]
name="Linux"
platform="Linux"
runnable=true
export_filter="all_resources"
include_filter=""
exclude_filter=""
export_path=""
script_export_mode=2

[preset.0.options]
custom_template/debug=""
custom_template/release=""
debug/export_console_wrapper=0
binary_format/embed_pck=true
texture_format/s3tc_bptc=true
texture_format/etc2_astc=false
binary_format/architecture="x86_64"

[preset.1]
name="Android"
platform="Android"
runnable=true
export_filter="all_resources"
include_filter=""
exclude_filter=""
export_path=""
script_export_mode=2

[preset.1.options]
custom_template/debug=""
custom_template/release=""
gradle_build/use_gradle_build=false
gradle_build/compress_native_libraries=false
architectures/armeabi-v7a=false
architectures/arm64-v8a=true
architectures/x86=false
architectures/x86_64=false
version/code=$CODE
version/name="$VERSION"
package/unique_name="ru.streaming.krug"
package/name="Круг"
permissions/custom_permissions=PackedStringArray("android.permission.INTERNET", "android.permission.WAKE_LOCK", "android.permission.FOREGROUND_SERVICE", "android.permission.FOREGROUND_SERVICE_MEDIA_PLAYBACK", "android.permission.POST_NOTIFICATIONS")
plugins/KrugAudio=true
launcher_icons/main_192x192="res://icon_192.png"
launcher_icons/adaptive_foreground_432x432="res://icon_foreground_432.png"
launcher_icons/adaptive_background_432x432="res://icon_background_432.png"
launcher_icons/adaptive_monochrome_432x432="res://icon_monochrome_432.png"
keystore/release="$KS"
keystore/release_user="$KS_USER"
keystore/release_password="$KS_PASS"
texture_format/s3tc_bptc=true
texture_format/etc2_astc=true
EOF

if [ "$ONLY" != linux ]; then
	# Плагин собирается до импорта: при первом импорте редактор читает его описание (krugaudio.gdap).
	bash android/build_plugin.sh >"$BR/product-plugin.log" 2>&1 || { tail -20 "$BR/product-plugin.log"; exit 1; }
fi

# Импорт и проверка скриптов: экспорт «удачен» даже с битым скриптом, ошибки видны в логе.
"$G" --headless --path "$ROOT" --import >"$BR/product-import.log" 2>&1 || { tail -20 "$BR/product-import.log"; exit 1; }
if grep -qE "SCRIPT ERROR|Parse Error|Failed to load script" "$BR/product-import.log"; then
	grep -E -A3 "SCRIPT ERROR|Parse Error|Failed to load script" "$BR/product-import.log" | head -30
	exit 1
fi

if [ "$ONLY" = all ] || [ "$ONLY" = linux ]; then
	"$G" --headless --path "$ROOT" --export-release "Linux" "$OUT/krug-v$VERSION-linux.x86_64" >"$BR/product-linux.log" 2>&1 || { tail -20 "$BR/product-linux.log"; exit 1; }
	echo "готово: $OUT/krug-v$VERSION-linux.x86_64 ($(du -h "$OUT/krug-v$VERSION-linux.x86_64" | cut -f1))"
fi

if [ "$ONLY" = all ] || [ "$ONLY" = android ]; then
	# Экспортёр без Gradle игнорирует Android-плагины: классы и сервис дописываются вручную.
	"$G" --headless --path "$ROOT" --export-release "Android" "$OUT/krug-raw.apk" >"$BR/product-android.log" 2>&1 || { grep -vE "^\s*$" "$BR/product-android.log" | tail -30; exit 1; }
	python3 android/inject.py --apk "$OUT/krug-raw.apk" --out "$OUT/krug-v$VERSION-android.apk" --jar "$BR/plugin/build/classes.jar" \
		--keystore "$KS" --build-tools "$KRUG_BUILD_TOOLS" --android-jar "$KRUG_ANDROID_JAR" \
		--java "$KRUG_JAVA_HOME/bin/java"
	rm -f "$OUT/krug-raw.apk" "$OUT/krug-raw.apk.idsig"
	echo "готово: $OUT/krug-v$VERSION-android.apk ($(du -h "$OUT/krug-v$VERSION-android.apk" | cut -f1), код версии $CODE)"
fi
