#pragma once

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef void (*md_stores_log_cb)(const char *line);
typedef void (*md_stores_progress_cb)(uint64_t done, uint64_t total, const char *phase, void *ctx);

void md_stores_set_logger(md_stores_log_cb cb);
void md_stores_free_string(char *ptr);

char *md_stores_status(void);
char *md_stores_sign_in_saved(const char *steam_root, const char *registry_vdf);
char *md_stores_auth_begin_qr(void);
char *md_stores_auth_begin_credentials(const char *account, const char *password);
char *md_stores_auth_submit_code(uint64_t session_id, const char *code, uint32_t code_type);
char *md_stores_auth_poll(uint64_t session_id, const char *steam_root, const char *registry_vdf);
void md_stores_auth_cancel(uint64_t session_id);
void md_stores_sign_out(const char *steam_root, const char *registry_vdf, bool clear_saved);

char *md_stores_load_library(void);
// What the account has played on all its devices, by Steam's count:
// {"ok", "games": [{"appId", "minutes", "lastPlayed"}]}, lastPlayed in Unix seconds, 0 when Steam has none.
char *md_stores_load_play_times(void);
// The account's library collections, read only: {"ok", "collections": [{"id", "name", "apps"}]}.
char *md_stores_load_collections(void);
// One batched ask for the installed games' public builds: installed_json is [[app id, build in its manifest], ...];
// answers {"ok", "answered", "updates": [{"appId", "installed", "public"}]}, the games whose public build differs.
char *md_stores_check_updates(const char *installed_json);
// One of the download servers Steam gives the account, and how long it took to answer one request, its connection's
// handshakes included: {"ok", "host", "ms"}.
char *md_stores_cdn_check(void);

// free_bytes: the space the install may take; a negative value skips the check.
char *md_stores_install_app(uint32_t app_id,
                            const char *target_os,
                            const char *language,
                            const char *steam_root,
                            const char *library_host,
                            const char *library_guest,
                            const char *journal_dir,
                            int64_t free_bytes,
                            md_stores_progress_cb progress_cb,
                            void *progress_ctx);
void md_stores_cancel_install(uint32_t app_id);
void md_stores_set_download_limit(uint64_t bytes_per_second);
// While a game runs every download and update waits, and goes on where it was when the game ends.
void md_stores_set_game_running(bool running);
void md_stores_traffic(uint32_t app_id, uint64_t *network, uint64_t *disk);
char *md_stores_uninstall_app(uint32_t app_id,
                              const char *steam_root,
                              const char *library_host,
                              const char *library_guest);

char *md_stores_steam_prepare(uint32_t app_id,
                              const char *steam_root,
                              const char *registry_vdf,
                              const char *library_guest,
                              const char *language);
bool md_stores_steam_serve(int fd);
bool md_stores_steam_set_playing(uint32_t app_id, bool take_over);
void md_stores_steam_end(void);

#ifdef __cplusplus
}
#endif
