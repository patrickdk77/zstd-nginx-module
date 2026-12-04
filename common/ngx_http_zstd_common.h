
#ifndef _NGX_HTTP_ZSTD_COMMON_H_INCLUDED_
#define _NGX_HTTP_ZSTD_COMMON_H_INCLUDED_


#include <ngx_config.h>
#include <ngx_core.h>
#include <ngx_http.h>


#define NGX_HTTP_ZSTD_Q_UNSET  -1


typedef struct {
    ngx_int_t                    zstd;
    ngx_int_t                    dcz;
    ngx_int_t                    br;
    ngx_int_t                    gzip;
} ngx_http_zstd_ae_t;


static ngx_inline ngx_uint_t
ngx_http_zstd_tchar(u_char c)
{
    if ((c >= '0' && c <= '9') || ((c | 0x20) >= 'a' && (c | 0x20) <= 'z')) {
        return 1;
    }

    switch (c) {
    case '!': case '#': case '$': case '%': case '&': case '\'': case '*':
    case '+': case '-': case '.': case '^': case '_': case '`': case '|':
    case '~':
        return 1;
    }

    return 0;
}


static ngx_inline u_char *
ngx_http_zstd_skip_ows(u_char *p, u_char *last)
{
    while (p < last && (*p == ' ' || *p == '\t')) {
        p++;
    }

    return p;
}


static ngx_inline u_char *
ngx_http_zstd_skip_quoted(u_char *p, u_char *last)
{
    for (p++; p < last; p++) {

        if (*p == '\\') {
            if (++p == last) {
                break;
            }

            continue;
        }

        if (*p == '"') {
            return p + 1;
        }
    }

    return last;
}


static ngx_inline u_char *
ngx_http_zstd_skip_element(u_char *p, u_char *last)
{
    while (p < last && *p != ',') {

        if (*p == '"') {
            p = ngx_http_zstd_skip_quoted(p, last);
            continue;
        }

        p++;
    }

    return p;
}


static ngx_inline ngx_int_t
ngx_http_zstd_parse_q(u_char *p, u_char *last)
{
    ngx_int_t  q, scale;

    if (p == last || (*p != '0' && *p != '1')) {
        return NGX_ERROR;
    }

    q = (*p++ - '0') * 1000;

    if (p == last) {
        return q;
    }

    if (*p++ != '.') {
        return NGX_ERROR;
    }

    for (scale = 100; p < last; p++, scale /= 10) {
        if (scale == 0 || *p < '0' || *p > '9') {
            return NGX_ERROR;
        }

        q += (*p - '0') * scale;
    }

    return (q > 1000) ? NGX_ERROR : q;
}


static void
ngx_http_zstd_parse_ae_value(u_char *p, u_char *last, ngx_http_zstd_ae_t *ae)
{
    size_t       len, plen;
    u_char      *name, *pname, *value;
    ngx_int_t    q, *coding;
    ngx_uint_t   nq, bad, quoted;

    while (p < last) {

        if (*p == ' ' || *p == '\t' || *p == ',') {
            p++;
            continue;
        }

        name = p;

        while (p < last && ngx_http_zstd_tchar(*p)) {
            p++;
        }

        len = p - name;
        p = ngx_http_zstd_skip_ows(p, last);

        if (len == 0 || (p < last && *p != ';' && *p != ',')) {
            p = ngx_http_zstd_skip_element(p, last);
            continue;
        }

        q = 1000;
        nq = 0;
        bad = 0;

        while (p < last && *p == ';') {

            p = ngx_http_zstd_skip_ows(p + 1, last);

            if (p == last || *p == ';' || *p == ',') {
                continue;
            }

            pname = p;

            while (p < last && ngx_http_zstd_tchar(*p)) {
                p++;
            }

            plen = p - pname;

            if (plen == 0 || p == last || *p != '=') {
                bad = 1;
                break;
            }

            value = ++p;
            quoted = 0;

            if (p < last && *p == '"') {
                p = ngx_http_zstd_skip_quoted(p, last);
                quoted = 1;

            } else {
                while (p < last && ngx_http_zstd_tchar(*p)) {
                    p++;
                }
            }

            if (plen == 1 && (*pname == 'q' || *pname == 'Q')) {
                nq++;
                q = quoted ? NGX_ERROR : ngx_http_zstd_parse_q(value, p);
            }

            p = ngx_http_zstd_skip_ows(p, last);

            if (q == NGX_ERROR || (p < last && *p != ';' && *p != ',')) {
                bad = 1;
                break;
            }
        }

        if (bad) {
            p = ngx_http_zstd_skip_element(p, last);
        }

        if (bad || nq > 1) {
            q = 0;
        }

        coding = NULL;

        switch (len) {

        case 2:
            if (ngx_strncasecmp(name, (u_char *) "br", 2) == 0) {
                coding = &ae->br;
            }
            break;

        case 3:
            if (ngx_strncasecmp(name, (u_char *) "dcz", 3) == 0) {
                coding = &ae->dcz;
            }
            break;

        case 4:
            if (ngx_strncasecmp(name, (u_char *) "zstd", 4) == 0) {
                coding = &ae->zstd;

            } else if (ngx_strncasecmp(name, (u_char *) "gzip", 4) == 0) {
                coding = &ae->gzip;
            }
            break;

        case 6:
            if (ngx_strncasecmp(name, (u_char *) "x-gzip", 6) == 0) {
                coding = &ae->gzip;
            }
            break;
        }

        if (coding != NULL && *coding == NGX_HTTP_ZSTD_Q_UNSET) {
            *coding = q;
        }
    }
}


static void
ngx_http_zstd_parse_ae(ngx_http_request_t *r, ngx_http_zstd_ae_t *ae)
{
    ngx_uint_t        i;
    ngx_list_part_t  *part;
    ngx_table_elt_t  *h;

    ae->zstd = NGX_HTTP_ZSTD_Q_UNSET;
    ae->dcz = NGX_HTTP_ZSTD_Q_UNSET;
    ae->br = NGX_HTTP_ZSTD_Q_UNSET;
    ae->gzip = NGX_HTTP_ZSTD_Q_UNSET;

    part = &r->headers_in.headers.part;
    h = part->elts;

    for (i = 0; /* void */ ; i++) {

        if (i >= part->nelts) {
            if (part->next == NULL) {
                break;
            }

            part = part->next;
            h = part->elts;
            i = 0;
        }

        if (h[i].hash == 0
            || h[i].key.len != sizeof("Accept-Encoding") - 1
            || ngx_strncasecmp(h[i].key.data, (u_char *) "Accept-Encoding",
                               sizeof("Accept-Encoding") - 1)
               != 0)
        {
            continue;
        }

        ngx_http_zstd_parse_ae_value(h[i].value.data,
                                     h[i].value.data + h[i].value.len, ae);
    }

    if (ae->zstd == NGX_HTTP_ZSTD_Q_UNSET) {
        ae->zstd = 0;
    }

    if (ae->dcz == NGX_HTTP_ZSTD_Q_UNSET) {
        ae->dcz = 0;
    }

    if (ae->br == NGX_HTTP_ZSTD_Q_UNSET) {
        ae->br = 0;
    }

    if (ae->gzip == NGX_HTTP_ZSTD_Q_UNSET) {
        ae->gzip = 0;
    }
}


static ngx_int_t
ngx_http_zstd_accepted(ngx_http_request_t *r)
{
    ngx_http_zstd_ae_t  ae;

    if (r != r->main) {
        return NGX_DECLINED;
    }

    ngx_http_zstd_parse_ae(r, &ae);

    if (ae.zstd == 0 || ae.br > ae.zstd || ae.gzip > ae.zstd) {
        return NGX_DECLINED;
    }

    return NGX_OK;
}


static ngx_uint_t
ngx_http_zstd_has_vary(ngx_http_request_t *r, ngx_str_t *name)
{
    u_char           *p, *last, *start, *end;
    ngx_uint_t        i;
    ngx_list_part_t  *part;
    ngx_table_elt_t  *h;

    part = &r->headers_out.headers.part;
    h = part->elts;

    for (i = 0; /* void */ ; i++) {

        if (i >= part->nelts) {
            if (part->next == NULL) {
                break;
            }

            part = part->next;
            h = part->elts;
            i = 0;
        }

        if (h[i].hash == 0
            || h[i].key.len != sizeof("Vary") - 1
            || ngx_strncasecmp(h[i].key.data, (u_char *) "Vary",
                               sizeof("Vary") - 1)
               != 0)
        {
            continue;
        }

        p = h[i].value.data;
        last = p + h[i].value.len;

        while (p < last) {

            if (*p == ' ' || *p == '\t' || *p == ',') {
                p++;
                continue;
            }

            start = p;

            while (p < last && *p != ',') {
                p++;
            }

            for (end = p; end[-1] == ' ' || end[-1] == '\t'; end--) {
                /* void */
            }

            if ((end - start == 1 && *start == '*')
                || ((size_t) (end - start) == name->len
                    && ngx_strncasecmp(start, name->data, name->len) == 0))
            {
                return 1;
            }
        }
    }

    return 0;
}


static ngx_int_t
ngx_http_zstd_vary(ngx_http_request_t *r)
{
    ngx_table_elt_t           *h;
    ngx_http_core_loc_conf_t  *clcf;

    static ngx_str_t  accept_encoding = ngx_string("Accept-Encoding");

    r->gzip_vary = 1;

    clcf = ngx_http_get_module_loc_conf(r, ngx_http_core_module);

    if (clcf->gzip_vary) {
        return NGX_OK;
    }

    if (ngx_http_zstd_has_vary(r, &accept_encoding)) {
        return NGX_OK;
    }

    h = ngx_list_push(&r->headers_out.headers);
    if (h == NULL) {
        return NGX_ERROR;
    }

    h->hash = 1;
#if (nginx_version >= 1023000)
    h->next = NULL;
#endif
    ngx_str_set(&h->key, "Vary");
    ngx_str_set(&h->value, "Accept-Encoding");

    return NGX_OK;
}


#endif /* _NGX_HTTP_ZSTD_COMMON_H_INCLUDED_ */
