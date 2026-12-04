# Name
zstd-nginx-module - Nginx module for the [Zstandard compression](https://facebook.github.io/zstd/).

# Table of Contents

* [Name](#name)
* [Status](#status)
* [Synopsis](#synopsis)
* [Installation](#installation)
  * [Module order next to ngx_brotli](#module-order-next-to-ngx_brotli)
* [Content negotiation](#content-negotiation)
* [Directives](#directives)
  * [ngx_http_zstd_filter_module](#ngx_http_zstd_filter_module)
    * [zstd](#zstd)
    * [zstd_comp_level](#zstd_comp_level)
    * [zstd_min_length](#zstd_min_length)
    * [zstd_types](#zstd_types)
    * [zstd_buffers](#zstd_buffers)
    * [zstd_bypass](#zstd_bypass)
    * [zstd_target_cblock_size](#zstd_target_cblock_size)
    * [zstd_dcz](#zstd_dcz)
    * [zstd_dcz_offer](#zstd_dcz_offer)
    * [zstd_dcz_dictionary_uri](#zstd_dcz_dictionary_uri)
    * [zstd_dcz_dictionary](#zstd_dcz_dictionary)
    * [zstd_dict_file (removed)](#zstd_dict_file-removed)
  * [ngx_http_zstd_static_module](#ngx_http_zstd_static_module)
    * [zstd_static](#zstd_static)
* [Dictionary compression (dcz)](#dictionary-compression-dcz)
  * [Shared caches and CDNs](#shared-caches-and-cdns)
  * [How it works](#how-it-works)
  * [The dictionary file](#the-dictionary-file)
  * [The dictionary URI](#the-dictionary-uri)
  * [Memory with a dictionary](#memory-with-a-dictionary)
  * [What it saves](#what-it-saves)
  * [Other modules and other dictionaries](#other-modules-and-other-dictionaries)
* [Variables](#variables)
  * [ngx_http_zstd_filter_module](#ngx_http_zstd_filter_module)
    * [$zstd_ratio](#$zstd_ratio)
* [Tests](#tests)
* [Author](#author)

# Status

This Nginx module is currently considered experimental. Issues and PRs are welcome if you encounter any problems.

# Synopsis

```nginx

server {
    listen 127.0.0.1:8080;
    server_name localhost;

    location / {
        # enable zstd compression
        zstd on;
        zstd_min_length 256; # no less than 256 bytes
        zstd_comp_level 3; # set the level to 3

        proxy_pass http://127.0.0.1:8000;
    }
}

server {
    listen 127.0.0.1:8081;
    server_name localhost;

    location / {
        zstd_static on;
        root html;
    }
}
```

# Installation

To use theses modules, configure your nginx branch with `--add-module=/path/to/zstd-nginx-module`. Several points should be taken care of.

* `--add-dynamic-module=/path/to/zstd-nginx-module` builds both modules as dynamic modules instead, one `.so` file each. Load them in the main context of nginx.conf:

  ```nginx
  load_module modules/ngx_http_zstd_filter_module.so;
  load_module modules/ngx_http_zstd_static_module.so;
  ```

* The filter module needs libzstd 1.4.0 or newer, with its headers. Without it configure stops with "requires the ZStandard library 1.4.0 or newer". The static module does not use libzstd. nginx's gzip module is not required.
* configure looks for libzstd where the compiler finds it by default. To use another copy, set the environment variables `ZSTD_INC` to the directory that holds `zstd.h` and `ZSTD_LIB` to the directory that holds the library. When the module links `libzstd.so` from `ZSTD_LIB`, that directory goes into the run path of the nginx binary or the module.
* A static build tries `libzstd.a` first and then `libzstd.so`. A dynamic build tries `libzstd.so` first, because distribution builds of `libzstd.a` are not compiled with `-fPIC` and cannot be linked into a module.
* Rebuild the module after every libzstd upgrade. The filter uses parts of the libzstd API that may change between releases, and configure warns about that when it links `libzstd.so`. Such a build refuses a libzstd whose major or minor version differs from the one it was built with. `nginx -t` then fails and nginx does not start, with a message that ends in "rebuild the module". A new patch release passes, so a security update does not stop nginx. A module linked with `libzstd.a` carries its own copy of libzstd and gets libzstd fixes only when you rebuild it.

## Module order next to ngx_brotli

When the zstd and brotli filters are both on, the one that runs first decides. If it compresses the response, the other sees Content-Encoding set and leaves the response alone. zstd_static and brotli_static work the same way for precompressed files.

Static builds order themselves. In either configure order the zstd filter runs before the brotli filter and the gzip filter, and zstd_static runs before brotli_static and gzip_static. So `Accept-Encoding: br, zstd` gets zstd, and a higher q for br still gets br (see [Content negotiation](#content-negotiation)).

Dynamic builds follow the order of the `load_module` lines, and the module loaded last runs first. Put the zstd lines after brotli's, or brotli wins `br, zstd`:

```nginx
load_module modules/ngx_http_brotli_filter_module.so;
load_module modules/ngx_http_brotli_static_module.so;
load_module modules/ngx_http_zstd_filter_module.so;
load_module modules/ngx_http_zstd_static_module.so;
```

With the zstd modules built into nginx and ngx_brotli loaded with `load_module`, brotli runs first whatever the order of the lines.

# Content negotiation

Both modules read every Accept-Encoding line of a request and honour their q-values (RFC 9110, section 12.5.3). They choose zstd when the client gives it a q above 0 and gives neither br nor gzip (or x-gzip) a higher q. A tie goes to zstd. `zstd;q=0` refuses zstd, and `*` never selects it.

When br or gzip has the higher q, zstd steps aside and leaves the response to ngx_brotli or nginx's gzip module. It steps aside even where neither of them is on, and the response then goes out uncompressed. For example, `Accept-Encoding: gzip;q=1, zstd;q=0.5` gets an identity response from a location with `zstd on` and gzip off.

The filter sends `Vary: Accept-Encoding` on every response it would compress for a client that accepts zstd, whether or not this client does. The identity response carries it too, so a shared cache never hands a zstd response to a client without zstd. `gzip_vary` is not needed. When `gzip_vary` is on, nginx writes that line itself and the module adds none. The module also adds nothing when a Vary header already names Accept-Encoding, for example one set with `add_header`. zstd_static in "on" mode does the same whenever the `.zst` file exists. Where dcz applies, the line also names Available-Dictionary (see [How it works](#how-it-works)).

# Directives

## ngx_http_zstd_filter_module

The `ngx_http_zstd_filter_module` module is a filter that compresses responses using the _"zstd"_ method. This often helps to reduce the size of transmitted data by half or even more.

It compresses responses to main requests with status 200, 403 or 404, whose type is in `zstd_types`, that are at least `zstd_min_length` long and that have no Content-Encoding yet. A compressed response loses its Content-Length and Accept-Ranges, and its ETag becomes weak.

### zstd

**Syntax:** *zstd on | off;*  
**Default:** *zstd off;*  
**Context:** *http, server, location, if in location*

Enables or disables zstd compression for response. Where zstd is on and the server has a dcz dictionary file, dcz is on too unless `zstd_dcz off` is set (see [zstd_dcz](#zstd_dcz)).

### zstd_comp_level

**Syntax:** *zstd_comp_level level;*  
**Default:** *zstd_comp_level 1;*  
**Context:** *http, server, location*

Sets a zstd compression level of a response. Acceptable values are in the range from `ZSTD_minCLevel()` to `ZSTD_maxCLevel()`, except 0. With libzstd 1.5.7 that is -131072 to 22. Negative levels are faster and compress less.

When the response has a Content-Length, libzstd sizes its window and match tables to the body and writes the size into the frame header. For a body of unknown length a higher level needs more memory per response. With libzstd 1.5.7 the compression context takes about 1.4 MB at level 1 and 94 MB at level 19. The module frees it when the frame ends. With a dcz dictionary file the numbers differ, see [Memory with a dictionary](#memory-with-a-dictionary).

Levels 20 to 22 search deeper than level 19 but use level 19's window and match table sizes, so they need no more memory than level 19, with or without a dictionary. For zstd that window is 8 MiB. Chrome and Firefox refuse zstd responses that need a window larger than 8 MiB.

### zstd_min_length

**Syntax:** *zstd_min_length length;*  
**Default:** *zstd_min_length 20;*  
**Context:** *http, server, location*

Sets the minimum length of a response that will be compressed by zstd. The length is determined only from the `Content-Length` response header field. A response without one, such as a chunked response from an upstream, is compressed whatever its size.

### zstd_types

**Syntax:** *zstd_types mime-type ...;*  
**Default:** *zstd_types text/html;*  
**Context:** *http, server, location*

Enables zstd of responses for the specified MIME types in addition to `text/html`. The special value `*` matches any MIME type.

### zstd_buffers

**Syntax:** *zstd_buffers number size;*  
**Default:** *zstd_buffers 32 4k | 16 8k;*  
**Context:** *http, server, location*

Sets the number and size of buffers used to compress a response. By default the buffer size is equal to one memory page. This is either 4K or 8K, depending on a platform.

### zstd_bypass

**Syntax:** *zstd_bypass string ...;*  
**Default:** *-*  
**Context:** *http, server, location*

Leaves a response uncompressed when at least one of the values is not empty and not "0", the same rule as `proxy_no_cache`. The check runs after the status, type and length checks, so a bypassed response still carries `Vary: Accept-Encoding`.

zstd_bypass acts on the zstd filter only. zstd_static ignores it, and nginx's gzip or ngx_brotli may still compress a bypassed response. Turn them off in the same place if they must not.

The module does not add the request header or cookie that a value reads to Vary. Add it with `add_header`. Otherwise a shared cache may give the compressed copy to a request that zstd_bypass should have left alone, or the other way round:

```nginx
location /account/ {
    zstd on;
    zstd_bypass $cookie_session;
    add_header Vary Cookie;
}
```

zstd_bypass exists for BREACH. That attack works on any compressed HTTPS response that holds a secret, such as a CSRF token, next to text the attacker chooses, such as a search term echoed back. When the attacker's text repeats part of the secret, the response compresses a little better. An attacker who can make the victim's browser send many such requests and can see the size of each encrypted response learns the secret a few characters at a time. gzip and brotli leak the same way.

The real fix belongs in the application. Mask the secret in every response, so its bytes differ each time, as Rails and Django do with their CSRF tokens. Set session cookies with SameSite, so that a request started by another site does not carry them. zstd_bypass is the opt-out for responses that cannot do either.

### zstd_target_cblock_size

**Syntax:** *zstd_target_cblock_size size;*  
**Default:** *zstd_target_cblock_size 0;*  
**Context:** *http, server, location*

Asks libzstd to cut the compressed output into blocks of about this size. A client decodes a block only once all of it has arrived, and a zstd block can hold up to 128 KB of input. Smaller blocks let a browser read the top of a page sooner, for example the stylesheet links in its head.

0 turns this off and leaves the block size to libzstd. Any other value needs a module built against libzstd 1.5.6 or newer, or the configuration does not load. nginx checks the value against the range that the loaded libzstd reports, which is 1340 to 131072 for libzstd 1.5.7.

```nginx
location / {
    zstd on;
    zstd_target_cblock_size 4k;
}
```

### zstd_dcz

**Syntax:** *zstd_dcz on | off;*  
**Default:** *zstd_dcz on;*  
**Context:** *http, server, location*

Enables or disables dcz (RFC 9842): serving the dictionary, offering it, and compressing responses with it. It acts only where zstd is on and a dictionary file is set with [zstd_dcz_dictionary](#zstd_dcz_dictionary). Without a file nothing changes: no dictionary URI, no offer, and no Available-Dictionary in Vary. See [Dictionary compression (dcz)](#dictionary-compression-dcz), and read [Shared caches and CDNs](#shared-caches-and-cdns) before you run it behind a cache.

A server serves and offers the dictionary only when its server-level configuration, set at server or http level, has zstd and zstd_dcz on and a file. dcz applies in a location where zstd and zstd_dcz are on and the server serves the dictionary. `zstd on` in a location alone does not serve the dictionary, and that location sends plain zstd.

### zstd_dcz_offer

**Syntax:** *zstd_dcz_offer on | off;*  
**Default:** *zstd_dcz_offer on;*  
**Context:** *http, server, location*

Enables or disables the Link header that offers the dictionary to clients. Off keeps serving the dictionary and compressing with it, but stops the offer. It matters only where dcz applies.

### zstd_dcz_dictionary_uri

**Syntax:** *zstd_dcz_dictionary_uri uri;*  
**Default:** *zstd_dcz_dictionary_uri /zstd-dcz-dictionary;*  
**Context:** *http, server*

Sets the path at which each server serves its dictionary. It must start with "/", cannot be "/" alone, and may hold only letters, digits, `/` and the characters `-._~!$&'()*+,;=:@`. It must also be normalized: no `//`, `/./` or `/../`, and no `/.` or `/..` at the end. The query string of a request does not matter.

### zstd_dcz_dictionary

**Syntax:** *zstd_dcz_dictionary file;*  
**Default:** *-*  
**Context:** *http, server*

Sets the dcz dictionary file, for every server at http level or for one server at server level. The file name must contain the file's SHA-256. Without this directive there is no dcz. See [The dictionary file](#the-dictionary-file).

### zstd_dict_file (removed)

zstd_dict_file compressed every response against a dictionary file and sent it as `Content-Encoding: zstd`. RFC 8878 says content in that coding should not use a dictionary (section 6) and registers none (section 7.4), so browsers could not decode those responses. A configuration that still sets it fails to load. Remove the line to send plain zstd, and use [zstd_dcz_dictionary](#zstd_dcz_dictionary) for dictionary compression that browsers support.

## ngx_http_zstd_static_module

The `ngx_http_zstd_static_module` module allows sending precompressed files with the `.zst` filename extension instead of regular files.

### zstd_static

**Syntax:**	*zstd_static on | off | always;*  
**Default:** *zstd_static off;*  
**Context:** *http, server, location*  

Enables ("on") or disables ("off") checking the existence of precompressed files. In "on" mode the `.zst` file goes to clients that accept zstd under the rules in [Content negotiation](#content-negotiation). A client that prefers br or gzip falls through to the next handler, such as brotli_static or gzip_static. Whenever the `.zst` file exists the response carries `Vary: Accept-Encoding`, with or without `gzip_vary`. Byte ranges are allowed on the `.zst` file, as gzip_static allows them on `.gz` files.

With the _"always"_ value, "zstd" file is used in all cases, without checking if the client supports it. No Vary header is sent then.

A `.zst` file wins over dcz. A dcz client also accepts zstd, so it gets the `.zst` file.


# Dictionary compression (dcz)

dcz (RFC 9842, Compression Dictionary Transport) lets a browser fetch a dictionary from a site once and then receive later responses compressed against it. The dictionary is a file you make from your own site. A response that shares much of its text with the file, such as a page built from the same template, comes out smaller than with plain zstd. Browsers send dcz only over HTTPS and only once they hold a dictionary from the site. Chrome also requires a certificate from a publicly trusted root, so a test site with a private CA shows no dcz.

zstd_dcz is on by default, but nothing happens until a server has a dictionary file. With this configuration every server serves the file that `current.dict` points to, offers it, and uses it for every type in `zstd_types`:

```nginx
http {
    zstd on;
    zstd_types text/css application/javascript;
    zstd_dcz_dictionary /etc/nginx/dcz/current.dict;
}
```

## Shared caches and CDNs

A shared cache in front of nginx must key on Available-Dictionary, or zstd_dcz must be off behind it. A CDN or caching proxy that keys only on Accept-Encoding can store a dcz response and give it to a client that does not hold the dictionary. That client cannot decode it. Check your CDN, or set `zstd_dcz off;` on the servers behind it.

A cache that does key on it keeps one copy of each response that dcz applies to per Available-Dictionary value: one without a dictionary, one for the current dictionary, and for a while one for the old dictionary after a change. That takes more storage and lowers the hit rate.

## How it works

1. Every server that has a dictionary file answers requests for `zstd_dcz_dictionary_uri`, `/zstd-dcz-dictionary` by default, with it (see [The dictionary URI](#the-dictionary-uri)).
2. Where dcz applies, responses with status 200 whose type is in `zstd_types` carry an offer such as `Link: </zstd-dcz-dictionary?h=5b1f0c2e9a7d4e83>; rel="compression-dictionary"`. The offer does not depend on compression, so identity, short and HEAD responses and `.zst` files carry it too. It reads no request header and needs nothing in Vary. The `h` parameter is the start of the dictionary's SHA-256, so a new dictionary gets a new URL and never comes from a stale HTTP cache entry.
3. The browser fetches the dictionary and keeps it for as long as its Cache-Control header allows, one year by default. `Use-As-Dictionary: match="/*"` makes it apply to every path on the site. There is one dictionary per server, and no dictionaries per path.
4. From then on the browser adds dcz to Accept-Encoding and sends the dictionary's SHA-256 in Available-Dictionary.
5. The filter answers with `Content-Encoding: dcz` when all of these hold:
   * The response is one the filter would compress with zstd.
   * Accept-Encoding gives dcz a q above 0, and not below zstd's q.
   * There is exactly one Available-Dictionary line, and it holds the dictionary's SHA-256 as `:`, 44 base64 characters and `:`.
   * The request passes the cross-origin check of RFC 9842, section 9.3.3. It does when it is same-origin, a navigation, or a CORS request whose Origin the response allows with Access-Control-Allow-Origin (`*` or that origin, set with add_header or by the upstream). A request that lacks Sec-Fetch-Site or Sec-Fetch-Mode passes.
   * None of Sec-Fetch-Site, Sec-Fetch-Mode and Origin appears twice.

   Otherwise the response gets zstd, or no compression, as usual.

A dcz body is a 40-byte header, which holds the dictionary's SHA-256, followed by a zstd frame made with the dictionary. The frame carries a zstd checksum and gets the same compression level and the same handling of Content-Length, Accept-Ranges and ETag as zstd.

All of this needs a server that serves the dictionary. Where dcz applies, Vary names `Accept-Encoding, Available-Dictionary` on zstd, dcz and identity responses alike. With `gzip_vary` on, nginx writes `Vary: Accept-Encoding` and the module adds `Vary: Available-Dictionary`. A server without a file, or a location with `zstd on` on a server that does not serve the dictionary, gets plain zstd and only `Vary: Accept-Encoding`. Vary does not name Sec-Fetch-Site, Sec-Fetch-Mode or Origin. Chrome sends Available-Dictionary only on CORS requests and on same-origin requests, so a cross-origin request without CORS already has another cache key. `Vary: Origin` on every page would split shared caches per referring site.

## The dictionary file

`zstd_dcz_dictionary file` sets the dictionary for every server at http level, or for one server at server level, where it replaces the one from http level. It applies to every type in `zstd_types`. Good material is the text your responses repeat: the page template, menus, shared CSS and JavaScript, or the previous release of a large script that changes a little with each release.

Anyone can fetch the dictionary at its URI. Build it only from public content, never from pages that carry user data.

A dictionary made with `zstd --train` works. RFC 9842, section 5, has dcz treat every dictionary as raw content in the sense of RFC 8878, section 5. Chrome loads it that way (`ZSTD_dct_rawContent` in net/filter/zstd_source_stream.cc), and so does this module. The header and entropy tables at the start of a trained file are then plain bytes, and the training samples behind them find the matches. zstd's use of those tables, as with `zstd -D`, does not happen. Use the file as it is and name it by its SHA-256 like any other. In one test a 112,640-byte trained dictionary made four public HTML and Markdown files of 19 to 159 KB 2% to 7% smaller than plain zstd at level 3, header included.

The module has no SHA-256 code, so the file's hash comes from its name. The name must contain exactly one run of 64 hex digits, the file's SHA-256, in upper, lower or mixed case. Only the last part of the path counts, and a run longer than 64 digits does not count. When the configured name has no such run, the module follows symlinks, takes the run from the target's name and reads the target. So you can point the directive at a symlink and swap dictionaries by changing the symlink and reloading:

```nginx
http {
    zstd on;
    zstd_dcz_dictionary /etc/nginx/dcz/current.dict;
}
```

`nginx -t` fails for a name with no run or more than one. It cannot tell whether the run is the right hash. If it is wrong, browsers store the real hash, which never matches the name, so they only ever get plain zstd.

To put a new `site.dict` in place on a running server:

```sh
d=/etc/nginx/dcz
h=$(sha256sum "$d/site.dict" | cut -d' ' -f1)
mv "$d/site.dict" "$d/site-$h.dict"
brotli -q 11 -w 24 -k "$d/site-$h.dict"
ln -sfn "site-$h.dict" "$d/current.dict"
nginx -t && nginx -s reload
```

The brotli line is optional. It writes `site-<hash>.dict.br`, which the module serves to clients that accept br. The module looks for it next to the file whose name holds the hash, the symlink's target, and not next to the symlink. With no `.br` file there is no brotli copy and no message. An empty or unreadable `.br` file fails `nginx -t`. The module does not decode it or check what it holds, and it does not make a brotli copy itself, because `brotli -q 11` is too slow for a reload, about 14 s of CPU for 6.8 MiB of text.

This loop reports every dictionary whose name does not contain its own SHA-256, and every `.br` file that does not decode to its dictionary:

```sh
d=/etc/nginx/dcz
for f in "$d"/*.dict; do
    r=$(readlink -f "$f")
    h=$(sha256sum "$r" | cut -d' ' -f1)
    case "$(basename "$r" | tr ABCDEF abcdef)" in
        *"$h"*) ;;
        *) echo "$f: the name lacks its SHA-256 $h" ;;
    esac
    if [ -e "$r.br" ] && [ "$(brotli -dc "$r.br" | sha256sum | cut -d' ' -f1)" != "$h" ]; then
        echo "$r.br: does not decode to $r"
    fi
done
```

The file must be a regular file of at most 100 MiB, Chrome's limit for one dictionary, and not empty. A relative path starts from the directory of nginx.conf. nginx reads each file once per configuration load and shares it among all servers that name the same path. It also compresses the file once, at level 12, for the zstd copy, and keeps that copy in memory next to the raw bytes. In one test 8 MiB of web text added 0.22 s to `nginx -t` and made a 1.06 MB copy, and 100 MiB added 2.9 s and made 12.6 MB. `nginx -t` and every `nginx -s` command load the whole configuration too, so each of them reads the files, makes the zstd copies and builds the CDicts.

For each file nginx logs a line like this one at notice level, with its size, its SHA-256 and the memory of its prepared dictionaries:

```
zstd_dcz_dictionary "/etc/nginx/dcz/site-<hash>.dict": 152171 bytes, SHA-256 <hash>, 1 CDicts of 1063488 bytes in total, br copy "/etc/nginx/dcz/site-<hash>.dict.br" of 20092 bytes
```

The part from "br copy" on appears only when there is a `.br` file. `nginx -t`, `nginx -s reload` and a fresh start write the line to the error log. On a reload the master process writes it only when the error_log level is notice or lower.


## The dictionary URI

A server whose server-level configuration has zstd and zstd_dcz on and a dictionary file answers GET and HEAD for `zstd_dcz_dictionary_uri`, `/zstd-dcz-dictionary` by default. It needs no location. Each server serves its own copy, because the dictionary must come from the same origin as the responses it compresses. Other methods get 405. Without a file the URI is an ordinary path, and the request goes to the locations as usual.

nginx answers this request in the server rewrite phase. That is after realip, so the access log shows the client's address. It is also before location matching and before the access phases. So `deny`, `allow`, `auth_basic`, `auth_request`, `limit_req` and `limit_conn` do not apply to the dictionary, not even at server level, and neither do a server-level `return` or `rewrite`. A server-level `set` has not run either. `add_header` and `expires` at http or server level apply, but location-level ones do not.

The dictionary must be public anyway. Chrome fetches it in CORS mode without credentials, so it cannot need a cookie or a password. To keep a server from serving anything extra, give it no file or set `zstd_dcz off;` there.

Only a client's own request gets the dictionary. An internal redirect to the URI, such as `error_page 404 /zstd-dcz-dictionary;`, or a subrequest such as an SSI include, goes to the locations as usual.

The response comes in one of three forms, picked from Accept-Encoding:

* the brotli copy, when there is one and br has a q above 0 and not below zstd's;
* otherwise the zstd copy, when zstd has a q above 0;
* otherwise the raw bytes.

A tie between br and zstd goes to br, the smaller copy. The zstd copy always exists, and the brotli copy only when you make one (see [The dictionary file](#the-dictionary-file)). Browsers store the decoded bytes, so the hash is the same whichever copy they get.

Every form has Content-Type `application/octet-stream`, `Use-As-Dictionary: match="/*"`, `Cache-Control: public, max-age=31536000` and `Vary: Accept-Encoding`. `expires` at http or server level replaces the Cache-Control value. Each form has its own strong ETag. The raw bytes get the first 16 hex digits of the SHA-256, such as `"5b1f0c2e9a7d4e83"`, and each compressed copy adds `-` and the CRC-32 of its bytes. Range requests and If-None-Match work on each form.

## Memory with a dictionary

zstd_dcz_dictionary builds one prepared dictionary, a CDict, for each file and compression level in use. nginx builds them in the master process on every start and reload, and all responses at that level share them. Their size depends on the level more than on the file. With libzstd 1.5.7 a CDict stays at or under 2.6 MB at levels 1 to 6. For a file of 1 MiB or more it is 10.5 MB at level 9, and at level 19 it is 33.6 MB for a 1 MiB file and 83.9 MB for an 8 MiB file. Levels 20 to 22 get level 19's table sizes. Building the level 19 CDict for an 8 MiB file takes 1.5 to 1.8 s of CPU on each reload, so pick the level with that in mind. The notice line above gives the total for each dcz file.

Each response gets its own compression context on top, and the module frees it when the frame ends:

* For a body of unknown length the context's match tables are as large as the CDict's. With an 8 MiB file a response's context takes 10.2 MB at level 1 and 19.7 MB at level 9, because its window reaches the whole file (see below), and 94 MB at level 19, as much as plain zstd at level 19.
* For a body of known length and a CDict of at most 1.125 MiB, libzstd copies the CDict's tables into the context once the body is larger than 8 to 32 KB, depending on the level. With libzstd 1.5.7 and a file of 256 KB or more, that means levels 1 and 2. dcz tables have at least 2^18 entries, which makes the CDict of such a file 2.1 MB at level 3. The copy costs up to 1.125 MiB per response, and at level 1 it made the frames 0.6% to 1.0% smaller than searching the CDict where it is, in one test with three dictionaries.
* For a body of known length and a CDict above 1.125 MiB, the module makes libzstd search the CDict where it is, and the context is sized for the body. An 18,630-byte page at level 19 with an 8 MiB file takes 0.97 MB, as it would without a dictionary, instead of 84.7 MB.

A file larger than the level's window also raises the window of its dcz responses, so that the window reaches as much of the file as RFC 9842 allows. That limit is 1.25 times the file size rounded down to a power of two, and at least 8 MiB and at most 128 MiB. Each such response then needs more memory than plain zstd at the same level. With libzstd 1.5.7 a 17.9 MB file gets a 16 MiB window, and a response of unknown length at level 1 a context of 18.6 MB, against 1.4 MB for plain zstd.

## What it saves

A dictionary pays off when what it saves adds up to more than its download, which a browser makes once per site. Divide the size of the download by the average saving per response. The download is the `.br` file for clients that accept br. For the size of the zstd copy, fetch the dictionary URI with `Accept-Encoding: zstd`. To estimate the saving for one page at level 3:

```sh
plain=$(zstd -3 --no-check -c page.html | wc -c)
dcz=$(zstd -3 -c -D site.dict page.html | wc -c)
echo $((plain - dcz - 40))
```

For example, a 20,000-byte `.br` file that saves 500 bytes per response pays off after 40 responses per visitor. For a dictionary from `zstd --train`, `-D` also reads the file's entropy tables, which dcz does not use. With the 112,640-byte trained dictionary above the estimate stayed within 1% of what the module sent.

The CDict takes its search settings from the dictionary's size, and every dcz frame uses them, whatever the size of the response. So a dictionary much smaller than the responses can make large responses larger than plain zstd at level 2 and above. In one test an 8 KB dictionary made 40 public HTML, CSS and JavaScript files of 64 to 256 KB 1,630 bytes larger per response than plain zstd at level 2, 404 bytes at level 3 and 588 bytes at level 19, and 46 bytes smaller at level 1. Run the estimate on your large responses before you use a small dictionary at a higher level.

The first page never benefits. Chrome acts on the offer only in a document response, such as a page, and only after that page has finished loading. It currently ignores the offer on CSS, JavaScript and other subresources. The first page and everything it loads arrive with plain zstd, and dcz starts with the next page.

## Other modules and other dictionaries

A `.zst` file served by zstd_static wins over dcz. The client accepts zstd too, and that response varies only on Accept-Encoding.

The module does not check for a secure context. Browsers already send dcz only over HTTPS, and a server-side TLS check would turn dcz off behind every proxy that terminates TLS.

A browser that holds several dictionaries for one URL picks one (RFC 9842, section 2.2.3). A dictionary with a match-dest that fits the request comes first, then the one with the longest match pattern, then the one fetched last. This module's dictionary has `match="/*"` and no match-dest. A site that already serves its own dictionaries with longer patterns keeps them. A site that already serves its own dictionary with `match="/*"` some other way competes with this one, and whichever the browser fetched last wins. Set `zstd_dcz off;` on such a site, or serve that dictionary through `zstd_dcz_dictionary` instead.

# Variables

## ngx_http_zstd_filter_module

### $zstd_ratio

Achieved compression ratio, computed as the ratio between the original and compressed response sizes. The compressed size of a dcz response includes its 40-byte header. The variable is not found, "-" in a log, when the response was not compressed or compression failed.

# Tests

The tests in `t/` run with Test::Nginx. They also need the zstd command line tool 1.4.5 or newer, for `--patch-from`, the `timeout` command and the Perl module Compress::Zlib. The brotli command line tool is optional.

# Author

Alex Zhang (张超) zchao1995@gmail.com, UPYUN Inc.

# License

This Nginx module is licensed under [BSD 2-Clause License](LICENSE).
