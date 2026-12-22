#!/usr/bin/env python3
"""Какие тесты гонять PR: только затронутых модулей или все (CI, scripts/test-shard.sh).
  scripts/ci-test-scope.py --base SHA [--head REV] [--package-json FILE]   # печатает scope=…, targets=… и skip=…
  scripts/ci-test-scope.py --stream-only       # HEAD — коммит слияния PR: stream_only=true, если PR меняет только MUStream/ и .md
  scripts/ci-test-scope.py --self-test

Правило: PR меняет только файлы целей из Package.swift (`Sources/…`, `Tests/…Tests/`) и нейтральные (NEUTRAL: документы, MU Stream,
Info.plist) — тесты гоняются только у тестовых целей, чьё замыкание зависимостей содержит изменённую цель; MacUtilsTests зависит
от всех, поэтому идёт почти всегда. Долгие классы (HEAVY) в ней при этом пропускаются, если PR не трогает их модуль, его
зависимости, их файлы и образцы. Любой другой файл (Package.swift, workflow, ресурсы, скрипты), пустой или непонятный
список изменений — все тесты. Сомнение — все тесты. Прогон с пропусками не ставит метку tested-tree: полный набор пройдёт
на push в development, без него дерево в main не попадёт.
MU Stream (`MUStream/`) — отдельная программа со своими тестами (.github/workflows/mu-stream.yml), в сборку и тесты Mac Utils её
код не входит (scripts/check-module-deps.py), поэтому PR в development, который меняет только её, шарды не запускает.
Полный прогон этого дерева всё равно будет: push в development после слияния (метку tested-tree такой PR не ставит).
Цели берутся из `swift package dump-package`; пока в Package.swift нет модулей `MU*`, результат всегда `all`.
"""
import json
import re
import subprocess
import sys

NAME = re.compile(r"^MU[A-Za-z0-9]+$")
# Файлы вне целей, которые видят только тесты приложения (версия, «Что нового») или никто.
NEUTRAL = re.compile(r"^(docs/.*\.md$|MUStream/|Resources/Info\.plist$|[^/]+\.md$)")
# PR только из них шарды не запускает. docs/*.json сюда нельзя: docs/winter-constants.json читают тесты.
NO_SHARDS = re.compile(r"^(MUStream/|docs/.*\.md$|[^/]+\.md$)")
# Образцы одного модуля: изменились — как если бы изменился сам модуль.
FIXTURES = {"Tests/Fixtures/mu-link/": "MULink"}
# Долгие классы MacUtilsTests: начало имени класса → (модули, которые они проверяют; другие пути, от которых зависят).
HEAVY = {
    "Stitcher": (["MUScreenshot"], []),
    "Doc": (["MUTextEditor"], ["Tests/Fixtures/TextEditor/", "Tests/Fixtures/Doc"]),
    "TextEditorPerformance": (["MUTextEditor"], ["Tests/Fixtures/TextEditor/"]),
    "CopilotReplay": (["MUCopilot"], ["Sources/MacUtils/App/Copilot", "Tests/Fixtures/Copilot"]),
}


APP, APP_TESTS = "MacUtils", "MacUtilsTests"


def parse_targets(package):
    """{имя: {path, type, deps}} из вывода dump-package."""
    targets = {}
    for t in package.get("targets", []):
        deps = set()
        for d in t.get("dependencies", []):
            for key in ("target", "byName"):
                if key in d:
                    deps.add(d[key][0])
        path = t.get("path") or (("Tests/" if t.get("type") == "test" else "Sources/") + t["name"])
        targets[t["name"]] = {"path": path.rstrip("/"), "type": t.get("type", "regular"), "deps": deps}
    return targets


def closure(targets, name, seen=None):
    seen = seen if seen is not None else set()
    for dep in targets[name]["deps"]:
        if dep in targets and dep not in seen:
            seen.add(dep)
            closure(targets, dep, seen)
    return seen


def scope(changed_files, targets):
    """('all', None) или ('modules', [тестовые цели])."""
    if not changed_files:
        return "all", None
    changed = set()
    for f in changed_files:
        owner = None
        for name, t in targets.items():
            if f.startswith(t["path"] + "/") and (NAME.match(name) or name in (APP, APP_TESTS)
                                                  or (t["type"] == "test" and NAME.match(name.removesuffix("Tests")))):
                owner = name
                break
        if owner is None:
            owner = next((m for p, m in FIXTURES.items() if f.startswith(p) and m in targets), None)
        if owner is None and NEUTRAL.match(f) and APP in targets:
            owner = APP
        if owner is None:
            return "all", None
        changed.add(owner)
    tests = sorted(n for n, t in targets.items() if t["type"] == "test"
                   and (n in changed or closure(targets, n) & changed))
    # Изменение цели без тестов, которые её видят, — тоже все тесты: так не теряется непокрытый модуль.
    return ("modules", tests) if tests else ("all", None)


def skipped_heavy(changed_files, targets):
    """Начала имён долгих классов MacUtilsTests, которых изменения не касаются. Вызывать, только когда scope() не «all»."""
    skip = []
    for prefix, (modules, extra) in HEAVY.items():
        if any(m not in targets for m in modules):
            continue  # модуль переименован — тесты идут
        seen = set(modules).union(*(closure(targets, m) for m in modules))
        paths = [targets[m]["path"] + "/" for m in seen] + extra + [f"Tests/{APP_TESTS}/{prefix}"]
        # Общие помощники тестов (не *Tests.swift) видны всем классам цели.
        shared = [f for f in changed_files if f.startswith(f"Tests/{APP_TESTS}/") and not f.endswith("Tests.swift")]
        if not shared and not any(f.startswith(p) for f in changed_files for p in paths):
            skip.append(prefix)
    return skip


def stream_only(changed_files):
    """PR меняет только MU Stream и тексты .md, которых тесты Mac Utils не читают (и хоть что-то меняет)."""
    return bool(changed_files) and all(NO_SHARDS.match(f) for f in changed_files)


def self_test():
    assert stream_only(["MUStream/Sources/MUStream/VideoView.swift", "MUStream/Info.plist"])
    assert stream_only(["CLAUDE.md"]) and stream_only(["docs/VERSIONING.md", "MUStream/Info.plist"])
    for other in ([], ["CLAUDE.md", "Sources/MacUtils/A.swift"], ["docs/winter-constants.json"], ["Tests/Fixtures/TextEditor/CHECKLIST.md"],
                  ["MUStream/Info.plist", "Sources/MacUtils/A.swift"], ["MUStreamX/a"], ["Sources/MUMoonlightStream/A.swift"],
                  ["build.sh"], [".github/workflows/mu-stream.yml"], ["Package.swift"]):
        assert not stream_only(other), other
    pkg = {"targets": [
        {"name": "MUCore", "type": "regular", "dependencies": []},
        {"name": "MUQR", "type": "regular", "dependencies": [{"byName": ["MUCore", None]}]},
        {"name": "MUAudio", "type": "regular", "dependencies": []},
        {"name": "MUScreenShare", "type": "regular", "dependencies": [{"target": ["MUAudio", None]}]},
        {"name": "MacUtils", "type": "executable", "path": "Sources/MacUtils",
         "dependencies": [{"byName": ["MUQR", None]}, {"byName": ["MUScreenShare", None]}]},
        {"name": "MUQRTests", "type": "test", "dependencies": [{"byName": ["MUQR", None]}]},
        {"name": "MUScreenShareTests", "type": "test", "dependencies": [{"byName": ["MUScreenShare", None]}]},
        {"name": "MUAudioTests", "type": "test", "dependencies": [{"byName": ["MUAudio", None]}]},
        {"name": "MacUtilsAppTests", "type": "test", "path": "Tests/MacUtilsAppTests", "dependencies": [{"byName": ["MacUtils", None]}]},
    ]}
    t = parse_targets(pkg)
    assert scope(["Sources/MUQR/QRView.swift"], t) == ("modules", ["MUQRTests", "MacUtilsAppTests"])
    assert scope(["Sources/MUAudio/Tap.swift"], t) == ("modules", ["MUAudioTests", "MUScreenShareTests", "MacUtilsAppTests"])
    assert scope(["Tests/MUQRTests/QRTests.swift"], t) == ("modules", ["MUQRTests"])
    assert scope(["Sources/MUQR/A.swift", "Tests/MUScreenShareTests/B.swift"], t) == ("modules", ["MUQRTests", "MUScreenShareTests", "MacUtilsAppTests"])
    assert scope(["Sources/MUCore/X.swift"], t)[0] == "modules" and "MUQRTests" in scope(["Sources/MUCore/X.swift"], t)[1]
    for outside in (["Package.swift"], [".github/workflows/build.yml"], ["Resources/AppIcon.icns"], ["Tests/Fixtures/x.json"], ["docs/winter-constants.json"],
                    ["Sources/MUQR/A.swift", "scripts/test-shard.sh"], []):
        assert scope(outside, t) == ("all", None), outside
    assert scope(["Sources/MUQRX/A.swift"], t) == ("all", None), "каталог не цель"
    assert scope(["Sources/MUQR/A.swift"], parse_targets({"targets": [{"name": "MacUtils", "type": "regular"}]})) == ("all", None)
    assert scope(["Sources/MacUtils/A.swift"], parse_targets({"targets": [{"name": "MacUtils", "type": "regular"}]})) == ("all", None), "нет тестов, которые видят цель"
    # Приложение и нейтральные файлы — тесты целей, зависящих от приложения.
    for app in (["Sources/MacUtils/App/AppDelegate.swift"], ["Resources/Info.plist"], ["docs/a.md", "MUStream/Info.plist"]):
        assert scope(app, t) == ("modules", ["MacUtilsAppTests"]), app
    # Долгие классы: пропуск, только если не тронуты модуль, его зависимости, их файлы, образцы и общие помощники.
    h = parse_targets({"targets": [{"name": n, "type": "regular", "dependencies": [{"byName": [d, None]} for d in deps]} for n, deps in
                                   (("MUCore", []), ("MUQR", ["MUCore"]), ("MUSmooth", []), ("MUScreenshot", ["MUCore", "MUSmooth"]),
                                    ("MUTextEditor", ["MUCore"]), ("MUCopilot", ["MUCore"]))]})
    everything = list(HEAVY)
    link = parse_targets({"targets": [{"name": "MULink", "type": "regular"}, {"name": "MULinkTests", "type": "test", "dependencies": [{"byName": ["MULink", None]}]}]})
    assert scope(["Tests/Fixtures/mu-link/v.json"], link) == ("modules", ["MULinkTests"])
    assert skipped_heavy(["Sources/MUQR/A.swift", "Tests/MacUtilsTests/QRTests.swift", "Sources/MacUtils/App/A.swift"], h) == everything
    assert skipped_heavy(["Sources/MUCore/A.swift"], h) == []
    assert "Stitcher" not in skipped_heavy(["Sources/MUSmooth/A.swift"], h) and "Doc" in skipped_heavy(["Sources/MUSmooth/A.swift"], h)
    assert "Doc" not in skipped_heavy(["Sources/MUTextEditor/A.swift"], h) and "Stitcher" in skipped_heavy(["Sources/MUTextEditor/A.swift"], h)
    assert "Doc" not in skipped_heavy(["Tests/MacUtilsTests/DocE4Tests.swift"], h)
    assert "CopilotReplay" not in skipped_heavy(["Sources/MacUtils/App/CopilotEngines.swift"], h)
    assert skipped_heavy(["Tests/MacUtilsTests/TestSupport.swift"], h) == [], "общий помощник"
    assert skipped_heavy(["Sources/MUQR/A.swift"], {}) == [], "модуля нет — не пропускать"
    print("ci-test-scope: self-test ok")


def changed_files(base, head):
    out = subprocess.run(["git", "diff", "--name-only", "--no-renames", "-z", base, head], check=True, capture_output=True).stdout
    return [p for p in out.decode().split("\0") if p]


def main(argv):
    if "--self-test" in argv:
        return self_test()
    if "--stream-only" in argv:
        only = False
        try:
            parents = subprocess.run(["git", "rev-list", "--parents", "-n1", "HEAD"], check=True, capture_output=True, text=True).stdout.split()[1:]
            only = len(parents) == 2 and stream_only(changed_files(parents[0], "HEAD"))
        except Exception as e:  # любая ошибка — тесты как обычно
            print(f"::notice::Состав PR не определён ({e}) — тесты как обычно", file=sys.stderr)
        print(f"stream_only={'true' if only else 'false'}")
        return None
    arg = lambda k, d=None: argv[argv.index(k) + 1] if k in argv else d
    base, head = arg("--base"), arg("--head", "HEAD")
    kind, tests, skip = "all", None, []
    try:
        if base:
            pj = arg("--package-json")
            raw = open(pj).read() if pj else subprocess.run(["swift", "package", "dump-package"], check=True, capture_output=True, text=True).stdout
            files, targets = changed_files(base, head), parse_targets(json.loads(raw))
            kind, tests = scope(files, targets)
            if kind == "modules" and APP_TESTS in tests:
                skip = skipped_heavy(files, targets)
    except Exception as e:  # любая ошибка — все тесты
        kind, tests, skip = "all", None, []
        print(f"::notice::Область тестов не определена ({e}) — все тесты", file=sys.stderr)
    print(f"scope={kind}")
    print(f"targets={','.join(tests) if tests else ''}")
    print(f"skip={','.join(skip)}")


if __name__ == "__main__":
    main(sys.argv[1:])
