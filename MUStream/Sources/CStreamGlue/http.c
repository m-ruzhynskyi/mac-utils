// Мінімальний клієнт HTTP/1.1 для Sunshine. Власний, бо Sunshine вимагає клієнтський сертифікат, а URLSession узяв би
// ключ лише з Keychain. Сертифікат ПК самопідписаний: довіра — тільки точний збіг із закріпленим під час зв'язування.
#include "CStreamGlue.h"

#include <errno.h>
#include <fcntl.h>
#include <netdb.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

#include <openssl/err.h>
#include <openssl/pem.h>
#include <openssl/ssl.h>
#include <openssl/x509.h>

#define MAX_RESPONSE (16u * 1024 * 1024)
#define MAX_HEADERS (64u * 1024)
#define SLICE_MS 100

struct mus_cancel { atomic_bool fired; };

mus_cancel* mus_cancel_create(void) {
    mus_cancel* token = malloc(sizeof(*token));
    if (token) atomic_init(&token->fired, false);
    return token;
}
void mus_cancel_fire(mus_cancel* token) { atomic_store(&token->fired, true); }
void mus_cancel_free(mus_cancel* token) { free(token); }
void mus_free(void* pointer) { free(pointer); }

typedef struct { mus_cancel* cancel; uint64_t deadline; } waiter;  // deadline 0 — без межі

static uint64_t now_ms(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000000; }

// Чекає готовності сокета, раз на SLICE_MS перевіряючи скасування. 0 — готово.
static int wait_fd(int fd, short events, const waiter* w) {
    for (;;) {
        if (atomic_load(&w->cancel->fired)) return MUS_HTTP_CANCELLED;
        int slice = SLICE_MS;
        if (w->deadline) {
            uint64_t now = now_ms();
            if (now >= w->deadline) return MUS_HTTP_TIMEOUT;
            if (w->deadline - now < (uint64_t)slice) slice = (int)(w->deadline - now);
        }
        struct pollfd p = { .fd = fd, .events = events };
        int n = poll(&p, 1, slice);
        if (n > 0) return 0;
        if (n < 0 && errno != EINTR) return MUS_HTTP_IO;
    }
}

static int open_socket(const mus_http_request* r, const waiter* w, int* out) {
    char port[8];
    snprintf(port, sizeof(port), "%u", r->port);
    struct addrinfo hints = { .ai_family = AF_UNSPEC, .ai_socktype = SOCK_STREAM }, *list = NULL;
    if (getaddrinfo(r->host, port, &hints, &list) != 0) return MUS_HTTP_RESOLVE;
    int result = MUS_HTTP_CONNECT;
    for (struct addrinfo* a = list; a; a = a->ai_next) {
        int fd = socket(a->ai_family, a->ai_socktype, a->ai_protocol);
        if (fd < 0) continue;
        int on = 1;
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof(on));
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &on, sizeof(on));
        fcntl(fd, F_SETFD, FD_CLOEXEC);
        fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK);
        // З'єднання, на відміну від відповіді, завжди має межу: 5 с на адресу.
        waiter c = *w;
        uint64_t limit = now_ms() + 5000;
        if (!c.deadline || c.deadline > limit) c.deadline = limit;
        int status = connect(fd, a->ai_addr, a->ai_addrlen) == 0 ? 0 : (errno == EINPROGRESS ? wait_fd(fd, POLLOUT, &c) : MUS_HTTP_CONNECT);
        if (status == 0) {
            int error = 0;
            socklen_t size = sizeof(error);
            getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &size);
            if (error == 0) { *out = fd; freeaddrinfo(list); return 0; }
            status = MUS_HTTP_CONNECT;
        }
        close(fd);
        result = status;
        if (status == MUS_HTTP_CANCELLED) break;
    }
    freeaddrinfo(list);
    return result;
}

static X509* read_cert(const char* pem) {
    BIO* bio = BIO_new_mem_buf(pem, -1);
    X509* cert = bio ? PEM_read_bio_X509(bio, NULL, NULL, NULL) : NULL;
    BIO_free(bio);
    return cert;
}

static EVP_PKEY* read_key(const char* pem) {
    BIO* bio = BIO_new_mem_buf(pem, -1);
    EVP_PKEY* key = bio ? PEM_read_bio_PrivateKey(bio, NULL, NULL, NULL) : NULL;
    BIO_free(bio);
    return key;
}

// Повтор операції TLS на неблокувальному сокеті. >0 — байти, 0 — кінець, <0 — код MUS_HTTP_*.
typedef enum { OP_CONNECT, OP_READ, OP_WRITE } tls_op;
static int tls_run(SSL* ssl, int fd, tls_op op, void* data, int length, const waiter* w) {
    for (;;) {
        ERR_clear_error();
        int n = op == OP_CONNECT ? SSL_connect(ssl) : op == OP_READ ? SSL_read(ssl, data, length) : SSL_write(ssl, data, length);
        if (n > 0) return n;
        int status;
        switch (SSL_get_error(ssl, n)) {
            case SSL_ERROR_WANT_READ: status = wait_fd(fd, POLLIN, w); break;
            case SSL_ERROR_WANT_WRITE: status = wait_fd(fd, POLLOUT, w); break;
            case SSL_ERROR_ZERO_RETURN: return 0;
            // Сервер закрив з'єднання без прощання TLS: повноту тіла перевіряє Content-Length.
            case SSL_ERROR_SYSCALL: return op == OP_READ ? 0 : MUS_HTTP_TLS;
            default:
                if (op == OP_READ && ERR_GET_REASON(ERR_peek_error()) == SSL_R_UNEXPECTED_EOF_WHILE_READING) return 0;
                return MUS_HTTP_TLS;
        }
        if (status != 0) return status;
    }
}

typedef struct { int fd; SSL* ssl; } channel;

static int channel_write(const channel* c, const void* data, size_t length, const waiter* w) {
    const uint8_t* p = data;
    while (length > 0) {
        int chunk = length > 16384 ? 16384 : (int)length, n;
        if (c->ssl) {
            n = tls_run(c->ssl, c->fd, OP_WRITE, (void*)p, chunk, w);
            if (n <= 0) return n == 0 ? MUS_HTTP_IO : n;
        } else {
            n = (int)send(c->fd, p, (size_t)chunk, 0);
            if (n < 0) {
                if (errno == EINTR) continue;
                if (errno != EAGAIN) return MUS_HTTP_IO;
                int status = wait_fd(c->fd, POLLOUT, w);
                if (status != 0) return status;
                continue;
            }
        }
        p += n;
        length -= (size_t)n;
    }
    return 0;
}

static int channel_read(const channel* c, void* data, int length, const waiter* w) {
    if (c->ssl) return tls_run(c->ssl, c->fd, OP_READ, data, length, w);
    for (;;) {
        int n = (int)recv(c->fd, data, (size_t)length, 0);
        if (n >= 0) return n;
        if (errno == EINTR) continue;
        if (errno != EAGAIN) return MUS_HTTP_IO;
        int status = wait_fd(c->fd, POLLIN, w);
        if (status != 0) return status;
    }
}

// Відома довжина відповіді (заголовки + Content-Length) або 0. end — початок порожнього рядка; буфер завершено нулем.
static size_t expected_length(const char* buffer, const char* end) {
    for (const char* line = strstr(buffer, "\r\n"); line && line < end; line = strstr(line + 2, "\r\n")) {
        if (strncasecmp(line + 2, "content-length:", 15) == 0) {
            unsigned long long n = strtoull(line + 17, NULL, 10);
            return n > MAX_RESPONSE ? 0 : (size_t)(end - buffer) + 4 + (size_t)n;
        }
    }
    return 0;
}

static int exchange(const channel* c, const mus_http_request* r, const waiter* w, uint8_t** out, size_t* out_length) {
    bool v6 = strchr(r->host, ':') != NULL;
    char* head = NULL;
    int head_length = asprintf(&head, "%s %s HTTP/1.1\r\nHost: %s%s%s:%u\r\nConnection: close\r\nAccept: */*\r\n",
                               r->body ? "POST" : "GET", r->target, v6 ? "[" : "", r->host, v6 ? "]" : "", r->port);
    if (head_length < 0) return MUS_HTTP_IO;
    int status = channel_write(c, head, (size_t)head_length, w);
    free(head);
    if (status != 0) return status;
    if (r->body) {
        head_length = asprintf(&head, "Content-Type: %s\r\nContent-Length: %zu\r\n\r\n",
                               r->content_type ? r->content_type : "application/octet-stream", r->body_length);
        if (head_length < 0) return MUS_HTTP_IO;
        status = channel_write(c, head, (size_t)head_length, w);
        free(head);
        if (status == 0) status = channel_write(c, r->body, r->body_length, w);
    } else {
        status = channel_write(c, "\r\n", 2, w);
    }
    if (status != 0) return status;

    size_t capacity = 16384, length = 0, expected = 0, scanned = 0;
    bool headers_done = false;
    uint8_t* buffer = malloc(capacity + 1);
    if (!buffer) return MUS_HTTP_IO;
    for (;;) {
        if (length == capacity) {
            if (capacity >= MAX_RESPONSE) { free(buffer); return MUS_HTTP_TOO_LARGE; }
            uint8_t* bigger = realloc(buffer, capacity * 2 + 1);
            if (!bigger) { free(buffer); return MUS_HTTP_IO; }
            buffer = bigger;
            capacity *= 2;
        }
        int n = channel_read(c, buffer + length, (int)(capacity - length), w);
        if (n < 0) { free(buffer); return n; }
        if (n == 0) break;
        length += (size_t)n;
        buffer[length] = 0;
        if (!headers_done) {
            // Лише нові байти: інакше потік без кінця заголовків змушував би щоразу перечитувати весь буфер.
            size_t from = scanned > 3 ? scanned - 3 : 0;
            const uint8_t* end = memmem(buffer + from, length - from, "\r\n\r\n", 4);
            if ((end ? (size_t)(end - buffer) : length) > MAX_HEADERS) { free(buffer); return MUS_HTTP_TOO_LARGE; }
            if (end) {
                headers_done = true;
                expected = expected_length((const char*)buffer, (const char*)end);
            }
            scanned = length;
        }
        if (expected && length >= expected) break;
    }
    if (length == 0) { free(buffer); return MUS_HTTP_IO; }
    *out = buffer;
    *out_length = length;
    return MUS_HTTP_OK;
}

static int tls_open(const mus_http_request* r, int fd, const waiter* w, SSL_CTX** out_context, SSL** out_ssl) {
    X509 *pinned = read_cert(r->pinned_cert_pem), *own = r->client_cert_pem ? read_cert(r->client_cert_pem) : NULL;
    EVP_PKEY* key = r->client_key_pem ? read_key(r->client_key_pem) : NULL;
    SSL_CTX* context = SSL_CTX_new(TLS_client_method());
    SSL* ssl = NULL;
    X509* peer = NULL;
    int status = MUS_HTTP_TLS;
    if (!pinned || !context) goto done;
    SSL_CTX_set_min_proto_version(context, TLS1_2_VERSION);
    // Ланцюжка немає: сертифікат звіряється нижче, до надсилання запиту.
    SSL_CTX_set_verify(context, SSL_VERIFY_NONE, NULL);
    if (own && key && (SSL_CTX_use_certificate(context, own) != 1 || SSL_CTX_use_PrivateKey(context, key) != 1)) goto done;
    ssl = SSL_new(context);
    if (!ssl || SSL_set_fd(ssl, fd) != 1) goto done;
    status = tls_run(ssl, fd, OP_CONNECT, NULL, 0, w);
    if (status <= 0) { if (status == 0) status = MUS_HTTP_TLS; goto done; }
    peer = SSL_get1_peer_certificate(ssl);
    status = peer && X509_cmp(peer, pinned) == 0 ? 0 : MUS_HTTP_WRONG_CERT;
done:
    X509_free(peer);
    X509_free(pinned);
    X509_free(own);
    EVP_PKEY_free(key);
    if (status != 0) { SSL_free(ssl); SSL_CTX_free(context); return status; }
    *out_context = context;
    *out_ssl = ssl;
    return 0;
}

int mus_http_send(const mus_http_request* r, mus_cancel* cancel, uint8_t** response, size_t* response_length) {
    *response = NULL;
    *response_length = 0;
    waiter w = { cancel, r->timeout_ms ? now_ms() + r->timeout_ms : 0 };
    int fd = -1;
    int status = open_socket(r, &w, &fd);
    if (status != 0) return status;
    SSL_CTX* context = NULL;
    channel c = { fd, NULL };
    if (r->pinned_cert_pem) status = tls_open(r, fd, &w, &context, &c.ssl);
    if (status == 0) status = exchange(&c, r, &w, response, response_length);
    SSL_free(c.ssl);
    SSL_CTX_free(context);
    close(fd);
    return status;
}
