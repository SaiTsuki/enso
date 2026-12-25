#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
# Собирает Android-плагин воспроизведения «Круга» в AAR установленными средствами:
# javac, android.jar из Android SDK и классы Godot из шаблона экспорта. Без Gradle и без скачиваний.
# Инструменты и их настройка — в build_env.sh в корне проекта.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/../build_env.sh"

env_templates
env_android
BR="$KRUG_BUILD_ROOT"
JDK="$KRUG_JDK"
ANDROID_JAR="$KRUG_ANDROID_JAR"
GODOT_JAR="$BR/plugin/lib/classes.jar"
OUT="$BR/plugin/build"

# Классы Godot для компиляции берутся из исходного шаблона редактора, один раз.
if [ ! -f "$GODOT_JAR" ]; then
	[ -f "$KRUG_TEMPLATES/android_source.zip" ] || { echo "в шаблонах экспорта нет android_source.zip: $KRUG_TEMPLATES" >&2; exit 1; }
	mkdir -p "$(dirname "$GODOT_JAR")"
	unzip -o -q "$KRUG_TEMPLATES/android_source.zip" "libs/debug/godot-lib.template_debug.aar" -d "$BR/plugin"
	unzip -o -q "$BR/plugin/libs/debug/godot-lib.template_debug.aar" "classes.jar" -d "$BR/plugin/lib"
fi
rm -rf "$OUT"
mkdir -p "$OUT/classes"

SOURCES=$(find "$HERE/src" -name '*.java')
# классы Godot собраны под Java 17, поэтому нужен новый компилятор; на выходе байткод Java 11
"$JDK/bin/javac" --release 11 -Xlint:-options -classpath "$GODOT_JAR:$ANDROID_JAR" -d "$OUT/classes" $SOURCES
"$JDK/bin/jar" cf "$OUT/classes.jar" -C "$OUT/classes" .
rm -f "$HERE/plugins/krugaudio.aar"
"$JDK/bin/jar" cf "$HERE/plugins/krugaudio.aar" -C "$HERE" AndroidManifest.xml -C "$OUT" classes.jar
ls -la "$HERE/plugins/krugaudio.aar"
echo "готово"
