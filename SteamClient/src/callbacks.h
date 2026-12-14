#pragma once
#include <stdbool.h>
#include <stdint.h>

#define MD_USER 1
#define MD_CALLBACK_API_CALL_COMPLETED 703

// Steamworks' CallbackMsg_t as libsteam_api reads it.
struct md_callback_message {
    int32_t user;
    int32_t callback;
    uint8_t *data;
    int32_t size;
};
#ifdef __i386__
_Static_assert(sizeof(struct md_callback_message) == 16, "CallbackMsg_t is 16 bytes on i386");
#else
_Static_assert(sizeof(struct md_callback_message) == 24, "CallbackMsg_t is 24 bytes on x86-64");
#endif

// Queues a callback for the game's next Steam_BGetCallback.
void md_post_callback(int32_t callback, const void *data, uint32_t size);
// Completes a SteamAPICall_t now with this result and queues SteamAPICallCompleted_t; returns the call's handle.
uint64_t md_complete_call(int32_t callback, const void *data, uint32_t size);
// The same, for a result that carries its own call's handle: it is written at byte `handle_at` of the result.
uint64_t md_complete_call_naming(int32_t callback, const void *data, uint32_t size, uint32_t handle_at);
int8_t md_next_callback(struct md_callback_message *message);
void md_free_last_callback(void);
bool md_call_known(uint64_t call);
int8_t md_call_result(uint64_t call, void *answer, int32_t size, int32_t expected, int8_t *failed);
