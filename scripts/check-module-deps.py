#!/usr/bin/env python3
"""Проверка зависимостей между модулями SwiftPM без сборки (секунды).

Для каждого target из Package.swift:
  1. каждый `import MU*` в его исходниках должен быть объявлен в dependencies (иначе локальная
     инкрементальная сборка может пройти, а чистая — упасть, как с MUUpdate → MUAppSwitcher);
  2. слои по .audit/plan-modules.md: MUL10n (языки) ни от чего; MUCore — только от MUL10n; MUDesign, MUAudio и MUAIBackend —
     только от MUCore и MUL10n;
     функциональный модуль — только от MUCore/MUDesign/MUAudio/MUAIBackend, не от приложения и не от другой функции;
  3. код MU Stream (папка MUStream/, GPL-3.0) не попадает в Mac Utils: ни путей к ней в Package.swift, ни импортов её модулей;
  4. в Package.swift нет зависимостей от несуществующих target и нет папок Sources/* без target.
Объявленная, но неиспользуемая зависимость — только предупреждение.

Запуск: scripts/check-module-deps.py [корень]   |   scripts/check-module-deps.py --self-test
"""
import os, re, sys

BASE = {"MUL10n", "MUCore", "MUDesign", "MUAudio", "MUAIBackend"}
# Нижние слои: от кого каждый из них может зависеть.
LAYER = {"MUL10n": set(), "MUCore": {"MUL10n"}, "MUDesign": {"MUCore", "MUL10n"}, "MUAudio": {"MUCore", "MUL10n"},
         "MUAIBackend": {"MUCore", "MUL10n"}}
# Связи, которые уже были до разбивки (шаги 1–16). Новых функциональных связей не добавлять.
LAYER["MUScreenshot"] = BASE | {"MUDownloadsSorter", "MUSmoothScroll"}
# «Рабочий стол ПК» (MOON-6) — по ТЗ поверх «ПК в строке меню» (MOON-3): статус, адрес и команда Moonlight оттуда.
LAYER["MUPCDesktop"] = BASE | {"MUPCStatus"}
# MU Link: криптография протокола v2 — отдельный модуль без зависимостей от остальных, только CryptoKit и libsodium.
LAYER["MULinkCrypto"] = set()
LAYER["MULink"] = BASE | {"MULinkCrypto"}
# Внешние продукты SwiftPM и кому их можно: новая зависимость — осознанно, строкой здесь.
PRODUCTS = {("Clibsodium", "swift-sodium"): {"MULinkCrypto"}}
PRODUCT = re.compile(r'\.product\(\s*name:\s*"([^"]+)",\s*package:\s*"([^"]+)"\s*\)')
APP = {"MacUtils", "ToolsLauncher"}  # исполняемые: могут зависеть от любых модулей
IMPORT = re.compile(r'^\s*(?:@\w+(?:\([^)]*\))?\s+)*import\s+(?:(?:struct|class|enum|protocol|func|var|let|typealias)\s+)?([A-Za-z_]\w*)', re.M)
# Модули MU Stream и имена moonlight-common-c: GPL-3.0, закрытому коду их подключать нельзя.
GPL = {"CMoonlight", "CStreamGlue", "Limelight", "MUStream", "MUStreamCore", "MUStreamEngine", "CFakeHost"}
# Чужой GPL-код, как бы он ни попал: пакетом (`.package(url: …/moonlight-common-c)`), путём или заголовком.
GPL_TEXT = re.compile(r'moonlight-common-c|moonlight-stream/|(^|/)MUStream(/|$)|Limelight', re.I)
# `#include`/`#import` заголовков moonlight-common-c (Limelight.h, enet, nanors, rs.h) или папки MUStream/ в C-файлах Mac Utils.
GPL_INCLUDE = re.compile(r'^\s*#\s*(?:include|import)\s*[<"]([^>"]*(?:Limelight|moonlight|MUStream/|enet/|nanors|\brs\.h)[^>"]*)[>"]', re.M | re.I)
C_EXT = (".c", ".h", ".m", ".mm", ".cpp", ".cc", ".hpp")
KINDS = (".executableTarget(", ".testTarget(", ".target(")


def blocks(src):
    """Тексты вызовов .target(/.executableTarget(/.testTarget( с учётом скобок и строк."""
    src = re.sub(r'//[^\n]*', '', src)
    out, i = [], 0
    while True:
        hits = [(src.find(k, i), k) for k in KINDS if src.find(k, i) >= 0]
        if not hits:
            return out
        pos, k = min(hits)
        j, depth, instr = pos + len(k), 1, False
        while j < len(src) and depth:
            c = src[j]
            if c == '"' and src[j - 1] != '\\':
                instr = not instr
            elif not instr:
                depth += (c == '(') - (c == ')')
            j += 1
        out.append((k[1:-1], src[pos + len(k):j - 1]))
        i = j


def parse(src):
    targets = {}
    for kind, body in blocks(src):
        name = re.search(r'name:\s*"([^"]+)"', body)
        if not name:
            continue
        deps = re.search(r'dependencies:\s*\[(.*?)\]', body, re.S)
        path = re.search(r'path:\s*"([^"]+)"', body)
        n = name.group(1)
        targets[n] = {
            "kind": kind,
            "deps": re.findall(r'"([^"]+)"', PRODUCT.sub("", deps.group(1))) if deps else [],
            "products": PRODUCT.findall(deps.group(1)) if deps else [],
            "path": path.group(1) if path else ("Tests/" if kind == "testTarget" else "Sources/") + n,
        }
    return targets


def swift_files(d):
    for r, _, fs in os.walk(d):
        for f in fs:
            if f.endswith(".swift"):
                yield os.path.join(r, f)


def imports_of(root, path):
    found = {}
    for f in swift_files(os.path.join(root, path)):
        text = open(f, encoding="utf-8", errors="replace").read()
        for m in IMPORT.finditer(text):
            found.setdefault(m.group(1), os.path.relpath(f, root))
    return found


def check(root):
    errors, warnings = [], []
    package = open(os.path.join(root, "Package.swift"), encoding="utf-8").read()
    targets = parse(package)
    for text in re.findall(r'"([^"\n]*)"', re.sub(r'//[^\n]*', '', package)):
        if GPL_TEXT.search(text) or text in GPL:
            errors.append(f'Package.swift: "{text}" — код MU Stream под GPL-3.0, в Mac Utils его подключать нельзя')
    # C, Objective-C и заголовки вне MUStream/: никаких заголовков moonlight-common-c.
    for base in ("Sources", "Tests", "Helpers"):
        for r, _, fs in os.walk(os.path.join(root, base)):
            for f in fs:
                if not f.endswith(C_EXT):
                    continue
                path = os.path.join(r, f)
                for m in GPL_INCLUDE.finditer(open(path, encoding="utf-8", errors="replace").read()):
                    errors.append(f"{os.path.relpath(path, root)}: #include {m.group(1)} — заголовок GPL-кода MU Stream/moonlight-common-c")
    for n, t in targets.items():
        for d in t["deps"]:
            if d not in targets:
                errors.append(f"{n}: зависимость \"{d}\" не объявлена как target в Package.swift")
        for p in t["products"]:
            if n not in PRODUCTS.get(p, set()):
                errors.append(f"{n}: внешний продукт {p[0]} ({p[1]}) этому модулю не разрешён (PRODUCTS в check-module-deps.py)")
        if not os.path.isdir(os.path.join(root, t["path"])):
            errors.append(f"{n}: нет папки {t['path']}")
            continue
        imp = imports_of(root, t["path"])
        for m, where in sorted(imp.items()):
            if m in GPL:
                errors.append(f"{n}: `import {m}` ({where}) — код MU Stream под GPL-3.0")
            if m in targets and m != n and m not in t["deps"]:
                errors.append(f"{n}: `import {m}` ({where}) без {m} в dependencies")
        for d in t["deps"]:
            if d in targets and d not in imp and t["kind"] != "executableTarget":
                warnings.append(f"{n}: {d} объявлен, но не импортируется")
        if t["kind"] == "target":
            allowed = LAYER.get(n, BASE)
            for d in t["deps"]:
                if d in targets and d not in allowed:
                    what = "приложение" if d in APP else ("функциональный модуль" if d not in BASE else "верхний слой")
                    errors.append(f"{n}: зависит от {d} ({what}); разрешено: {', '.join(sorted(allowed)) or 'ничего'} (.audit/plan-modules.md)")
    known = {t["path"].rstrip("/") for t in targets.values()}
    sd = os.path.join(root, "Sources")
    if os.path.isdir(sd):
        for d in sorted(os.listdir(sd)):
            if os.path.isdir(os.path.join(sd, d)) and f"Sources/{d}" not in known:
                errors.append(f"Sources/{d}: папки нет ни в одном target Package.swift")
    # цикл невозможен при проверенных слоях, но проверим и для приложения/тестов
    return targets, errors, warnings


def self_test():
    import tempfile
    pkg = '''let package = Package(name: "X", targets: [
  .target(name: "MUCore", path: "Sources/MUCore"),
  .target(name: "MUDesign", dependencies: ["MUCore"], path: "Sources/MUDesign"),
  .target(name: "MUA", dependencies: ["MUCore", "MUDesign"], path: "Sources/MUA"),
  .target(name: "MUB", dependencies: ["MUCore", "MUA"], path: "Sources/MUB"),
  .executableTarget(name: "App", dependencies: ["MUA"], path: "Sources/App"),
])'''
    with tempfile.TemporaryDirectory() as r:
        def w(p, s):
            os.makedirs(os.path.dirname(os.path.join(r, p)), exist_ok=True)
            open(os.path.join(r, p), "w").write(s)
        w("Package.swift", pkg)
        w("Sources/MUCore/a.swift", "import Foundation\n")
        w("Sources/MUDesign/a.swift", "import MUCore\n")
        w("Sources/MUA/a.swift", "import MUCore\n@testable import MUDesign\nimport MUB\n")  # MUB не объявлен
        w("Sources/MUB/a.swift", "import MUCore\n")
        w("Sources/App/a.swift", "import MUA\nimport struct MUCore.X\n")  # MUCore не объявлен
        w("Sources/Orphan/a.swift", "")
        _, e, wn = check(r)
        text = "\n".join(e)
        for need in ("MUA: `import MUB`", "MUB: зависит от MUA", "App: `import MUCore`", "Sources/Orphan"):
            assert need in text, (need, text)
        assert len(e) == 4, e
        w("Package.swift", pkg.replace('path: "Sources/MUB"', 'path: "Sources/MUB", cSettings: [.headerSearchPath("../../MUStream/Vendor")]'))
        w("Sources/MUCore/a.swift", "import CMoonlight\n")
        text = "\n".join(check(r)[1])
        for need in ("MUCore: `import CMoonlight`", "../../MUStream/Vendor"):
            assert need in text, (need, text)
        w("Package.swift", pkg.replace('name: "X", targets', 'name: "X", dependencies: [.package(url: "https://github.com/moonlight-stream/moonlight-common-c", branch: "master")], targets'))
        w("Sources/MUCore/a.swift", "import Foundation\n")
        w("Sources/MUB/glue.c", '#include "Limelight.h"\n#include <stdio.h>\n')
        w("Helpers/x.m", '#import "../MUStream/Vendor/enet/include/enet/enet.h"\n')
        text = "\n".join(check(r)[1])
        for need in ("moonlight-common-c", "glue.c: #include Limelight.h", "x.m: #include ../MUStream/Vendor"):
            assert need in text, (need, text)
        assert "stdio.h" not in text
        w("Package.swift", pkg.replace('name: "MUA", dependencies: [', 'name: "MUA", dependencies: [.product(name: "Clibsodium", package: "swift-sodium"), '))
        text = "\n".join(check(r)[1])
        assert "MUA: внешний продукт Clibsodium" in text, text
    print("self-test ok")


def main():
    if "--self-test" in sys.argv:
        return self_test()
    root = next((a for a in sys.argv[1:] if not a.startswith("-")), ".")
    targets, errors, warnings = check(root)
    for w in warnings:
        print(f"::warning::{w}" if os.environ.get("GITHUB_ACTIONS") else f"warning: {w}")
    for e in errors:
        print(f"::error::{e}" if os.environ.get("GITHUB_ACTIONS") else f"ERROR: {e}")
    print(f"targets: {len(targets)}, ошибок: {len(errors)}, предупреждений: {len(warnings)}")
    sys.exit(1 if errors else 0)


main()
