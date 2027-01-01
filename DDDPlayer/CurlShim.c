#include "CurlShim.h"
#include <curl/curl.h>
#include <pthread.h>
#include <string.h>
#include <stdio.h>
#include <stdlib.h>

static pthread_once_t once = PTHREAD_ONCE_INIT;
static pthread_mutex_t share_lock = PTHREAD_MUTEX_INITIALIZER;
static CURLSH *share = NULL;

static void lock_cb(CURL *handle, curl_lock_data data, curl_lock_access access, void *userptr) {
    (void)handle; (void)data; (void)access; (void)userptr;
    pthread_mutex_lock(&share_lock);
}

static void unlock_cb(CURL *handle, curl_lock_data data, curl_lock_access access, void *userptr) {
    (void)handle; (void)data; (void)access; (void)userptr;
    pthread_mutex_unlock(&share_lock);
}

static void init_once(void) {
    curl_global_init(CURL_GLOBAL_DEFAULT);
    share = curl_share_init();
    if (share) {
        curl_share_setopt(share, CURLSHOPT_LOCKFUNC, lock_cb);
        curl_share_setopt(share, CURLSHOPT_UNLOCKFUNC, unlock_cb);
        curl_share_setopt(share, CURLSHOPT_SHARE, CURL_LOCK_DATA_COOKIE);
    }
}

static size_t write_tramp(char *ptr, size_t size, size_t nmemb, void *userdata) {
    CurlShimRequest *req = userdata;
    size_t n = size * nmemb;
    if (n == 0) return 0;
    return req->write_cb(req->userdata, ptr, n) ? n : 0;
}

static size_t header_tramp(char *ptr, size_t size, size_t nmemb, void *userdata) {
    CurlShimRequest *req = userdata;
    size_t n = size * nmemb;
    if (n == 0) return 0;
    req->header_cb(req->userdata, ptr, n);
    return n;
}

int curl_shim_perform(CurlShimRequest *req, char *error, size_t error_len, char *final_url, size_t final_url_len) {
    pthread_once(&once, init_once);
    if (error && error_len) error[0] = 0;
    if (final_url && final_url_len) final_url[0] = 0;
    CURL *h = curl_easy_init();
    if (!h) {
        if (error && error_len) snprintf(error, error_len, "curl_easy_init failed");
        return 1;
    }

    char errbuf[CURL_ERROR_SIZE];
    errbuf[0] = 0;
    struct curl_slist *list = NULL;

    if (req->impersonate && req->impersonate[0]) {
        curl_easy_impersonate(h, req->impersonate, req->default_headers);
    }
    curl_easy_setopt(h, CURLOPT_URL, req->url);
    curl_easy_setopt(h, CURLOPT_ACCEPT_ENCODING, "");
    curl_easy_setopt(h, CURLOPT_WRITEFUNCTION, write_tramp);
    curl_easy_setopt(h, CURLOPT_WRITEDATA, req);
    curl_easy_setopt(h, CURLOPT_HEADERFUNCTION, header_tramp);
    curl_easy_setopt(h, CURLOPT_HEADERDATA, req);
    curl_easy_setopt(h, CURLOPT_NOSIGNAL, 1L);
    curl_easy_setopt(h, CURLOPT_ERRORBUFFER, errbuf);
    curl_easy_setopt(h, CURLOPT_FOLLOWLOCATION, req->follow_redirects ? 1L : 0L);
    curl_easy_setopt(h, CURLOPT_MAXREDIRS, 10L);
    long timeout_ms = (long)(req->timeout > 0 ? req->timeout * 1000.0 : 15000.0);
    curl_easy_setopt(h, CURLOPT_TIMEOUT_MS, timeout_ms);
    curl_easy_setopt(h, CURLOPT_CONNECTTIMEOUT_MS, timeout_ms < 10000 ? timeout_ms : 10000L);
    if (req->ca_bundle && req->ca_bundle[0]) {
        curl_easy_setopt(h, CURLOPT_CAINFO, req->ca_bundle);
        curl_easy_setopt(h, CURLOPT_SSL_VERIFYPEER, 1L);
        curl_easy_setopt(h, CURLOPT_SSL_VERIFYHOST, 2L);
    }
    if (req->shared_cookies && share) {
        curl_easy_setopt(h, CURLOPT_SHARE, share);
        curl_easy_setopt(h, CURLOPT_COOKIEFILE, "");
    }

    const char *method = req->method && req->method[0] ? req->method : "GET";
    if (strcmp(method, "GET") == 0) {
        curl_easy_setopt(h, CURLOPT_HTTPGET, 1L);
    } else if (strcmp(method, "HEAD") == 0) {
        curl_easy_setopt(h, CURLOPT_NOBODY, 1L);
        curl_easy_setopt(h, CURLOPT_CUSTOMREQUEST, "HEAD");
    } else if (strcmp(method, "POST") == 0) {
        curl_easy_setopt(h, CURLOPT_POST, 1L);
        curl_easy_setopt(h, CURLOPT_POSTFIELDS, req->body);
        curl_easy_setopt(h, CURLOPT_POSTFIELDSIZE_LARGE, (curl_off_t)req->body_len);
    } else {
        curl_easy_setopt(h, CURLOPT_CUSTOMREQUEST, method);
        if (req->body && req->body_len) {
            curl_easy_setopt(h, CURLOPT_POSTFIELDS, req->body);
            curl_easy_setopt(h, CURLOPT_POSTFIELDSIZE_LARGE, (curl_off_t)req->body_len);
        }
    }

    if (req->headers && req->headers[0]) {
        const char *p = req->headers;
        while (*p) {
            const char *end = strchr(p, '\n');
            size_t len = end ? (size_t)(end - p) : strlen(p);
            if (len > 0) {
                char *line = malloc(len + 1);
                if (line) {
                    memcpy(line, p, len);
                    line[len] = 0;
                    list = curl_slist_append(list, line);
                    free(line);
                }
            }
            if (!end) break;
            p = end + 1;
        }
    }
    if (req->body && req->body_len) list = curl_slist_append(list, "Expect:");
    if (list) curl_easy_setopt(h, CURLOPT_HTTPHEADER, list);

    CURLcode rc = curl_easy_perform(h);
    if (rc == CURLE_OK) {
        long status = 0;
        curl_easy_getinfo(h, CURLINFO_RESPONSE_CODE, &status);
        req->status = status;
        char *effective = NULL;
        curl_easy_getinfo(h, CURLINFO_EFFECTIVE_URL, &effective);
        if (effective && final_url && final_url_len) {
            strncpy(final_url, effective, final_url_len - 1);
            final_url[final_url_len - 1] = 0;
        }
    } else if (error && error_len) {
        const char *message = errbuf[0] ? errbuf : curl_easy_strerror(rc);
        snprintf(error, error_len, "%s", message);
    }

    if (list) curl_slist_free_all(list);
    curl_easy_cleanup(h);
    return rc == CURLE_OK ? 0 : (int)rc;
}
