#!/usr/bin/env python3
"""Перезапуск задач CI, упавших не из-за кода (.github/workflows/ci-retry.yml).
  scripts/ci-retry.py RUN_ID ATTEMPT   # перезапускает и ждёт попытку, пока сбой инфраструктурный; GH_TOKEN, REPO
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
import time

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
    # Цикл: попытка 1 — сбой раннера → перезапуск; попытка 2 — снова сбой → перезапуск; попытка 3 — предел.
    state = {"attempt": 1, "t": 0, "reruns": 0}
    infra_jobs = [abandoned, job("test", "failure")]

    def get_run(_):
        return {"run_attempt": state["attempt"], "status": "completed", "conclusion": "failure"}

    def rerun(_):
        state["reruns"] += 1
        state["attempt"] += 1

    def sleep(seconds):
        state["t"] += seconds
    loop = lambda jobs, attempt=1: rerun_loop(1, attempt, get_run, lambda r, a: jobs, ann, rerun, sleep, lambda: state["t"], 3600)
    assert len(loop(infra_jobs)) == 2 and state["reruns"] == 2 and state["attempt"] == 3
    state.update(attempt=1, reruns=0)
    assert loop([job("test-shard 0", "failure", steps=("success", "failure"))]) == [] and state["reruns"] == 0, "настоящий провал"
    state.update(attempt=2, reruns=0)
    assert loop(infra_jobs, attempt=1) == [] and state["reruns"] == 0, "уже перезапущен кем-то"
    print("ci-retry: self-test ok")


def rerun_loop(run_id, attempt, get_run, get_jobs, annotations, rerun, sleep, now, wait_seconds):
    """Перезапуски одного прогона: до MAX_ATTEMPTS попыток. Перезапуск через GITHUB_TOKEN новый workflow_run не порождает,
    поэтому следующую попытку ждёт та же задача. Возвращает список причин перезапуска."""
    done = []
    while True:
        run = get_run(run_id)
        if run.get("run_attempt") != attempt:
            print(f"Прогон {run_id}: уже попытка {run.get('run_attempt')} (перезапущен не мной) — не вмешиваюсь.")
            return done
        if run.get("status") != "completed" or run.get("conclusion") != "failure":
            print(f"Прогон {run_id}, попытка {attempt}: {run.get('status')}/{run.get('conclusion')} — повтор не нужен.")
            return done
        if attempt >= MAX_ATTEMPTS:
            print(f"Прогон {run_id}: попытка {attempt} из {MAX_ATTEMPTS} — больше не перезапускаю.")
            return done
        retry, reason = classify(get_jobs(run_id, attempt), annotations)
        if not retry:
            print(f"Прогон {run_id}, попытка {attempt}: {reason} — без повтора.")
            return done
        print(f"::notice::Прогон {run_id}, попытка {attempt}: {reason} — перезапускаю упавшие задачи.")
        rerun(run_id)
        done.append(reason)
        attempt += 1
        deadline = now() + wait_seconds
        while True:
            sleep(60)
            run = get_run(run_id)
            if run.get("run_attempt") == attempt and run.get("status") == "completed":
                break
            if now() >= deadline:
                print(f"Прогон {run_id}, попытка {attempt} не закончилась за отведённое время — дальше не слежу.")
                return done


def main(argv):
    if argv == ["--self-test"]:
        self_test()
        return 0
    if len(argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    run_id, attempt = argv[0], int(argv[1])
    repo = os.environ["REPO"]
    wait = float(os.environ.get("WAIT_MINUTES", "80")) * 60
    rerun_loop(
        run_id, attempt,
        get_run=lambda r: api(f"repos/{repo}/actions/runs/{r}"),
        get_jobs=lambda r, a: api(f"repos/{repo}/actions/runs/{r}/attempts/{a}/jobs?per_page=100")["jobs"],
        annotations=lambda job: [a.get("message", "") for a in api(f"repos/{repo}/check-runs/{job['id']}/annotations")],
        rerun=lambda r: subprocess.run(["gh", "run", "rerun", str(r), "--failed", "--repo", repo], check=True),
        sleep=time.sleep, now=time.monotonic, wait_seconds=wait)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
