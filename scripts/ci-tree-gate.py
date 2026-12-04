#!/usr/bin/env python3
"""Один прогон тестов на дерево (CI, задача tested-tree в .github/workflows/build.yml).
  scripts/ci-tree-gate.py find TREE    # tested=true, если дерево уже прошло все тесты в успешном прогоне CI
  scripts/ci-tree-gate.py wait TREE    # ждать прогон, который уже гоняет это дерево; tested=true|false
  scripts/ci-tree-gate.py --self-test
Окружение: GH_TOKEN, REPO (owner/name), RUN_ID (свой прогон), GITHUB_OUTPUT; WAIT_MINUTES (по умолчанию 75).

На одно дерево часто стартуют два полных прогона сразу: push в development и pull_request development→main
(дерево слияния то же). Прогон с полным набором тестов (push, PR в main) кладёт метку `tree-claim-<дерево>`;
среди незавершённых прогонов с такой меткой тесты гоняет один — ведущий (метка раньше всех, при равенстве — меньший
номер прогона), остальные ждут его и берут результат: метку `tested-tree-<дерево>`, её кладёт задача test только
после того, как все шарды выполнили все тесты и сборка прошла. Ведущий завершился без метки (упал, отменён) —
выбирается следующий ведущий из ещё ждущих; истекло ожидание или любая ошибка API — тесты как обычно.
Доверие — только прогонам build.yml из этого же репозитория (не форки) с итогом success.
"""
import json
import os
import subprocess
import sys
import time

WORKFLOW = ".github/workflows/build.yml"


def api(path):
    out = subprocess.run(["gh", "api", path], check=True, capture_output=True, text=True).stdout
    return json.loads(out)


def artifacts(repo, name):
    return api(f"repos/{repo}/actions/artifacts?name={name}&per_page=100").get("artifacts", [])


def ours(run, repo):
    return run.get("path") == WORKFLOW and (run.get("head_repository") or {}).get("full_name") == repo


def tested_by(arts, get_run, repo):
    """Номер успешного прогона, который выполнил все тесты дерева, или None."""
    for art in arts:
        if art.get("expired"):
            continue
        run = get_run(art["workflow_run"]["id"])
        if ours(run, repo) and run.get("status") == "completed" and run.get("conclusion") == "success":
            return run["id"]
    return None


def leader(claims, get_run, repo):
    """Ведущий среди незавершённых прогонов с меткой дерева: (номер прогона) или None."""
    alive = []
    for art in claims:
        if art.get("expired"):
            continue
        run = get_run(art["workflow_run"]["id"])
        if ours(run, repo) and run.get("status") != "completed":
            alive.append((art.get("created_at") or "", run["id"]))
    return min(alive)[1] if alive else None


def output(**values):
    path = os.environ.get("GITHUB_OUTPUT")
    lines = "".join(f"{k}={v}\n" for k, v in values.items())
    if path:
        with open(path, "a", encoding="utf-8") as f:
            f.write(lines)
    sys.stdout.write(lines)


def gate(tree, repo, me, get_run, list_artifacts, sleep, now, wait_seconds):
    """'tested' — дерево уже проверено; 'run' — гонять тесты самим. Ждёт ведущего, пока он идёт."""
    deadline = now() + wait_seconds
    waited_for = set()
    while True:
        run = tested_by(list_artifacts(f"tested-tree-{tree}"), get_run, repo)
        if run:
            print(f"::notice::Дерево {tree} прошло все тесты в прогоне {run} — повторно не гоняю.")
            return "tested"
        lead = leader(list_artifacts(f"tree-claim-{tree}"), get_run, repo)
        if lead is None or lead == me:
            if waited_for:
                print(f"::notice::Прогон(ы) {', '.join(map(str, sorted(waited_for)))} не проверили дерево {tree} — тесты гоняю сам.")
            return "run"
        if now() >= deadline:
            print(f"::notice::Прогон {lead} с деревом {tree} не закончился за отведённое время — тесты как обычно.")
            return "run"
        if lead not in waited_for:
            print(f"::notice::Дерево {tree} уже проверяет прогон {lead} — жду его результат.")
            waited_for.add(lead)
        sleep(30)


def self_test():
    repo, me = "o/r", 300
    runs = {
        100: {"id": 100, "path": WORKFLOW, "head_repository": {"full_name": repo}, "status": "completed", "conclusion": "success"},
        101: {"id": 101, "path": WORKFLOW, "head_repository": {"full_name": "fork/r"}, "status": "completed", "conclusion": "success"},
        102: {"id": 102, "path": ".github/workflows/other.yml", "head_repository": {"full_name": repo}, "status": "completed", "conclusion": "success"},
        103: {"id": 103, "path": WORKFLOW, "head_repository": {"full_name": repo}, "status": "completed", "conclusion": "failure"},
        200: {"id": 200, "path": WORKFLOW, "head_repository": {"full_name": repo}, "status": "in_progress"},
        300: {"id": 300, "path": WORKFLOW, "head_repository": {"full_name": repo}, "status": "in_progress"},
        301: {"id": 301, "path": WORKFLOW, "head_repository": {"full_name": "fork/r"}, "status": "in_progress"},
    }
    art = lambda run, at="2026-12-04T10:00:00Z", expired=False: {"workflow_run": {"id": run}, "created_at": at, "expired": expired}
    get = runs.__getitem__
    # Метка результата: только успешный прогон build.yml этого репозитория.
    assert tested_by([art(101), art(102), art(103), art(100, expired=True)], get, repo) is None
    assert tested_by([art(103), art(100)], get, repo) == 100
    # Ведущий: незавершённый, метка раньше; при равенстве времени — меньший номер; завершённые и форки не в счёт.
    assert leader([art(300, "2026-12-04T10:00:01Z"), art(200, "2026-12-04T10:00:02Z")], get, repo) == 300
    assert leader([art(300), art(200)], get, repo) == 200
    assert leader([art(100, "2026-12-04T09:00:00Z"), art(301, "2026-12-04T09:00:00Z"), art(300)], get, repo) == 300
    assert leader([], get, repo) is None

    def scenario(claims, results_after, wait_seconds=3600):
        """claims — метки дерева; results_after[n] — метки результата после n ожиданий; вернуть (итог, ожиданий)."""
        clock = {"t": 0, "sleeps": 0}
        state = {"runs": dict(runs)}

        def list_artifacts(name):
            if name.startswith("tree-claim-"):
                return claims
            return results_after.get(clock["sleeps"], results_after.get("default", []))

        def sleep(seconds):
            clock["t"] += seconds
            clock["sleeps"] += 1
            if clock["sleeps"] == 2 and "finish" in results_after:
                state["runs"][200] = dict(runs[200], status="completed", conclusion=results_after["finish"])
        result = gate("t", repo, me, lambda r: state["runs"][r], list_artifacts, sleep, lambda: clock["t"], wait_seconds)
        return result, clock["sleeps"]

    assert scenario([], {"default": [art(100)]}) == ("tested", 0), "уже проверено — сразу"
    assert scenario([art(300)], {}) == ("run", 0), "сам ведущий — гоняет"
    # Ведущий 200 идёт; после двух ожиданий у него метка результата.
    assert scenario([art(200, "2026-12-04T09:00:00Z"), art(300)], {2: [art(100)], "default": []}) == ("tested", 2)
    # Ведущий упал без метки — после него ведущий я: гоняю сам.
    assert scenario([art(200, "2026-12-04T09:00:00Z"), art(300)], {"finish": "failure", "default": []}) == ("run", 2)
    # Ждать не дольше отведённого.
    assert scenario([art(200, "2026-12-04T09:00:00Z"), art(300)], {"default": []}, wait_seconds=90) == ("run", 3)
    print("ci-tree-gate: self-test ok")


def main(argv):
    if argv == ["--self-test"]:
        self_test()
        return 0
    if len(argv) != 2 or argv[0] not in ("find", "wait"):
        print(__doc__, file=sys.stderr)
        return 2
    mode, tree = argv
    output(tested="false")
    repo, me = os.environ["REPO"], int(os.environ.get("RUN_ID", "0"))
    cache = {}

    def get_run(run_id):
        if mode == "wait" or run_id not in cache:  # при ожидании статус меняется
            cache[run_id] = api(f"repos/{repo}/actions/runs/{run_id}")
        return cache[run_id]

    try:
        if mode == "find":
            run = tested_by(artifacts(repo, f"tested-tree-{tree}"), get_run, repo)
            if run:
                print(f"::notice::Дерево {tree} прошло все тесты в прогоне {run} — повторно не гоняю.")
                output(tested="true")
            return 0
        wait = float(os.environ.get("WAIT_MINUTES", "75")) * 60
        result = gate(tree, repo, me, get_run, lambda name: artifacts(repo, name), time.sleep, time.monotonic, wait)
        if result == "tested":
            output(tested="true")
    except Exception as e:  # любая ошибка — тесты как обычно
        print(f"::notice::Проверка дерева не удалась ({e}) — тесты как обычно.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
