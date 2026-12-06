#!/usr/bin/env python3
"""Делит список тестов на шарды для CI (задача test-shard в .github/workflows/build.yml).
  swift test --skip-build --list-tests | scripts/test-shard.py INDEX COUNT [--weights FILE] [--preload SHARD=SEC]
  scripts/test-shard.py --passed LOG   # тесты, которые XCTest в логе закончил (passed/skipped): «Цель.Класс/тест»
  scripts/test-shard.py --crash LOG    # «retry <тест>», если падение xctest — известное (см. crash_retry), иначе «no <почему>»
  scripts/test-shard.py --self-test

Каждый тест попадает ровно в один шард, раскладка зависит только от списка и файла весов.
Медленные тесты из --weights раскладываются по времени: самый долгий — в самый лёгкий шард.
Остальные — по SHA-1 имени, поэтому новый тест не сдвигает чужие.
--preload — секунды, которые шард тратит не на тесты (шард 0 ещё собирает приложение).
"""
import hashlib
import re
import sys

FINISHED = re.compile(r"Test Case '-\[([A-Za-z0-9_]+)\.([A-Za-z0-9_]+) ([A-Za-z0-9_]+)\]' (passed|skipped) \(")


def finished(lines):
    """Тесты, которые XCTest закончил без провала (passed/skipped), в виде строк `--list-tests`."""
    names = []
    for line in lines:
        m = FINISHED.search(line)
        if m:
            names.append(f"{m.group(1)}.{m.group(2)}/{m.group(3)}")
    return sorted(set(names))


def read_weights(path):
    weights = {}
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            seconds, name = line.split(None, 1)
            weights[name] = float(seconds)
    return weights


def plan(tests, count, weights=None, preload=None):
    """Номер шарда для каждого теста: {имя: шард}."""
    weights = weights or {}
    load = [0.0] * count
    for shard, seconds in (preload or {}).items():
        load[shard] += seconds
    shards = {}
    slow = sorted((name for name in set(tests) if name in weights), key=lambda n: (-weights[n], n))
    for name in slow:
        shard = load.index(min(load))
        shards[name] = shard
        load[shard] += weights[name]
    for name in tests:
        if name not in shards:
            shards[name] = int(hashlib.sha1(name.encode()).hexdigest(), 16) % count
    return shards


STARTED = re.compile(r"Test Case '-\[([A-Za-z0-9_]+)\.([A-Za-z0-9_]+) ([A-Za-z0-9_]+)\]' started")
SIGNAL = re.compile(r"signal code (\d+)")
FAILED = re.compile(r"Test Case '-\[[^\]]*\]' failed \(|: error: -\[")
# Сторож зависаний (#250) убивает xctest сигналом SIGABRT и пишет «завис»: зависание — не падение, не повторяется.
HUNG = re.compile(r"завис|тесты молчат")


def crash_retry(lines):
    """Повторять ли незаконченные тесты после падения процесса xctest: (True, последний начатый) или (False, почему).

    Только известная подпись (.audit/task-doc-sigsegv.md): SIGSEGV (11) на тесте MacUtilsTests.Doc*, когда в этом же
    процессе раньше шли тесты Copilot*, ни один тест не провалился и не всё закончено. Любое другое падение — провал шарда.
    """
    started, signals, failed, hung = [], [], False, False
    for line in lines:
        started += [f"{m.group(1)}.{m.group(2)}/{m.group(3)}" for m in STARTED.finditer(line)]
        signals += [int(m.group(1)) for m in SIGNAL.finditer(line)]
        failed = failed or bool(FAILED.search(line))
        hung = hung or bool(HUNG.search(line))
    last = started[-1] if started else None
    if not signals:
        return False, "не падение процесса"
    if failed:
        return False, "есть проваленные тесты"
    if hung:
        return False, "зависание (сторож)"
    if set(signals) != {11}:
        return False, f"сигнал {sorted(set(signals))}, повтор только для SIGSEGV (11)"
    if not last or not last.startswith("MacUtilsTests.Doc"):
        return False, f"последний начатый тест {last or '?'} — не MacUtilsTests.Doc*"
    if not any(name.startswith("MacUtilsTests.Copilot") for name in started[:-1]):
        return False, "до падения в процессе не было тестов Copilot*"
    return True, last


def self_test():
    tests = [f"MacUtilsTests.Case{c}/test{t}" for c in range(40) for t in range(25)]
    weights = {tests[i]: float(200 - i * 5) for i in range(30)}
    weights["MacUtilsTests.Gone/testRemoved"] = 999.0
    for count in (1, 2, 3, 5):
        shards = plan(tests, count, weights, {0: 150.0})
        parts = [[n for n in tests if shards[n] == k] for k in range(count)]
        assert sorted(sum(parts, [])) == sorted(tests), "каждый тест ровно в одном шарде"
        assert set(shards) == set(tests), "в плане только тесты из списка"
        assert shards == plan(list(reversed(tests)), count, weights, {0: 150.0}), "порядок списка не важен"
        slow = [sum(weights.get(n, 0) for n in p) + (150 if k == 0 else 0) for k, p in enumerate(parts)]
        assert max(slow) - min(slow) <= 200, f"медленные разложены ровно: {slow}"
    before = plan(tests, 3, weights)
    after = plan(tests + ["MacUtilsTests.New/testAdded"], 3, weights)
    assert all(after[n] == before[n] for n in tests), "новый тест не сдвигает чужие"
    log = [
        "Test Case '-[MacUtilsTests.DocBordersTests testBorderWidthLikeWord]' started.",
        "Test Case '-[MacUtilsTests.DocBordersTests testBorderWidthLikeWord]' passed (0.003 seconds).",
        "2026-12-04T10:55:43Z Test Case '-[MUCoreTests.PrefTests testSkip]' skipped (0.001 seconds).",
        "Test Case '-[MacUtilsTests.DocE4Tests testFormatStateShowsNewProps]' started.",
        "Test Case '-[MacUtilsTests.CopilotHoldTests testWindowIsSpeeerror: Process '/x/xctest' exited with signal code 11",
        "Test Case '-[MacUtilsTests.DocE4Tests testA]' failed (0.1 seconds).",
    ]
    assert finished(log) == ["MUCoreTests.PrefTests/testSkip", "MacUtilsTests.DocBordersTests/testBorderWidthLikeWord"], finished(log)
    copilot = "Test Case '-[MacUtilsTests.CopilotHoldTests testA]' started."
    doc = "Test Case '-[MacUtilsTests.DocE4Tests testFormatStateShowsNewProps]' started."
    crash = "error: Process '/x/xctest' exited with signal code 11"
    assert crash_retry([copilot, "Test Case '-[MacUtilsTests.CopilotHoldTests testA]' passed (0.1 seconds).", doc, crash]) == \
        (True, "MacUtilsTests.DocE4Tests/testFormatStateShowsNewProps")
    # Ошибка swift test врезается в буферизованную строку теста — имя всё равно читается.
    assert crash_retry([copilot, "Test Case '-[MacUtilsTests.CopilotHoldTests testWindowIsSpee" + crash, doc])[0]
    assert not crash_retry([copilot, doc])[0], "без падения"
    assert not crash_retry([copilot, doc, crash.replace("11", "6")])[0], "SIGABRT"
    assert not crash_retry([copilot, doc, "::error::Шард 1: тесты молчат 600 с — завис x", crash])[0], "зависание"
    assert not crash_retry([copilot, "Test Case '-[MacUtilsTests.StepsTests testA]' started.", crash])[0], "не Doc*"
    assert not crash_retry([doc, crash])[0], "без Copilot* раньше"
    assert not crash_retry([copilot, "x.swift:1: error: -[MacUtilsTests.CopilotHoldTests testA] : XCTAssertTrue failed", doc, crash])[0]
    print("test-shard: self-test ok")


def main(argv):
    if argv == ["--self-test"]:
        self_test()
        return 0
    if len(argv) == 2 and argv[0] == "--crash":
        with open(argv[1], encoding="utf-8", errors="replace") as f:
            retry, detail = crash_retry(f)
        print(("retry " if retry else "no ") + detail)
        return 0
    if len(argv) == 2 and argv[0] == "--passed":
        with open(argv[1], encoding="utf-8", errors="replace") as f:
            for name in finished(f):
                print(name)
        return 0
    args, weights, preload = [], {}, {}
    it = iter(argv)
    for arg in it:
        if arg == "--weights":
            weights = read_weights(next(it))
        elif arg == "--preload":
            shard, seconds = next(it).split("=")
            preload[int(shard)] = float(seconds)
        else:
            args.append(arg)
    if len(args) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    index, count = int(args[0]), int(args[1])
    if not 0 <= index < count:
        print(f"Шард {index} вне 0..{count - 1}", file=sys.stderr)
        return 2
    tests = [line.strip() for line in sys.stdin if line.strip()]
    if not tests:
        print("Пустой список тестов", file=sys.stderr)
        return 1
    if len(set(tests)) != len(tests):
        print("В списке тестов повторы", file=sys.stderr)
        return 1
    shards = plan(tests, count, weights, preload)
    for name in tests:
        if shards[name] == index:
            print(name)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
