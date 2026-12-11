#!/usr/bin/env python3
"""Переводы интерфейса Mac Utils (uk, en, ru): каталоги `Sources/<Модуль>/Localizable.xcstrings` и вызовы `L("…")`.

  scripts/l10n.py init <Модуль>                 — подключить модулю переводы: L10n.swift, пустой каталог, Package.swift
  scripts/l10n.py sync <Модуль> [--prune]       — ключи L("…") из кода → каталог (новые; пропавшие — stale или удалить)
  scripts/l10n.py export <Модуль> [--all]       — таблица TSV для перевода и вычитки (по умолчанию — только непереведённое)
  scripts/l10n.py import <Модуль> <файл.tsv>    — переводы из таблицы в каталог (state = translated)
  scripts/l10n.py wrap <Модуль> [--write] [файлы…] — черновик: русские строки в известных местах → L("…"), \\(x) → %@
  scripts/l10n.py --self-test

Ключ — русский текст, как в коде. Исходный язык каталога — ru: русское значение пишется, только когда оно отличается
от ключа (формы множественного числа). Правила и глоссарий — docs/l10n-glossary.md; проверки — тесты L10n* в
Tests/MacUtilsTests (одинаковые ключи и плейсхолдеры в трёх языках, код ↔ каталог, «храповик» Tests/l10n-baseline.json).
Таблица TSV: столбцы key, form, uk, en (и необязательный ru). form — пусто или форма числа (one, few, many, other).
Перевод строки и табуляция внутри значений — \\n и \\t.
"""
import difflib
import json
import os
import re
import sys

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
LANGS = ("uk", "en")
FORMS = {"ru": ("one", "few", "many", "other"), "uk": ("one", "few", "many", "other"), "en": ("one", "other")}
CYR = re.compile(r"[А-Яа-яЁёІіЇїЄєҐґ]")
# Начало вызова L("…"): не часть другого имени (RL, URL, LL) и не объявление `func L(`.
L_CALL = re.compile(r'(?<![A-Za-z0-9_.])LK?\(\s*"')
LOG = re.compile(r'\b(?:Log\.|log\(|Logger\(|logger\.|log\.|print\(|debugPrint\(|NSLog\(|os_log\(|fatalError\(|'
                 r'precondition\(|preconditionFailure\(|assert\(|assertionFailure\(|mayShow\()|OnScreen\(|l10n: data')
# Места, где русская строка — почти наверняка текст интерфейса (для `wrap`).
WRAP_BEFORE = re.compile(
    r'(?:\b(?:Text|Button|Toggle|Label|Section|Picker|Footnote|GroupLabel|Row|ToggleRow|Banner|Pill|SettingsPage|'
    r'PageHeader|NSMenuItem|addItem|Toast\.show|alert|confirmationDialog)\(\s*(?:\.\w+,\s*)?'
    r'|\.(?:help|navigationTitle|accessibilityLabel|accessibilityHint|accessibilityValue)\(\s*'
    r'|\b(?:title|subtitle|message|detail|label|placeholder|prompt|withTitle|actionTitle|statusText|purpose):\s*'
    r'|\.(?:title|toolTip|messageText|informativeText|placeholderString|stringValue|prompt)\s*=\s*)$')


# MARK: - Строковые литералы Swift

def unescape(body):
    """Текст литерала Swift без кавычек → строка. Интерполяция \\( — ошибка (ключ должен быть постоянным)."""
    out, i = [], 0
    while i < len(body):
        c = body[i]
        if c != "\\":
            out.append(c)
            i += 1
            continue
        n = body[i + 1] if i + 1 < len(body) else ""
        if n == "(":
            raise ValueError("интерполяция в ключе L(): замените \\(…) на %@ и передайте значение аргументом")
        if n == "u" and body[i + 2:i + 3] == "{":
            end = body.index("}", i)
            out.append(chr(int(body[i + 3:end], 16)))
            i = end + 1
            continue
        out.append({"n": "\n", "t": "\t", "r": "\r", "0": "\0", '"': '"', "'": "'", "\\": "\\"}.get(n, n))
        i += 2
    return "".join(out)


def literal_end(text, start):
    """Индекс закрывающей кавычки однострочного литерала, начатого кавычкой `start` (с учётом \\(…) и вложенных строк)."""
    i = start + 1
    while i < len(text):
        c = text[i]
        if c == "\\" and text[i + 1:i + 2] == "(":
            i = interpolation_end(text, i + 2)
            continue
        if c == "\\":
            i += 2
            continue
        if c == '"':
            return i
        if c == "\n":
            return -1
        i += 1
    return -1


def interpolation_end(text, i):
    """Индекс сразу за `)` интерполяции, тело которой начинается с `i`."""
    depth = 1
    while i < len(text) and depth:
        c = text[i]
        if c == '"':
            end = literal_end(text, i)
            if end < 0:
                return len(text)
            i = end + 1
            continue
        depth += (c == "(") - (c == ")")
        i += 1
    return i


def keys_in(text, where="?"):
    """Ключи L("…") в исходнике: [(ключ, строка)], ошибки — [(сообщение, строка)]."""
    keys, errors = [], []
    for m in L_CALL.finditer(text):
        line = text.count("\n", 0, m.start()) + 1
        if "//" in re.sub(r'"(?:\\.|[^"\\])*"', '""', text[text.rfind("\n", 0, m.start()) + 1:m.start()]):
            continue  # в комментарии (`LK("…")` в документации), не вызов
        quote = m.end() - 1
        if text[quote:quote + 3] == '"""':
            errors.append((f"{where}:{line}: многострочный ключ в L() — не поддерживается", line))
            continue
        end = literal_end(text, quote)
        if end < 0:
            errors.append((f"{where}:{line}: незакрытый литерал в L()", line))
            continue
        try:
            keys.append((unescape(text[quote + 1:end]), line))
        except ValueError as e:
            errors.append((f"{where}:{line}: {e}", line))
    return keys, errors


def swift_files(module):
    base = os.path.join(ROOT, "Sources", module)
    for d, _, names in sorted(os.walk(base)):
        for n in sorted(names):
            if n.endswith(".swift"):
                yield os.path.join(d, n)


def module_keys(module):
    keys, errors = {}, []
    for f in swift_files(module):
        found, errs = keys_in(open(f, encoding="utf-8").read(), os.path.relpath(f, ROOT))
        errors += [e for e, _ in errs]
        for k, line in found:
            keys.setdefault(k, f"{os.path.relpath(f, ROOT)}:{line}")
    return keys, errors


# MARK: - Каталог

def catalog_path(module):
    return os.path.join(ROOT, "Sources", module, "Localizable.xcstrings")


def load(module):
    path = catalog_path(module)
    if not os.path.exists(path):
        sys.exit(f"нет {os.path.relpath(path, ROOT)} — сначала scripts/l10n.py init {module}")
    return json.load(open(path, encoding="utf-8"))


def save(module, catalog):
    # Как пишет Xcode: два пробела, « : », ключи по порядку — меньше шума в diff после правки в Xcode.
    text = json.dumps(catalog, ensure_ascii=False, indent=2, sort_keys=True, separators=(",", " : "))
    open(catalog_path(module), "w", encoding="utf-8").write(text + "\n")


def unit(value):
    return {"stringUnit": {"state": "translated", "value": value}}


def is_translated(entry, lang):
    loc = entry.get("localizations", {}).get(lang)
    if not loc:
        return False
    if "stringUnit" in loc:
        return loc["stringUnit"].get("state") == "translated" and bool(loc["stringUnit"].get("value"))
    plural = loc.get("variations", {}).get("plural", {})
    return all(plural.get(f, {}).get("stringUnit", {}).get("state") == "translated" for f in FORMS[lang])


def is_plural(entry):
    return any("variations" in loc for loc in entry.get("localizations", {}).values())


# MARK: - Команды

L10N_SWIFT = '''import Foundation
import MUL10n

/// Строка интерфейса на выбранном языке. Ключ — русский текст, переводы — `Localizable.xcstrings` этого модуля
/// (`scripts/l10n.py sync {module}`, docs/l10n-glossary.md); `args` — значения для `%@` / `%lld`.
func L(_ key: String, _ args: CVarArg...) -> String {{
    MUL10n.text(key, bundle: "MacUtils_{module}", args: args)
}}

/// Ключ, который переводится позже, при показе (`LT`): для строк в данных, созданных один раз (`static let`,
/// описания функций, наборы), — так они меняют язык на лету. Возвращает сам ключ.
func LK(_ key: String) -> String {{ key }}

/// Перевод ключа, сохранённого через `LK("…")`.
func LT(_ key: String) -> String {{
    MUL10n.text(key, bundle: "MacUtils_{module}")
}}
'''


def add_to_package(package, module):
    """Package.swift: MUL10n в зависимостях модуля и каталог в его ресурсах."""
    m = re.search(r'\.(?:target|executableTarget)\(\s*name:\s*"%s",' % re.escape(module), package)
    if not m:
        raise SystemExit(f"в Package.swift нет target \"{module}\"")
    end = package.index("\n        ),", m.end())
    block = package[m.start():end]
    if '"MUL10n"' not in block:
        if "dependencies: [" in block:
            block = block.replace("dependencies: [", 'dependencies: ["MUL10n", ', 1)
        else:
            block = block.replace(f'name: "{module}",', f'name: "{module}",\n            dependencies: ["MUL10n"],', 1)
    if "Localizable.xcstrings" not in block:
        block = re.sub(r'(path:\s*"[^"]+")(,?)', r'\1,\n            resources: [.copy("Localizable.xcstrings")]', block, 1)
    return package[:m.start()] + block + package[end:]


def cmd_init(module):
    base = os.path.join(ROOT, "Sources", module)
    if not os.path.isdir(base):
        sys.exit(f"нет папки Sources/{module}")
    helper = os.path.join(base, "L10n.swift")
    if not os.path.exists(helper):
        open(helper, "w", encoding="utf-8").write(L10N_SWIFT.format(module=module))
    if not os.path.exists(catalog_path(module)):
        save(module, {"sourceLanguage": "ru", "strings": {}, "version": "1.0"})
    pkg = os.path.join(ROOT, "Package.swift")
    text = add_to_package(open(pkg, encoding="utf-8").read(), module)  # прочитать до открытия на запись
    open(pkg, "w", encoding="utf-8").write(text)
    print(f"{module}: L10n.swift, Localizable.xcstrings, Package.swift (MUL10n, resources). "
          f"Дальше: L(\"…\") в коде → scripts/l10n.py sync {module}")


def sync(catalog, keys, prune=False):
    strings = catalog.setdefault("strings", {})
    added = [k for k in keys if k not in strings]
    for k in added:
        strings[k] = {"extractionState": "manual"}
    for k in keys:
        if strings[k].get("extractionState") == "stale":
            strings[k]["extractionState"] = "manual"
    gone = [k for k in strings if k not in keys]
    for k in gone:
        if prune:
            del strings[k]
        else:
            strings[k]["extractionState"] = "stale"
    return added, gone


def cmd_sync(module, prune):
    keys, errors = module_keys(module)
    for e in errors:
        print("ERROR:", e)
    catalog = load(module)
    added, gone = sync(catalog, keys, prune)
    save(module, catalog)
    todo = [k for k, e in catalog["strings"].items() if not all(is_translated(e, lang) for lang in LANGS)]
    print(f"{module}: ключей {len(keys)}, новых {len(added)}, {'удалено' if prune else 'stale'} {len(gone)}, "
          f"без перевода {len(todo)}")
    return 1 if errors else 0


def tsv(value):
    return value.replace("\\", "\\\\").replace("\t", "\\t").replace("\n", "\\n")


def untsv(value):
    return re.sub(r"\\(.)", lambda m: {"t": "\t", "n": "\n"}.get(m.group(1), m.group(1)), value)


def export_rows(catalog, everything=False):
    rows = [("key", "form", "ru", "uk", "en")]
    for key in sorted(catalog.get("strings", {})):
        entry = catalog["strings"][key]
        if entry.get("extractionState") == "stale":
            continue
        if not everything and all(is_translated(entry, lang) for lang in LANGS):
            continue
        locs = entry.get("localizations", {})
        if is_plural(entry):
            for form in FORMS["ru"]:
                vals = [locs.get(lang, {}).get("variations", {}).get("plural", {}).get(form, {})
                        .get("stringUnit", {}).get("value", "") for lang in ("ru", "uk", "en")]
                rows.append((key, form, *vals))
        else:
            vals = [locs.get(lang, {}).get("stringUnit", {}).get("value", "") for lang in ("ru", "uk", "en")]
            rows.append((key, "", *vals))
    return "\n".join("\t".join(tsv(c) for c in r) for r in rows) + "\n"


def import_rows(catalog, text):
    lines = [line for line in text.splitlines() if line.strip()]
    head = lines[0].split("\t")
    if "key" not in head or "form" not in head:
        raise SystemExit("первая строка таблицы — заголовок: key, form, uk, en (ru — по желанию)")
    count, unknown = 0, []
    for line in lines[1:]:
        row = dict(zip(head, (untsv(c) for c in line.split("\t"))))
        key, form = row["key"], row.get("form", "")
        entry = catalog["strings"].get(key)
        if entry is None:
            unknown.append(key)
            continue
        for lang in ("ru", "uk", "en"):
            value = row.get(lang, "")
            if not value or (lang == "ru" and not form):  # русский без форм числа — это сам ключ
                continue
            locs = entry.setdefault("localizations", {})
            if form:
                if form not in FORMS[lang]:
                    continue
                loc = locs.setdefault(lang, {})
                loc.pop("stringUnit", None)
                loc.setdefault("variations", {}).setdefault("plural", {})[form] = unit(value)
            else:
                locs[lang] = unit(value)
            count += 1
    return count, unknown


def cmd_export(module, everything):
    sys.stdout.write(export_rows(load(module), everything))


def cmd_import(module, path):
    catalog = load(module)
    count, unknown = import_rows(catalog, open(path, encoding="utf-8").read())
    save(module, catalog)
    for k in unknown:
        print(f"нет в каталоге (сначала sync): {k}")
    print(f"{module}: записано значений {count}")


# MARK: - wrap

def wrap_line(line):
    """Строка исходника → (новая строка, число обёрнутых литералов). Только однострочные литералы в известных местах."""
    if LOG.search(line) or line.lstrip().startswith("//"):
        return line, 0
    out, i, done = [], 0, 0
    while i < len(line):
        c = line[i]
        if line.startswith("//", i):
            out.append(line[i:])
            break
        if c != '"':
            out.append(c)
            i += 1
            continue
        if line.startswith('"""', i):
            out.append(line[i:])
            break
        end = literal_end(line, i)
        if end < 0:
            out.append(line[i:])
            break
        body = line[i + 1:end]
        before = "".join(out)
        if CYR.search(body) and WRAP_BEFORE.search(before) and not re.search(r'(?<![A-Za-z0-9_.])L\(\s*$', before):
            out.append(wrapped(body))
            done += 1
        else:
            out.append(line[i:end + 1])
        i = end + 1
    return "".join(out), done


def wrapped(body):
    """Тело литерала → `L("…")`; интерполяции → %@ и аргументы "\\(…)"."""
    parts, args, i, start = [], [], 0, 0
    while i < len(body):
        if body[i] == "\\" and body[i + 1:i + 2] == "(":
            parts.append(body[start:i])
            end = interpolation_end(body, i + 2)
            args.append(body[i + 2:end - 1])
            parts.append(None)
            i = start = end
            continue
        i += 2 if body[i] == "\\" else 1
    parts.append(body[start:])
    if not args:
        return f'L("{body}")'
    text = "".join("%@" if p is None else p.replace("%", "%%") for p in parts)
    return f'L("{text}", ' + ", ".join(f'"\\({a})"' for a in args) + ")"


def cmd_wrap(module, write, only):
    total = 0
    for f in swift_files(module):
        rel = os.path.relpath(f, ROOT)
        if only and rel not in only and os.path.basename(f) not in only:
            continue
        if os.path.basename(f) == "L10n.swift":
            continue
        old = open(f, encoding="utf-8").read().split("\n")
        new, n = [], 0
        in_multi = False
        for line in old:
            if line.count('"""') % 2:
                in_multi = not in_multi
                new.append(line)
                continue
            if in_multi:
                new.append(line)
                continue
            changed, k = wrap_line(line)
            new.append(changed)
            n += k
        if not n:
            continue
        total += n
        if write:
            open(f, "w", encoding="utf-8").write("\n".join(new))
        else:
            sys.stdout.writelines(difflib.unified_diff([x + "\n" for x in old], [x + "\n" for x in new], rel, rel, n=0))
    print(f"{module}: обёрнуто {total}{'' if write else ' (черновик; --write — записать)'}. Дальше: проверить diff, "
          f"Int в %@ → %lld, sync, перевод", file=sys.stderr)


# MARK: - Самопроверка

def self_test():
    assert unescape(r'Он сказал \"да\"\n\u{00A0}\\') == 'Он сказал "да"\n\u00a0\\'
    try:
        unescape(r"Функция \(x)")
        raise AssertionError("интерполяция должна быть ошибкой")
    except ValueError:
        pass
    src = 'let a = L("Готово")\nfunc L(_ key: String) {}\nlet b = RL("не наш")\nlet c = L("Шаг %lld из %lld", 1, 2)\n' \
          'let d = L("Функция «\\(name)»")\nlet e = URL("x")\nlet f = LK("Позже")\nlet g = LT(f)\n/// Ключ через `LK("…")`\nlet h = Info(link: "macutils://x", title: L("Ссылка"))\n'
    keys, errors = keys_in(src)
    assert [k for k, _ in keys] == ["Готово", "Шаг %lld из %lld", "Позже", "Ссылка"], keys
    assert len(errors) == 1 and "интерполяция" in errors[0][0], errors

    line, n = wrap_line('        Text("Функция «\\(feature.title)» включена — 100%")')
    assert n == 1 and line == '        Text(L("Функция «%@» включена — 100%%", "\\(feature.title)"))', line
    line, n = wrap_line('        Button("Готово") { close() }')
    assert (line, n) == ('        Button(L("Готово")) { close() }', 1), line
    line, n = wrap_line('        Log.info("Запуск \\(x)")')
    assert n == 0
    line, n = wrap_line('        let synonyms = ["название", "имя"]')
    assert n == 0, line
    line, n = wrap_line('        Text(L("Уже"))')
    assert n == 0, line
    line, n = wrap_line('        Row("Открыть", subtitle: "Нужен: \\(who(.a))", systemImage: "x")')
    assert line == '        Row(L("Открыть"), subtitle: L("Нужен: %@", "\\(who(.a))"), systemImage: "x")' and n == 2, line
    line, n = wrap_line('        Text("Вложенная \\(ok ? "да" : "нет")")')
    assert line == '        Text(L("Вложенная %@", "\\(ok ? "да" : "нет")"))', line

    catalog = {"sourceLanguage": "ru", "strings": {"Старое": {"extractionState": "manual"}}, "version": "1.0"}
    added, gone = sync(catalog, {"Готово": "", "%lld функций": ""})
    assert added == ["Готово", "%lld функций"] and gone == ["Старое"]
    assert catalog["strings"]["Старое"]["extractionState"] == "stale"
    table = "key\tform\tru\tuk\ten\nГотово\t\t\tГотово\tDone\n" \
            "%lld функций\tone\t%lld функция\t%lld функція\t%lld feature\n" \
            "%lld функций\tfew\t%lld функции\t%lld функції\t\n" \
            "%lld функций\tmany\t%lld функций\t%lld функцій\t\n" \
            "%lld функций\tother\t%lld функции\t%lld функції\t%lld features\n" \
            "Нет такого\t\t\tНемає\tNone\n"
    count, unknown = import_rows(catalog, table)
    assert unknown == ["Нет такого"], unknown
    assert is_translated(catalog["strings"]["Готово"], "uk") and is_translated(catalog["strings"]["Готово"], "en")
    plural = catalog["strings"]["%lld функций"]
    assert all(is_translated(plural, lang) for lang in ("ru", "uk", "en")), plural
    assert export_rows(catalog).count("\n") == 1, export_rows(catalog)  # всё переведено — только заголовок
    assert "Готово\t\t\tГотово\tDone" in export_rows(catalog, everything=True)
    assert untsv(tsv("а\tб\nв\\г")) == "а\tб\nв\\г"

    pkg = '''        .target(
            name: "MUQR",
            dependencies: ["MUCore", "MUDesign"],
            path: "Sources/MUQR"
        ),
        .target(
            name: "MUPCClipboard",
            path: "Sources/MUPCClipboard"
        ),
'''
    out = add_to_package(add_to_package(pkg, "MUQR"), "MUPCClipboard")
    assert 'dependencies: ["MUL10n", "MUCore", "MUDesign"],\n            path: "Sources/MUQR",\n' \
           '            resources: [.copy("Localizable.xcstrings")]\n        ),' in out, out
    assert 'name: "MUPCClipboard",\n            dependencies: ["MUL10n"],\n            path: "Sources/MUPCClipboard",' in out, out
    assert add_to_package(out, "MUQR") == out
    print("self-test ok")


def main(argv):
    if not argv or argv[0] in ("-h", "--help"):
        print(__doc__)
        return 0
    if argv[0] == "--self-test":
        self_test()
        return 0
    cmd, rest = argv[0], argv[1:]
    if not rest:
        sys.exit(f"{cmd}: укажите модуль (имя папки в Sources)")
    module, flags = rest[0], rest[1:]
    if cmd == "init":
        cmd_init(module)
    elif cmd == "sync":
        return cmd_sync(module, "--prune" in flags)
    elif cmd == "export":
        cmd_export(module, "--all" in flags)
    elif cmd == "import":
        if not flags:
            sys.exit("import: укажите файл .tsv")
        cmd_import(module, flags[0])
    elif cmd == "wrap":
        cmd_wrap(module, "--write" in flags, {f for f in flags if not f.startswith("--")})
    else:
        sys.exit(f"неизвестная команда {cmd}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
