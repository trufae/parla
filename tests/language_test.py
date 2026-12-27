#!/usr/bin/env python3
"""Exercise saved language selection and relocated catalogs without a display."""
import gettext
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

app, core = (Path(arg).resolve() for arg in sys.argv[1:])
root = Path(__file__).resolve().parent.parent
with tempfile.TemporaryDirectory(prefix="parla-language-") as folder:
    folder = Path(folder)
    config = folder / "config"
    # Keep the C locale checks, but ask GLib to emit UTF-8 to the captured
    # pipe instead of transliterating Chinese help text to ASCII question marks.
    env = dict(os.environ, XDG_CONFIG_HOME=str(config), PARLA_TEST_CONFIG=str(config),
               LC_ALL="C", LANG="C", CHARSET="UTF-8")
    for language in (None, "eo", "fr", "nl", "zh_CN"):
        shutil.rmtree(config, ignore_errors=True)
        if language is None:
            env.pop("LANGUAGE", None)
        else:
            env["LANGUAGE"] = language
        subprocess.run([str(core), "--language-settings"], env=env, check=True, timeout=30)

    # An app bundle path takes precedence on macOS, even with no installed
    # language-specific locale. Other platforms use the relocatable ../share path.
    if sys.platform == "darwin":
        binary = folder / "Parla.app/Contents/MacOS/parla"
        locales = folder / "Parla.app/Contents/Resources/share/locale"
    else:
        binary = folder / "bin" / app.name
        locales = folder / "share/locale"
    binary.parent.mkdir(parents=True)
    shutil.copy2(app, binary)
    codes = [code for line in (root / "po/LINGUAS").read_text().splitlines()
             for code in line.split("#", 1)[0].split()]
    for code in codes:
        catalog = locales / code / "LC_MESSAGES/parla.mo"
        catalog.parent.mkdir(parents=True)
        subprocess.run(["msgfmt", "-c", str(root / "po" / (code + ".po")),
                        "-o", str(catalog)], check=True)

    chinese = gettext.translation("parla", localedir=locales, languages=["zh_CN"])
    for count in (0, 1, 2, 10):
        saved = chinese.ngettext("Saved %d file", "Saved %d files", count) % count
        assert saved == f"已保存 {count} 个文件", saved

    esperanto = gettext.translation("parla", localedir=locales, languages=["eo"])
    for count, expected in ((0, "0 dosieroj konservitaj"), (1, "1 dosiero konservita"),
                            (2, "2 dosieroj konservitaj")):
        saved = esperanto.ngettext("Saved %d file", "Saved %d files", count) % count
        assert saved == expected, saved

    french = gettext.translation("parla", localedir=locales, languages=["fr"])
    for count, expected in ((0, "0 fichier enregistré"), (1, "1 fichier enregistré"),
                            (2, "2 fichiers enregistrés"),
                            (10, "10 fichiers enregistrés")):
        saved = french.ngettext("Saved %d file", "Saved %d files", count) % count
        assert saved == expected, saved

    settings = config / "parla/settings.ini"
    settings.parent.mkdir(parents=True, exist_ok=True)
    for language, inherited, locale, expected in (
        ("ca", "nl", "C", "Mostra la finestra principal"),
        ("eo", "ca", "C", "Montru la ĉefan fenestron"),
        ("fr", "ca", "C", "Afficher la fenêtre principale"),
        ("nl", "ca", "C", "Hoofdvenster tonen"),
        ("zh_CN", "ca", "C", "显示主窗口"),
        ("en", "ca", "C", "Show the main window"),
        ("", "nl", "en_US.UTF-8", "Hoofdvenster tonen"),
        ("", "zh_CN", "en_US.UTF-8", "显示主窗口"),
        ("unsupported", "ca", "en_US.UTF-8", "Mostra la finestra principal"),
        ("", "", "C", "Show the main window"),
    ):
        settings.write_text("[General]\nlanguage=" + language + "\n")
        env.update(LC_ALL=locale, LANG=locale, LANGUAGE=inherited)
        result = subprocess.run([str(binary), "--help"], env=env, check=True,
                                capture_output=True, text=True, encoding="utf-8",
                                errors="replace", timeout=30)
        assert expected in result.stdout, (language, inherited, result.stdout)
    if sys.platform == "darwin":
        settings.write_text("[General]\nlanguage=\n")
        for name in ("LANGUAGE", "LC_ALL", "LC_MESSAGES", "LANG"):
            env.pop(name, None)
        # NSArgumentDomain supplies native preferences without changing the
        # user's system settings. --help exits before GLib parses the rest.
        for languages, expected in (("(ca)", "Mostra la finestra principal"),
                                    ("(en, ca)", "Show the main window"),
                                    ("(nl-NL, en)", "Hoofdvenster tonen"),
                                    ("(zh-CN, en)", "显示主窗口"),
                                    ("(zh-Hans, en)", "显示主窗口"),
                                    ("(zh-Hans-CN, en)", "显示主窗口"),
                                    ("(zh-Hans-SG, en)", "显示主窗口"),
                                    ("(zh-Hant-TW, en)", "Show the main window"),
                                    ("(en, zh-Hans)", "Show the main window")):
            result = subprocess.run([str(binary), "--help", "-AppleLanguages", languages],
                                    env=env, check=True, capture_output=True,
                                    text=True, encoding="utf-8", errors="replace", timeout=30)
            assert expected in result.stdout, (languages, result.stdout)
    print("Language persistence, environment overrides, C locale and relocated catalogs: PASS")
