use Test::Nginx::Socket;
use File::Basename qw(dirname);
use lib 'lib';

my $suite = dirname(__FILE__) . '/suite';
my $mtime = 0x5be17d33;

system('zstd', '-q', '-f', '-19', '-o', "$suite/test.zst.$$", "$suite/test")
    == 0 or die "zstd failed on $suite/test\n";
rename("$suite/test.zst.$$", "$suite/test.zst")
    or die "rename to $suite/test.zst failed: $!\n";
utime($mtime, $mtime, "$suite/test", "$suite/test.zst")
    or die "utime on $suite failed: $!\n";

our $zst_len = -s "$suite/test.zst";
our $zst_etag = sprintf('"%x-%x"', $mtime, $zst_len);

no_long_string();
log_level 'debug';
repeat_each(3);
plan tests => repeat_each() * 64;
run_tests();


__DATA__


=== TEST 1: zstd_static off
--- config
    location /test {
        zstd_static off;
        root ../../t/suite;
    }
--- request
GET /test
--- response_headers
Content-Length: 38672
ETag: "5be17d33-9710"
!Content-Encoding
--- no_error_log
[error]



=== TEST 2: zstd_static off (with accept-encoding header)
--- config
    location /test {
        zstd_static off;
        root ../../t/suite;
    }
--- request
GET /test
Accept-Encoding: gzip,zstd
--- response_headers
Content-Length: 38672
ETag: "5be17d33-9710"
!Content-Encoding
--- no_error_log
[error]



=== TEST 3: zstd_static on
--- config
    location /test {
        zstd_static on;
        root ../../t/suite;
    }
--- request
GET /test
--- more_headers
Accept-Encoding: gzip, zstd
--- response_headers eval
"Content-Length: $::zst_len
ETag: $::zst_etag
!Content-Encoding
Content-Encoding: zstd"
--- no_error_log
[error]



=== TEST 4: zstd_static on (without accept-encoding header)
--- config
    location /test {
        zstd_static on;
        root ../../t/suite;
    }
--- request
GET /test
--- response_headers
Content-Length: 38672
ETag: "5be17d33-9710"
Content-Encoding: zstd
!Content-Encoding
--- no_error_log
[error]



=== TEST 5: zstd_static on (without zstd component in accept-encoding header)
--- config
    location /test {
        zstd_static on;
        root ../../t/suite;
    }
--- request
GET /test
--- more_headers
Accept-Encoding: gzip, br
--- response_headers
Content-Length: 38672
ETag: "5be17d33-9710"
!Content-Encoding
--- no_error_log
[error]



=== TEST 6: zstd_static always
--- config
    location /test {
        zstd_static always;
        root ../../t/suite;
    }
--- request
GET /test
--- more_headers
Accept-Encoding: gzip, br
--- response_headers eval
"Content-Length: $::zst_len
ETag: $::zst_etag
Content-Encoding: zstd"
--- no_error_log
[error]



=== TEST 6: zstd_static always (without accept-encoding header)
--- config
    location /test {
        zstd_static always;
        root ../../t/suite;
    }
--- request
GET /test
--- response_headers eval
"Content-Length: $::zst_len
ETag: $::zst_etag
Content-Encoding: zstd"
--- no_error_log
[error]



=== TEST 7: zstd_static always (without zstd component in accept-encoding header)
--- config
    location /test {
        zstd_static always;
        root ../../t/suite;
    }
--- request
GET /test
--- more_headers
Accept-Encoding: gzip, br
--- response_headers eval
"Content-Length: $::zst_len
ETag: $::zst_etag
Content-Encoding: zstd"
--- no_error_log
[error]


=== TEST 8: zstd_static always (file does not exist)
--- config
    location /test2 {
        zstd_static always;
        root ../../t/suite;
    }
--- request
GET /test2
--- more_headers
Accept-Encoding: gzip, br
--- error_code: 404



=== TEST 9: zstd_static on (file does not exist)
--- config
    location /test2 {
        zstd_static on;
        root ../../t/suite;
    }
--- request
GET /test2
--- more_headers
Accept-Encoding: gzip, br
--- error_code: 404



=== TEST 10: zstd_static off (file does not exist)
--- config
    location /test2 {
        zstd_static off;
        root ../../t/suite;
    }
--- request
GET /test2
--- more_headers
Accept-Encoding: gzip, br
--- error_code: 404



=== TEST 11: zstd_static with an unknown value
--- config
    location /test {
        zstd_static maybe;
        root ../../t/suite;
    }
--- request
GET /test
--- must_die
--- error_log
invalid value "maybe"



=== TEST 12: zstd_static on, zstd in the middle of Accept-Encoding
--- config
    location /test {
        zstd_static on;
        root ../../t/suite;
    }
--- request
GET /test
--- more_headers
Accept-Encoding: gzip, zstd, br
--- response_headers
Content-Encoding: zstd



=== TEST 13: zstd_static on, zstd;q=0
--- config
    location /test {
        zstd_static on;
        root ../../t/suite;
    }
--- request
GET /test
--- more_headers
Accept-Encoding: zstd;q=0, gzip
--- response_headers
!Content-Encoding



=== TEST 14: zstd_static on, zstd on a second line after 25 headers
--- config
    location /test {
        zstd_static on;
        root ../../t/suite;
    }
--- request
GET /test
--- more_headers
X-Filler-1: x
X-Filler-2: x
X-Filler-3: x
X-Filler-4: x
X-Filler-5: x
X-Filler-6: x
X-Filler-7: x
X-Filler-8: x
X-Filler-9: x
X-Filler-10: x
X-Filler-11: x
X-Filler-12: x
X-Filler-13: x
X-Filler-14: x
X-Filler-15: x
X-Filler-16: x
X-Filler-17: x
X-Filler-18: x
X-Filler-19: x
X-Filler-20: x
X-Filler-21: x
X-Filler-22: x
X-Filler-23: x
X-Filler-24: x
X-Filler-25: x
Accept-Encoding: gzip
Accept-Encoding: zstd
--- response_headers
Content-Encoding: zstd



=== TEST 15: zstd_static on with no .zst leaves the request to gzip
--- config
    location /plain.txt {
        zstd_static on;
        gzip on;
        gzip_types text/plain;
    }
--- user_files
>>> plain.txt
zstd_static finds no plain.txt.zst, so gzip may compress this file.
--- request
GET /plain.txt
--- more_headers
Accept-Encoding: gzip, zstd
--- response_headers
Content-Encoding: gzip



=== TEST 16: zstd_static on, br with a higher q
--- config
    location /test {
        zstd_static on;
        root ../../t/suite;
    }
--- request
GET /test
--- more_headers
Accept-Encoding: zstd;q=0.5, br
--- response_headers
!Content-Encoding



=== TEST 17: zstd_static on, zstd with a higher q
--- config
    location /test {
        zstd_static on;
        root ../../t/suite;
    }
--- request
GET /test
--- more_headers
Accept-Encoding: zstd, gzip;q=0.5
--- response_headers
Content-Encoding: zstd



=== TEST 18: zstd_static on with a byte range
--- config
    location /test {
        zstd_static on;
        root ../../t/suite;
    }
--- request
GET /test
--- more_headers
Accept-Encoding: zstd
Range: bytes=0-9
--- error_code: 206
--- response_headers eval
"Content-Encoding: zstd
Content-Length: 10
Content-Range: bytes 0-9/$::zst_len"



=== TEST 19: zstd_static always with an empty .zst in a subrequest
--- config
    location /ssi.html {
        ssi on;
    }
    location /empty {
        zstd_static always;
    }
--- user_files eval
[
    [ "ssi.html" => "a<!--# include virtual=\"/empty\" -->b\n" ],
    [ "empty" => "" ],
    [ "empty.zst" => "" ],
]
--- request
GET /ssi.html
--- response_body
ab
--- no_error_log
[alert]
