// Падение xctest по сигналу (SIGSEGV и т. п.) в CI видно только как «signal code 11»: отчёта ReportCrash на раннере
// нет, а буфер stdout с последними строками теста теряется. Обработчик при MU_CRASH_TRACE=1: сбросить stdout
// (настоящий последний тест), напечатать в stderr сигнал, адрес и стек упавшего потока, затем упасть как обычно.
// Имена Swift — «искажённые», scripts/test-shard.sh пропускает их через swift-demangle.
#include "CrashTrace.h"
#include <execinfo.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int installed = 0;
static const int signals[] = {SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGABRT, SIGFPE};

static void say(const char *text) { (void)!write(STDERR_FILENO, text, strlen(text)); }

static void say_number(unsigned long value, int base) {
    char buffer[32];
    int i = (int)sizeof(buffer);
    buffer[--i] = 0;
    do { buffer[--i] = "0123456789abcdef"[value % (unsigned)base]; value /= (unsigned)base; } while (value && i > 0);
    say(buffer + i);
}

static void handler(int sig, siginfo_t *info, void *context) {
    (void)context;
    fflush(stdout);
    say("\n=== MU_CRASH_TRACE: сигнал ");
    say_number((unsigned long)sig, 10);
    say(", адрес 0x");
    say_number((unsigned long)(info ? info->si_addr : 0), 16);
    say(", поток 0x");
    say_number((unsigned long)pthread_mach_thread_np(pthread_self()), 16);
    say(" ===\n");
    void *frames[96];
    int count = backtrace(frames, 96);
    backtrace_symbols_fd(frames, count, STDERR_FILENO);
    say("=== MU_CRASH_TRACE: конец ===\n");
    // Дальше — как без обработчика: отчёт о падении и код сигнала для swift test.
    signal(sig, SIG_DFL);
    raise(sig);
}

__attribute__((constructor)) static void install(void) {
    const char *flag = getenv("MU_CRASH_TRACE");
    if (!flag || strcmp(flag, "1") != 0) return;
    // Свой стек для обработчика: переполнение стека главного потока тоже напечатается.
    static char alternate[1 << 16];
    stack_t stack = {.ss_sp = alternate, .ss_size = sizeof(alternate), .ss_flags = 0};
    sigaltstack(&stack, NULL);
    for (size_t i = 0; i < sizeof(signals) / sizeof(signals[0]); i++) {
        struct sigaction action;
        memset(&action, 0, sizeof(action));
        action.sa_sigaction = handler;
        action.sa_flags = SA_SIGINFO | SA_ONSTACK;
        sigemptyset(&action.sa_mask);
        sigaction(signals[i], &action, NULL);
    }
    installed = 1;
}

int mu_crash_trace_installed(void) { return installed; }
