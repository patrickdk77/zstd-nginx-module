use Test::Nginx::Socket;
use Cwd qw(realpath);
use Digest::SHA qw(sha256_hex);
use File::Temp qw(tempdir);

our $dir = realpath(tempdir(CLEANUP => 1));
our $dict = "a dictionary file for the Vary tests\n" x 200;
our $file = "$dir/site-" . sha256_hex($dict) . ".dict";

open(my $fh, '>:raw', $file) or die "$file: $!\n";
print $fh $dict;
close($fh);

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



=== TEST 9: where dcz applies, a zstd page names Available-Dictionary
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;

    location /t {
        default_type text/html;
        alias ../../t/suite/test;
    }
--- request
GET /t
--- more_headers
Accept-Encoding: zstd
--- response_headers
Content-Encoding: zstd
Vary: Accept-Encoding, Available-Dictionary



=== TEST 10: where dcz applies, the identity page names it too
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;

    location /t {
        default_type text/html;
        alias ../../t/suite/test;
    }
--- request
GET /t
--- more_headers
Accept-Encoding: gzip
--- response_headers
!Content-Encoding
Vary: Accept-Encoding, Available-Dictionary



=== TEST 11: with gzip_vary on, dcz adds Available-Dictionary alone
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;

    location /t {
        default_type text/html;
        gzip_vary on;
        alias ../../t/suite/test;
    }
--- request
GET /t
--- more_headers
Accept-Encoding: zstd
--- response_headers
Content-Encoding: zstd
--- raw_response_headers_like eval
qr/\r\nVary: Accept-Encoding\r\n.*\r\nVary: Available-Dictionary\r\n/s



=== TEST 12: an existing Available-Dictionary token is not repeated
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;

    location /t {
        default_type text/html;
        add_header Vary "available-dictionary";
        alias ../../t/suite/test;
    }
--- request
GET /t
--- more_headers
Accept-Encoding: zstd
--- response_headers
Content-Encoding: zstd
Vary: available-dictionary, Accept-Encoding



=== TEST 13: zstd_static and zstd with dcz in one location
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;

    location /s.html {
        zstd_static on;
        zstd_min_length 1;
    }
--- user_files
>>> s.html
<p>a page that the zstd filter may compress</p>
>>> s.html.zst
zstd
--- request
GET /s.html
--- more_headers
Accept-Encoding: gzip
--- response_headers
!Content-Encoding
Vary: Accept-Encoding, Available-Dictionary



=== TEST 14: where dcz applies, text/plain names Available-Dictionary too
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;

    location /t {
        zstd_types text/plain;
        alias ../../t/suite/test;
    }
--- request
GET /t
--- more_headers
Accept-Encoding: zstd
--- response_headers
Content-Encoding: zstd
Vary: Accept-Encoding, Available-Dictionary



=== TEST 15: zstd on only in a location names only Accept-Encoding
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    location /t {
        zstd on;
        default_type text/html;
        alias ../../t/suite/test;
    }
--- request
GET /t
--- more_headers
Accept-Encoding: zstd
--- response_headers
Content-Encoding: zstd
Vary: Accept-Encoding



=== TEST 16: without a file Vary names only Accept-Encoding
--- config
    zstd on;

    location /t {
        default_type text/html;
        alias ../../t/suite/test;
    }
--- request
GET /t
--- more_headers
Accept-Encoding: zstd
--- response_headers
Content-Encoding: zstd
Vary: Accept-Encoding
