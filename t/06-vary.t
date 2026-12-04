use Test::Nginx::Socket;

repeat_each(2);
plan tests => repeat_each() * (blocks() * 3);
run_tests();


__DATA__

=== TEST 1: a zstd response carries Vary without gzip_vary
--- config
    location /t {
        zstd on;
        zstd_types text/plain;
        alias ../../t/suite/test;
    }
--- request
GET /t
--- more_headers
Accept-Encoding: zstd
--- response_headers
Content-Encoding: zstd
Vary: Accept-Encoding



=== TEST 2: the identity response carries Vary too
--- config
    location /t {
        zstd on;
        zstd_types text/plain;
        alias ../../t/suite/test;
    }
--- request
GET /t
--- more_headers
Accept-Encoding: gzip
--- response_headers
!Content-Encoding
Vary: Accept-Encoding



=== TEST 3: gzip_vary on gives one Vary line
--- config
    location /t {
        zstd on;
        zstd_types text/plain;
        gzip_vary on;
        alias ../../t/suite/test;
    }
--- request
GET /t
--- more_headers
Accept-Encoding: zstd
--- response_headers
Content-Encoding: zstd
Vary: Accept-Encoding



=== TEST 4: an existing Vary token is not repeated
--- config
    location /t {
        zstd on;
        zstd_types text/plain;
        add_header Vary "Origin, accept-encoding";
        alias ../../t/suite/test;
    }
--- request
GET /t
--- more_headers
Accept-Encoding: zstd
--- response_headers
Content-Encoding: zstd
Vary: Origin, accept-encoding



=== TEST 5: zstd_static on, the .zst response carries Vary
--- config
    location /s.txt {
        zstd_static on;
    }
--- user_files
>>> s.txt
plain
>>> s.txt.zst
zstd
--- request
GET /s.txt
--- more_headers
Accept-Encoding: zstd
--- response_headers
Content-Encoding: zstd
Vary: Accept-Encoding



=== TEST 6: zstd_static on, the identity response carries Vary
--- config
    location /s.txt {
        zstd_static on;
    }
--- user_files
>>> s.txt
plain
>>> s.txt.zst
zstd
--- request
GET /s.txt
--- more_headers
Accept-Encoding: gzip
--- response_headers
!Content-Encoding
Vary: Accept-Encoding



=== TEST 7: zstd_static and zstd in one location push one Vary line
--- config
    location /s.txt {
        zstd_static on;
        zstd on;
        zstd_types text/plain;
        zstd_min_length 1;
    }
--- user_files
>>> s.txt
plain text that the zstd filter may compress
>>> s.txt.zst
zstd
--- request
GET /s.txt
--- more_headers
Accept-Encoding: gzip
--- response_headers
!Content-Encoding
Vary: Accept-Encoding



=== TEST 8: zstd_static always sends no Vary
--- config
    location /s.txt {
        zstd_static always;
    }
--- user_files
>>> s.txt
plain
>>> s.txt.zst
zstd
--- request
GET /s.txt
--- more_headers
Accept-Encoding: gzip
--- response_headers
Content-Encoding: zstd
!Vary
