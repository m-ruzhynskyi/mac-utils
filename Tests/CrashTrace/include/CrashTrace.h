// Стек упавшего потока xctest — в stderr (CI, scripts/test-shard.sh). Подключается сам при загрузке тестов,
// работает только при MU_CRASH_TRACE=1. Swift-код его не вызывает.
#pragma once
int mu_crash_trace_installed(void);
