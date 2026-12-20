// Несправжній Sunshine: лише 127.0.0.1, лише для тестів. Серверна половина зв'язування написана окремо від
// клієнтської (moonlight-common-c) за поведінкою Sunshine (nvhttp.cpp), тому перевіряє її, а не повторює.
#pragma once
#include <stdbool.h>
#include <stdint.h>

#pragma clang assume_nonnull begin
typedef struct fake_host fake_host;

// pin — код, який «людина ввела» на ПК.
fake_host* _Nullable fake_host_start(const char* pin);
void fake_host_stop(fake_host* host);
uint16_t fake_host_http_port(const fake_host* host);
uint16_t fake_host_https_port(const fake_host* host);
void fake_host_set_pin(fake_host* host, const char* pin);
bool fake_host_paired(const fake_host* host);
// Програма, що вже транслюється (0 — жодна).
void fake_host_set_running(fake_host* host, int app);
// Новий сертифікат, ніби Sunshine перевстановили.
void fake_host_replace_certificate(fake_host* host);
// Не відповідати на /pair, доки не скасують.
void fake_host_hold_pairing(fake_host* host, bool hold);
// Останній запит (шлях із параметрами) із заданим початком; звільнити free().
char* _Nullable fake_host_last_request(fake_host* host, const char* prefix);
#pragma clang assume_nonnull end
