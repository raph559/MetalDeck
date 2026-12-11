#include "stubs.h"

#include <pthread.h>
#include <stdio.h>
#include <string.h>

#include "account.h"

#ifdef __i386__
// Entered from a slot's stub with the slot in ecx; on entry esp % 16 == 12, [esp+4] is `this` (or the sret buffer
// for struct returns, with `this` at [esp+8]). i386 System V pops the hidden sret pointer with `ret $4`.
__asm__(".text\n"
        ".globl md_stub_common\n.hidden md_stub_common\n.type md_stub_common,@function\n"
        "md_stub_common:\n"
        " sub $4, %esp\n"
        " push %ecx\n"
        " push 12(%esp)\n"
        " call md_stub_answer\n"
        " add $12, %esp\n"
        " ret\n"
        ".globl md_stub_common_flt\n.hidden md_stub_common_flt\n.type md_stub_common_flt,@function\n"
        "md_stub_common_flt:\n"
        " sub $4, %esp\n"
        " push %ecx\n"
        " push 12(%esp)\n"
        " call md_stub_answer\n"
        " add $12, %esp\n"
        " fldz\n"
        " ret\n"
        ".globl md_stub_common_mem\n.hidden md_stub_common_mem\n.type md_stub_common_mem,@function\n"
        "md_stub_common_mem:\n"
        " push %ecx\n"
        " push 12(%esp)\n"
        " push 12(%esp)\n"
        " call md_stub_answer_mem\n"
        " add $12, %esp\n"
        " ret $4\n");
#else
// Entered from a slot's stub with `this` in rdi and the slot in esi (or, for a method returning a struct through
// memory, the buffer in rdi, `this` in rsi and the slot in edx). Every return register a caller may read is zeroed.
__asm__(".text\n"
        ".globl md_stub_common\n.hidden md_stub_common\n.type md_stub_common,@function\n"
        "md_stub_common:\n"
        " sub $8, %rsp\n"
        " call md_stub_answer\n"
        " add $8, %rsp\n"
        " xor %edx, %edx\n"
        " pxor %xmm0, %xmm0\n"
        " pxor %xmm1, %xmm1\n"
        " ret\n"
        ".globl md_stub_common_mem\n.hidden md_stub_common_mem\n.type md_stub_common_mem,@function\n"
        "md_stub_common_mem:\n"
        " sub $8, %rsp\n"
        " call md_stub_answer_mem\n"
        " add $8, %rsp\n"
        " ret\n");
#endif

static const char empty[1];

#define NOTED_SLOTS 4096
static pthread_mutex_t noted_lock = PTHREAD_MUTEX_INITIALIZER;
static struct {
    const struct md_version *version;
    uint32_t slot;
} noted[NOTED_SLOTS];

static void note_once(const struct md_version *version, uint32_t slot) {
    size_t i = (((uintptr_t)version >> 4) * 31 + slot) % NOTED_SLOTS;
    pthread_mutex_lock(&noted_lock);
    for (size_t probe = 0; probe < NOTED_SLOTS; probe++, i = (i + 1) % NOTED_SLOTS) {
        if (noted[i].version == version && noted[i].slot == slot) {
            pthread_mutex_unlock(&noted_lock);
            return;
        }
        if (!noted[i].version) {
            noted[i].version = version;
            noted[i].slot = slot;
            break;
        }
    }
    pthread_mutex_unlock(&noted_lock);
    char what[256];
    snprintf(what, sizeof(what), "%s slot %u answered as unavailable", version->version, slot);
    md_note(what);
}

uint64_t md_stub_answer(const struct md_interface *self, uint32_t slot) __attribute__((used));
uint64_t md_stub_answer(const struct md_interface *self, uint32_t slot) {
    const struct md_version *version = self->info;
    note_once(version, slot);
    if (slot < version->count && version->kinds[slot].kind == K_STR) return (uint64_t)(uintptr_t)empty;
    return 0;
}

void *md_stub_answer_mem(void *answer, const struct md_interface *self, uint32_t slot) __attribute__((used));
void *md_stub_answer_mem(void *answer, const struct md_interface *self, uint32_t slot) {
    const struct md_version *version = self->info;
    note_once(version, slot);
    if (slot < version->count) memset(answer, 0, version->kinds[slot].size);
    return answer;
}

const struct md_interface *md_find_interface(const char *version) {
    if (!version) return NULL;
    for (const struct md_interface_entry *entry = md_interfaces; entry->version; entry++)
        if (!strcmp(entry->version, version)) return entry->object;
    return NULL;
}
