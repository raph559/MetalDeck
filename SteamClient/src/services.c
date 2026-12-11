// ISteamUser, ISteamUtils, ISteamApps and ISteamFriends, answered from the account the host sent.

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>

#include "account.h"
#include "callbacks.h"
#include "generated.h"

#define CALLBACK_ENCRYPTED_APP_TICKET 154
#define CALLBACK_USER_STATS_RECEIVED 1101
#define CALLBACK_USER_STATS_STORED 1102
#define ERESULT_OK 1
#define ERESULT_FAIL 2
#define ERESULT_NO_CONNECTION 3
#define BEGIN_AUTH_INVALID_TICKET 1
#define LICENSE_HAS 0
#define LICENSE_DOES_NOT_HAVE 1
#define LICENSE_NO_AUTH 2
#define UNIVERSE_PUBLIC 1
#define PERSONA_OFFLINE 0
#define PERSONA_ONLINE 1
#define BATTERY_AC 255
#define CALL_FAILURE_NONE 0xffffffffu
#define CALL_FAILURE_INVALID_HANDLE 2

static time_t loaded;

__attribute__((constructor)) static void remember_load_time(void) {
    loaded = time(NULL);
}

static void copy_out(char *to, size_t size, const char *from) {
    if (to && size) snprintf(to, size, "%s", from);
}

static void make_directories(char *path) {
    for (char *p = path + 1; *p; p++) {
        if (*p != '/') continue;
        *p = 0;
        mkdir(path, 0755);
        *p = '/';
    }
    mkdir(path, 0755);
}

int32_t user_GetHSteamUser(void *self) {
    (void)self;
    return MD_USER;
}

int8_t user_BLoggedOn(void *self) {
    (void)self;
    return md_connected() && md_account.online;
}

md_steam_id user_GetSteamID(void *self) {
    (void)self;
    return (md_steam_id){md_account.steam_id};
}

int8_t user_GetUserDataFolder(void *self, char *buffer, int32_t size) {
    (void)self;
    if (!md_connected() || !buffer || size <= 0) return 0;
    const char *home = getenv("HOME");
    char path[1024];
    snprintf(path, sizeof(path), "%s/.local/share/Steam/userdata/%u/%u/local", home ? home : "/home/deck",
             (uint32_t)md_account.steam_id, md_account.app_id);
    make_directories(path);
    if (strlen(path) >= (size_t)size) return 0;
    copy_out(buffer, (size_t)size, path);
    return 1;
}

uint32_t user_GetAuthSessionTicket(void *self, void *ticket, int32_t size, uint32_t *length, const void *identity) {
    (void)self, (void)ticket, (void)size, (void)identity;
    if (length) *length = 0;
    md_note("ISteamUser::GetAuthSessionTicket answered as unavailable");
    return 0;
}

uint32_t user_GetAuthTicketForWebApi(void *self, const char *identity) {
    (void)self, (void)identity;
    md_note("ISteamUser::GetAuthTicketForWebApi answered as unavailable");
    return 0;
}

uint32_t user_BeginAuthSession(void *self, const void *ticket, int32_t size, uint64_t steam_id) {
    (void)self, (void)ticket, (void)size, (void)steam_id;
    return BEGIN_AUTH_INVALID_TICKET;
}

uint32_t user_UserHasLicenseForApp(void *self, uint64_t steam_id, uint32_t app) {
    (void)self;
    if (!md_connected() || steam_id != md_account.steam_id) return LICENSE_NO_AUTH;
    return md_owns(app) ? LICENSE_HAS : LICENSE_DOES_NOT_HAVE;
}

uint64_t user_RequestEncryptedAppTicket(void *self, void *data, int32_t size) {
    (void)self, (void)data, (void)size;
    md_note("ISteamUser::RequestEncryptedAppTicket answered with no connection");
    int32_t result = ERESULT_NO_CONNECTION;
    return md_complete_call(CALLBACK_ENCRYPTED_APP_TICKET, &result, sizeof(result));
}

uint32_t utils_GetSecondsSinceAppActive(void *self) {
    (void)self;
    return (uint32_t)(time(NULL) - loaded);
}

uint32_t utils_GetSecondsSinceComputerActive(void *self) {
    (void)self;
    return (uint32_t)(time(NULL) - loaded);
}

uint32_t utils_GetConnectedUniverse(void *self) {
    (void)self;
    return UNIVERSE_PUBLIC;
}

uint32_t utils_GetServerRealTime(void *self) {
    (void)self;
    return (uint32_t)(time(NULL) + md_account.time_offset);
}

const char *utils_GetIPCountry(void *self) {
    (void)self;
    return md_account.country;
}

uint8_t utils_GetCurrentBatteryPower(void *self) {
    (void)self;
    return BATTERY_AC;
}

uint32_t utils_GetAppID(void *self) {
    (void)self;
    return md_account.app_id ? md_account.app_id : md_app_id_from_environment();
}

int8_t utils_IsAPICallCompleted(void *self, uint64_t call, int8_t *failed) {
    (void)self;
    bool known = md_call_known(call);
    if (failed) *failed = !known;
    return known;
}

uint32_t utils_GetAPICallFailureReason(void *self, uint64_t call) {
    (void)self;
    return md_call_known(call) ? CALL_FAILURE_NONE : CALL_FAILURE_INVALID_HANDLE;
}

int8_t utils_GetAPICallResult(void *self, uint64_t call, void *answer, int32_t size, int32_t expected,
                              int8_t *failed) {
    (void)self;
    return md_call_result(call, answer, size, expected, failed);
}

uint32_t utils_GetIPCCallCount(void *self) {
    (void)self;
    return 0;
}

void utils_RunFrame(void *self) {
    (void)self;
}

// The Steam overlay is MetalDeck's own side menu and quick access, which games cannot open.
int8_t utils_NoOverlay(void *self) {
    (void)self;
    return 0;
}

void input_RunFrame(void *self, int8_t reserved) {
    (void)self, (void)reserved;
}

void controller_RunFrame(void *self) {
    (void)self;
}

const char *utils_GetSteamUILanguage(void *self) {
    (void)self;
    return md_account.language[0] ? md_account.language : "english";
}

// As on a Steam Deck, where the client runs its full-screen interface.
int8_t utils_IsSteamOnDeck(void *self) {
    (void)self;
    return 1;
}

// No filtering: the text comes back as written, which is what a caller must get to show it at all.
int32_t utils_FilterText(void *self, uint32_t context, uint64_t source, const char *input, char *output,
                         uint32_t size) {
    (void)self, (void)context, (void)source;
    copy_out(output, size, input ? input : "");
    return 0;
}

int8_t apps_BIsSubscribed(void *self) {
    (void)self;
    return md_owns(md_account.app_id);
}

const char *apps_GetCurrentGameLanguage(void *self) {
    (void)self;
    return md_account.language[0] ? md_account.language : "english";
}

int8_t apps_BIsSubscribedApp(void *self, uint32_t app) {
    (void)self;
    return md_owns(app);
}

int8_t apps_BIsDlcInstalled(void *self, uint32_t app) {
    (void)self;
    return md_owns(app);
}

int32_t apps_GetDLCCount(void *self) {
    (void)self;
    return md_connected() ? (int32_t)md_account.dlc_count : 0;
}

int8_t apps_BGetDLCDataByIndex(void *self, int32_t index, uint32_t *app, int8_t *available, char *name,
                               int32_t size) {
    (void)self;
    if (!md_connected() || index < 0 || (size_t)index >= md_account.dlc_count) return 0;
    const struct md_dlc *dlc = &md_account.dlc[index];
    if (app) *app = dlc->app;
    if (available) *available = dlc->owned;
    if (size > 0) copy_out(name, (size_t)size, dlc->name);
    return 1;
}

uint32_t apps_GetInstalledDepots(void *self, uint32_t app, uint32_t *depots, uint32_t size) {
    (void)self;
    if (!md_connected() || app != md_account.app_id || !depots) return 0;
    uint32_t count = 0;
    for (; count < size && count < md_account.depot_count; count++) depots[count] = md_account.depots[count];
    return count;
}

uint32_t apps_GetAppInstallDir(void *self, uint32_t app, char *folder, uint32_t size) {
    (void)self;
    const struct md_installed *installed = md_installed_app(app);
    if (!installed || !folder || strlen(installed->dir) >= size) return 0;
    copy_out(folder, size, installed->dir);
    return (uint32_t)strlen(installed->dir);
}

int8_t apps_BIsAppInstalled(void *self, uint32_t app) {
    (void)self;
    return md_installed_app(app) != NULL;
}

md_steam_id apps_GetAppOwner(void *self) {
    (void)self;
    return (md_steam_id){md_account.steam_id};
}

int32_t apps_GetAppBuildId(void *self) {
    (void)self;
    return (int32_t)md_account.build_id;
}

const char *friends_GetPersonaName(void *self) {
    (void)self;
    return md_account.name;
}

uint32_t friends_GetPersonaState(void *self) {
    (void)self;
    return md_connected() && md_account.online ? PERSONA_ONLINE : PERSONA_OFFLINE;
}

const char *friends_GetFriendPersonaName(void *self, uint64_t steam_id) {
    (void)self;
    return md_connected() && steam_id == md_account.steam_id ? md_account.name : "";
}

uint32_t friends_GetFriendPersonaState(void *self, uint64_t steam_id) {
    return md_connected() && steam_id == md_account.steam_id ? friends_GetPersonaState(self) : PERSONA_OFFLINE;
}

const char *friends_GetPlayerNickname(void *self, uint64_t steam_id) {
    (void)self, (void)steam_id;
    return NULL;
}

int8_t friends_SetRichPresence(void *self, const char *key, const char *value) {
    (void)self, (void)key, (void)value;
    return 1;
}

// Steamworks packs Linux callback structs to 4 bytes on both i386 and x86-64.
#pragma pack(push, 4)
struct md_user_stats_received {
    uint64_t game_id;
    int32_t result;
    uint64_t steam_id;
};

struct md_user_stats_stored {
    uint64_t game_id;
    int32_t result;
};
#pragma pack(pop)
_Static_assert(sizeof(struct md_user_stats_received) == 20, "UserStatsReceived_t is 20 bytes on Linux");
_Static_assert(sizeof(struct md_user_stats_stored) == 12, "UserStatsStored_t is 12 bytes on Linux");

int8_t userstats_RequestCurrentStats(void *self) {
    (void)self;
    if (!md_connected()) return 0;
    struct md_user_stats_received received = {utils_GetAppID(NULL), ERESULT_OK, md_account.steam_id};
    md_post_callback(CALLBACK_USER_STATS_RECEIVED, &received, sizeof(received));
    return 1;
}

int8_t userstats_GetAchievement(void *self, const char *name, int8_t *achieved) {
    (void)self, (void)name;
    if (achieved) *achieved = 0;
    return md_connected();
}

int8_t userstats_GetAchievementAndUnlockTime(void *self, const char *name, int8_t *achieved, uint32_t *unlock_time) {
    (void)self, (void)name;
    if (achieved) *achieved = 0;
    if (unlock_time) *unlock_time = 0;
    return md_connected();
}

int8_t userstats_StoreStats(void *self) {
    (void)self;
    if (!md_connected()) return 0;
    struct md_user_stats_stored stored = {utils_GetAppID(NULL), ERESULT_OK};
    md_post_callback(CALLBACK_USER_STATS_STORED, &stored, sizeof(stored));
    return 1;
}

int8_t userstats_IndicateAchievementProgress(void *self, const char *name, uint32_t current, uint32_t max) {
    (void)self, (void)name, (void)current, (void)max;
    return md_connected();
}

uint32_t userstats_GetNumAchievements(void *self) {
    (void)self;
    return 0;
}

uint64_t userstats_RequestUserStats(void *self, uint64_t steam_id) {
    (void)self;
    int32_t result = (md_connected() && steam_id == md_account.steam_id) ? ERESULT_OK : ERESULT_FAIL;
    struct md_user_stats_received received = {utils_GetAppID(NULL), result, steam_id};
    return md_complete_call(CALLBACK_USER_STATS_RECEIVED, &received, sizeof(received));
}
