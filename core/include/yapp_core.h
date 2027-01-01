#ifndef YAPP_CORE_H
#define YAPP_CORE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct YappEngine YappEngine;

/* Lifecycle */
YappEngine *yapp_engine_new(const char *db_path);
void yapp_engine_free(YappEngine *engine);
void yapp_free_string(char *ptr);

/* Indexing */
void yapp_start_indexing(YappEngine *engine);
void yapp_refresh_apps(YappEngine *engine);
void yapp_set_running_apps(const YappEngine *engine, const char *paths_newline_sep);

/* Search (mode: 0=All, 1=Files, 2=Clipboard, 3=Snippets, 4=Windows, 5=Quicklinks) */
char *yapp_search(const YappEngine *engine, const char *query, uint32_t mode, uint32_t limit);
char *yapp_stats(const YappEngine *engine);

/* Frecency */
void yapp_record_use(const YappEngine *engine, const char *item_key);

/* Clipboard */
int64_t yapp_add_clipboard(const YappEngine *engine, const char *content, const char *source_app);
bool yapp_toggle_clipboard_pin(const YappEngine *engine, int64_t id);
bool yapp_delete_clipboard(const YappEngine *engine, int64_t id);
bool yapp_clear_clipboard(const YappEngine *engine, bool keep_pinned);

/* Snippets */
char *yapp_list_snippets(const YappEngine *engine);
int64_t yapp_upsert_snippet(
    const YappEngine *engine,
    int64_t id,
    const char *name,
    const char *keyword,
    const char *content
);
bool yapp_delete_snippet(const YappEngine *engine, int64_t id);
char *yapp_match_snippet_suffix(const YappEngine *engine, const char *buffer, const char *clipboard_text);
char *yapp_expand_snippet(const char *content, const char *clipboard_text);

/* Quicklinks */
char *yapp_list_quicklinks(const YappEngine *engine);
int64_t yapp_upsert_quicklink(
    const YappEngine *engine,
    int64_t id,
    const char *name,
    const char *keyword,
    const char *url_template
);
bool yapp_delete_quicklink(const YappEngine *engine, int64_t id);

/* Command Hotkeys & Aliases */
char *yapp_list_command_bindings(const YappEngine *engine);
bool yapp_upsert_command_binding(
    const YappEngine *engine,
    const char *target_id,
    const char *label,
    const char *alias,
    const char *hotkey
);
bool yapp_delete_command_binding(const YappEngine *engine, const char *target_id);

/* Offline Speech-to-Text (TinyASR) */
typedef struct YappAsrModels YappAsrModels;
typedef struct YappAsrSession YappAsrSession;

YappAsrModels *yapp_asr_load(
    const char *asr_path,
    const char *vad_path,
    const char *para_path,
    uint32_t threads,
    char **err_out
);
void yapp_asr_free(YappAsrModels *models);

YappAsrSession *yapp_asr_session_new(
    const YappAsrModels *models,
    const char *lang,
    const char *context_phrases,
    char **err_out
);
char *yapp_asr_session_push(YappAsrSession *session, const float *samples, size_t len);
char *yapp_asr_session_finish(YappAsrSession *session);
void yapp_asr_session_free(YappAsrSession *session);

#ifdef __cplusplus
}
#endif

#endif /* YAPP_CORE_H */
