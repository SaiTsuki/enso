# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
# Определяет инструменты сборки «Круга». Сам не запускается: его читают build.sh и android/build_plugin.sh.
#
# Любой путь можно задать переменными окружения или один раз записать в build.local.sh в корне проекта
# (в репозиторий этот файл не входит). Значения из build.local.sh дополняют переменные окружения.
#
#   KRUG_GODOT        редактор Godot (бинарник); иначе сборка из Steam, иначе godot в PATH
#   KRUG_TEMPLATES    каталог шаблонов экспорта; иначе ищется рядом с редактором из Steam или в ~/.local/share
#   KRUG_SDK          Android SDK; иначе ANDROID_HOME или ANDROID_SDK_ROOT
#   KRUG_JDK          JDK с javac 17+ для компиляции плагина; иначе JAVA_HOME, иначе javac из PATH
#   KRUG_JAVA_HOME    JDK, чьей java работают инструменты SDK; по умолчанию тот же
#   KRUG_BUILD_TOOLS  каталог build-tools из SDK; иначе самый свежий
#   KRUG_ANDROID_JAR  android.jar; иначе из самой свежей платформы
#   KRUG_KEYSTORE     хранилище ключа подписи APK; иначе отладочное в KRUG_BUILD_ROOT
#   KRUG_BUILD_ROOT   рабочий каталог сборки (по умолчанию ~/.cache/krug-build)
#   KRUG_OUT          куда класть результат (только build.sh; по умолчанию ./out)

KRUG_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[ -f "$KRUG_ROOT/build.local.sh" ] && . "$KRUG_ROOT/build.local.sh"
KRUG_BUILD_ROOT="${KRUG_BUILD_ROOT:-$HOME/.cache/krug-build}"
STEAM_GODOT="$HOME/.local/share/Steam/steamapps/common/Godot Engine"
# версия движка — из features проекта: по ней ищутся шаблоны экспорта
KRUG_VER="$(sed -n 's/^config\/features=PackedStringArray("\([0-9.]*\)".*/\1/p' "$KRUG_ROOT/project.godot")"

die() { echo "$*" >&2; exit 1; }

# самый свежий подкаталог: сортировка по номерам версии, а не по алфавиту
newest_dir() { ls -1d "$1"/*/ 2>/dev/null | sort -V | tail -n 1; }

env_godot() {
	if [ -z "${KRUG_GODOT:-}" ]; then
		if [ -x "$STEAM_GODOT/godot.x11.opt.tools.64" ]; then
			KRUG_GODOT="$STEAM_GODOT/godot.x11.opt.tools.64"
		elif command -v godot >/dev/null 2>&1; then
			KRUG_GODOT="$(command -v godot)"
		else
			die "не найден редактор Godot: задайте KRUG_GODOT"
		fi
	fi
	[ -x "$KRUG_GODOT" ] || die "нет редактора Godot: $KRUG_GODOT"
	# Сборка из Steam хранит данные рядом с бинарником и не смотрит XDG-каталоги, а при прямом запуске
	# трогала бы настройки самого редактора. Поэтому сборка всегда идёт копией в рабочем каталоге;
	# копия обновляется, когда редактор новее.
	KRUG_G="$KRUG_BUILD_ROOT/godot/godot"
	mkdir -p "$KRUG_BUILD_ROOT/godot"
	if [ ! -x "$KRUG_G" ] || [ "$KRUG_GODOT" -nt "$KRUG_G" ]; then
		cp "$KRUG_GODOT" "$KRUG_G"
	fi
}

env_templates() {
	local d
	if [ -z "${KRUG_TEMPLATES:-}" ]; then
		for d in "$STEAM_GODOT/editor_data/export_templates/$KRUG_VER.stable" \
			"$HOME/.local/share/godot/export_templates/$KRUG_VER.stable"; do
			if [ -f "$d/android_release.apk" ] && [ -f "$d/linux_release.x86_64" ]; then
				KRUG_TEMPLATES="$d"
				break
			fi
		done
	fi
	[ -f "${KRUG_TEMPLATES:-}/android_release.apk" ] && [ -f "${KRUG_TEMPLATES:-}/linux_release.x86_64" ] \
		|| die "нет шаблонов экспорта Godot $KRUG_VER: задайте KRUG_TEMPLATES"
}

env_android() {
	if [ -z "${KRUG_SDK:-}" ]; then
		KRUG_SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
	fi
	[ -d "$KRUG_SDK" ] || die "не найден Android SDK: задайте KRUG_SDK или ANDROID_HOME"
	if [ -z "${KRUG_JDK:-}" ]; then
		if [ -n "${JAVA_HOME:-}" ] && [ -x "$JAVA_HOME/bin/javac" ]; then
			KRUG_JDK="$JAVA_HOME"
		elif command -v javac >/dev/null 2>&1; then
			KRUG_JDK="$(dirname "$(dirname "$(readlink -f "$(command -v javac)")")")"
		else
			die "не найден JDK: задайте KRUG_JDK"
		fi
	fi
	[ -x "$KRUG_JDK/bin/javac" ] || die "нет javac в $KRUG_JDK"
	KRUG_JAVA_HOME="${KRUG_JAVA_HOME:-$KRUG_JDK}"
	[ -x "$KRUG_JAVA_HOME/bin/java" ] || die "нет java в $KRUG_JAVA_HOME"
	KRUG_BUILD_TOOLS="${KRUG_BUILD_TOOLS:-$(newest_dir "$KRUG_SDK/build-tools")}"
	KRUG_ANDROID_JAR="${KRUG_ANDROID_JAR:-$(newest_dir "$KRUG_SDK/platforms")android.jar}"
	[ -x "$KRUG_BUILD_TOOLS/aapt2" ] || die "в SDK нет build-tools (aapt2): $KRUG_SDK"
	[ -f "$KRUG_ANDROID_JAR" ] || die "в SDK нет платформы Android (android.jar): $KRUG_SDK"
}

env_keystore() {
	KRUG_KEYSTORE="${KRUG_KEYSTORE:-$KRUG_BUILD_ROOT/debug.keystore}"
	if [ ! -f "$KRUG_KEYSTORE" ]; then
		# Отладочный ключ подписи APK: подписанное им обновление ставится поверх прежней сборки.
		"$KRUG_JAVA_HOME/bin/keytool" -genkeypair -keystore "$KRUG_KEYSTORE" -alias androiddebugkey -keyalg RSA \
			-keysize 2048 -validity 10000 -storepass android -keypass android -dname "CN=Android Debug, O=Android, C=US" >/dev/null 2>&1 \
			|| die "не удалось создать ключ подписи: $KRUG_KEYSTORE"
	fi
}
