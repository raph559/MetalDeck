// ISteamRemoteStorage: a game's Steam Cloud files, kept where Steam's own client keeps them,
// ~/.local/share/Steam/userdata/<account>/<app>/remote. Nothing is sent to or fetched from Steam's servers, so the
// cloud answers as off for the account and the app, as when a player turns Steam Cloud off.

#include <fcntl.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <time.h>
#include <unistd.h>

#include "account.h"
#include "callbacks.h"
#include "generated.h"

#define CALLBACK_FILE_WRITE_ASYNC_COMPLETE 1331
#define CALLBACK_FILE_READ_ASYNC_COMPLETE 1332
#define ERESULT_OK 1
#define ERESULT_FAIL 2
#define ERESULT_FILE_NOT_FOUND 9
#define NAME_MAX_BYTES 260
#define QUOTA_BYTES (1024ull << 20)
#define MAX_FILES 4096
#define MAX_STREAMS 16
#define MAX_READS 16
#define STATX_BASIC_STATS 0x7ffu

#pragma pack(push, 4)
struct md_file_write_async_complete {
    int32_t result;
};
struct md_file_read_async_complete {
    uint64_t call;
    int32_t result;
    uint32_t offset;
    uint32_t read;
};
#pragma pack(pop)
_Static_assert(sizeof(struct md_file_read_async_complete) == 20, "RemoteStorageFileReadAsyncComplete_t is 20 bytes");

struct listed {
    char *name;
    int32_t size;
};

struct stream {
    uint64_t handle;
    int fd;
    char path[1024], temporary[1100];
};

struct pending_read {
    uint64_t call;
    uint8_t *data;
    uint32_t size;
};

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static struct listed *listing;
static int32_t listing_count;
static struct stream streams[MAX_STREAMS];
static uint64_t next_stream = 1;
static struct pending_read reads[MAX_READS];
static int noted_listing, noted_write;

static int root(char *path, size_t size) {
    uint32_t account = (uint32_t)md_account.steam_id, app = md_account.app_id;
    if (!account || !app) return 0;
    const char *home = getenv("HOME");
    int n = snprintf(path, size, "%s/.local/share/Steam/userdata/%u/%u/remote", home ? home : "/home/deck", account,
                     app);
    return n > 0 && (size_t)n < size;
}

static void make_parents(char *path) {
    for (char *p = path + 1; *p; p++) {
        if (*p != '/') continue;
        *p = 0;
        mkdir(path, 0755);
        *p = '/';
    }
}

// The file a game names, under the remote folder; refuses names that leave it.
static int resolve(const char *name, char *path, size_t size) {
    if (!name || !*name || name[0] == '/' || name[0] == '\\' || strlen(name) >= NAME_MAX_BYTES) return 0;
    char base[1024];
    if (!root(base, sizeof(base))) return 0;
    int n = snprintf(path, size, "%s/%s", base, name);
    if (n <= 0 || (size_t)n >= size) return 0;
    char *relative = path + strlen(base) + 1;
    for (char *p = relative; *p; p++)
        if (*p == '\\') *p = '/';
    for (const char *part = relative; *part;) {
        const char *end = strchr(part, '/');
        size_t length = end ? (size_t)(end - part) : strlen(part);
        if ((length == 1 && part[0] == '.') || (length == 2 && part[0] == '.' && part[1] == '.') || !length) return 0;
        part = end ? end + 1 : part + length;
    }
    return 1;
}

// Size and modification time, by statx: stat's glibc symbols are newer than the glibc games may bring.
static int file_info(const char *path, int64_t *size, int64_t *mtime) {
    uint64_t buffer[32] = {0};
    if (syscall(SYS_statx, AT_FDCWD, path, 0, STATX_BASIC_STATS, buffer) == 0) {
        uint32_t mode;
        memcpy(&mode, (uint8_t *)buffer + 28, sizeof(mode));
        if (((mode & 0xffff) & S_IFMT) != S_IFREG) return 0;
        if (size) memcpy(size, (uint8_t *)buffer + 40, sizeof(*size));
        if (mtime) memcpy(mtime, (uint8_t *)buffer + 112, sizeof(*mtime));
        return 1;
    }
    int fd = open(path, O_RDONLY);
    if (fd < 0) return 0;
    off_t end = lseek(fd, 0, SEEK_END);
    close(fd);
    if (end < 0) return 0;
    if (size) *size = end;
    if (mtime) *mtime = 0;
    return 1;
}

static int write_all(int fd, const void *data, size_t size) {
    const uint8_t *at = data;
    while (size) {
        ssize_t n = write(fd, at, size);
        if (n <= 0) return 0;
        at += n, size -= (size_t)n;
    }
    return 1;
}

// A file is replaced whole: the new bytes go to a temporary file renamed over it, so a session killed mid-write
// keeps the old save.
static int open_temporary(const char *path, char *temporary, size_t size) {
    char parents[1024];
    snprintf(parents, sizeof(parents), "%s", path);
    make_parents(parents);
    if (snprintf(temporary, size, "%s.metaldeck-%d", path, (int)getpid()) >= (int)size) return -1;
    return open(temporary, O_WRONLY | O_CREAT | O_TRUNC, 0644);
}

static int finish_temporary(int fd, const char *temporary, const char *path, int ok) {
    ok = ok && fsync(fd) == 0;
    ok = close(fd) == 0 && ok;
    ok = ok && rename(temporary, path) == 0;
    if (!ok) unlink(temporary);
    return ok;
}

static int write_file(const char *name, const void *data, int64_t size) {
    char path[1024], temporary[1100];
    if (size < 0 || (size && !data) || !resolve(name, path, sizeof(path))) return 0;
    int fd = open_temporary(path, temporary, sizeof(temporary));
    if (fd < 0) return 0;
    int ok = finish_temporary(fd, temporary, path, write_all(fd, data, (size_t)size));
    if (ok && !noted_write) {
        noted_write = 1;
        char note[400];
        snprintf(note, sizeof(note), "remote storage: kept %s (%lld bytes) on this device", name, (long long)size);
        md_note(note);
    }
    return ok;
}

static int64_t read_file(const char *name, void *data, int64_t size, int64_t offset) {
    char path[1024];
    if (size < 0 || offset < 0 || (size && !data) || !resolve(name, path, sizeof(path))) return -1;
    int fd = open(path, O_RDONLY);
    if (fd < 0) return -1;
    if (offset && lseek(fd, (off_t)offset, SEEK_SET) < 0) {
        close(fd);
        return -1;
    }
    int64_t done = 0;
    while (done < size) {
        ssize_t n = read(fd, (uint8_t *)data + done, (size_t)(size - done));
        if (n < 0) {
            close(fd);
            return -1;
        }
        if (!n) break;
        done += n;
    }
    close(fd);
    return done;
}

// Linux dirent64 as getdents64 gives it, the same on i386 and x86-64.
struct dirent64_raw {
    uint64_t inode;
    int64_t offset;
    uint16_t length;
    uint8_t type;
    char name[];
};

static void list_folder(const char *folder, const char *prefix) {
    int fd = open(folder, O_RDONLY | O_DIRECTORY);
    if (fd < 0) return;
    char buffer[8192];
    for (;;) {
        long got = syscall(SYS_getdents64, fd, buffer, sizeof(buffer));
        if (got <= 0) break;
        for (long at = 0; at < got;) {
            struct dirent64_raw *entry = (struct dirent64_raw *)(buffer + at);
            at += entry->length;
            const char *name = entry->name;
            if (!strcmp(name, ".") || !strcmp(name, "..") || strstr(name, ".metaldeck-")) continue;
            char path[1024], relative[1024];
            if (snprintf(path, sizeof(path), "%s/%s", folder, name) >= (int)sizeof(path)) continue;
            if (snprintf(relative, sizeof(relative), "%s%s", prefix, name) >= (int)sizeof(relative)) continue;
            int64_t size;
            if (file_info(path, &size, NULL)) {
                if (listing_count >= MAX_FILES) continue;
                struct listed *grown = realloc(listing, (size_t)(listing_count + 1) * sizeof(*listing));
                if (!grown) continue;
                listing = grown;
                listing[listing_count].name = strdup(relative);
                listing[listing_count].size = size > INT32_MAX ? INT32_MAX : (int32_t)size;
                if (listing[listing_count].name) listing_count++;
            } else if (strlen(relative) + 2 < sizeof(relative)) {
                strcat(relative, "/");
                list_folder(path, relative);
            }
        }
    }
    close(fd);
}

// The listing a game walks with GetFileCount and GetFileNameAndSize; names stay valid until the next count.
static void refresh_listing(void) {
    for (int32_t i = 0; i < listing_count; i++) free(listing[i].name);
    free(listing);
    listing = NULL, listing_count = 0;
    char base[1024];
    if (root(base, sizeof(base))) list_folder(base, "");
    if (!noted_listing) {
        noted_listing = 1;
        char note[256];
        snprintf(note, sizeof(note), "remote storage: %d file(s) kept on this device for app %u", (int)listing_count,
                 md_account.app_id);
        md_note(note);
    }
}

static uint64_t used_bytes(void) {
    uint64_t used = 0;
    for (int32_t i = 0; i < listing_count; i++) used += (uint64_t)listing[i].size;
    return used;
}

int8_t storage_FileWrite(void *self, const char *name, const void *data, int32_t size) {
    (void)self;
    pthread_mutex_lock(&lock);
    int ok = write_file(name, data, size);
    pthread_mutex_unlock(&lock);
    return ok;
}

int32_t storage_FileRead(void *self, const char *name, void *data, int32_t size) {
    (void)self;
    pthread_mutex_lock(&lock);
    int64_t got = read_file(name, data, size, 0);
    pthread_mutex_unlock(&lock);
    return got < 0 ? 0 : (int32_t)got;
}

uint64_t storage_FileWriteAsync(void *self, const char *name, const void *data, uint32_t size) {
    (void)self;
    pthread_mutex_lock(&lock);
    int ok = size <= INT32_MAX && write_file(name, data, size);
    pthread_mutex_unlock(&lock);
    struct md_file_write_async_complete complete = {ok ? ERESULT_OK : ERESULT_FAIL};
    return md_complete_call(CALLBACK_FILE_WRITE_ASYNC_COMPLETE, &complete, sizeof(complete));
}

uint64_t storage_FileReadAsync(void *self, const char *name, uint32_t offset, uint32_t size) {
    (void)self;
    struct md_file_read_async_complete complete = {0, ERESULT_FILE_NOT_FOUND, offset, 0};
    uint8_t *data = malloc(size ? size : 1);
    pthread_mutex_lock(&lock);
    int64_t got = data ? read_file(name, data, size, offset) : -1;
    struct pending_read *slot = NULL;
    for (int i = 0; i < MAX_READS && !slot; i++)
        if (!reads[i].data) slot = &reads[i];
    if (got >= 0 && slot) {
        complete.result = ERESULT_OK;
        complete.read = (uint32_t)got;
    }
    uint64_t call = md_complete_call_naming(CALLBACK_FILE_READ_ASYNC_COMPLETE, &complete, sizeof(complete), 0);
    if (got >= 0 && slot && call) {
        *slot = (struct pending_read){call, data, (uint32_t)got};
        data = NULL;
    }
    pthread_mutex_unlock(&lock);
    free(data);
    return call;
}

int8_t storage_FileReadAsyncComplete(void *self, uint64_t call, void *buffer, uint32_t size) {
    (void)self;
    pthread_mutex_lock(&lock);
    struct pending_read *slot = NULL;
    for (int i = 0; i < MAX_READS && !slot; i++)
        if (reads[i].data && reads[i].call == call) slot = &reads[i];
    int ok = slot && buffer && size >= slot->size;
    if (ok) memcpy(buffer, slot->data, slot->size);
    if (slot) {
        free(slot->data);
        *slot = (struct pending_read){0};
    }
    pthread_mutex_unlock(&lock);
    return ok;
}

int8_t storage_FileForget(void *self, const char *name) {
    (void)self, (void)name;
    return 1;
}

int8_t storage_FileDelete(void *self, const char *name) {
    (void)self;
    char path[1024];
    pthread_mutex_lock(&lock);
    int ok = resolve(name, path, sizeof(path)) && unlink(path) == 0;
    pthread_mutex_unlock(&lock);
    return ok;
}

int8_t storage_SetSyncPlatforms(void *self, const char *name, uint32_t platforms) {
    (void)self, (void)platforms;
    char path[1024];
    return resolve(name, path, sizeof(path));
}

uint64_t storage_FileWriteStreamOpen(void *self, const char *name) {
    (void)self;
    uint64_t handle = 0;
    pthread_mutex_lock(&lock);
    for (int i = 0; i < MAX_STREAMS && !handle; i++) {
        struct stream *s = &streams[i];
        if (s->handle) continue;
        if (!resolve(name, s->path, sizeof(s->path))) break;
        s->fd = open_temporary(s->path, s->temporary, sizeof(s->temporary));
        if (s->fd < 0) break;
        s->handle = handle = next_stream++;
    }
    pthread_mutex_unlock(&lock);
    return handle;
}

static struct stream *find_stream(uint64_t handle) {
    for (int i = 0; i < MAX_STREAMS; i++)
        if (handle && streams[i].handle == handle) return &streams[i];
    return NULL;
}

int8_t storage_FileWriteStreamWriteChunk(void *self, uint64_t handle, const void *data, int32_t size) {
    (void)self;
    pthread_mutex_lock(&lock);
    struct stream *s = find_stream(handle);
    int ok = s && size >= 0 && (data || !size) && write_all(s->fd, data, (size_t)size);
    pthread_mutex_unlock(&lock);
    return ok;
}

int8_t storage_FileWriteStreamClose(void *self, uint64_t handle) {
    (void)self;
    pthread_mutex_lock(&lock);
    struct stream *s = find_stream(handle);
    int ok = s && finish_temporary(s->fd, s->temporary, s->path, 1);
    if (s) *s = (struct stream){0};
    pthread_mutex_unlock(&lock);
    return ok;
}

int8_t storage_FileWriteStreamCancel(void *self, uint64_t handle) {
    (void)self;
    pthread_mutex_lock(&lock);
    struct stream *s = find_stream(handle);
    if (s) {
        close(s->fd);
        unlink(s->temporary);
        *s = (struct stream){0};
    }
    pthread_mutex_unlock(&lock);
    return s != NULL;
}

int8_t storage_FileExists(void *self, const char *name) {
    (void)self;
    char path[1024];
    return resolve(name, path, sizeof(path)) && file_info(path, NULL, NULL);
}

int8_t storage_FilePersisted(void *self, const char *name) {
    return storage_FileExists(self, name);
}

int32_t storage_GetFileSize(void *self, const char *name) {
    (void)self;
    char path[1024];
    int64_t size = 0;
    if (!resolve(name, path, sizeof(path)) || !file_info(path, &size, NULL)) return 0;
    return size > INT32_MAX ? INT32_MAX : (int32_t)size;
}

int64_t storage_GetFileTimestamp(void *self, const char *name) {
    (void)self;
    char path[1024];
    int64_t mtime = 0;
    if (!resolve(name, path, sizeof(path)) || !file_info(path, NULL, &mtime)) return 0;
    return mtime;
}

uint32_t storage_GetSyncPlatforms(void *self, const char *name) {
    (void)self;
    return storage_FileExists(NULL, name) ? 0xffffffffu : 0;
}

int32_t storage_GetFileCount(void *self) {
    (void)self;
    pthread_mutex_lock(&lock);
    refresh_listing();
    int32_t count = listing_count;
    pthread_mutex_unlock(&lock);
    return count;
}

const char *storage_GetFileNameAndSize(void *self, int32_t index, int32_t *size) {
    (void)self;
    pthread_mutex_lock(&lock);
    if (!listing) refresh_listing();
    const char *name = index >= 0 && index < listing_count ? listing[index].name : "";
    if (size) *size = index >= 0 && index < listing_count ? listing[index].size : 0;
    pthread_mutex_unlock(&lock);
    return name;
}

int8_t storage_GetQuota(void *self, uint64_t *total, uint64_t *available) {
    (void)self;
    pthread_mutex_lock(&lock);
    if (!listing) refresh_listing();
    uint64_t used = used_bytes();
    pthread_mutex_unlock(&lock);
    if (total) *total = QUOTA_BYTES;
    if (available) *available = used < QUOTA_BYTES ? QUOTA_BYTES - used : 0;
    return 1;
}

int8_t storage_GetQuota32(void *self, int32_t *total, int32_t *available) {
    uint64_t big_total, big_available;
    storage_GetQuota(self, &big_total, &big_available);
    if (total) *total = (int32_t)big_total;
    if (available) *available = (int32_t)big_available;
    return 1;
}

int8_t storage_IsCloudEnabledForAccount(void *self) {
    (void)self;
    return 0;
}

int8_t storage_IsCloudEnabledForApp(void *self) {
    (void)self;
    return 0;
}

void storage_SetCloudEnabledForApp(void *self, int8_t enabled) {
    (void)self, (void)enabled;
}
