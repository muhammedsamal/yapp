#ifndef MYCAST_CORE_H
#define MYCAST_CORE_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct MycastEngine MycastEngine;

/* Lifecycle */
MycastEngine *mycast_engine_new(const char *db_path);
void mycast_engine_free(MycastEngine *engine);
void mycast_free_string(char *ptr);

/* Indexing */
void mycast_start_indexing(MycastEngine *engine);
void mycast_refresh_apps(MycastEngine *engine);
void mycast_set_running_apps(const MycastEngine *engine, const char *paths_newline_sep);

/* Search (mode: 0=All, 1=Files, 2=Clipboard, 3=Snippets, 4=Windows, 5=Quicklinks) */
char *mycast_search(const MycastEngine *engine, const char *query, uint32_t mode, uint32_t limit);
char *mycast_stats(const MycastEngine *engine);

/* Frecency */
void mycast_record_use(const MycastEngine *engine, const char *item_key);

/* Clipboard */
int64_t mycast_add_clipboard(const MycastEngine *engine, const char *content, const char *source_app);
bool mycast_toggle_clipboard_pin(const MycastEngine *engine, int64_t id);
bool mycast_delete_clipboard(const MycastEngine *engine, int64_t id);
bool mycast_clear_clipboard(const MycastEngine *engine, bool keep_pinned);

/* Snippets */
char *mycast_list_snippets(const MycastEngine *engine);
int64_t mycast_upsert_snippet(
    const MycastEngine *engine,
    int64_t id,
    const char *name,
    const char *keyword,
    const char *content
);
bool mycast_delete_snippet(const MycastEngine *engine, int64_t id);
char *mycast_match_snippet_suffix(const MycastEngine *engine, const char *buffer, const char *clipboard_text);
char *mycast_expand_snippet(const char *content, const char *clipboard_text);

/* Quicklinks */
char *mycast_list_quicklinks(const MycastEngine *engine);
int64_t mycast_upsert_quicklink(
    const MycastEngine *engine,
    int64_t id,
    const char *name,
    const char *keyword,
    const char *url_template
);
bool mycast_delete_quicklink(const MycastEngine *engine, int64_t id);

/* Command Hotkeys & Aliases */
char *mycast_list_command_bindings(const MycastEngine *engine);
bool mycast_upsert_command_binding(
    const MycastEngine *engine,
    const char *target_id,
    const char *label,
    const char *alias,
    const char *hotkey
);
bool mycast_delete_command_binding(const MycastEngine *engine, const char *target_id);

#ifdef __cplusplus
}
#endif

#endif /* MYCAST_CORE_H */
