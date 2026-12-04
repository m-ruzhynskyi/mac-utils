#!/usr/bin/env python3
"""Перезапуск задач CI, упавших не из-за кода (.github/workflows/ci-retry.yml).
  scripts/ci-retry.py RUN_ID ATTEMPT   # печатает retry=true|false и причину; GH_TOKEN, REPO; пишет в GITHUB_OUTPUT
  scripts/ci-retry.py --self-test

Инфраструктурный сбой — задача macOS, которой GitHub так и не выдал раннер («The job was not acquired by Runner…»,
«abandoned»: без раннера и без единого шага) или потерял раннер посреди работы. Перезапуск (`gh run rerun --failed`,
та же запись прогона, следующая попытка) — только если ВСЕ упавшие задачи такие; сводная задача test и release, упавшие
следом за ними, не в счёт. Настоящий провал (тест, сборка, проверка зависимостей) — никогда не перезапускается.
Попыток всего не больше трёх: исходная и два автоматических повтора.
"""
import json
import os
import re
import subprocess
import sys

MAX_ATTEMPTS = 3
INFRA = re.compile(r"not acquired by Runner|lost communication with the server|runner has received a shutdown signal"
                   r"|The hosted runner encountered an error", re.I)
# Сводные задачи: падают, потому что упала задача, от которой они зависят.
DERIVED = {"test", "release"}


def api(path):
    return json.loads(subprocess.run(["gh", "api", path], check=True, capture_output=True, text=True).stdout)


def classify(jobs, annotations):
    """(повторять ли, пояснение). jobs — задачи одной попытки; annotations(job) — сообщения проверки задачи."""
    infra, real = [], []
    for job in jobs:
        if job.get("conclusion") not in ("failure", "cancelled", "timed_out"):
            continue
        if job["name"] in DERIVED:
            continue
        ran_steps = any(step.get("conclusion") not in (None, "skipped") for step in job.get("steps") or [])
        no_runner = not job.get("runner_name")
        messages = annotations(job)
        if (no_runner and not ran_steps) or any(INFRA.search(m) for m in messages):
            infra.append(job["name"])
        else:
            real.append(job["name"])
    if real:
        return False, f"настоящий провал: {', '.join(real)}"
    if not infra:
        return False, "инфраструктурных сбоев нет"
    return True, f"раннер не выдан или потерян: {', '.join(infra)}"


def self_test():
    job = lambda name, conclusion, runner="GitHub Actions 1", steps=("success",): {
        "name": name, "conclusion": conclusion, "runner_name": runner, "steps": [{"conclusion": c} for c in steps]}
    notes = {"lost": ["The self-hosted runner: x lost communication with the server."]}
    ann = lambda j: notes.get(j.get("runner_name"), [])
    abandoned = job("test-shard 1", "cancelled", runner="", steps=())
    # Раннер не выдан — повтор; сводная test падает следом и не мешает.
    assert classify([job("test-shard 0", "success"), abandoned, job("test", "failure")], ann)[0]
    assert classify([job("app", "cancelled", runner=None, steps=())], ann)[0]
    # Раннер потерян посреди работы — повтор.
    assert classify([job("test-shard 2", "failure", runner="lost", steps=("success", "failure"))], ann)[0]
    # Настоящий провал рядом со сбоем — без повтора.
    assert not classify([abandoned, job("test-shard 2", "failure", steps=("success", "failure"))], ann)[0]
    assert not classify([abandoned, job("module-deps", "failure")], ann)[0]
    # Отменённая задача, которая уже работала (отмена человеком, тайм-аут) — не инфраструктура.
    assert not classify([job("test-shard 0", "cancelled", steps=("success", "cancelled"))], ann)[0]
    assert not classify([job("test", "failure")], ann)[0], "только сводная — нечего повторять"
    assert not classify([job("app", "success")], ann)[0]
    print("ci-retry: self-test ok")


def main(argv):
    if argv == ["--self-test"]:
        self_test()
        return 0
    if len(argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    run_id, attempt = argv[0], int(argv[1])
    repo = os.environ["REPO"]
    retry, reason = False, f"попытка {attempt} из {MAX_ATTEMPTS}"
    if attempt < MAX_ATTEMPTS:
        jobs = api(f"repos/{repo}/actions/runs/{run_id}/attempts/{attempt}/jobs?per_page=100")["jobs"]
        annotations = lambda job: [a.get("message", "") for a in api(f"repos/{repo}/check-runs/{job['id']}/annotations")]
        retry, reason = classify(jobs, annotations)
    print(f"retry={'true' if retry else 'false'} — {reason}")
    if os.environ.get("GITHUB_OUTPUT"):
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as f:
            f.write(f"retry={'true' if retry else 'false'}\nreason={' '.join(reason.split())}\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
