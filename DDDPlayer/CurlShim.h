#ifndef CurlShim_h
#define CurlShim_h

#include <stddef.h>

typedef int (*CurlShimWrite)(void *userdata, const void *data, size_t len);
typedef void (*CurlShimHeader)(void *userdata, const char *line, size_t len);

typedef struct {
    const char *url;
    const char *method;
    const char *headers; // "Name: value\n..." one header per line
    const void *body;
    size_t body_len;
    double timeout;
    int follow_redirects;
    int shared_cookies;
    const char *impersonate; // "chrome150"
    int default_headers;
    const char *ca_bundle;
    CurlShimWrite write_cb;
    CurlShimHeader header_cb;
    void *userdata;
    long status;
} CurlShimRequest;

/// Performs one request; 0 on success, non-zero with `error` filled otherwise.
int curl_shim_perform(CurlShimRequest *req, char *error, size_t error_len, char *final_url, size_t final_url_len);

#endif
