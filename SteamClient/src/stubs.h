#pragma once
#include <stdint.h>

enum md_kind { K_ZERO, K_STR, K_FLOAT, K_REG_STRUCT, K_MEM };

// Returned in rax on x86-64 and via hidden sret + ret $4 on i386, matching C++ CSteamID / CGameID.
typedef struct {
    uint64_t raw;
} md_steam_id;

struct md_return {
    enum md_kind kind;
    uint32_t size;
};

struct md_version {
    const char *family;
    const char *version;
    uint32_t count;
    const struct md_return *kinds;
};

// The object a game holds: Itanium C++ objects start with their vtable pointer, which is all a caller reads.
struct md_interface {
    void *const *vtable;
    const struct md_version *info;
};

struct md_interface_entry {
    const char *version;
    const struct md_interface *object;
};

extern const struct md_interface_entry md_interfaces[];

const struct md_interface *md_find_interface(const char *version);
