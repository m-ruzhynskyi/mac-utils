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
// /cancel: 0 — закрити, 1 — відповісти <cancel>0</cancel>, 2 — відповісти 1, але лишити відкритим.
void fake_host_set_cancel(fake_host* host, int mode);
// Новий сертифікат, ніби Sunshine перевстановили.
void fake_host_replace_certificate(fake_host* host);
// Не відповідати на /pair, доки не скасують.
void fake_host_hold_pairing(fake_host* host, bool hold);
// На кожен запит HTTP відповідати цими байтами (NULL — як звичайно).
void fake_host_set_raw_reply(fake_host* host, const char* _Nullable bytes);
// На кожен запит HTTP слати заголовки без кінця, доки клієнт не піде. Скільки надіслано — fake_host_flooded.
void fake_host_start_flood(fake_host* host);
uint64_t fake_host_flooded(const fake_host* host);
// Останній запит (шлях із параметрами) із заданим початком; звільнити free().
// Забути записані запити (щоб перевіряти лише наступні).
void fake_host_clear_log(fake_host* host);
char* _Nullable fake_host_last_request(fake_host* host, const char* prefix);
#pragma clang assume_nonnull end
