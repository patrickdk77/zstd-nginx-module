
/*
 * Copyright (C) Alex Zhang
 */


#include <ngx_config.h>
#include <ngx_core.h>
#include <ngx_http.h>

#define ZSTD_STATIC_LINKING_ONLY
#include <zstd.h>

#include <ngx_http_zstd_common.h>


#define NGX_HTTP_ZSTD_LEVEL_UNSET           NGX_MAX_INT_T_VALUE

#define NGX_HTTP_ZSTD_WINDOW_LOG_MAX        23
#define NGX_HTTP_ZSTD_HASH_LOG_MAX          22
#define NGX_HTTP_ZSTD_CHAIN_LOG_MAX         24

#define NGX_HTTP_ZSTD_DICT_MAX_SIZE         (100 * 1024 * 1024)

#define NGX_HTTP_ZSTD_DCZ_HASH_LEN          32
#define NGX_HTTP_ZSTD_DCZ_ZST_LEVEL         12


typedef struct {
    ngx_str_t                    file;
    ngx_str_t                    data;
    ngx_str_t                    etag;
    ngx_str_t                    zst;
    ngx_str_t                    zst_etag;
    ngx_str_t                    br;
    ngx_str_t                    br_etag;
    u_char                       hash[NGX_HTTP_ZSTD_DCZ_HASH_LEN];
} ngx_http_zstd_dcz_dict_t;


typedef struct {
    ngx_array_t                  dcz_dicts;
} ngx_http_zstd_main_conf_t;


typedef struct {
    ngx_flag_t                   enable;
    ngx_flag_t                   dcz;
    ngx_int_t                    level;
    ssize_t                      min_length;
    size_t                       target_cblock_size;

    ngx_hash_t                   types;

    ngx_bufs_t                   bufs;

    ngx_array_t                 *types_keys;
    ngx_array_t                 *bypass;

    ngx_str_t                    dcz_uri;

    ngx_http_zstd_dcz_dict_t    *dcz_dict;
} ngx_http_zstd_loc_conf_t;


typedef struct {
    ngx_chain_t                 *in;
    ngx_chain_t                 *free;
    ngx_chain_t                 *busy;
    ngx_chain_t                 *out;
    ngx_chain_t                **last_out;

    ngx_buf_t                   *in_buf;
    ngx_buf_t                   *out_buf;
    ngx_int_t                    bufs;

    ZSTD_inBuffer                buffer_in;
    ZSTD_outBuffer               buffer_out;

    ZSTD_CCtx                   *cctx;

    ngx_http_request_t          *request;

    off_t                        length;
    off_t                        bytes_in;
    off_t                        bytes_out;

    unsigned                     last:1;
    unsigned                     flush:1;
    unsigned                     done:1;
    unsigned                     failed:1;
    unsigned                     nomem:1;
} ngx_http_zstd_ctx_t;


typedef struct {
    ngx_conf_post_handler_pt  post_handler;
} ngx_http_zstd_comp_level_bounds_t;


static ngx_http_output_header_filter_pt  ngx_http_next_header_filter;
static ngx_http_output_body_filter_pt  ngx_http_next_body_filter;

static ngx_str_t  ngx_http_zstd_ratio = ngx_string("zstd_ratio");


static ngx_int_t ngx_http_zstd_header_filter(ngx_http_request_t *r);
static ngx_int_t ngx_http_zstd_body_filter(ngx_http_request_t *r,
    ngx_chain_t *in);
static ngx_int_t ngx_http_zstd_filter_add_data(ngx_http_request_t *r,
    ngx_http_zstd_ctx_t *ctx);
static ngx_int_t ngx_http_zstd_filter_get_buf(ngx_http_request_t *r,
    ngx_http_zstd_ctx_t *ctx);
static ngx_int_t ngx_http_zstd_filter_start(ngx_http_request_t *r,
    ngx_http_zstd_ctx_t *ctx);
static ngx_int_t ngx_http_zstd_filter_compress(ngx_http_request_t *r,
    ngx_http_zstd_ctx_t *ctx);
static ngx_int_t ngx_http_zstd_filter_out(ngx_http_request_t *r,
    ngx_http_zstd_ctx_t *ctx, ngx_buf_t *b);
static void ngx_http_zstd_filter_free_cctx(void *data);
static ngx_int_t ngx_http_zstd_ok(ngx_http_request_t *r);
static ngx_uint_t ngx_http_zstd_dcz_serves(ngx_http_zstd_loc_conf_t *zlcf);
static ngx_int_t ngx_http_zstd_dcz_dictionary_handler(ngx_http_request_t *r);
static ngx_int_t ngx_http_zstd_preconfiguration(ngx_conf_t *cf);
static ngx_int_t ngx_http_zstd_filter_init(ngx_conf_t *cf);
static void *ngx_http_zstd_create_main_conf(ngx_conf_t *cf);
static char *ngx_http_zstd_read_file(ngx_conf_t *cf, char *directive,
    ngx_str_t *file, ngx_str_t *data, ngx_uint_t optional);
static void *ngx_http_zstd_create_loc_conf(ngx_conf_t *cf);
static char *ngx_http_zstd_merge_loc_conf(ngx_conf_t *cf, void *parent,
    void *child);
static ngx_int_t ngx_http_zstd_add_variables(ngx_conf_t *cf);
static ngx_int_t ngx_http_zstd_ratio_variable(ngx_http_request_t *r,
    ngx_http_variable_value_t *vv, uintptr_t data);
static char *ngx_http_zstd_comp_level(ngx_conf_t *cf, void *post, void *data);
static char *ngx_http_zstd_target_cblock_size(ngx_conf_t *cf, void *post,
    void *data);
static char *ngx_http_zstd_dcz_uri(ngx_conf_t *cf, void *post, void *data);
static char *ngx_http_zstd_dcz_dictionary(ngx_conf_t *cf, ngx_command_t *cmd,
    void *conf);
static ngx_int_t ngx_http_zstd_dcz_compress(ngx_conf_t *cf,
    ngx_http_zstd_dcz_dict_t *dict);
static ngx_int_t ngx_http_zstd_dcz_etag(ngx_conf_t *cf, ngx_str_t *raw,
    ngx_str_t *body, ngx_str_t *etag);
static ngx_uint_t ngx_http_zstd_dcz_name_hash(ngx_str_t *name, u_char *hash);
static ngx_uint_t ngx_http_zstd_hex_digit(u_char c);
static void ngx_http_zstd_dcz_log_dicts(ngx_conf_t *cf);
static char *ngx_http_zstd_dict_file(ngx_conf_t *cf, ngx_command_t *cmd,
    void *conf);
static char *ngx_conf_zstd_set_num_slot_with_negatives(ngx_conf_t *cf, ngx_command_t *cmd, void *conf);


static ngx_http_zstd_comp_level_bounds_t  ngx_http_zstd_comp_level_bounds = {
    ngx_http_zstd_comp_level
};

static ngx_conf_post_handler_pt  ngx_http_zstd_target_cblock_size_p =
    ngx_http_zstd_target_cblock_size;

static ngx_conf_post_handler_pt  ngx_http_zstd_dcz_uri_p =
    ngx_http_zstd_dcz_uri;


static ngx_command_t  ngx_http_zstd_filter_commands[] = {

    { ngx_string("zstd"),
      NGX_HTTP_MAIN_CONF|NGX_HTTP_SRV_CONF|NGX_HTTP_LOC_CONF|NGX_HTTP_LIF_CONF
      |NGX_CONF_FLAG,
      ngx_conf_set_flag_slot,
      NGX_HTTP_LOC_CONF_OFFSET,
      offsetof(ngx_http_zstd_loc_conf_t, enable),
      NULL },

    { ngx_string("zstd_comp_level"),
      NGX_HTTP_MAIN_CONF|NGX_HTTP_SRV_CONF|NGX_HTTP_LOC_CONF|NGX_CONF_TAKE1,
      ngx_conf_zstd_set_num_slot_with_negatives,
      NGX_HTTP_LOC_CONF_OFFSET,
      offsetof(ngx_http_zstd_loc_conf_t, level),
      &ngx_http_zstd_comp_level_bounds },

    { ngx_string("zstd_types"),
      NGX_HTTP_MAIN_CONF|NGX_HTTP_SRV_CONF|NGX_HTTP_LOC_CONF|NGX_CONF_1MORE,
      ngx_http_types_slot,
      NGX_HTTP_LOC_CONF_OFFSET,
      offsetof(ngx_http_zstd_loc_conf_t, types_keys),
      &ngx_http_html_default_types[0] },

    { ngx_string("zstd_buffers"),
      NGX_HTTP_MAIN_CONF|NGX_HTTP_SRV_CONF|NGX_HTTP_LOC_CONF|NGX_CONF_TAKE2,
      ngx_conf_set_bufs_slot,
      NGX_HTTP_LOC_CONF_OFFSET,
      offsetof(ngx_http_zstd_loc_conf_t, bufs),
      NULL },

    { ngx_string("zstd_min_length"),
      NGX_HTTP_MAIN_CONF|NGX_HTTP_SRV_CONF|NGX_HTTP_LOC_CONF|NGX_CONF_TAKE1,
      ngx_conf_set_size_slot,
      NGX_HTTP_LOC_CONF_OFFSET,
      offsetof(ngx_http_zstd_loc_conf_t, min_length),
      NULL },

    { ngx_string("zstd_bypass"),
      NGX_HTTP_MAIN_CONF|NGX_HTTP_SRV_CONF|NGX_HTTP_LOC_CONF|NGX_CONF_1MORE,
      ngx_http_set_predicate_slot,
      NGX_HTTP_LOC_CONF_OFFSET,
      offsetof(ngx_http_zstd_loc_conf_t, bypass),
      NULL },

    { ngx_string("zstd_target_cblock_size"),
      NGX_HTTP_MAIN_CONF|NGX_HTTP_SRV_CONF|NGX_HTTP_LOC_CONF|NGX_CONF_TAKE1,
      ngx_conf_set_size_slot,
      NGX_HTTP_LOC_CONF_OFFSET,
      offsetof(ngx_http_zstd_loc_conf_t, target_cblock_size),
      &ngx_http_zstd_target_cblock_size_p },

    { ngx_string("zstd_dict_file"),
      NGX_HTTP_MAIN_CONF|NGX_CONF_TAKE1,
      ngx_http_zstd_dict_file,
      0,
      0,
      NULL },

    { ngx_string("zstd_dcz"),
      NGX_HTTP_MAIN_CONF|NGX_HTTP_SRV_CONF|NGX_HTTP_LOC_CONF|NGX_CONF_FLAG,
      ngx_conf_set_flag_slot,
      NGX_HTTP_LOC_CONF_OFFSET,
      offsetof(ngx_http_zstd_loc_conf_t, dcz),
      NULL },

    { ngx_string("zstd_dcz_dictionary_uri"),
      NGX_HTTP_MAIN_CONF|NGX_HTTP_SRV_CONF|NGX_CONF_TAKE1,
      ngx_conf_set_str_slot,
      NGX_HTTP_LOC_CONF_OFFSET,
      offsetof(ngx_http_zstd_loc_conf_t, dcz_uri),
      &ngx_http_zstd_dcz_uri_p },

    { ngx_string("zstd_dcz_dictionary"),
      NGX_HTTP_MAIN_CONF|NGX_HTTP_SRV_CONF|NGX_CONF_TAKE1,
      ngx_http_zstd_dcz_dictionary,
      NGX_HTTP_LOC_CONF_OFFSET,
      0,
      NULL },

    ngx_null_command
};


static ngx_http_module_t  ngx_http_zstd_filter_module_ctx = {
    ngx_http_zstd_preconfiguration,         /* preconfiguration */
    ngx_http_zstd_filter_init,              /* postconfiguration */

    ngx_http_zstd_create_main_conf,         /* create main configuration */
    NULL,                                   /* init main configuration */

    NULL,                                   /* create server configuration */
    NULL,                                   /* merge server configuration */

    ngx_http_zstd_create_loc_conf,          /* create location configuration */
    ngx_http_zstd_merge_loc_conf,           /* merge location configuration */
};


ngx_module_t  ngx_http_zstd_filter_module = {
    NGX_MODULE_V1,
    &ngx_http_zstd_filter_module_ctx,       /* module context */
    ngx_http_zstd_filter_commands,          /* module directives */
    NGX_HTTP_MODULE,                        /* module type */
    NULL,                                   /* init master */
    NULL,                                   /* init module */
    NULL,                                   /* init process */
    NULL,                                   /* init thread */
    NULL,                                   /* exit thread */
    NULL,                                   /* exit process */
    NULL,                                   /* exit master */
    NGX_MODULE_V1_PADDING
};


static ngx_int_t
ngx_http_zstd_header_filter(ngx_http_request_t *r)
{
    ngx_table_elt_t           *h;
    ngx_http_zstd_loc_conf_t  *zlcf;
    ngx_http_zstd_ctx_t       *ctx;

    zlcf = ngx_http_get_module_loc_conf(r, ngx_http_zstd_filter_module);

    if (!zlcf->enable
        || (r->headers_out.status != NGX_HTTP_OK
            && r->headers_out.status != NGX_HTTP_FORBIDDEN
            && r->headers_out.status != NGX_HTTP_NOT_FOUND)
       || (r->headers_out.content_encoding
           && r->headers_out.content_encoding->value.len)
       || (r->headers_out.content_length_n != -1
           && r->headers_out.content_length_n < zlcf->min_length)
       || ngx_http_test_content_type(r, &zlcf->types) == NULL
       || r->header_only
       || r != r->main)
    {
        return ngx_http_next_header_filter(r);
    }

    if (ngx_http_zstd_vary(r) != NGX_OK) {
        return NGX_ERROR;
    }

    switch (ngx_http_test_predicates(r, zlcf->bypass)) {

    case NGX_ERROR:
        return NGX_ERROR;

    case NGX_DECLINED:
        return ngx_http_next_header_filter(r);

    default: /* NGX_OK */
        break;
    }

    if (ngx_http_zstd_ok(r) != NGX_OK) {
        return ngx_http_next_header_filter(r);
    }

    ctx = ngx_pcalloc(r->pool, sizeof(ngx_http_zstd_ctx_t));
    if (ctx == NULL) {
        return NGX_ERROR;
    }

    ngx_http_set_ctx(r, ctx, ngx_http_zstd_filter_module);

    ctx->request = r;
    ctx->last_out = &ctx->out;
    ctx->length = r->headers_out.content_length_n;

    h = ngx_list_push(&r->headers_out.headers);
    if (h == NULL) {
        return NGX_ERROR;
    }

    h->hash = 1;
#if (nginx_version >= 1023000)
    h->next = NULL;
#endif
    ngx_str_set(&h->key, "Content-Encoding");
    ngx_str_set(&h->value, "zstd");
    r->headers_out.content_encoding = h;

    r->main_filter_need_in_memory = 1;

    ngx_http_clear_content_length(r);
    ngx_http_clear_accept_ranges(r);
    ngx_http_weak_etag(r);

    return ngx_http_next_header_filter(r);
}


static ngx_int_t
ngx_http_zstd_body_filter(ngx_http_request_t *r, ngx_chain_t *in)
{
    ngx_int_t             rc;
    ngx_uint_t            flush;
    ngx_chain_t          *cl;
    ngx_http_zstd_ctx_t  *ctx;

    ctx = ngx_http_get_module_ctx(r, ngx_http_zstd_filter_module);

    if (ctx == NULL || ctx->done || r->header_only) {
        return ngx_http_next_body_filter(r, in);
    }

    ngx_log_debug0(NGX_LOG_DEBUG_HTTP, r->connection->log, 0,
                   "http zstd filter");

    if (ctx->cctx == NULL) {
        if (ngx_http_zstd_filter_start(r, ctx) != NGX_OK) {
            goto failed;
        }
    }

    if (in) {
        if (ngx_chain_add_copy(r->pool, &ctx->in, in) != NGX_OK) {
            goto failed;
        }

        r->connection->buffered |= NGX_HTTP_GZIP_BUFFERED;
    }

    if (ctx->nomem) {

        /* flush busy buffers */

        if (ngx_http_next_body_filter(r, NULL) == NGX_ERROR) {
            goto failed;
        }

        cl = NULL;

        ngx_chain_update_chains(r->pool, &ctx->free, &ctx->busy, &cl,
                                (ngx_buf_tag_t) &ngx_http_zstd_filter_module);

        flush = 0;
        ctx->nomem = 0;

    } else {
        flush = ctx->busy ? 1 : 0;
    }

    for ( ;; ) {

        /* cycle while we can write to a client */

        for ( ;; ) {

            rc = ngx_http_zstd_filter_add_data(r, ctx);

            if (rc == NGX_DECLINED) {
                break;
            }

            if (rc == NGX_AGAIN) {
                continue;
            }

            rc = ngx_http_zstd_filter_get_buf(r, ctx);

            if (rc == NGX_ERROR) {
                goto failed;
            }

            if (rc == NGX_DECLINED) {
                break;
            }

            rc = ngx_http_zstd_filter_compress(r, ctx);

            if (rc == NGX_ERROR) {
                goto failed;
            }

            if (rc == NGX_OK) {
                break;
            }

            /* rc == NGX_AGAIN */
        }

        if (ctx->out == NULL && !flush) {
            return ctx->busy ? NGX_AGAIN : NGX_OK;
        }

        rc = ngx_http_next_body_filter(r, ctx->out);

        if (rc == NGX_ERROR) {
            goto failed;
        }

        ngx_chain_update_chains(r->pool, &ctx->free, &ctx->busy, &ctx->out,
                                (ngx_buf_tag_t) &ngx_http_zstd_filter_module);

        ctx->last_out = &ctx->out;
        ctx->nomem = 0;
        flush = 0;

        if (ctx->done) {
            return rc;
        }
    }

failed:

    ctx->done = 1;
    ctx->failed = 1;

    ngx_http_zstd_filter_free_cctx(ctx);

    return NGX_ERROR;
}


static ngx_int_t
ngx_http_zstd_filter_compress(ngx_http_request_t *r, ngx_http_zstd_ctx_t *ctx)
{
    size_t              rc, pos_in, pos_out;
    ngx_buf_t          *b;
    ZSTD_EndDirective   mode;

    if (ctx->last) {
        mode = ZSTD_e_end;

    } else if (ctx->flush) {
        mode = ZSTD_e_flush;

    } else {
        mode = ZSTD_e_continue;
    }

    ngx_log_debug7(NGX_LOG_DEBUG_HTTP, r->connection->log, 0,
                   "zstd compress in: src:%p pos:%uz size:%uz "
                   "dst:%p pos:%uz size:%uz mode:%d",
                   ctx->buffer_in.src, ctx->buffer_in.pos, ctx->buffer_in.size,
                   ctx->buffer_out.dst, ctx->buffer_out.pos,
                   ctx->buffer_out.size, (int) mode);

    pos_in = ctx->buffer_in.pos;
    pos_out = ctx->buffer_out.pos;

    rc = ZSTD_compressStream2(ctx->cctx, &ctx->buffer_out, &ctx->buffer_in,
                              mode);

    if (ZSTD_isError(rc)) {
        ngx_log_error(NGX_LOG_ALERT, r->connection->log, 0,
                      "ZSTD_compressStream2() failed: %s",
                      ZSTD_getErrorName(rc));

        return NGX_ERROR;
    }

    ngx_log_debug3(NGX_LOG_DEBUG_HTTP, r->connection->log, 0,
                   "zstd compress out: pos:%uz pos:%uz rc:%uz",
                   ctx->buffer_in.pos, ctx->buffer_out.pos, rc);

    if (ctx->buffer_in.pos != pos_in) {
        ctx->in_buf->pos += ctx->buffer_in.pos - pos_in;
    }

    if (ctx->buffer_out.pos != pos_out) {
        ctx->out_buf->last += ctx->buffer_out.pos - pos_out;

    } else if (ctx->buffer_in.pos == pos_in
               && (mode == ZSTD_e_continue || rc != 0))
    {
        ngx_log_error(NGX_LOG_ALERT, r->connection->log, 0,
                      "ZSTD_compressStream2() made no progress");

        return NGX_ERROR;
    }

    if (mode == ZSTD_e_continue || rc != 0) {

        if (ctx->buffer_out.pos < ctx->buffer_out.size) {
            return NGX_AGAIN;
        }

        /* the output buffer is full */

        if (ngx_http_zstd_filter_out(r, ctx, ctx->out_buf) != NGX_OK) {
            return NGX_ERROR;
        }

        ngx_memzero(&ctx->buffer_out, sizeof(ZSTD_outBuffer));

        return NGX_AGAIN;
    }

    /* the flush or the end of the frame is complete */

    b = ctx->out_buf;

    if (b->last == b->pos) {
        b = ngx_calloc_buf(r->pool);
        if (b == NULL) {
            return NGX_ERROR;
        }

    } else {
        ngx_memzero(&ctx->buffer_out, sizeof(ZSTD_outBuffer));
    }

    if (mode == ZSTD_e_end) {
        b->last_buf = 1;
        ctx->done = 1;

        ngx_http_zstd_filter_free_cctx(ctx);

    } else {
        b->flush = 1;
        ctx->flush = 0;
    }

    r->connection->buffered &= ~NGX_HTTP_GZIP_BUFFERED;

    if (ngx_http_zstd_filter_out(r, ctx, b) != NGX_OK) {
        return NGX_ERROR;
    }

    return NGX_OK;
}


static ngx_int_t
ngx_http_zstd_filter_add_data(ngx_http_request_t *r, ngx_http_zstd_ctx_t *ctx)
{
    ngx_chain_t  *cl;

    if (ctx->buffer_in.pos < ctx->buffer_in.size || ctx->flush || ctx->last) {
        return NGX_OK;
    }

    ngx_log_debug1(NGX_LOG_DEBUG_HTTP, r->connection->log, 0,
                   "zstd in: %p", ctx->in);

    if (ctx->in == NULL) {
        return NGX_DECLINED;
    }

    cl = ctx->in;
    ctx->in_buf = cl->buf;
    ctx->in = cl->next;

    ngx_free_chain(r->pool, cl);

    ctx->buffer_in.src = ctx->in_buf->pos;
    ctx->buffer_in.pos = 0;
    ctx->buffer_in.size = ctx->in_buf->last - ctx->in_buf->pos;

    ctx->bytes_in += ctx->buffer_in.size;

    if (ctx->in_buf->last_buf) {
        ctx->last = 1;

    } else if (ctx->in_buf->flush) {
        ctx->flush = 1;

    } else if (ctx->buffer_in.size == 0) {
        return NGX_AGAIN;
    }

    return NGX_OK;
}


static ngx_int_t
ngx_http_zstd_filter_get_buf(ngx_http_request_t *r, ngx_http_zstd_ctx_t *ctx)
{
    ngx_chain_t               *cl;
    ngx_http_zstd_loc_conf_t  *zlcf;

    if (ctx->buffer_out.pos < ctx->buffer_out.size) {
        return NGX_OK;
    }

    zlcf = ngx_http_get_module_loc_conf(r, ngx_http_zstd_filter_module);

    if (ctx->free) {
        cl = ctx->free;
        ctx->free = ctx->free->next;
        ctx->out_buf = cl->buf;
        ngx_free_chain(r->pool, cl);

        ctx->out_buf->flush = 0;
        ctx->out_buf->last_buf = 0;

    } else if (ctx->bufs < zlcf->bufs.num) {
        ctx->out_buf = ngx_create_temp_buf(r->pool, zlcf->bufs.size);
        if (ctx->out_buf == NULL) {
            return NGX_ERROR;
        }

        ctx->out_buf->tag = (ngx_buf_tag_t) &ngx_http_zstd_filter_module;
        ctx->out_buf->recycled = 1;
        ctx->bufs++;

    } else {
        ctx->nomem = 1;
        return NGX_DECLINED;
    }

    ctx->buffer_out.dst = ctx->out_buf->pos;
    ctx->buffer_out.pos = 0;
    ctx->buffer_out.size = ctx->out_buf->end - ctx->out_buf->start;

    return NGX_OK;
}


static ngx_int_t
ngx_http_zstd_filter_start(ngx_http_request_t *r, ngx_http_zstd_ctx_t *ctx)
{
    size_t                     rc;
    ngx_pool_cleanup_t        *cln;
    ngx_http_zstd_loc_conf_t  *zlcf;

    zlcf = ngx_http_get_module_loc_conf(r, ngx_http_zstd_filter_module);

    cln = ngx_pool_cleanup_add(r->pool, 0);
    if (cln == NULL) {
        return NGX_ERROR;
    }

    ctx->cctx = ZSTD_createCCtx();
    if (ctx->cctx == NULL) {
        ngx_log_error(NGX_LOG_ALERT, r->connection->log, 0,
                      "ZSTD_createCCtx() failed");
        return NGX_ERROR;
    }

    cln->handler = ngx_http_zstd_filter_free_cctx;
    cln->data = ctx;

    rc = ZSTD_CCtx_setParameter(ctx->cctx, ZSTD_c_compressionLevel,
                                (int) zlcf->level);
    if (ZSTD_isError(rc)) {
        ngx_log_error(NGX_LOG_ALERT, r->connection->log, 0,
                      "ZSTD_CCtx_setParameter(ZSTD_c_compressionLevel) "
                      "failed: %s", ZSTD_getErrorName(rc));
        return NGX_ERROR;
    }

    /* no level up to 19 needs a larger window or CCtx than level 19 */

    if (zlcf->level > 19) {
        rc = ZSTD_CCtx_setParameter(ctx->cctx, ZSTD_c_windowLog,
                                    NGX_HTTP_ZSTD_WINDOW_LOG_MAX);
        if (ZSTD_isError(rc)) {
            ngx_log_error(NGX_LOG_ALERT, r->connection->log, 0,
                          "ZSTD_CCtx_setParameter(ZSTD_c_windowLog) "
                          "failed: %s", ZSTD_getErrorName(rc));
            return NGX_ERROR;
        }

        rc = ZSTD_CCtx_setParameter(ctx->cctx, ZSTD_c_hashLog,
                                    NGX_HTTP_ZSTD_HASH_LOG_MAX);
        if (ZSTD_isError(rc)) {
            ngx_log_error(NGX_LOG_ALERT, r->connection->log, 0,
                          "ZSTD_CCtx_setParameter(ZSTD_c_hashLog) "
                          "failed: %s", ZSTD_getErrorName(rc));
            return NGX_ERROR;
        }

        rc = ZSTD_CCtx_setParameter(ctx->cctx, ZSTD_c_chainLog,
                                    NGX_HTTP_ZSTD_CHAIN_LOG_MAX);
        if (ZSTD_isError(rc)) {
            ngx_log_error(NGX_LOG_ALERT, r->connection->log, 0,
                          "ZSTD_CCtx_setParameter(ZSTD_c_chainLog) "
                          "failed: %s", ZSTD_getErrorName(rc));
            return NGX_ERROR;
        }
    }

#if (ZSTD_VERSION_NUMBER >= 10506)

    if (zlcf->target_cblock_size) {
        rc = ZSTD_CCtx_setParameter(ctx->cctx, ZSTD_c_targetCBlockSize,
                                    (int) zlcf->target_cblock_size);
        if (ZSTD_isError(rc)) {
            ngx_log_error(NGX_LOG_ALERT, r->connection->log, 0,
                          "ZSTD_CCtx_setParameter(ZSTD_c_targetCBlockSize) "
                          "failed: %s", ZSTD_getErrorName(rc));
            return NGX_ERROR;
        }
    }

#endif

    if (ctx->length >= 0) {
        rc = ZSTD_CCtx_setPledgedSrcSize(ctx->cctx,
                                         (unsigned long long) ctx->length);
        if (ZSTD_isError(rc)) {
            ngx_log_error(NGX_LOG_ALERT, r->connection->log, 0,
                          "ZSTD_CCtx_setPledgedSrcSize() failed: %s",
                          ZSTD_getErrorName(rc));
            return NGX_ERROR;
        }
    }

    return NGX_OK;
}


static ngx_int_t
ngx_http_zstd_filter_out(ngx_http_request_t *r, ngx_http_zstd_ctx_t *ctx,
    ngx_buf_t *b)
{
    ngx_chain_t  *cl;

    cl = ngx_alloc_chain_link(r->pool);
    if (cl == NULL) {
        return NGX_ERROR;
    }

    cl->buf = b;
    cl->next = NULL;

    *ctx->last_out = cl;
    ctx->last_out = &cl->next;

    ctx->bytes_out += b->last - b->pos;

    return NGX_OK;
}


static void
ngx_http_zstd_filter_free_cctx(void *data)
{
    ngx_http_zstd_ctx_t *ctx = data;

    size_t  rc;

    if (ctx->cctx == NULL) {
        return;
    }

    ngx_log_debug1(NGX_LOG_DEBUG_HTTP, ctx->request->connection->log, 0,
                   "zstd free: %p", ctx->cctx);

    rc = ZSTD_freeCCtx(ctx->cctx);
    ctx->cctx = NULL;

    if (ZSTD_isError(rc)) {
        ngx_log_error(NGX_LOG_ALERT, ctx->request->connection->log, 0,
                      "ZSTD_freeCCtx() failed: %s", ZSTD_getErrorName(rc));
    }
}


static ngx_int_t
ngx_http_zstd_ok(ngx_http_request_t *r)
{
    if (ngx_http_zstd_accepted(r) != NGX_OK) {
        return NGX_DECLINED;
    }

    r->gzip_tested = 1;
    r->gzip_ok = 0;

    return NGX_OK;
}


static ngx_uint_t
ngx_http_zstd_dcz_serves(ngx_http_zstd_loc_conf_t *zlcf)
{
    return zlcf->enable && zlcf->dcz && zlcf->dcz_dict != NULL;
}


static ngx_int_t
ngx_http_zstd_dcz_dictionary_handler(ngx_http_request_t *r)
{
    ngx_int_t                  rc;
    ngx_buf_t                 *b;
    ngx_str_t                 *body, *etag, encoding;
    ngx_chain_t                out;
    ngx_table_elt_t           *h;
#if (nginx_version < 1023000)
    ngx_table_elt_t          **ccp;
#endif
    ngx_http_zstd_ae_t         ae;
    ngx_http_zstd_dcz_dict_t  *dict;
    ngx_http_zstd_loc_conf_t  *zlcf;

    zlcf = ngx_http_get_module_loc_conf(r, ngx_http_zstd_filter_module);

    if (r->uri.len != zlcf->dcz_uri.len
        || r->internal
        || !ngx_http_zstd_dcz_serves(zlcf)
        || ngx_strncmp(r->uri.data, zlcf->dcz_uri.data, r->uri.len) != 0)
    {
        return NGX_DECLINED;
    }

    if (!(r->method & (NGX_HTTP_GET|NGX_HTTP_HEAD))) {
        return NGX_HTTP_NOT_ALLOWED;
    }

    rc = ngx_http_discard_request_body(r);
    if (rc != NGX_OK) {
        return rc;
    }

    dict = zlcf->dcz_dict;

    ngx_http_zstd_parse_ae(r, &ae);

    if (dict->br.len && ae.br > 0 && ae.br >= ae.zstd) {
        body = &dict->br;
        etag = &dict->br_etag;
        ngx_str_set(&encoding, "br");

    } else if (ae.zstd > 0) {
        body = &dict->zst;
        etag = &dict->zst_etag;
        ngx_str_set(&encoding, "zstd");

    } else {
        body = &dict->data;
        etag = &dict->etag;
        ngx_str_null(&encoding);
    }

    r->headers_out.status = NGX_HTTP_OK;
    r->headers_out.content_length_n = body->len;

    ngx_str_set(&r->headers_out.content_type, "application/octet-stream");
    r->headers_out.content_type_len = r->headers_out.content_type.len;
    r->headers_out.content_type_lowcase = NULL;

    if (encoding.len) {
        h = ngx_list_push(&r->headers_out.headers);
        if (h == NULL) {
            return NGX_HTTP_INTERNAL_SERVER_ERROR;
        }

        h->hash = 1;
#if (nginx_version >= 1023000)
        h->next = NULL;
#endif
        ngx_str_set(&h->key, "Content-Encoding");
        h->value = encoding;
        r->headers_out.content_encoding = h;
    }

    if (ngx_http_zstd_vary(r) != NGX_OK) {
        return NGX_HTTP_INTERNAL_SERVER_ERROR;
    }

    h = ngx_list_push(&r->headers_out.headers);
    if (h == NULL) {
        return NGX_HTTP_INTERNAL_SERVER_ERROR;
    }

    h->hash = 1;
#if (nginx_version >= 1023000)
    h->next = NULL;
#endif
    ngx_str_set(&h->key, "ETag");
    h->value = *etag;
    r->headers_out.etag = h;

    h = ngx_list_push(&r->headers_out.headers);
    if (h == NULL) {
        return NGX_HTTP_INTERNAL_SERVER_ERROR;
    }

    h->hash = 1;
#if (nginx_version >= 1023000)
    h->next = NULL;
#endif
    ngx_str_set(&h->key, "Use-As-Dictionary");
    ngx_str_set(&h->value, "match=\"/*\"");

    h = ngx_list_push(&r->headers_out.headers);
    if (h == NULL) {
        return NGX_HTTP_INTERNAL_SERVER_ERROR;
    }

    h->hash = 1;
    ngx_str_set(&h->key, "Cache-Control");
    ngx_str_set(&h->value, "public, max-age=31536000");

#if (nginx_version >= 1023000)

    h->next = NULL;
    r->headers_out.cache_control = h;

#else

    if (ngx_array_init(&r->headers_out.cache_control, r->pool, 1,
                       sizeof(ngx_table_elt_t *))
        != NGX_OK)
    {
        return NGX_HTTP_INTERNAL_SERVER_ERROR;
    }

    ccp = ngx_array_push(&r->headers_out.cache_control);
    if (ccp == NULL) {
        return NGX_HTTP_INTERNAL_SERVER_ERROR;
    }

    *ccp = h;

#endif

    r->allow_ranges = 1;

    b = ngx_calloc_buf(r->pool);
    if (b == NULL) {
        return NGX_HTTP_INTERNAL_SERVER_ERROR;
    }

    rc = ngx_http_send_header(r);

    if (rc == NGX_ERROR || rc > NGX_OK || r->header_only) {
        ngx_http_finalize_request(r, rc);
        return NGX_DONE;
    }

    b->pos = body->data;
    b->last = body->data + body->len;
    b->memory = 1;
    b->last_buf = 1;
    b->last_in_chain = 1;

    out.buf = b;
    out.next = NULL;

    ngx_http_finalize_request(r, ngx_http_output_filter(r, &out));

    return NGX_DONE;
}


static void *
ngx_http_zstd_create_main_conf(ngx_conf_t *cf)
{
    ngx_http_zstd_main_conf_t  *zmcf;

    zmcf = ngx_pcalloc(cf->pool, sizeof(ngx_http_zstd_main_conf_t));
    if (zmcf == NULL) {
        return NULL;
    }

    if (ngx_array_init(&zmcf->dcz_dicts, cf->pool, 4,
                       sizeof(ngx_http_zstd_dcz_dict_t *))
        != NGX_OK)
    {
        return NULL;
    }

    return zmcf;
}


static char *
ngx_http_zstd_read_file(ngx_conf_t *cf, char *directive, ngx_str_t *file,
    ngx_str_t *data, ngx_uint_t optional)
{
    off_t             size;
    char             *rv;
    u_char           *p, *last;
    ssize_t           n;
    ngx_fd_t          fd;
    ngx_file_info_t   fi;

    fd = ngx_open_file(file->data, NGX_FILE_RDONLY|NGX_FILE_NONBLOCK,
                       NGX_FILE_OPEN, 0);

    if (fd == NGX_INVALID_FILE) {
        if (optional && ngx_errno == NGX_ENOENT) {
            return NGX_CONF_OK;
        }

        ngx_conf_log_error(NGX_LOG_EMERG, cf, ngx_errno,
                           ngx_open_file_n " \"%V\" failed", file);
        return NGX_CONF_ERROR;
    }

    rv = NGX_CONF_ERROR;

    if (ngx_fd_info(fd, &fi) == NGX_FILE_ERROR) {
        ngx_conf_log_error(NGX_LOG_EMERG, cf, ngx_errno,
                           ngx_fd_info_n " \"%V\" failed", file);
        goto close;
    }

    if (!ngx_is_file(&fi)) {
        ngx_conf_log_error(NGX_LOG_EMERG, cf, 0,
                           "%s \"%V\" is not a regular file",
                           directive, file);
        goto close;
    }

    size = ngx_file_size(&fi);

    if (size == 0) {
        ngx_conf_log_error(NGX_LOG_EMERG, cf, 0,
                           "%s \"%V\" is empty", directive, file);
        goto close;
    }

    if (size > NGX_HTTP_ZSTD_DICT_MAX_SIZE) {
        ngx_conf_log_error(NGX_LOG_EMERG, cf, 0,
                           "%s \"%V\" is larger than %d bytes",
                           directive, file, NGX_HTTP_ZSTD_DICT_MAX_SIZE);
        goto close;
    }

    data->len = (size_t) size;

    data->data = ngx_pnalloc(cf->pool, data->len);
    if (data->data == NULL) {
        goto close;
    }

    last = data->data + data->len;

    for (p = data->data; p < last; p += n) {

        n = ngx_read_fd(fd, p, last - p);

        if (n == -1) {
            if (ngx_errno == NGX_EINTR) {
                n = 0;
                continue;
            }

            ngx_conf_log_error(NGX_LOG_EMERG, cf, ngx_errno,
                               ngx_read_fd_n " \"%V\" failed", file);
            goto close;
        }

        if (n == 0) {
            ngx_conf_log_error(NGX_LOG_EMERG, cf, 0,
                               "%s \"%V\" ended after %uz of %uz bytes",
                               directive, file, (size_t) (p - data->data),
                               data->len);
            goto close;
        }
    }

    rv = NGX_CONF_OK;

close:

    if (ngx_close_file(fd) == NGX_FILE_ERROR) {
        ngx_conf_log_error(NGX_LOG_ALERT, cf, ngx_errno,
                           ngx_close_file_n " \"%V\" failed", file);
    }

    return rv;
}


static void *
ngx_http_zstd_create_loc_conf(ngx_conf_t *cf)
{
    ngx_http_zstd_loc_conf_t  *conf;

    conf = ngx_pcalloc(cf->pool, sizeof(ngx_http_zstd_loc_conf_t));
    if (conf == NULL) {
        return NULL;
    }

    /*
     * set by ngx_pcalloc():
     *
     *    conf->bufs.num = 0;
     *    conf->types = { NULL };
     *    conf->types_keys = NULL;
     *    conf->dcz_uri = { 0, NULL };
     */

    conf->enable = NGX_CONF_UNSET;
    conf->dcz = NGX_CONF_UNSET;
    conf->dcz_dict = NGX_CONF_UNSET_PTR;
    conf->level = NGX_HTTP_ZSTD_LEVEL_UNSET;
    conf->min_length = NGX_CONF_UNSET;
    conf->target_cblock_size = NGX_CONF_UNSET_SIZE;
    conf->bypass = NGX_CONF_UNSET_PTR;

    return conf;
}


static char *
ngx_http_zstd_merge_loc_conf(ngx_conf_t *cf, void *parent, void *child)
{
    ngx_http_zstd_loc_conf_t *prev = parent;
    ngx_http_zstd_loc_conf_t *conf = child;

    ngx_conf_merge_value(conf->enable, prev->enable, 0);
    ngx_conf_merge_value(conf->dcz, prev->dcz, 1);
    ngx_conf_merge_str_value(conf->dcz_uri, prev->dcz_uri,
                             "/zstd-dcz-dictionary");
    ngx_conf_merge_ptr_value(conf->dcz_dict, prev->dcz_dict, NULL);

    if (conf->level == NGX_HTTP_ZSTD_LEVEL_UNSET) {
        conf->level = (prev->level == NGX_HTTP_ZSTD_LEVEL_UNSET)
                      ? 1 : prev->level;
    }

    ngx_conf_merge_value(conf->min_length, prev->min_length, 20);
    ngx_conf_merge_size_value(conf->target_cblock_size,
                              prev->target_cblock_size, 0);
    ngx_conf_merge_ptr_value(conf->bypass, prev->bypass, NULL);

    if (ngx_http_merge_types(cf, &conf->types_keys, &conf->types,
                             &prev->types_keys, &prev->types,
                             ngx_http_html_default_types))
    {
        return NGX_CONF_ERROR;
    }

    ngx_conf_merge_bufs_value(conf->bufs, prev->bufs,
                              (128 * 1024) / ngx_pagesize, ngx_pagesize);

    return NGX_CONF_OK;
}


static ngx_int_t
ngx_http_zstd_preconfiguration(ngx_conf_t *cf)
{
#if (NGX_HTTP_ZSTD_SHARED_LIB)

    if (ZSTD_versionNumber() / 100 != ZSTD_VERSION_NUMBER / 100) {
        ngx_conf_log_error(NGX_LOG_EMERG, cf, 0,
                           "ngx_http_zstd_filter_module was built with "
                           "libzstd " ZSTD_VERSION_STRING " and cannot use "
                           "the loaded libzstd %s, rebuild the module",
                           ZSTD_versionString());
        return NGX_ERROR;
    }

#endif

    return ngx_http_zstd_add_variables(cf);
}


static ngx_int_t
ngx_http_zstd_filter_init(ngx_conf_t *cf)
{
    ngx_uint_t                   s;
    ngx_http_phase_t            *ph;
    ngx_http_handler_pt         *h;
    ngx_http_zstd_loc_conf_t    *zlcf;
    ngx_http_core_srv_conf_t   **cscfp;
    ngx_http_core_main_conf_t   *cmcf;

    cmcf = ngx_http_conf_get_module_main_conf(cf, ngx_http_core_module);
    cscfp = cmcf->servers.elts;

    for (s = 0; s < cmcf->servers.nelts; s++) {
        zlcf = cscfp[s]->ctx->loc_conf[ngx_http_zstd_filter_module.ctx_index];

        if (ngx_http_zstd_dcz_serves(zlcf)) {
            break;
        }
    }

    if (s < cmcf->servers.nelts) {
        ph = &cmcf->phases[NGX_HTTP_SERVER_REWRITE_PHASE];

        h = ngx_array_push(&ph->handlers);
        if (h == NULL) {
            return NGX_ERROR;
        }

        *h = ngx_http_zstd_dcz_dictionary_handler;
    }

    ngx_http_zstd_dcz_log_dicts(cf);

    ngx_http_next_header_filter = ngx_http_top_header_filter;
    ngx_http_top_header_filter = ngx_http_zstd_header_filter;

    ngx_http_next_body_filter = ngx_http_top_body_filter;
    ngx_http_top_body_filter = ngx_http_zstd_body_filter;

    return NGX_OK;
}


static ngx_int_t
ngx_http_zstd_add_variables(ngx_conf_t *cf)
{
    ngx_http_variable_t  *v;

    v = ngx_http_add_variable(cf, &ngx_http_zstd_ratio,
                              NGX_HTTP_VAR_NOCACHEABLE);
    if (v == NULL) {
        return NGX_ERROR;
    }

    v->get_handler = ngx_http_zstd_ratio_variable;

    return NGX_OK;
}


static ngx_int_t
ngx_http_zstd_ratio_variable(ngx_http_request_t *r,
    ngx_http_variable_value_t *vv, uintptr_t data)
{
    off_t                 ratio_int, ratio_frac;
    ngx_http_zstd_ctx_t  *ctx;

    ctx = ngx_http_get_module_ctx(r, ngx_http_zstd_filter_module);
    if (ctx == NULL || !ctx->done || ctx->failed || ctx->bytes_out == 0) {
        vv->not_found = 1;
        return NGX_OK;
    }

    vv->data = ngx_pnalloc(r->pool, NGX_OFF_T_LEN + 4);
    if (vv->data == NULL) {
        return NGX_ERROR;
    }

    ratio_int = ctx->bytes_in / ctx->bytes_out;
    ratio_frac = ctx->bytes_in * 1000 / ctx->bytes_out % 1000;

    vv->len = ngx_sprintf(vv->data, "%O.%03O", ratio_int, ratio_frac)
              - vv->data;

    vv->valid = 1;
    vv->no_cacheable = 1;

    return NGX_OK;
}


static char *
ngx_http_zstd_comp_level(ngx_conf_t *cf, void *post, void *data)
{
    ngx_int_t  *np = data;

    if (*np == 0 || *np < (ngx_int_t)ZSTD_minCLevel() || *np > ZSTD_maxCLevel()) {
        ngx_conf_log_error(NGX_LOG_EMERG, cf, 0,
                           "zstd compress level must between %i and %i excluding 0",
                           (ngx_int_t)ZSTD_minCLevel(), ZSTD_maxCLevel());

        return NGX_CONF_ERROR;
    }

    return NGX_CONF_OK;
}


static char *
ngx_http_zstd_target_cblock_size(ngx_conf_t *cf, void *post, void *data)
{
    size_t  *sp = data;

#if (ZSTD_VERSION_NUMBER >= 10506)

    ZSTD_bounds  bounds;

    if (*sp == 0) {
        return NGX_CONF_OK;
    }

    bounds = ZSTD_cParam_getBounds(ZSTD_c_targetCBlockSize);

    if (ZSTD_isError(bounds.error)) {
        ngx_conf_log_error(NGX_LOG_EMERG, cf, 0,
                           "the loaded libzstd %s does not support "
                           "\"zstd_target_cblock_size\"",
                           ZSTD_versionString());
        return NGX_CONF_ERROR;
    }

    if (*sp < (size_t) bounds.lowerBound || *sp > (size_t) bounds.upperBound) {
        ngx_conf_log_error(NGX_LOG_EMERG, cf, 0,
                           "\"zstd_target_cblock_size\" must be 0 or "
                           "between %d and %d",
                           bounds.lowerBound, bounds.upperBound);
        return NGX_CONF_ERROR;
    }

    return NGX_CONF_OK;

#else

    if (*sp == 0) {
        return NGX_CONF_OK;
    }

    ngx_conf_log_error(NGX_LOG_EMERG, cf, 0,
                       "\"zstd_target_cblock_size\" needs libzstd 1.5.6 or "
                       "newer, the module was built with libzstd "
                       ZSTD_VERSION_STRING);
    return NGX_CONF_ERROR;

#endif
}


static char *
ngx_http_zstd_dcz_uri(ngx_conf_t *cf, void *post, void *data)
{
    ngx_str_t  *uri = data;

    u_char  *p, *q, *last;

    if (uri->len == 0 || uri->data[0] != '/') {
        return "must start with \"/\"";
    }

    if (uri->len == 1) {
        return "must not be \"/\"";
    }

    last = uri->data + uri->len;

    for (p = uri->data; p < last; p++) {

        if ((*p >= '0' && *p <= '9')
            || ((*p | 0x20) >= 'a' && (*p | 0x20) <= 'z'))
        {
            continue;
        }

        switch (*p) {
        case '/': case '-': case '.': case '_': case '~': case '!': case '$':
        case '&': case '\'': case '(': case ')': case '*': case '+': case ',':
        case ';': case '=': case ':': case '@':
            continue;
        }

        return "has a character that a URI path cannot carry unencoded";
    }

    /* r->uri is normalized, so any other form never matches */

    for (p = uri->data; p < last; p = q) {

        for (q = p + 1; q < last && *q != '/'; q++) {
            /* void */
        }

        if ((q - p == 1 && q < last)
            || (q - p == 2 && p[1] == '.')
            || (q - p == 3 && p[1] == '.' && p[2] == '.'))
        {
            return "must be a normalized path without \"//\", \"/./\", "
                   "\"/../\" or a trailing \"/.\" or \"/..\"";
        }
    }

    return NGX_CONF_OK;
}


static char *
ngx_http_zstd_dcz_dictionary(ngx_conf_t *cf, ngx_command_t *cmd, void *conf)
{
    ngx_http_zstd_loc_conf_t *zlcf = conf;

    u_char                      hash[NGX_HTTP_ZSTD_DCZ_HASH_LEN];
    u_char                     *p, *real;
    ngx_str_t                  *value, name, resolved, br;
    ngx_uint_t                  i, n;
    ngx_http_zstd_dcz_dict_t   *dict, **dp;
    ngx_http_zstd_main_conf_t  *zmcf;
#if (NGX_HAVE_MAX_PATH)
    u_char                      buffer[NGX_MAX_PATH];
#endif

    if (zlcf->dcz_dict != NGX_CONF_UNSET_PTR) {
        return "is duplicate";
    }

    value = cf->args->elts;

    name = value[1];

    if (ngx_conf_full_name(cf->cycle, &name, 1) != NGX_OK) {
        return NGX_CONF_ERROR;
    }

    n = ngx_http_zstd_dcz_name_hash(&name, hash);

    if (n > 1) {
        ngx_conf_log_error(NGX_LOG_EMERG, cf, 0,
                           "zstd_dcz_dictionary \"%V\" has more than one run "
                           "of 64 hex digits in its name, it must have "
                           "exactly one, the SHA-256 of the file", &name);
        return NGX_CONF_ERROR;
    }

    if (n == 0) {

#if (NGX_HAVE_MAX_PATH)
        real = buffer;
#else
        real = NULL;
#endif

        real = ngx_realpath(name.data, real);

        if (real == NULL) {
            ngx_conf_log_error(NGX_LOG_EMERG, cf, ngx_errno,
                               ngx_realpath_n " \"%V\" failed", &name);
            return NGX_CONF_ERROR;
        }

        resolved.len = ngx_strlen(real);
        resolved.data = ngx_pnalloc(cf->pool, resolved.len + 1);

        if (resolved.data != NULL) {
            ngx_memcpy(resolved.data, real, resolved.len + 1);
        }

#if !(NGX_HAVE_MAX_PATH)
        ngx_free(real);
#endif

        if (resolved.data == NULL) {
            return NGX_CONF_ERROR;
        }

        n = ngx_http_zstd_dcz_name_hash(&resolved, hash);

        if (n != 1) {
            ngx_conf_log_error(NGX_LOG_EMERG, cf, 0,
                               "zstd_dcz_dictionary \"%V\" resolves to "
                               "\"%V\", whose name must have exactly one run "
                               "of 64 hex digits, the SHA-256 of the file",
                               &name, &resolved);
            return NGX_CONF_ERROR;
        }

        name = resolved;
    }

    zmcf = ngx_http_conf_get_module_main_conf(cf, ngx_http_zstd_filter_module);

    dp = zmcf->dcz_dicts.elts;

    for (i = 0; i < zmcf->dcz_dicts.nelts; i++) {
        if (dp[i]->file.len == name.len
            && ngx_strncmp(dp[i]->file.data, name.data, name.len) == 0)
        {
            zlcf->dcz_dict = dp[i];
            return NGX_CONF_OK;
        }
    }

    dict = ngx_pcalloc(cf->pool, sizeof(ngx_http_zstd_dcz_dict_t));
    if (dict == NULL) {
        return NGX_CONF_ERROR;
    }

    dict->file = name;
    ngx_memcpy(dict->hash, hash, NGX_HTTP_ZSTD_DCZ_HASH_LEN);

    if (ngx_http_zstd_read_file(cf, "zstd_dcz_dictionary", &dict->file,
                                &dict->data, 0)
        != NGX_CONF_OK)
    {
        return NGX_CONF_ERROR;
    }

    dict->etag.len = sizeof("\"0123456789abcdef\"") - 1;
    dict->etag.data = ngx_pnalloc(cf->pool, dict->etag.len);
    if (dict->etag.data == NULL) {
        return NGX_CONF_ERROR;
    }

    p = dict->etag.data;
    *p++ = '"';
    p = ngx_hex_dump(p, hash, (dict->etag.len - 2) / 2);
    *p = '"';

    if (ngx_http_zstd_dcz_compress(cf, dict) != NGX_OK) {
        return NGX_CONF_ERROR;
    }

    br.len = dict->file.len + sizeof(".br") - 1;
    br.data = ngx_pnalloc(cf->pool, br.len + 1);
    if (br.data == NULL) {
        return NGX_CONF_ERROR;
    }

    ngx_memcpy(ngx_cpymem(br.data, dict->file.data, dict->file.len), ".br",
               sizeof(".br"));

    if (ngx_http_zstd_read_file(cf, "zstd_dcz_dictionary", &br, &dict->br, 1)
        != NGX_CONF_OK)
    {
        return NGX_CONF_ERROR;
    }

    if (dict->br.len
        && ngx_http_zstd_dcz_etag(cf, &dict->etag, &dict->br, &dict->br_etag)
           != NGX_OK)
    {
        return NGX_CONF_ERROR;
    }

    dp = ngx_array_push(&zmcf->dcz_dicts);
    if (dp == NULL) {
        return NGX_CONF_ERROR;
    }

    *dp = dict;
    zlcf->dcz_dict = dict;

    return NGX_CONF_OK;
}


static ngx_int_t
ngx_http_zstd_dcz_compress(ngx_conf_t *cf, ngx_http_zstd_dcz_dict_t *dict)
{
    u_char     *buf;
    size_t      rc, size;
    ZSTD_CCtx  *cctx;

    size = ZSTD_compressBound(dict->data.len);

    buf = ngx_alloc(size, cf->log);
    if (buf == NULL) {
        return NGX_ERROR;
    }

    cctx = ZSTD_createCCtx();
    if (cctx == NULL) {
        ngx_conf_log_error(NGX_LOG_EMERG, cf, 0, "ZSTD_createCCtx() failed");
        ngx_free(buf);
        return NGX_ERROR;
    }

    rc = ZSTD_CCtx_setParameter(cctx, ZSTD_c_compressionLevel,
                                NGX_HTTP_ZSTD_DCZ_ZST_LEVEL);

    if (!ZSTD_isError(rc)) {
        rc = ZSTD_CCtx_setParameter(cctx, ZSTD_c_checksumFlag, 1);
    }

    if (!ZSTD_isError(rc)) {
        rc = ZSTD_compress2(cctx, buf, size, dict->data.data, dict->data.len);
    }

    ZSTD_freeCCtx(cctx);

    if (ZSTD_isError(rc)) {
        ngx_conf_log_error(NGX_LOG_EMERG, cf, 0,
                           "zstd_dcz_dictionary \"%V\" could not be "
                           "compressed: %s", &dict->file,
                           ZSTD_getErrorName(rc));
        ngx_free(buf);
        return NGX_ERROR;
    }

    dict->zst.len = rc;
    dict->zst.data = ngx_pnalloc(cf->pool, rc);

    if (dict->zst.data != NULL) {
        ngx_memcpy(dict->zst.data, buf, rc);
    }

    ngx_free(buf);

    if (dict->zst.data == NULL) {
        return NGX_ERROR;
    }

    return ngx_http_zstd_dcz_etag(cf, &dict->etag, &dict->zst,
                                  &dict->zst_etag);
}


static ngx_int_t
ngx_http_zstd_dcz_etag(ngx_conf_t *cf, ngx_str_t *raw, ngx_str_t *body,
    ngx_str_t *etag)
{
    etag->len = sizeof("\"0123456789abcdef-01234567\"") - 1;
    etag->data = ngx_pnalloc(cf->pool, etag->len);
    if (etag->data == NULL) {
        return NGX_ERROR;
    }

    ngx_sprintf(etag->data, "%*s-%08xD\"", raw->len - 1, raw->data,
                ngx_crc32_long(body->data, body->len));

    return NGX_OK;
}


static ngx_uint_t
ngx_http_zstd_dcz_name_hash(ngx_str_t *name, u_char *hash)
{
    u_char      *p, *start, *last, *run;
    ngx_uint_t   i, n;

    last = name->data + name->len;

    for (start = last; start > name->data; start--) {
        if (ngx_path_separator(start[-1])) {
            break;
        }
    }

    n = 0;
    run = NULL;

    for (p = start; p < last; /* void */) {

        if (!ngx_http_zstd_hex_digit(*p)) {
            p++;
            continue;
        }

        start = p;

        while (p < last && ngx_http_zstd_hex_digit(*p)) {
            p++;
        }

        if (p - start == 2 * NGX_HTTP_ZSTD_DCZ_HASH_LEN) {
            run = start;
            n++;
        }
    }

    if (n != 1) {
        return n;
    }

    for (i = 0; i < NGX_HTTP_ZSTD_DCZ_HASH_LEN; i++) {
        hash[i] = (u_char) ngx_hextoi(&run[2 * i], 2);
    }

    return 1;
}


static ngx_uint_t
ngx_http_zstd_hex_digit(u_char c)
{
    return (c >= '0' && c <= '9') || ((c | 0x20) >= 'a' && (c | 0x20) <= 'f');
}


static void
ngx_http_zstd_dcz_log_dicts(ngx_conf_t *cf)
{
    u_char                       hex[2 * NGX_HTTP_ZSTD_DCZ_HASH_LEN];
    ngx_uint_t                   i;
    ngx_http_zstd_dcz_dict_t   **dp;
    ngx_http_zstd_main_conf_t   *zmcf;

    zmcf = ngx_http_conf_get_module_main_conf(cf, ngx_http_zstd_filter_module);

    dp = zmcf->dcz_dicts.elts;

    for (i = 0; i < zmcf->dcz_dicts.nelts; i++) {

        ngx_hex_dump(hex, dp[i]->hash, NGX_HTTP_ZSTD_DCZ_HASH_LEN);

        if (dp[i]->br.len == 0) {
            ngx_log_error(NGX_LOG_NOTICE, cf->log, 0,
                          "zstd_dcz_dictionary \"%V\": %uz bytes, "
                          "SHA-256 %*s",
                          &dp[i]->file, dp[i]->data.len, sizeof(hex), hex);
            continue;
        }

        ngx_log_error(NGX_LOG_NOTICE, cf->log, 0,
                      "zstd_dcz_dictionary \"%V\": %uz bytes, SHA-256 %*s, "
                      "br copy \"%V.br\" of %uz bytes",
                      &dp[i]->file, dp[i]->data.len, sizeof(hex), hex,
                      &dp[i]->file, dp[i]->br.len);
    }
}


static char *
ngx_conf_zstd_set_num_slot_with_negatives(ngx_conf_t *cf, ngx_command_t *cmd, void *conf)
{
    char  *p = conf;

    ngx_int_t        *np;
    ngx_str_t        *value;
    ngx_conf_post_t  *post;


    np = (ngx_int_t *) (p + cmd->offset);

    if (*np != NGX_HTTP_ZSTD_LEVEL_UNSET) {
        return "is duplicate";
    }

    value = cf->args->elts;

    if (*(value[1].data) == '-') {
        // Parse ignoring the leading '-' character
        *np = ngx_atoi(value[1].data + 1, value[1].len - 1);

        // NGX_ERROR is -1 so we need to check for that before making the parsed
        // result negative
        if (*np == NGX_ERROR) {
            return "invalid number";
        }

        *np = -*np;
    } else {
        *np = ngx_atoi(value[1].data, value[1].len);

        if (*np == NGX_ERROR) {
            return "invalid number";
        }
    }

    if (cmd->post) {
        post = cmd->post;
        return post->post_handler(cf, post, np);
    }

    return NGX_CONF_OK;
}


static char *
ngx_http_zstd_dict_file(ngx_conf_t *cf, ngx_command_t *cmd, void *conf)
{
    return "is removed because browsers cannot decode zstd responses made "
           "with a dictionary, use zstd_dcz_dictionary";
}
