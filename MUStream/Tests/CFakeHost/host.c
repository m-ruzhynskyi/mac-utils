#include "CFakeHost.h"

#include <arpa/inet.h>
#include <poll.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

#include <openssl/evp.h>
#include <openssl/pem.h>
#include <openssl/rand.h>
#include <openssl/rsa.h>
#include <openssl/sha.h>
#include <openssl/ssl.h>
#include <openssl/x509.h>

#define MAX_LOG 64

struct fake_host {
    char pin[16];
    int fd[2];              // 0 — HTTP, 1 — HTTPS
    uint16_t port[2];
    pthread_t thread;
    atomic_bool stop, hold;
    atomic_int running;
    atomic_int cancel_mode;
    char* raw;
    atomic_bool flood;
    atomic_ullong flooded;
    pthread_mutex_t lock;
    EVP_PKEY* key;
    X509* cert;
    X509* client;           // кандидат на зв'язування
    X509* trusted;          // зв'язаний клієнт
    uint8_t aes[16], secret[16], challenge[16], client_hash[32];
    char* log[MAX_LOG];
    int log_count;
};

// --- Допоміжне -----------------------------------------------------------------

static char* to_hex(const uint8_t* data, size_t n) {
    char* out = malloc(n * 2 + 1);
    for (size_t i = 0; i < n; i++) snprintf(out + i * 2, 3, "%02x", data[i]);
    out[n * 2] = 0;
    return out;
}

static uint8_t* from_hex(const char* hex, size_t* n) {
    *n = strlen(hex) / 2;
    uint8_t* out = malloc(*n + 1);
    for (size_t i = 0; i < *n; i++) {
        unsigned v = 0;
        sscanf(hex + i * 2, "%2x", &v);
        out[i] = (uint8_t)v;
    }
    out[*n] = 0;
    return out;
}

static char* argument(const char* query, const char* name) {
    size_t n = strlen(name);
    for (const char* p = query; p && *p; p = strchr(p, '&') ? strchr(p, '&') + 1 : NULL) {
        if (strncmp(p, name, n) == 0 && p[n] == '=') return strndup(p + n + 1, strcspn(p + n + 1, "&"));
    }
    return NULL;
}

static void ecb(const uint8_t* key, const uint8_t* in, int n, uint8_t* out, int encrypt) {
    EVP_CIPHER_CTX* c = EVP_CIPHER_CTX_new();
    int a = 0, b = 0;
    EVP_CipherInit_ex(c, EVP_aes_128_ecb(), NULL, key, NULL, encrypt);
    EVP_CIPHER_CTX_set_padding(c, 0);
    EVP_CipherUpdate(c, out, &a, in, n);
    EVP_CipherFinal_ex(c, out + a, &b);
    EVP_CIPHER_CTX_free(c);
}

static void make_identity(EVP_PKEY** key, X509** cert) {
    *key = EVP_RSA_gen(2048);
    *cert = X509_new();
    ASN1_INTEGER_set(X509_get_serialNumber(*cert), 1);
    X509_gmtime_adj(X509_getm_notBefore(*cert), -3600);
    X509_gmtime_adj(X509_getm_notAfter(*cert), 86400);
    X509_set_pubkey(*cert, *key);
    X509_NAME* name = X509_get_subject_name(*cert);
    X509_NAME_add_entry_by_txt(name, "CN", MBSTRING_ASC, (const unsigned char*)"Fake Sunshine", -1, -1, 0);
    X509_set_issuer_name(*cert, name);
    X509_sign(*cert, *key, EVP_sha256());
}

static void hash_parts(const uint8_t* a, size_t an, X509* cert, const uint8_t* b, size_t bn, uint8_t out[32]) {
    const ASN1_BIT_STRING* signature = NULL;
    X509_get0_signature(&signature, NULL, cert);
    EVP_MD_CTX* c = EVP_MD_CTX_new();
    EVP_DigestInit_ex(c, EVP_sha256(), NULL);
    EVP_DigestUpdate(c, a, an);
    EVP_DigestUpdate(c, ASN1_STRING_get0_data(signature), (size_t)ASN1_STRING_length(signature));
    EVP_DigestUpdate(c, b, bn);
    EVP_DigestFinal_ex(c, out, NULL);
    EVP_MD_CTX_free(c);
}

// --- Відповіді -----------------------------------------------------------------

#define ROOT "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<root status_code=\"200\">"

static char* pair_phase(fake_host* h, const char* q, bool https) {
    char* out = NULL;
    char *phrase = argument(q, "phrase"), *salt = argument(q, "salt"), *cert = argument(q, "clientcert");
    char *challenge = argument(q, "clientchallenge"), *response = argument(q, "serverchallengeresp"), *secret = argument(q, "clientpairingsecret");
    size_t n = 0;
    if (phrase && strcmp(phrase, "getservercert") == 0 && salt && cert) {
        uint8_t digest[32], *s = from_hex(salt, &n);
        EVP_MD_CTX* c = EVP_MD_CTX_new();
        EVP_DigestInit_ex(c, EVP_sha256(), NULL);
        EVP_DigestUpdate(c, s, 16);
        EVP_DigestUpdate(c, h->pin, strlen(h->pin));
        EVP_DigestFinal_ex(c, digest, NULL);
        EVP_MD_CTX_free(c);
        memcpy(h->aes, digest, 16);
        free(s);
        uint8_t* pem = from_hex(cert, &n);
        BIO* in = BIO_new_mem_buf(pem, (int)n);
        X509_free(h->client);
        h->client = PEM_read_bio_X509(in, NULL, NULL, NULL);
        BIO_free(in);
        free(pem);
        BIO* mem = BIO_new(BIO_s_mem());
        PEM_write_bio_X509(mem, h->cert);
        char* text = NULL;
        long length = BIO_get_mem_data(mem, &text);
        char* hex = to_hex((uint8_t*)text, (size_t)length);
        asprintf(&out, ROOT "<paired>1</paired><plaincert>%s</plaincert></root>", hex);
        free(hex);
        BIO_free(mem);
    } else if (challenge && h->client) {
        uint8_t *data = from_hex(challenge, &n), plain[16], reply[48], sealed[48];
        ecb(h->aes, data, 16, plain, 0);
        free(data);
        RAND_bytes(h->secret, 16);
        RAND_bytes(h->challenge, 16);
        hash_parts(plain, 16, h->cert, h->secret, 16, reply);
        memcpy(reply + 32, h->challenge, 16);
        ecb(h->aes, reply, 48, sealed, 1);
        char* hex = to_hex(sealed, 48);
        asprintf(&out, ROOT "<paired>1</paired><challengeresponse>%s</challengeresponse></root>", hex);
        free(hex);
    } else if (response && h->client) {
        uint8_t* data = from_hex(response, &n);
        ecb(h->aes, data, 32, h->client_hash, 0);
        free(data);
        uint8_t packet[16 + 512];
        size_t signed_length = 512;
        EVP_MD_CTX* c = EVP_MD_CTX_new();
        EVP_DigestSignInit(c, NULL, EVP_sha256(), NULL, h->key);
        EVP_DigestSign(c, packet + 16, &signed_length, h->secret, 16);
        EVP_MD_CTX_free(c);
        memcpy(packet, h->secret, 16);
        char* hex = to_hex(packet, 16 + signed_length);
        asprintf(&out, ROOT "<paired>1</paired><pairingsecret>%s</pairingsecret></root>", hex);
        free(hex);
    } else if (secret && h->client) {
        uint8_t *data = from_hex(secret, &n), expected[32];
        hash_parts(h->challenge, 16, h->client, data, 16, expected);
        EVP_MD_CTX* c = EVP_MD_CTX_new();
        EVP_DigestVerifyInit(c, NULL, EVP_sha256(), NULL, X509_get0_pubkey(h->client));
        bool ok = n > 16 && memcmp(expected, h->client_hash, 32) == 0 && EVP_DigestVerify(c, data + 16, n - 16, data, 16) == 1;
        EVP_MD_CTX_free(c);
        free(data);
        if (ok) { X509_free(h->trusted); h->trusted = X509_dup(h->client); }
        asprintf(&out, ROOT "<paired>%d</paired></root>", ok);
    } else if (phrase && strcmp(phrase, "pairchallenge") == 0 && https) {
        asprintf(&out, ROOT "<paired>1</paired></root>");
    }
    free(phrase); free(salt); free(cert); free(challenge); free(response); free(secret);
    return out;
}

static char* respond(fake_host* h, char* target, bool https, bool trusted) {
    char *query = strchr(target, '?'), *out = NULL;
    if (query) *query++ = 0; else query = "";
    int running = atomic_load(&h->running);
    if (strcmp(target, "/serverinfo") == 0) {
        asprintf(&out, ROOT "<hostname>Тестовий ПК</hostname><appversion>7.1.431.-1</appversion><GfeVersion>3.23.0.74</GfeVersion>"
                 "<HttpsPort>%u</HttpsPort><ServerCodecModeSupport>786689</ServerCodecModeSupport><PairStatus>%d</PairStatus>"
                 "<currentgame>%d</currentgame><state>%s</state></root>", h->port[1], https && trusted, running,
                 running ? "SUNSHINE_SERVER_BUSY" : "SUNSHINE_SERVER_FREE");
    } else if (strcmp(target, "/pair") == 0) {
        out = pair_phase(h, query, https);
    } else if (strcmp(target, "/unpair") == 0) {
        asprintf(&out, ROOT "</root>");
    } else if (https && trusted && strcmp(target, "/applist") == 0) {
        asprintf(&out, ROOT "<App><IsHdrSupported>0</IsHdrSupported><AppTitle>Гра &amp; Ко</AppTitle><ID>7</ID></App>"
                 "<App><AppTitle>Desktop</AppTitle><ID>881448767</ID></App></root>");
    } else if (https && trusted && strcmp(target, "/cancel") == 0) {
        // 1 — відмовити (`<cancel>0</cancel>`), 2 — погодитися, але не закрити (завислий ПК).
        int mode = atomic_load(&h->cancel_mode);
        if (mode == 0) atomic_store(&h->running, 0);
        asprintf(&out, ROOT "<cancel>%d</cancel></root>", mode == 1 ? 0 : 1);
    } else if (https && trusted && (strcmp(target, "/launch") == 0 || strcmp(target, "/resume") == 0)) {
        // Як Sunshine: після запуску програма значиться відкритою.
        char* id = strstr(query, "appid=");
        if (strcmp(target, "/launch") == 0 && id) atomic_store(&h->running, atoi(id + 6));
        asprintf(&out, ROOT "<sessionUrl0>rtspenc://127.0.0.1:48010</sessionUrl0><gamesession>1</gamesession></root>");
    }
    if (!out) asprintf(&out, "<?xml version=\"1.0\"?>\n<root status_code=\"%d\" status_message=\"not allowed\"/>", https && !trusted ? 401 : 404);
    return out;
}

// --- Сервер --------------------------------------------------------------------

static int accept_any(int ok, X509_STORE_CTX* context) { (void)ok; (void)context; return 1; }

static void serve(fake_host* h, int fd, bool https) {
    struct timeval limit = { .tv_sec = 5 };
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, sizeof(limit));
    int on = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof(on));
    SSL_CTX* context = NULL;
    SSL* ssl = NULL;
    X509* peer = NULL;
    bool trusted = false;
    if (https) {
        context = SSL_CTX_new(TLS_server_method());
        SSL_CTX_use_certificate(context, h->cert);
        SSL_CTX_use_PrivateKey(context, h->key);
        SSL_CTX_set_verify(context, SSL_VERIFY_PEER, accept_any);
        ssl = SSL_new(context);
        SSL_set_fd(ssl, fd);
        if (SSL_accept(ssl) != 1) goto done;
        peer = SSL_get1_peer_certificate(ssl);
        trusted = peer && h->trusted && X509_cmp(peer, h->trusted) == 0;
    }
    char request[32768];
    int length = 0;
    while (length < (int)sizeof(request) - 1) {
        int space = (int)sizeof(request) - 1 - length;
        int n = ssl ? SSL_read(ssl, request + length, space) : (int)recv(fd, request + length, (size_t)space, 0);
        if (n <= 0) goto done;
        length += n;
        request[length] = 0;
        if (strstr(request, "\r\n\r\n")) break;
    }
    char* start = strchr(request, ' ');
    if (!start) goto done;
    *strchr(++start, ' ') = 0;
    pthread_mutex_lock(&h->lock);
    if (h->log_count < MAX_LOG) h->log[h->log_count++] = strdup(start);
    pthread_mutex_unlock(&h->lock);
    if (strncmp(start, "/pair?", 6) == 0) {
        while (atomic_load(&h->hold) && !atomic_load(&h->stop)) {
            struct pollfd p = { .fd = fd, .events = POLLIN };
            if (poll(&p, 1, 20) > 0) goto done;  // клієнт пішов
        }
    }
    if (!ssl && atomic_load(&h->flood)) {
        static char junk[65536];
        memset(junk, 'a', sizeof(junk));
        ssize_t sent;
        while (!atomic_load(&h->stop) && (sent = send(fd, junk, sizeof(junk), 0)) > 0) atomic_fetch_add(&h->flooded, (unsigned long long)sent);
        goto done;
    }
    pthread_mutex_lock(&h->lock);
    char* raw = !ssl && h->raw ? strdup(h->raw) : NULL;
    pthread_mutex_unlock(&h->lock);
    if (raw) { send(fd, raw, strlen(raw), 0); free(raw); goto done; }
    char *body = respond(h, start, https, trusted), *reply = NULL;
    int total = asprintf(&reply, "HTTP/1.1 200 OK\r\nContent-Length: %zu\r\n\r\n%s", strlen(body), body);
    if (ssl) SSL_write(ssl, reply, total); else send(fd, reply, (size_t)total, 0);
    free(body);
    free(reply);
done:
    if (ssl) SSL_shutdown(ssl);
    X509_free(peer);
    SSL_free(ssl);
    SSL_CTX_free(context);
    close(fd);
}

static void* loop(void* context) {
    fake_host* h = context;
    while (!atomic_load(&h->stop)) {
        struct pollfd p[2] = { { .fd = h->fd[0], .events = POLLIN }, { .fd = h->fd[1], .events = POLLIN } };
        if (poll(p, 2, 50) <= 0) continue;
        for (int i = 0; i < 2; i++) {
            if (!(p[i].revents & POLLIN)) continue;
            int fd = accept(h->fd[i], NULL, NULL);
            if (fd >= 0) serve(h, fd, i == 1);
        }
    }
    return NULL;
}

fake_host* fake_host_start(const char* pin) {
    fake_host* h = calloc(1, sizeof(*h));
    snprintf(h->pin, sizeof(h->pin), "%s", pin);
    pthread_mutex_init(&h->lock, NULL);
    make_identity(&h->key, &h->cert);
    for (int i = 0; i < 2; i++) {
        struct sockaddr_in address = { .sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };
        socklen_t size = sizeof(address);
        h->fd[i] = socket(AF_INET, SOCK_STREAM, 0);
        if (bind(h->fd[i], (struct sockaddr*)&address, size) != 0 || listen(h->fd[i], 8) != 0) return NULL;
        getsockname(h->fd[i], (struct sockaddr*)&address, &size);
        h->port[i] = ntohs(address.sin_port);
    }
    pthread_create(&h->thread, NULL, loop, h);
    return h;
}

void fake_host_stop(fake_host* h) {
    atomic_store(&h->stop, true);
    pthread_join(h->thread, NULL);
    close(h->fd[0]);
    close(h->fd[1]);
    X509_free(h->cert);
    X509_free(h->client);
    X509_free(h->trusted);
    EVP_PKEY_free(h->key);
    for (int i = 0; i < h->log_count; i++) free(h->log[i]);
    free(h->raw);
    free(h);
}

void fake_host_set_raw_reply(fake_host* h, const char* bytes) {
    pthread_mutex_lock(&h->lock);
    free(h->raw);
    h->raw = bytes ? strdup(bytes) : NULL;
    pthread_mutex_unlock(&h->lock);
}
void fake_host_start_flood(fake_host* h) { atomic_store(&h->flood, true); }
uint64_t fake_host_flooded(const fake_host* h) { return atomic_load(&h->flooded); }

uint16_t fake_host_http_port(const fake_host* h) { return h->port[0]; }
uint16_t fake_host_https_port(const fake_host* h) { return h->port[1]; }
void fake_host_set_pin(fake_host* h, const char* pin) { snprintf(h->pin, sizeof(h->pin), "%s", pin); }
bool fake_host_paired(const fake_host* h) { return h->trusted != NULL; }
void fake_host_set_running(fake_host* h, int app) { atomic_store(&h->running, app); }
void fake_host_set_cancel(fake_host* h, int mode) { atomic_store(&h->cancel_mode, mode); }
void fake_host_hold_pairing(fake_host* h, bool hold) { atomic_store(&h->hold, hold); }

void fake_host_replace_certificate(fake_host* h) {
    X509_free(h->cert);
    EVP_PKEY_free(h->key);
    make_identity(&h->key, &h->cert);
}

void fake_host_clear_log(fake_host* h) {
    pthread_mutex_lock(&h->lock);
    for (int i = 0; i < h->log_count; i++) free(h->log[i]);
    h->log_count = 0;
    pthread_mutex_unlock(&h->lock);
}

char* fake_host_last_request(fake_host* h, const char* prefix) {
    char* out = NULL;
    pthread_mutex_lock(&h->lock);
    for (int i = h->log_count - 1; i >= 0 && !out; i--) {
        if (strncmp(h->log[i], prefix, strlen(prefix)) == 0) out = strdup(h->log[i]);
    }
    pthread_mutex_unlock(&h->lock);
    return out;
}
