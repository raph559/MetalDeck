#include "account.h"

#include <errno.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

#define DEFAULT_SOCKET "/tmp/metaldeck-steam.sock"
#define MAX_FRAME (1u << 20)

struct md_account md_account;

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static int host = -1;
static bool connected;

static bool write_all(int fd, const void *data, size_t size) {
    const char *p = data;
    while (size) {
        ssize_t n = send(fd, p, size, MSG_NOSIGNAL);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return false;
        p += n;
        size -= (size_t)n;
    }
    return true;
}

static bool read_all(int fd, void *data, size_t size) {
    char *p = data;
    while (size) {
        ssize_t n = recv(fd, p, size, 0);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return false;
        p += n;
        size -= (size_t)n;
    }
    return true;
}

static bool send_frame(int fd, const char *text) {
    size_t size = strlen(text);
    unsigned char length[4] = {size & 0xff, (size >> 8) & 0xff, (size >> 16) & 0xff, (size >> 24) & 0xff};
    return write_all(fd, length, 4) && write_all(fd, text, size);
}

static char *receive_frame(int fd) {
    unsigned char length[4];
    if (!read_all(fd, length, 4)) return NULL;
    uint32_t size = length[0] | (uint32_t)length[1] << 8 | (uint32_t)length[2] << 16 | (uint32_t)length[3] << 24;
    if (size > MAX_FRAME) return NULL;
    char *text = malloc(size + 1);
    if (!text) return NULL;
    if (!read_all(fd, text, size)) {
        free(text);
        return NULL;
    }
    text[size] = 0;
    return text;
}

static int open_host(void) {
    const char *path = getenv("METALDECK_STEAM_SOCKET");
    if (!path || !*path) path = DEFAULT_SOCKET;
    struct sockaddr_un address = {.sun_family = AF_UNIX};
    if (strlen(path) >= sizeof(address.sun_path)) return -1;
    strcpy(address.sun_path, path);
    for (int attempt = 0; attempt < 3; attempt++) {
        int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
        if (fd < 0) return -1;
        if (connect(fd, (struct sockaddr *)&address, sizeof(address)) == 0) {
            struct timeval wait = {.tv_sec = 10};
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, sizeof(wait));
            return fd;
        }
        close(fd);
        struct timespec pause = {.tv_nsec = 100 * 1000 * 1000};
        nanosleep(&pause, NULL);
    }
    return -1;
}

static int compare_ids(const void *a, const void *b) {
    uint32_t x = *(const uint32_t *)a, y = *(const uint32_t *)b;
    return x < y ? -1 : x > y;
}

static void parse_ids(const char *text, uint32_t **ids, size_t *count) {
    size_t capacity = 1;
    for (const char *p = text; *p; p++) capacity += *p == ',';
    *ids = calloc(capacity, sizeof(uint32_t));
    *count = 0;
    if (!*ids) return;
    const char *p = text;
    while (*p) {
        char *end;
        unsigned long id = strtoul(p, &end, 10);
        if (end == p) break;
        (*ids)[(*count)++] = (uint32_t)id;
        p = *end == ',' ? end + 1 : end;
    }
    qsort(*ids, *count, sizeof(uint32_t), compare_ids);
}

static void copy_text(char *to, size_t size, const char *from) {
    snprintf(to, size, "%s", from);
}

bool md_parse_account(char *text, struct md_account *account) {
    memset(account, 0, sizeof(*account));
    char *line = strtok(text, "\n");
    if (!line || strcmp(line, "account")) return false;
    size_t installed_capacity = 0, dlc_capacity = 0;
    while ((line = strtok(NULL, "\n"))) {
        char *value = strchr(line, '=');
        if (!value) continue;
        *value++ = 0;
        if (!strcmp(line, "owned")) account->owned = !strcmp(value, "1");
        else if (!strcmp(line, "online")) account->online = !strcmp(value, "1");
        else if (!strcmp(line, "steam_id")) account->steam_id = strtoull(value, NULL, 10);
        else if (!strcmp(line, "app")) account->app_id = (uint32_t)strtoul(value, NULL, 10);
        else if (!strcmp(line, "build")) account->build_id = (uint32_t)strtoul(value, NULL, 10);
        else if (!strcmp(line, "time")) account->time_offset = strtoll(value, NULL, 10) - (int64_t)time(NULL);
        else if (!strcmp(line, "name")) copy_text(account->name, sizeof(account->name), value);
        else if (!strcmp(line, "country")) copy_text(account->country, sizeof(account->country), value);
        else if (!strcmp(line, "language")) copy_text(account->language, sizeof(account->language), value);
        else if (!strcmp(line, "install_dir")) copy_text(account->install_dir, sizeof(account->install_dir), value);
        else if (!strcmp(line, "apps")) parse_ids(value, &account->apps, &account->app_count);
        else if (!strcmp(line, "depots")) parse_ids(value, &account->depots, &account->depot_count);
        else if (!strcmp(line, "installed")) {
            char *dir = strchr(value, ' ');
            if (!dir) continue;
            *dir++ = 0;
            if (account->installed_count == installed_capacity) {
                installed_capacity = installed_capacity ? installed_capacity * 2 : 16;
                void *grown = realloc(account->installed, installed_capacity * sizeof(*account->installed));
                if (!grown) continue;
                account->installed = grown;
            }
            account->installed[account->installed_count++] =
                (struct md_installed){(uint32_t)strtoul(value, NULL, 10), strdup(dir)};
        } else if (!strcmp(line, "dlc")) {
            char *owned = strchr(value, ' ');
            if (!owned) continue;
            *owned++ = 0;
            char *name = strchr(owned, ' ');
            name = name ? name + 1 : "";
            if (account->dlc_count == dlc_capacity) {
                dlc_capacity = dlc_capacity ? dlc_capacity * 2 : 16;
                void *grown = realloc(account->dlc, dlc_capacity * sizeof(*account->dlc));
                if (!grown) continue;
                account->dlc = grown;
            }
            account->dlc[account->dlc_count++] =
                (struct md_dlc){(uint32_t)strtoul(value, NULL, 10), owned[0] == '1', strdup(name)};
        }
    }
    if (!account->language[0]) copy_text(account->language, sizeof(account->language), "english");
    return true;
}

uint32_t md_app_id_from_environment(void) {
    const char *names[] = {"SteamAppId", "SteamGameId"};
    for (size_t i = 0; i < 2; i++) {
        const char *value = getenv(names[i]);
        if (value && *value) {
            // A Steam game id holds the app id in its low 24 bits.
            uint64_t id = strtoull(value, NULL, 10) & 0xffffff;
            if (id) return (uint32_t)id;
        }
    }
    FILE *file = fopen("steam_appid.txt", "r");
    if (!file) return 0;
    unsigned long id = 0;
    if (fscanf(file, "%lu", &id) != 1) id = 0;
    fclose(file);
    return (uint32_t)id;
}

bool md_connect(void) {
    pthread_mutex_lock(&lock);
    if (connected) {
        pthread_mutex_unlock(&lock);
        return true;
    }
    uint32_t app = md_app_id_from_environment();
    int fd = app ? open_host() : -1;
    bool ok = false;
    if (fd >= 0) {
        char request[96];
        snprintf(request, sizeof(request), "hello\napp=%u\npid=%d\n", app, (int)getpid());
        char *answer = send_frame(fd, request) ? receive_frame(fd) : NULL;
        struct md_account account;
        if (answer && md_parse_account(answer, &account)) {
            if (!account.app_id) account.app_id = app;
            md_account = account;
            ok = account.owned;
        }
        free(answer);
    }
    if (ok) {
        host = fd;
        connected = true;
    } else if (fd >= 0) {
        close(fd);
    }
    pthread_mutex_unlock(&lock);
    if (!ok)
        fprintf(stderr, "MetalDeck Steam: %s\n",
                !app ? "no app id" : fd < 0 ? "MetalDeck's Steam service is not reachable"
                                           : "the signed-in account does not own this app");
    return ok;
}

bool md_connected(void) {
    return connected;
}

bool md_owns(uint32_t app) {
    if (!connected) return false;
    return bsearch(&app, md_account.apps, md_account.app_count, sizeof(uint32_t), compare_ids) != NULL;
}

const struct md_installed *md_installed_app(uint32_t app) {
    if (!connected) return NULL;
    for (size_t i = 0; i < md_account.installed_count; i++)
        if (md_account.installed[i].app == app) return &md_account.installed[i];
    return NULL;
}

void md_note(const char *what) {
    fprintf(stderr, "MetalDeck Steam: %s\n", what);
    pthread_mutex_lock(&lock);
    if (host >= 0) {
        char frame[512];
        snprintf(frame, sizeof(frame), "note\nwhat=%s\n", what);
        if (!send_frame(host, frame)) {
            close(host);
            host = -1;
        }
    }
    pthread_mutex_unlock(&lock);
}
