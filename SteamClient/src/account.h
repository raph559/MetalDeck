#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

struct md_installed {
    uint32_t app;
    char *dir;
};

struct md_dlc {
    uint32_t app;
    bool owned;
    char *name;
};

// What the host told this process when it connected: the account, its licenses and the installed apps.
struct md_account {
    bool owned;
    bool online;
    uint64_t steam_id;
    uint32_t app_id;
    uint32_t build_id;
    int64_t time_offset;
    char name[128];
    char country[8];
    char language[32];
    char install_dir[1024];
    uint32_t *apps;
    size_t app_count;
    uint32_t *depots;
    size_t depot_count;
    struct md_installed *installed;
    size_t installed_count;
    struct md_dlc *dlc;
    size_t dlc_count;
};

extern struct md_account md_account;

// Connects to the host and reads the account; false when the host cannot be reached or refuses the app.
bool md_connect(void);
bool md_connected(void);
bool md_owns(uint32_t app);
const struct md_installed *md_installed_app(uint32_t app);
// Tells the host something the session log should show (an interface or method answered as unavailable).
void md_note(const char *what);
// Parses a host answer into an account; exposed for the tests.
bool md_parse_account(char *text, struct md_account *account);
uint32_t md_app_id_from_environment(void);
