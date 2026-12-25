#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
"""Встраивает в APK плагин «Круга» без Gradle: классы отдельным dex, сервис в манифест, подпись.

Экспортёр Godot без Gradle игнорирует Android-плагины. Здесь манифест читается средствами
aapt2, дополняется сервисом и ориентацией, собирается заново; APK пересобирается,
выравнивается и подписывается. Только установленные инструменты, скачиваний нет.

Использование: inject.py --apk вход.apk --out выход.apk --jar classes.jar --keystore отладочный
"""
import argparse
import os
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile
import xml.etree.ElementTree as ET

ANDROID = "http://schemas.android.com/apk/res/android"
ET.register_namespace("android", ANDROID)
PERMISSIONS = [
    "android.permission.WAKE_LOCK",
    "android.permission.FOREGROUND_SERVICE",
    "android.permission.FOREGROUND_SERVICE_MEDIA_PLAYBACK",
    "android.permission.POST_NOTIFICATIONS",
]
SERVICE = "ru.streaming.krug.KrugAudioService"
# Движок находит плагин по этой записи в манифесте; без неё singleton не появится.
PLUGIN_META = ("org.godotengine.plugin.v1.KrugAudio", "ru.streaming.krug.KrugAudioPlugin")


def android(name):
    return "{%s}%s" % (ANDROID, name)


# Перечисления и флаги aapt2 принимает только именами, а не числами.
ENUMS = {
    "installLocation": {0: "auto", 1: "internalOnly", 2: "preferExternal"},
    "appCategory": {8: "accessibility", 1: "audio", 0: "game", 3: "image", 6: "maps", 5: "news", 7: "productivity", 4: "social", 2: "video"},
    "launchMode": {0: "standard", 1: "singleTop", 2: "singleTask", 3: "singleInstance", 4: "singleInstancePerTask"},
}
FLAGS = {
    "configChanges": {16384: "colorMode", 4096: "density", 1073741824: "fontScale", 268435456: "fontWeightAdjustment", 32768: "grammaticalGender",
                      16: "keyboard", 32: "keyboardHidden", 8192: "layoutDirection", 4: "locale", 1: "mcc", 2: "mnc", 64: "navigation", 128: "orientation",
                      256: "screenLayout", 1024: "screenSize", 2048: "smallestScreenSize", 8: "touchscreen", 512: "uiMode"},
}
SOFT_INPUT_STATES = {0: "stateUnspecified", 1: "stateUnchanged", 2: "stateHidden", 3: "stateAlwaysHidden", 4: "stateVisible", 5: "stateAlwaysVisible"}
SOFT_INPUT_ADJUST = {16: "adjustResize", 32: "adjustPan", 48: "adjustNothing"}


def to_text(name, value):
    """Числовое значение атрибута превращает в текст, который принимает aapt2."""
    if name in ENUMS:
        return ENUMS[name][int(value, 0)]
    if name in FLAGS:
        number = int(value, 0)
        return "|".join(text for bit, text in sorted(FLAGS[name].items()) if number & bit)
    if name == "windowSoftInputMode":
        number = int(value, 0)
        parts = [SOFT_INPUT_STATES[number & 0xF]] + [text for bit, text in SOFT_INPUT_ADJUST.items() if number & bit == bit and bit]
        return "|".join(p for p in parts if p)
    return value


def run(args, **kw):
    result = subprocess.run(args, capture_output=True, text=True, **kw)
    if result.returncode != 0:
        raise SystemExit("команда не удалась: %s\n%s%s" % (" ".join(args[:3]), result.stdout[-1500:], result.stderr[-2500:]))
    return result.stdout


def dump_manifest(aapt2, apk):
    """Текст манифеста из дампа aapt2: элементы по отступам, атрибуты без ресурсных номеров."""
    out = run([aapt2, "dump", "xmltree", "--file", "AndroidManifest.xml", apk])
    root = None
    stack = []
    for raw in out.splitlines():
        text = raw.strip()
        if not text or text.startswith(("N:", "warn:")):
            continue
        indent = len(raw) - len(raw.lstrip(" "))
        if text.startswith("E: "):
            # отступ меньше — открытые элементы закрываются, как в обычном XML
            while stack and stack[-1][0] >= indent:
                stack.pop()
            element = ET.Element(text[3:].split(" (line=")[0])
            if stack:
                stack[-1][1].append(element)
            else:
                root = element
            stack.append((indent, element))
            continue
        if not text.startswith("A: "):
            continue
        match = re.match(r"A: (\S+?)\(0x[0-9a-f]+\)=(.*)$", text) or re.match(r"A: ([^=]+)=(.*)$", text)
        name, value = match.group(1), match.group(2).strip()
        name = name.replace(ANDROID + ":", "android:")
        if name.startswith("platformBuildVersion"):
            continue
        if value.startswith('"'):
            value = re.match(r'"((?:[^"\\]|\\.)*)"', value).group(1)
        while stack and stack[-1][0] >= indent:
            stack.pop()
        element = stack[-1][1]
        short = name[8:] if name.startswith("android:") else name
        if short in ENUMS or short in FLAGS or short == "windowSoftInputMode":
            value = to_text(short, value)
        element.set(android(short) if name.startswith("android:") else name, value)
    return root


def resource_names(aapt2, apk, android_jar):
    """Номера ресурсов — в имена: @0x7f0a0000 становится @mipmap/icon, системные — @android:..."""
    names = {}
    for source, prefix in ((apk, "@"), (android_jar, "@android:")):
        out = run([aapt2, "dump", "resources", source])
        for match in re.finditer(r"resource (0x[0-9a-f]+) (\S+)", out):
            names.setdefault(match.group(1), prefix + match.group(2))
    return names


# Манифесту нужны только номера ресурсов. Ресурсы шаблона объявлены закрытыми, поэтому
# для сборки манифеста создаются заглушки с теми же номерами; в APK остаются настоящие.
PNG_1X1 = bytes.fromhex("89504e470d0a1a0a0000000d49484452000000010000000108060000001f15c4890000000d49444154789c6360000000020001e221bc330000000049454e44ae426082")


def stub_resources(apk, referenced, names, work, package):
    res = os.path.join(work, "res")
    os.makedirs(os.path.join(res, "values"))
    os.makedirs(os.path.join(res, "xml"))
    items = []
    stable = []
    with zipfile.ZipFile(apk) as zf:
        entries = zf.namelist()
        for value in sorted(referenced):
            target = names.get(value[1:], "")
            if not target.startswith("@") or ":" in target:
                continue
            kind, _, name = target[1:].partition("/")
            stable.append("%s:%s/%s = %s" % (package, kind, name, value[1:]))
            if kind == "string":
                items.append('<string name="%s">.</string>' % name)
            elif kind == "style":
                items.append('<style name="%s" />' % name)
            elif kind == "xml":
                write(os.path.join(res, "xml", name + ".xml"), b"<paths/>")
            else:
                found = [e for e in entries if re.match(r"res/%s[^/]*/%s\.(png|webp|jpg)$" % (re.escape(kind), re.escape(name)), e)]
                if found:
                    data = zf.read(found[0])
                    folder = os.path.join(res, found[0].split("/")[1].replace("-v4", ""))
                    os.makedirs(folder, exist_ok=True)
                    write(os.path.join(folder, os.path.basename(found[0])), data)
                else:
                    folder = os.path.join(res, kind + "-mdpi")
                    os.makedirs(folder, exist_ok=True)
                    write(os.path.join(folder, name + ".png"), PNG_1X1)
    if items:
        write(os.path.join(res, "values", "krug.xml"), ("<?xml version='1.0' encoding='utf-8'?><resources>%s</resources>" % "".join(items)).encode())
    write(os.path.join(work, "stable-ids.txt"), "\n".join(stable).encode())


def write(path, data):
    with open(path, "wb") as fh:
        fh.write(data)


def patch(root, orientation):
    have = {e.get(android("name")) for e in root.findall("uses-permission")}
    app_at = list(root).index(root.find("application"))
    for name in PERMISSIONS:
        if name not in have:
            element = ET.Element("uses-permission")
            element.set(android("name"), name)
            root.insert(app_at, element)
            app_at += 1
    app = root.find("application")
    if not any(e.get(android("name")) == SERVICE for e in app.findall("service")):
        service = ET.SubElement(app, "service")
        service.set(android("name"), SERVICE)
        service.set(android("exported"), "false")
        service.set(android("foregroundServiceType"), "mediaPlayback")
    if not any(e.get(android("name")) == PLUGIN_META[0] for e in app.findall("meta-data")):
        meta = ET.SubElement(app, "meta-data")
        meta.set(android("name"), PLUGIN_META[0])
        meta.set(android("value"), PLUGIN_META[1])
    for activity in app.findall("activity"):
        if str(activity.get(android("name"), "")).endswith("GodotApp"):
            activity.set(android("screenOrientation"), orientation)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--apk", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--jar", required=True, help="classes.jar плагина")
    parser.add_argument("--keystore", required=True)
    parser.add_argument("--build-tools", required=True)
    parser.add_argument("--android-jar", required=True)
    parser.add_argument("--java", default="java")
    parser.add_argument("--orientation", default="sensor")
    args = parser.parse_args()

    aapt2 = os.path.join(args.build_tools, "aapt2")
    names = resource_names(aapt2, args.apk, args.android_jar)
    root = dump_manifest(aapt2, args.apk)
    referenced = {value for element in root.iter() for value in element.attrib.values() if value.startswith("@0x7f")}
    for element in root.iter():
        for key, value in list(element.attrib.items()):
            if value.startswith("@0x"):
                element.set(key, names.get(value[1:], value))
    patch(root, args.orientation)
    work = tempfile.mkdtemp(prefix="krug-inject-")
    stub_resources(args.apk, referenced, names, work, root.get("package"))
    try:
        manifest = os.path.join(work, "AndroidManifest.xml")
        with open(manifest, "wb") as fh:
            fh.write(ET.tostring(root, encoding="utf-8", xml_declaration=True))
        compiled = os.path.join(work, "compiled.zip")
        run([aapt2, "compile", "--dir", os.path.join(work, "res"), "-o", compiled])
        linked = os.path.join(work, "linked.apk")
        run([aapt2, "link", "-o", linked, "--manifest", manifest, "-I", args.android_jar, compiled,
             "--stable-ids", os.path.join(work, "stable-ids.txt")])
        with zipfile.ZipFile(linked) as zf:
            new_manifest = zf.read("AndroidManifest.xml")

        dex_dir = os.path.join(work, "dex")
        os.mkdir(dex_dir)
        d8 = os.path.join(args.build_tools, "lib", "d8.jar")
        run([args.java, "-cp", d8, "com.android.tools.r8.D8", "--release", "--min-api", "24",
             "--lib", args.android_jar, "--output", dex_dir, args.jar])
        with open(os.path.join(dex_dir, "classes.dex"), "rb") as fh:
            new_dex = fh.read()

        with zipfile.ZipFile(args.apk) as zin:
            names = zin.namelist()
            indexes = [int(m.group(1) or 1) for n in names for m in [re.match(r"classes(\d*)\.dex$", n)] if m]
            dex_name = "classes%d.dex" % (max(indexes) + 1)
            unsigned = os.path.join(work, "unsigned.apk")
            with zipfile.ZipFile(unsigned, "w") as zout:
                for info in zin.infolist():
                    name = info.filename
                    upper = name.upper()
                    if name == "AndroidManifest.xml" or (upper.startswith("META-INF/") and upper.endswith((".SF", ".RSA", ".DSA", ".EC", "MANIFEST.MF"))):
                        continue
                    item = zipfile.ZipInfo(name, date_time=info.date_time)
                    item.compress_type = info.compress_type
                    item.external_attr = info.external_attr
                    zout.writestr(item, zin.read(name))
                zout.writestr("AndroidManifest.xml", new_manifest)
                zout.writestr(dex_name, new_dex)

        aligned = os.path.join(work, "aligned.apk")
        run([os.path.join(args.build_tools, "zipalign"), "-f", "-p", "4", unsigned, aligned])
        run([args.java, "-jar", os.path.join(args.build_tools, "lib", "apksigner.jar"), "sign",
             "--ks", args.keystore, "--ks-pass", "pass:android", "--ks-key-alias", "androiddebugkey",
             "--key-pass", "pass:android", aligned])
        run([args.java, "-jar", os.path.join(args.build_tools, "lib", "apksigner.jar"), "verify", aligned])
        with open(aligned, "rb") as src, open(args.out, "wb") as dst:
            dst.write(src.read())
        print("готово: %s (+%s, сервис %s, ориентация %s)" % (args.out, dex_name, SERVICE, args.orientation))
    finally:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
