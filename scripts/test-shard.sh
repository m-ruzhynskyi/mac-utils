#!/bin/bash
# Запускает долю тестов — шард INDEX из COUNT (CI, задача test-shard в .github/workflows/build.yml).
#   swift build --build-tests && ./scripts/test-shard.sh 0 3
#   SHARD_PRELOAD=0=170 — секунды шарда не на тесты (см. scripts/test-shard.py)
#   SHARD_REPORT=файл   — куда записать «listed= assigned= executed= tree= scope=» для сверки шардов
#   TEST_SCOPE_BASE=SHA — PR: гонять только тесты модулей, затронутых против SHA (scripts/ci-test-scope.py); иначе все
#   SHARD_STALL=600      — сколько секунд тишины в выводе считать зависанием (стеки в лог, xctest — SIGABRT)
#   SHARD_HANG_SIGNAL=ABRT — чем остановить зависший xctest (ABRT даёт отчёт о падении со всеми потоками)
# Падает, если XCTest выполнил не столько тестов, сколько досталось шарду: тест не теряется молча.
# Зависание и падение xctest называют последний начатый тест и печатают стеки/отчёт о падении (scripts/ci-crash-report.py).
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

# Последний начатый тест в логе $LOG.
last_started() {
    grep -E "^Test Case '.*' started\.$" "$LOG" | tail -1 | sed -E "s/^Test Case '(.*)' started\.$/\1/" || true
}

# PID процессов xctest среди потомков PID $1.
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

# Один процесс xctest на список тестов $2 (часть $1); лог — $WORK/log-$1.txt, потом дописывается в $WORK/log.txt.
# Зависание и падение — с именем теста, стеками и отчётом; код выхода — как у swift test.
run_part() {
    local part="$1" list="$2"
    LOG="$WORK/log-$part.txt"
    : > "$LOG"
    # Имена — только [A-Za-z0-9_./]; точку экранируем, якоря не дают захватить чужой тест по префиксу.
    local filter="^($(sed 's/\./\\./g' "$list" | paste -sd'|' -))\$"
    touch "$WORK/started"
    # Tests/CrashTrace: при падении xctest — стек упавшего потока в лог (блок «MU_CRASH_TRACE»).
    # NSUnbufferedIO (как у xcodebuild): xctest пишет в трубу построчно, а не кусками по несколько минут — сторож
    # видит, что тесты идут, а последний «started» в логе — правда последний.
    NSUnbufferedIO=YES MU_CRASH_TRACE=1 swift test --skip-build --filter "$filter" > "$LOG" 2>&1 &
    local test_pid=$! tail_pid
    tail -n +1 -f "$LOG" &
    tail_pid=$!
    # Сторож: вывод молчит SHARD_STALL секунд (самый долгий тест — ~1,5 мин, см. test-weights.txt) — тест завис. Стеки xctest — в лог (sample),
    # затем SIGABRT: отчёт со всеми потоками, и шард падает сразу с именем теста, а не через 35 мин по тайм-ауту шага.
    local stall="${SHARD_STALL:-600}" hung="" crashed="" last_size=-1 quiet=0 size status=0 signal pid
    while kill -0 "$test_pid" 2>/dev/null; do
        sleep 5
        size=$(stat -f %z "$LOG" 2>/dev/null || echo 0)
        if [[ "$size" != "$last_size" ]]; then last_size=$size; quiet=0; continue; fi
        quiet=$((quiet + 5))
        if (( quiet >= stall )); then hung=1; break; fi
    done
    if [[ -n "$hung" ]]; then
        echo "::error::Шард $INDEX: тесты молчат $stall с — завис $(last_started)"
        # Только свои xctest — потомки этого swift test; чужие процессы на раннере не трогаем.
        for pid in $(own_xctest "$test_pid"); do
            echo "::group::Стеки xctest $pid (sample)"
            sample "$pid" 3 2>/dev/null | sed -n '1,400p' || true
            echo "::endgroup::"
            kill "-${SHARD_HANG_SIGNAL:-ABRT}" "$pid" 2>/dev/null || true
        done
        sleep 5
        kill "$test_pid" 2>/dev/null || true
    fi
    wait "$test_pid" || status=$?
    sleep 1
    kill "$tail_pid" 2>/dev/null || true
    wait "$tail_pid" 2>/dev/null || true
    if [[ -z "$hung" ]] && grep -qE "signal code [0-9]+|error: Process '[^']*xctest" "$LOG"; then
        # Строка swift test об ошибке врезается в середину буферизованного вывода xctest: место падения — последний
        # начатый тест в логе (он ниже этой строки), а не тест рядом с ней.
        signal=$(grep -oE "signal code [0-9]+" "$LOG" | head -1 || true)
        echo "::error::Шард $INDEX: xctest упал (${signal:-без сигнала}) — последний начатый тест: $(last_started)"
        crashed=1
    fi
    if [[ -n "$hung" || -n "$crashed" ]]; then
        if grep -q "=== MU_CRASH_TRACE: сигнал" "$LOG"; then
            echo "::group::Стек упавшего потока (MU_CRASH_TRACE, имена Swift раскрыты)"
            sed -n '/=== MU_CRASH_TRACE: сигнал/,/=== MU_CRASH_TRACE: конец/p' "$LOG" \
                | { xcrun swift-demangle --simplified 2>/dev/null || cat; } | sed -n '1,120p'
            echo "::endgroup::"
        fi
        # ReportCrash пишет отчёт не сразу.
        for _ in 1 2 3 4 5 6; do
            [[ -n "$(find ~/Library/Logs/DiagnosticReports -name 'xctest*.ips' -newer "$WORK/started" 2>/dev/null)" ]] && break
            sleep 5
        done
        echo "::group::Отчёт о падении xctest"
        python3 -I scripts/ci-crash-report.py --since "$(stat -f %m "$WORK/started")" || true
        echo "::endgroup::"
    fi
    cat "$LOG" >> "$WORK/log.txt"
    if [[ -n "$hung" && "$status" -eq 0 ]]; then status=1; fi
    return "$status"
}

EXECUTED=0
if [[ "$ASSIGNED" -gt 0 ]]; then
    : > "$WORK/log.txt"
    # Тесты документа (MacUtilsTests.Doc*, редактор с окнами и TextKit) — отдельным процессом xctest: в общем процессе
    # шарда xctest падал на них по сигналу 11 (CI, с 28.11), состояние предыдущих тестов шарда до них не доходит.
    grep -E '^MacUtilsTests\.Doc' "$WORK/mine.txt" > "$WORK/part-doc.txt" || true
    grep -vE '^MacUtilsTests\.Doc' "$WORK/mine.txt" > "$WORK/part-main.txt" || true
    # Как раньше с `swift test | tee` под pipefail: упал тест — шард падает с кодом swift test, отчёт шарда не пишется.
    STATUS=0
    if [[ -s "$WORK/part-main.txt" ]]; then run_part main "$WORK/part-main.txt" || STATUS=$?; fi
    if [[ -s "$WORK/part-doc.txt" ]]; then
        echo "Шард $INDEX: тесты документа — отдельным процессом ($(wc -l < "$WORK/part-doc.txt" | tr -d ' '))"
        run_part doc "$WORK/part-doc.txt" || { s=$?; [[ "$STATUS" -ne 0 ]] || STATUS=$s; }
    fi
    [[ "$STATUS" -eq 0 ]] || exit "$STATUS"
    # Каждая цель тестов (MacUtilsTests, MURemoteConnectionsTests…) — свой бандл и свой прогон XCTest:
    # складываем итоги всех бандлов («Executed N» сразу после «Test Suite '<цель>.xctest' passed/failed»).
    EXECUTED=$(awk '/^Test Suite .*\.xctest. (passed|failed) at/ { grab = 1; next }
        grab && match($0, /Executed [0-9]+ tests?/) { s += substr($0, RSTART + 9, RLENGTH - 9) + 0; grab = 0 }
        END { print s + 0 }' "$WORK/log.txt")
fi
if [[ -n "${SHARD_REPORT:-}" ]]; then
    echo "listed=$LISTED assigned=$ASSIGNED executed=$EXECUTED tree=$(git rev-parse 'HEAD^{tree}') scope=$SCOPE" > "$SHARD_REPORT"
fi
if [[ "$EXECUTED" != "$ASSIGNED" ]]; then
    echo "::error::Шард $INDEX: выполнено $EXECUTED тестов, а досталось $ASSIGNED"
    exit 1
fi
