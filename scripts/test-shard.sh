#!/bin/bash
# Запускает долю тестов — шард INDEX из COUNT (CI, задача test-shard в .github/workflows/build.yml).
#   swift build --build-tests && ./scripts/test-shard.sh 0 3
#   SHARD_PRELOAD=0=170 — секунды шарда не на тесты (см. scripts/test-shard.py)
#   SHARD_REPORT=файл   — куда записать «listed= assigned= executed= tree= scope= count= retried=» для сверки шардов
#   SHARD_STALL=300     — сколько секунд тишины в выводе считать зависанием (стеки xctest — в лог, шард падает сразу)
#   TEST_SCOPE_BASE=SHA — PR: гонять только тесты модулей, затронутых против SHA (scripts/ci-test-scope.py); иначе все
# Падает, если XCTest выполнил не столько тестов, сколько досталось шарду: тест не теряется молча.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $# -eq 2 ]] || { echo "Использование: $0 INDEX COUNT" >&2; exit 2; }
INDEX="$1"; COUNT="$2"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
swift test --skip-build --list-tests > "$WORK/all.txt"
SCOPE=all
if [[ -n "${TEST_SCOPE_BASE:-}" ]]; then
    SCOPE_OUT="$(python3 scripts/ci-test-scope.py --base "$TEST_SCOPE_BASE")"
    echo "$SCOPE_OUT"
    if [[ "$(sed -n 's/^scope=//p' <<< "$SCOPE_OUT")" == "modules" ]]; then
        SCOPE=modules
        TARGETS="$(sed -n 's/^targets=//p' <<< "$SCOPE_OUT")"
        # Строки списка: «Цель.Класс/тест»; оставляем только тесты нужных целей.
        PATTERN="^($(sed 's/,/|/g' <<< "$TARGETS"))\\."
        grep -E "$PATTERN" "$WORK/all.txt" > "$WORK/scoped.txt" || true
        SKIP="$(sed -n 's/^skip=//p' <<< "$SCOPE_OUT")"
        if [[ -n "$SKIP" ]]; then
            grep -vE "^MacUtilsTests\.($(sed 's/,/|/g' <<< "$SKIP"))" "$WORK/scoped.txt" > "$WORK/light.txt" || true
            echo "Долгие классы не затронуты и пропущены: $SKIP ($(($(wc -l < "$WORK/scoped.txt") - $(wc -l < "$WORK/light.txt"))) тестов)"
            mv "$WORK/light.txt" "$WORK/scoped.txt"
        fi
        [[ -s "$WORK/scoped.txt" ]] || { echo "::error::В выбранных целях ($TARGETS) нет тестов"; exit 1; }
        mv "$WORK/scoped.txt" "$WORK/all.txt"
        echo "Область: модули $TARGETS"
    fi
fi
PLAN_ARGS=(--weights scripts/test-weights.txt)
[[ -n "${SHARD_PRELOAD:-}" ]] && PLAN_ARGS+=(--preload "$SHARD_PRELOAD")
python3 scripts/test-shard.py "$INDEX" "$COUNT" "${PLAN_ARGS[@]}" < "$WORK/all.txt" > "$WORK/mine.txt"
LISTED=$(wc -l < "$WORK/all.txt" | tr -d ' ')
ASSIGNED=$(wc -l < "$WORK/mine.txt" | tr -d ' ')
echo "Шард $INDEX/$COUNT: $ASSIGNED из $LISTED тестов"

# Вывод XCTest построчно: при падении процесса в логе остаются все законченные тесты и последний начатый.
export NSUnbufferedIO=YES

# Каждая цель тестов (MacUtilsTests, MURemoteConnectionsTests…) — свой бандл и свой прогон XCTest:
# складываем итоги всех бандлов («Executed N» сразу после «Test Suite '<цель>.xctest' passed/failed»).
executed_in() {
    awk '/^Test Suite .*\.xctest. (passed|failed) at/ { grab = 1; next }
        grab && match($0, /Executed [0-9]+ tests?/) { s += substr($0, RSTART + 9, RLENGTH - 9) + 0; grab = 0 }
        END { print s + 0 }' "$1"
}

# Потомки процесса $1 с именем xctest: только свои, чужие процессы не трогаем.
own_xctest() {
    ps -axo pid=,ppid=,comm= | awk -v root="$1" '
        { parent[$1] = $2; name[$1] = $3 }
        END {
            for (pid in parent) {
                if (name[pid] !~ /(^|\/)xctest$/) continue
                for (p = parent[pid]; p != "" && p != 0 && p != 1; p = parent[p]) if (p == root) { print pid; break }
            }
        }'
}

# swift test по списку тестов (файл $1), лог — в $2; код возврата swift test.
# Сторож (из #250): вывод молчит SHARD_STALL секунд — тест завис. В лог — его имя и стеки xctest, шард падает сразу, а не
# через 40 мин по тайм-ауту задачи. Слова «тесты молчат» в логе $2 запрещают повтор (test-shard.py --crash).
run_tests() {
    # Имена — только [A-Za-z0-9_./]; точку экранируем, якоря не дают захватить чужой тест по префиксу.
    local filter status=0 test_pid tail_pid pid last size=0 now quiet=0 hung="" stall="${SHARD_STALL:-300}"
    filter="^($(sed 's/\./\\./g' "$1" | paste -sd'|' -))\$"
    : > "$2"
    swift test --skip-build --filter "$filter" > "$2" 2>&1 &
    test_pid=$!
    tail -n +1 -f "$2" &
    tail_pid=$!
    while kill -0 "$test_pid" 2>/dev/null; do
        sleep 2
        now=$(wc -c < "$2")
        if [[ "$now" -ne "$size" ]]; then size=$now; quiet=0; continue; fi
        quiet=$((quiet + 2))
        if (( quiet >= stall )); then hung=1; break; fi
    done
    if [[ -n "$hung" ]]; then
        last=$(grep -oE "Test Case '[^']*' started" "$2" | tail -1 || true)
        echo "::error::Шард $INDEX: тесты молчат $stall с — завис: ${last:-ни один тест не начат}" >> "$2"   # в вывод попадёт через tail
        for pid in $(own_xctest "$test_pid"); do
            echo "::group::Стеки xctest $pid (sample)"
            sample "$pid" 3 2>/dev/null | sed -n '1,400p' || true
            echo "::endgroup::"
            kill -ABRT "$pid" 2>/dev/null || true
        done
        sleep 3
        for pid in $(own_xctest "$test_pid"); do kill -KILL "$pid" 2>/dev/null || true; done
        kill "$test_pid" 2>/dev/null || true
    fi
    wait "$test_pid" || status=$?
    sleep 1   # tail дочитывает конец лога
    kill "$tail_pid" 2>/dev/null || true
    wait "$tail_pid" 2>/dev/null || true
    [[ -z "$hung" || "$status" -ne 0 ]] || status=1
    return "$status"
}

EXECUTED=0
RETRIED=0
if [[ "$ASSIGNED" -gt 0 ]]; then
    STATUS=0
    run_tests "$WORK/mine.txt" "$WORK/log.txt" || STATUS=$?
    if [[ "$STATUS" -eq 0 ]]; then
        EXECUTED=$(executed_in "$WORK/log.txt")
    else
        # Карантин одной известной подписи (.audit/task-doc-sigsegv.md, решает test-shard.py --crash): SIGSEGV процесса
        # xctest на MacUtilsTests.Doc* после Copilot*, ни одного проваленного теста. Тогда — один повтор незаконченных тестов
        # отдельным процессом; шард помечается (retried=1), и дерево такого прогона не получает метку tested-tree.
        # Любое другое падение, зависание (сторож #250, SIGABRT) и падение после всех тестов — провал шарда.
        # При совмещении с #250 повтор должен идти тем же запуском со сторожем (run_part), а не голым run_tests.
        VERDICT=$(python3 scripts/test-shard.py --crash "$WORK/log.txt")
        python3 scripts/test-shard.py --passed "$WORK/log.txt" | grep -Fxf "$WORK/mine.txt" > "$WORK/done.txt" || true
        grep -Fvxf "$WORK/done.txt" "$WORK/mine.txt" > "$WORK/rest.txt" || true
        DONE=$(wc -l < "$WORK/done.txt" | tr -d ' ')
        REST=$(wc -l < "$WORK/rest.txt" | tr -d ' ')
        if [[ "$VERDICT" != retry\ * || "$REST" -eq 0 ]]; then
            echo "::error::Шард $INDEX: тесты не прошли (swift test, код $STATUS; повтора нет: ${VERDICT#no }${REST:+, незакончено $REST})"
            exit 1
        fi
        echo "::warning::Шард $INDEX: xctest упал (SIGSEGV) на ${VERDICT#retry } после Copilot* — известное падение (.audit/task-doc-sigsegv.md). Закончено $DONE, повтор $REST тестов отдельным процессом; дерево не получит метку tested-tree."
        RETRIED=1
        run_tests "$WORK/rest.txt" "$WORK/retry.txt" || { echo "::error::Шард $INDEX: повтор после падения xctest не прошёл"; exit 1; }
        EXECUTED=$((DONE + $(executed_in "$WORK/retry.txt")))
    fi
fi
if [[ -n "${SHARD_REPORT:-}" ]]; then
    echo "listed=$LISTED assigned=$ASSIGNED executed=$EXECUTED tree=$(git rev-parse 'HEAD^{tree}') scope=$SCOPE count=$COUNT retried=$RETRIED" > "$SHARD_REPORT"
fi
if [[ "$EXECUTED" != "$ASSIGNED" ]]; then
    echo "::error::Шард $INDEX: выполнено $EXECUTED тестов, а досталось $ASSIGNED"
    exit 1
fi
