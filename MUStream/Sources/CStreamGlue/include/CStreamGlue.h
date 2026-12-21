// Тонкий шар C між Swift і OpenSSL/Opus/moonlight-common-c. GPL-3.0, див. LICENSE.
#pragma once
#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#pragma clang assume_nonnull begin

// --- HTTP(S) -----------------------------------------------------------------

enum {
    MUS_HTTP_OK = 0,
    MUS_HTTP_RESOLVE = -1,      // ім'я не знайдено
    MUS_HTTP_CONNECT = -2,      // порт не відповідає
    MUS_HTTP_TIMEOUT = -3,
    MUS_HTTP_CANCELLED = -4,
    MUS_HTTP_TLS = -5,
    MUS_HTTP_WRONG_CERT = -6,   // сертифікат ПК не той, що закріплено
    MUS_HTTP_IO = -7,
    MUS_HTTP_TOO_LARGE = -8,
};

typedef struct mus_cancel mus_cancel;
mus_cancel* _Nullable mus_cancel_create(void);
void mus_cancel_fire(mus_cancel* token);
void mus_cancel_free(mus_cancel* token);

typedef struct {
    const char* host;
    uint16_t port;
    const char* target;                         // шлях із запитом, починається з '/'
    const char* _Nullable pinned_cert_pem;      // не NULL — HTTPS, приймається лише цей сертифікат
    const char* _Nullable client_cert_pem;
    const char* _Nullable client_key_pem;
    const char* _Nullable content_type;
    const uint8_t* _Nullable body;              // не NULL — POST
    size_t body_length;
    uint32_t timeout_ms;                        // 0 — без межі (чекаємо, поки людина введе код)
} mus_http_request;

// Один запит, одне з'єднання. Відповідь — сирі байти HTTP, звільнити mus_free(). Блокує потік.
int mus_http_send(const mus_http_request* request, mus_cancel* cancel,
                  uint8_t* _Nullable * _Nonnull response, size_t* response_length);
void mus_free(void* _Nullable pointer);

// --- Журнал moonlight-common-c -----------------------------------------------

typedef void (*mus_log_sink)(const char* line);
// Ставити до першого з'єднання. Може викликатися з кількох потоків.
void mus_install_logger(mus_log_sink _Nullable sink);

// --- Opus ---------------------------------------------------------------------

typedef struct mus_opus mus_opus;
mus_opus* _Nullable mus_opus_create(int sample_rate, int channels, int streams, int coupled, const unsigned char* mapping);
// Повертає кількість кадрів або від'ємний код Opus. data == NULL — пакет загубився.
int mus_opus_decode(mus_opus* decoder, const unsigned char* _Nullable data, int length, float* pcm, int max_frames);
void mus_opus_destroy(mus_opus* decoder);

#pragma clang assume_nonnull end
