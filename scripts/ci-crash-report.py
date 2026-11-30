#!/usr/bin/env python3
"""Отчёты о падении xctest — в лог CI (scripts/test-shard.sh), чтобы падение было видно без доступа к раннеру.
  scripts/ci-crash-report.py --since EPOCH [--dir DIR] [--process xctest]
  scripts/ci-crash-report.py --self-test

Берёт отчёты .ips процесса, записанные после EPOCH (секунды), и печатает: исключение и сигнал, поток с ошибкой
(до 40 кадров: библиотека, функция) и верхние кадры остальных потоков — по ним видно, чей таймер, процесс-ребёнок
или поток сработал в момент падения. Отчёта нет (ReportCrash не успел или выключен) — так и пишет, код выхода 0.
"""
import json
import os
import sys
import tempfile

FAULT_FRAMES = 40
OTHER_FRAMES = 6
MAX_THREADS = 40


def parse(text):
    """Отчёт .ips: первая строка — заголовок JSON, остальное — тело JSON."""
    head, _, body = text.partition("\n")
    return json.loads(head), json.loads(body)


def frame_line(frame, images):
    index = frame.get("imageIndex")
    image = images[index].get("name", "?") if isinstance(index, int) and 0 <= index < len(images) else "?"
    symbol = frame.get("symbol")
    if symbol:
        return f"{image}  {symbol} + {frame.get('symbolLocation', 0)}"
    return f"{image}  +{frame.get('imageOffset', 0)}"


def thread_title(number, thread, faulting):
    parts = [f"Поток {number}"]
    if thread.get("name"):
        parts.append(thread["name"])
    if thread.get("queue"):
        parts.append(f"очередь {thread['queue']}")
    if faulting:
        parts.append("← ошибка")
    return " · ".join(parts)


def summary(header, body):
    lines = []
    name = header.get("app_name") or body.get("procName") or "?"
    lines.append(f"Падение {name} ({header.get('timestamp', '?')})")
    exc = body.get("exception") or {}
    lines.append(f"Исключение: {exc.get('type', '?')} {exc.get('signal', '')} {exc.get('subtype', '')}".rstrip())
    term = body.get("termination") or {}
    if term.get("indicator"):
        lines.append(f"Завершение: {term['indicator']}")
    for key, values in (body.get("asi") or {}).items():
        for value in values if isinstance(values, list) else [values]:
            lines.append(f"Сообщение {key}: {value}")
    images = body.get("usedImages") or []
    threads = body.get("threads") or []
    faulting = body.get("faultingThread")
    order = ([faulting] if isinstance(faulting, int) and 0 <= faulting < len(threads) else []) + \
        [i for i in range(len(threads)) if i != faulting]
    for i in order[:MAX_THREADS]:
        thread = threads[i]
        limit = FAULT_FRAMES if i == faulting else OTHER_FRAMES
        lines.append(thread_title(i, thread, i == faulting))
        for frame in (thread.get("frames") or [])[:limit]:
            lines.append("    " + frame_line(frame, images))
    if len(order) > MAX_THREADS:
        lines.append(f"… ещё потоков: {len(order) - MAX_THREADS}")
    return lines


def reports(directory, since, process):
    found = []
    try:
        names = os.listdir(directory)
    except OSError:
        return found
    for name in names:
        if not (name.startswith(process) and name.endswith(".ips")):
            continue
        path = os.path.join(directory, name)
        try:
            if os.path.getmtime(path) >= since:
                found.append(path)
        except OSError:
            continue
    return sorted(found, key=os.path.getmtime)


def self_test():
    header = {"app_name": "xctest", "timestamp": "2026-11-30 10:00:00.00 +0000", "bug_type": "309"}
    body = {
        "procName": "xctest",
        "exception": {"type": "EXC_BAD_ACCESS", "signal": "SIGSEGV", "subtype": "KERN_INVALID_ADDRESS at 0x10"},
        "termination": {"indicator": "Segmentation fault: 11"},
        "asi": {"libsystem_c.dylib": ["abort() called"]},
        "faultingThread": 1,
        "usedImages": [{"name": "libsystem_c.dylib"}, {"name": "MacUtilsPackageTests"}],
        "threads": [
            {"name": "main", "queue": "com.apple.main-thread", "frames": [{"imageIndex": 1, "imageOffset": 42}]},
            {"queue": "com.apple.root.default-qos", "frames": [
                {"imageIndex": 0, "symbol": "getenv", "symbolLocation": 12},
                {"imageIndex": 1, "symbol": "WarmProcess.terminate()", "symbolLocation": 300},
                {"imageIndex": 9, "imageOffset": 7}]},
        ],
    }
    text = "\n".join(summary(header, body))
    assert "EXC_BAD_ACCESS SIGSEGV KERN_INVALID_ADDRESS at 0x10" in text, text
    assert "Завершение: Segmentation fault: 11" in text, text
    assert "Сообщение libsystem_c.dylib: abort() called" in text, text
    assert text.index("Поток 1 · очередь com.apple.root.default-qos · ← ошибка") < text.index("Поток 0"), "сначала поток с ошибкой"
    assert "libsystem_c.dylib  getenv + 12" in text and "MacUtilsPackageTests  +42" in text and "?  +7" in text, text
    with tempfile.TemporaryDirectory() as folder:
        fresh = os.path.join(folder, "xctest-2026-11-30-100000.ips")
        with open(fresh, "w", encoding="utf-8") as f:
            f.write(json.dumps(header) + "\n" + json.dumps(body))
        old = os.path.join(folder, "xctest-2026-11-29-100000.ips")
        with open(old, "w", encoding="utf-8") as f:
            f.write("{}\n{}")
        os.utime(old, (1000, 1000))
        other = os.path.join(folder, "Finder-2026-11-30-100000.ips")
        with open(other, "w", encoding="utf-8") as f:
            f.write("{}\n{}")
        assert reports(folder, 2000, "xctest") == [fresh], "только свежие отчёты своего процесса"
        assert run(["--since", "2000", "--dir", folder]) == 0
    assert reports("/nonexistent-folder", 0, "xctest") == []
    print("ci-crash-report: self-test ok")


def run(argv):
    since, directory, process = None, os.path.expanduser("~/Library/Logs/DiagnosticReports"), "xctest"
    it = iter(argv)
    for arg in it:
        if arg == "--since":
            since = float(next(it))
        elif arg == "--dir":
            directory = next(it)
        elif arg == "--process":
            process = next(it)
        else:
            print(__doc__, file=sys.stderr)
            return 2
    if since is None:
        print(__doc__, file=sys.stderr)
        return 2
    paths = reports(directory, since, process)
    if not paths:
        print(f"Отчёта о падении {process} в {directory} нет")
        return 0
    for path in paths:
        try:
            with open(path, encoding="utf-8", errors="replace") as f:
                header, body = parse(f.read())
        except (OSError, ValueError) as error:
            print(f"{path}: не прочитан ({error})")
            continue
        print("\n".join(summary(header, body)))
    return 0


def main(argv):
    if argv == ["--self-test"]:
        self_test()
        return 0
    return run(argv)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
