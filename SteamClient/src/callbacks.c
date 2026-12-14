#include "callbacks.h"

#include <pthread.h>
#include <stdlib.h>
#include <string.h>

struct entry {
    uint64_t call;
    int32_t callback;
    uint32_t size;
    uint8_t *data;
    struct entry *next;
};

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static struct entry *queue, *queue_tail, *delivered, *calls;
static uint64_t next_call = 1;

static struct entry *make(int32_t callback, const void *data, uint32_t size) {
    struct entry *entry = calloc(1, sizeof(*entry));
    if (!entry) return NULL;
    entry->data = malloc(size ? size : 1);
    if (!entry->data) {
        free(entry);
        return NULL;
    }
    memcpy(entry->data, data, size);
    entry->callback = callback;
    entry->size = size;
    return entry;
}

static void enqueue(struct entry *entry) {
    if (queue_tail) queue_tail->next = entry;
    else queue = entry;
    queue_tail = entry;
}

void md_post_callback(int32_t callback, const void *data, uint32_t size) {
    struct entry *entry = make(callback, data, size);
    if (!entry) return;
    pthread_mutex_lock(&lock);
    enqueue(entry);
    pthread_mutex_unlock(&lock);
}

uint64_t md_complete_call(int32_t callback, const void *data, uint32_t size) {
    return md_complete_call_naming(callback, data, size, UINT32_MAX);
}

uint64_t md_complete_call_naming(int32_t callback, const void *data, uint32_t size, uint32_t handle_at) {
    struct entry *result = make(callback, data, size);
    if (!result) return 0;
    pthread_mutex_lock(&lock);
    uint64_t call = next_call++;
    result->call = call;
    if (handle_at <= size && size - handle_at >= sizeof(call)) memcpy(result->data + handle_at, &call, sizeof(call));
    result->next = calls;
    calls = result;
    pthread_mutex_unlock(&lock);
    // SteamAPICallCompleted_t: the call, the result's callback id and its size.
    struct {
        uint64_t call;
        int32_t callback;
        uint32_t size;
    } completed = {call, callback, size};
    _Static_assert(sizeof(completed) == 16, "SteamAPICallCompleted_t is 16 bytes");
    md_post_callback(MD_CALLBACK_API_CALL_COMPLETED, &completed, sizeof(completed));
    return call;
}

int8_t md_next_callback(struct md_callback_message *message) {
    pthread_mutex_lock(&lock);
    if (!delivered && queue) {
        delivered = queue;
        queue = queue->next;
        if (!queue) queue_tail = NULL;
        delivered->next = NULL;
    }
    struct entry *entry = delivered;
    if (entry && message) {
        message->user = MD_USER;
        message->callback = entry->callback;
        message->data = entry->data;
        message->size = (int32_t)entry->size;
    }
    pthread_mutex_unlock(&lock);
    return entry != NULL;
}

void md_free_last_callback(void) {
    pthread_mutex_lock(&lock);
    struct entry *entry = delivered;
    delivered = NULL;
    pthread_mutex_unlock(&lock);
    if (entry) {
        free(entry->data);
        free(entry);
    }
}

bool md_call_known(uint64_t call) {
    pthread_mutex_lock(&lock);
    struct entry *entry = calls;
    while (entry && entry->call != call) entry = entry->next;
    pthread_mutex_unlock(&lock);
    return entry != NULL;
}

int8_t md_call_result(uint64_t call, void *answer, int32_t size, int32_t expected, int8_t *failed) {
    pthread_mutex_lock(&lock);
    struct entry **link = &calls;
    while (*link && (*link)->call != call) link = &(*link)->next;
    struct entry *entry = *link;
    bool matches = entry && entry->callback == expected && size >= 0 && (uint32_t)size == entry->size;
    if (matches) *link = entry->next;
    pthread_mutex_unlock(&lock);
    if (failed) *failed = !matches;
    if (!matches) return 0;
    memcpy(answer, entry->data, entry->size);
    free(entry->data);
    free(entry);
    return 1;
}
