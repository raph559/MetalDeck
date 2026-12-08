// The entry points Valve's libsteam_api.so loads from ~/.steam/sdk64/steamclient.so, and ISteamClient.

#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "account.h"
#include "callbacks.h"
#include "generated.h"
#include "stubs.h"

#define EXPORT __attribute__((visibility("default")))

static atomic_int next_pipe = 1;

int32_t client_CreateSteamPipe(void *self) {
    (void)self;
    return atomic_fetch_add(&next_pipe, 1);
}

int8_t client_BReleaseSteamPipe(void *self, int32_t pipe) {
    (void)self, (void)pipe;
    return 1;
}

int32_t client_ConnectToGlobalUser(void *self, int32_t pipe) {
    (void)self, (void)pipe;
    return md_connect() ? MD_USER : 0;
}

int32_t client_CreateLocalUser(void *self, int32_t *pipe, uint32_t type) {
    (void)self, (void)pipe, (void)type;
    md_note("game servers are not served");
    return 0;
}

void client_ReleaseUser(void *self, int32_t pipe, int32_t user) {
    (void)self, (void)pipe, (void)user;
}

void *client_GetInterface(void *self, int32_t user, int32_t pipe, const char *version) {
    (void)self, (void)user, (void)pipe;
    const struct md_interface *found = md_find_interface(version);
    if (!found && version) {
        char what[160];
        snprintf(what, sizeof(what), "no interface %s", version);
        md_note(what);
    }
    return (void *)found;
}

void *client_GetUtils(void *self, int32_t pipe, const char *version) {
    return client_GetInterface(self, 0, pipe, version);
}

void client_RunFrame(void *self) {
    (void)self;
}

uint32_t client_GetIPCCallCount(void *self) {
    (void)self;
    return 0;
}

void client_SetWarningMessageHook(void *self, void *hook) {
    (void)self, (void)hook;
}

int8_t client_BShutdownIfAllPipesClosed(void *self) {
    (void)self;
    return 0;
}

void client_SetPostAPIResult(void *self, void *function) {
    (void)self, (void)function;
}

void client_SetCheckCallbackRegistered(void *self, void *function) {
    (void)self, (void)function;
}

void client_DestroyAllInterfaces(void *self) {
    (void)self;
}

EXPORT void *CreateInterface(const char *version, int *status) {
    const struct md_interface *found = md_find_interface(version);
    if (found && strcmp(found->info->family, "ISteamClient")) found = NULL;
    if (status) *status = found ? 0 : 1;
    return (void *)found;
}

EXPORT int8_t Steam_BGetCallback(int32_t pipe, struct md_callback_message *message, int32_t *call) {
    (void)pipe;
    if (call) *call = 0;
    return md_next_callback(message);
}

EXPORT int8_t Steam_FreeLastCallback(int32_t pipe) {
    (void)pipe;
    md_free_last_callback();
    return 1;
}

EXPORT int8_t Steam_GetAPICallResult(int32_t pipe, uint64_t call, void *answer, int32_t size, int32_t expected,
                                     int8_t *failed) {
    (void)pipe;
    return md_call_result(call, answer, size, expected, failed);
}

EXPORT void Steam_ReleaseThreadLocalMemory(int thread_exit) {
    (void)thread_exit;
}

EXPORT int8_t Steam_IsKnownInterface(const char *version) {
    return md_find_interface(version) != NULL;
}

EXPORT void Steam_NotifyMissingInterface(int32_t pipe, const char *version) {
    (void)pipe;
    char what[160];
    snprintf(what, sizeof(what), "the game misses interface %s", version ? version : "?");
    md_note(what);
}

// Crash reports go to Valve through the client; there is none, so they are dropped.
EXPORT void Breakpad_SteamMiniDumpInit(uint32_t version, const char *date, const char *time) {
    (void)version, (void)date, (void)time;
}

EXPORT void Breakpad_SteamSetAppID(uint32_t app) {
    (void)app;
}

EXPORT int Breakpad_SteamSetSteamID(uint64_t steam_id) {
    (void)steam_id;
    return 0;
}

EXPORT int Breakpad_SteamWriteMiniDumpSetComment(const char *comment) {
    (void)comment;
    return 0;
}

EXPORT void Breakpad_SteamWriteMiniDumpUsingExceptionInfoWithBuildId(int code, int build) {
    (void)code, (void)build;
}

EXPORT void Breakpad_SteamSendMiniDump(void *a, uint32_t b, void *c) {
    (void)a, (void)b, (void)c;
}
