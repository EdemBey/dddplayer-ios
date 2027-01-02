#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Torrent streaming on libtorrent. Only dt_stream_open and dt_stream_read block.

typedef struct dt_torrent dt_torrent;
typedef struct dt_stream dt_stream;

typedef struct {
    int64_t rate;  // bytes per second
    int32_t peers;
    int32_t connections; // with those being opened
    bool resting;  // all that is wanted now is downloaded
    int64_t done;  // bytes of the current file
    int64_t size;
    int64_t ready; // downloaded in a row from the position
    int64_t room;  // how much more fits on the disk
} dt_stats;

// Starts the session once. cache_dir is emptied: files of an earlier launch are not reused.
void dt_start(const char *cache_dir);
// Call when the app is back: iOS closes the sockets of a suspended app.
void dt_reopen_network(void);

// source is a magnet link or a path of a .torrent file. NULL and a message on failure.
dt_torrent *dt_add(const char *source, int max_peers, char *error, size_t error_size);
void dt_add_trackers(dt_torrent *torrent, const char *const *urls, int count);
// Copies the address of a web seed (an HTTP copy of the files), false if there is no such one.
bool dt_web_seed(dt_torrent *torrent, int index, char *url, size_t url_size);
void dt_add_web_seed(dt_torrent *torrent, const char *url);
// 1: the list of files is known, 0: not yet, -1: failed.
int dt_ready(dt_torrent *torrent);
int dt_file_count(dt_torrent *torrent);
// Copies the file's path inside the torrent, returns its size.
int64_t dt_file(dt_torrent *torrent, int index, char *path, size_t path_size);
// position is the place being watched, in bytes of the current file.
dt_stats dt_get_stats(dt_torrent *torrent, int64_t position);
// Stretches the window ahead of the reader before the start, 0 is the usual one.
void dt_set_preload(dt_torrent *torrent, int64_t bytes);
void dt_set_max_peers(dt_torrent *torrent, int count);
// How many seconds of requests wait at each peer.
void dt_set_queue_seconds(int seconds);
// The failure that stopped the torrent (a full disk), empty if there is none.
void dt_get_error(dt_torrent *torrent, char *error, size_t error_size);
// Deletes the downloaded files. Open streams fail from now on, they still have to be closed.
void dt_close(dt_torrent *torrent);

// Opening another file of the torrent deletes the previous one.
dt_stream *dt_stream_open(dt_torrent *torrent, int index);
// Waits for the data as long as it takes. Bytes read (0 at the end), -1 on failure or dt_stream_cancel.
int64_t dt_stream_read(dt_stream *stream, int64_t position, void *buffer, int64_t size);
// Interrupts reads until dt_stream_resume.
void dt_stream_cancel(dt_stream *stream);
void dt_stream_resume(dt_stream *stream);
void dt_stream_close(dt_stream *stream);

#ifdef __cplusplus
}
#endif
