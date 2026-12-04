use Test::Nginx::Socket;
use File::Basename;
use lib 'lib';

my $dirname = dirname(__FILE__);
$ENV{'TEST_NGINX_PERL_PATH'}="$ENV{'PWD'}/$dirname";

add_block_preprocessor(sub {
    my $block = shift;

    if (!defined $block->config) {
        $block->set_value("config", <<'END');
    location /t {
        zstd on;
        zstd_types text/plain;
        alias ../../t/suite/test;
    }
END
    }

    if (!defined $block->request) {
        $block->set_value("request", "GET /t");
    }
});

no_long_string();
log_level 'debug';
repeat_each(3);
plan tests => repeat_each() * 105;
run_tests();


__DATA__


=== TEST 1: zstd off
--- config
	location /filter {
		zstd off;
		proxy_pass http://127.0.0.1:$TEST_NGINX_SERVER_PORT/test;
	}
	location /test {
		root $TEST_NGINX_PERL_PATH/suite/;
	}
--- request
GET /filter
--- response_headers
Content-Length: 38672
!Content-Encoding
--- no_error_log
[error]


=== TEST 2: zstd off (with accept-encoding header)
--- config
    location /filter {
        zstd off;
        proxy_pass http://127.0.0.1:$TEST_NGINX_SERVER_PORT/test;
    }
    location /test {
        root $TEST_NGINX_PERL_PATH/suite/;
    }
--- request
GET /filter
Accept-Encoding: gzip,zstd
--- response_headers
Content-Length: 38672
!Content-Encoding
--- no_error_log
[error]



=== TEST 3: zstd on
--- config
    location /filter {
        zstd on;
		zstd_types text/plain;
        proxy_pass http://127.0.0.1:$TEST_NGINX_SERVER_PORT/test;
    }
    location /test {
        root $TEST_NGINX_PERL_PATH/suite/;
    }
--- request
GET /filter
--- more_headers
Accept-Encoding: gzip, zstd
--- response_headers
!Content-Length
Transfer-Encoding: chunked
Content-Encoding: zstd
--- no_error_log
[error]



=== TEST 4: zstd on (without accept-encoding header)
--- config
    location /filter {
        zstd on;
		zstd_types text/plain;
        proxy_pass http://127.0.0.1:$TEST_NGINX_SERVER_PORT/test;
    }
    location /test {
        root $TEST_NGINX_PERL_PATH/suite/;
    }
--- request
GET /filter
--- response_headers
Content-Length: 38672
!Content-Encoding
--- no_error_log
[error]



=== TEST 5: zstd on (without zstd component in accept-encoding header)
--- config
    location /filter {
        zstd on;
		zstd_types text/plain;
        proxy_pass http://127.0.0.1:$TEST_NGINX_SERVER_PORT/test;
    }
    location /test {
        root $TEST_NGINX_PERL_PATH/suite/;
    }
--- request
GET /filter
--- more_headers
Accept-Encoding: gzip, br
--- response_headers
Content-Length: 38672
!Content-Encoding
--- no_error_log
[error]



=== TEST 6: zstd zstd_min_length (greater than min_length)
--- config
    location /filter {
        zstd on;
		zstd_min_length 1024;
		zstd_types text/plain;
        proxy_pass http://127.0.0.1:$TEST_NGINX_SERVER_PORT/test;
    }
    location /test {
        root $TEST_NGINX_PERL_PATH/suite/;
    }
--- request
GET /filter
--- more_headers
Accept-Encoding: zstd, br
--- response_headers
!Content-Length
Transfer-Encoding: chunked
Content-Encoding: zstd
Content-type: text/plain
--- no_error_log
[error]



=== TEST 7: zstd zstd_min_length (less than length)
--- config
    location /filter {
        zstd on;
		zstd_types text/plain;
        zstd_min_length 60k;
        proxy_pass http://127.0.0.1:$TEST_NGINX_SERVER_PORT/test;
    }
    location /test {
        root $TEST_NGINX_PERL_PATH/suite/;
    }
--- request
GET /filter
--- more_headers
Accept-Encoding: zstd, br
--- response_headers
Content-Length: 38672
!Content-Encoding
--- no_error_log
[error]

=== TEST 8 zstd & gzip
--- config
    location /filter {
        zstd on;
        zstd_min_length 1024;
        zstd_types text/plain;

		gzip on;
		gzip_min_length 1024;
		gzip_types text/plain;
        proxy_pass http://127.0.0.1:$TEST_NGINX_SERVER_PORT/test;
    }
    location /test {
        root $TEST_NGINX_PERL_PATH/suite/;
    }
--- request
GET /filter
--- more_headers
Accept-Encoding: zstd, gzip, br
--- response_headers
!Content-Length
Transfer-Encoding: chunked
Content-Encoding: zstd
Content-type: text/plain
--- no_error_log
[error]

=== TEST 9 zstd & gzip (Accept-Encoding start with gzip)
--- config
    location /filter {
        zstd on;
        zstd_min_length 1024;
        zstd_types text/plain;

        gzip on;
        gzip_min_length 1024;
        gzip_types text/plain;
        proxy_pass http://127.0.0.1:$TEST_NGINX_SERVER_PORT/test;
    }
    location /test {
        root $TEST_NGINX_PERL_PATH/suite/;
    }
--- request
GET /filter
--- more_headers
Accept-Encoding: gzip, zstd, br
--- response_headers
!Content-Length
Transfer-Encoding: chunked
Content-Encoding: zstd
Content-type: text/plain
--- no_error_log
[error]

=== TEST 10 zstd & gzip (hit gzip)
--- config
    location /filter {
        zstd on;
        zstd_min_length 60k;
        zstd_types text/plain;

        gzip on;
        gzip_min_length 1024;
        gzip_types text/plain;
        proxy_pass http://127.0.0.1:$TEST_NGINX_SERVER_PORT/test;
    }
    location /test {
        root $TEST_NGINX_PERL_PATH/suite/;
    }
--- request
GET /filter
--- more_headers
Accept-Encoding: zstd, gzip, br
--- response_headers
!Content-Length
Transfer-Encoding: chunked
Content-Encoding: gzip
Content-type: text/plain
--- no_error_log
[error]

=== TEST 11 zstd on (file does not exist)
--- config
    location /filter {
        zstd on;
	zstd_types text/plain;
        proxy_pass http://127.0.0.1:$TEST_NGINX_SERVER_PORT/test2;
    }
    location /test {
        root $TEST_NGINX_PERL_PATH/suite/;
    }
--- request
GET /filter
--- more_headers
Accept-Encoding: gzip, br
--- error_code: 404



=== TEST 12 zstd off (file does not exist)
--- config
    location /filter {
        zstd off;
        proxy_pass http://127.0.0.1:$TEST_NGINX_SERVER_PORT/test2;
    }
    location /test {
        root $TEST_NGINX_PERL_PATH/suite/;
    }
--- request
GET /filter
--- more_headers
Accept-Encoding: gzip, br
--- error_code: 404



=== TEST 13: zstd_min_length with two values
--- config
    location /filter {
        zstd on;
        zstd_min_length 10 20;
    }
--- request
GET /filter
--- must_die
--- error_log
invalid number of arguments in "zstd_min_length" directive



=== TEST 14: zstd_comp_level set twice in one block
--- config
    location /filter {
        zstd on;
        zstd_comp_level -1;
        zstd_comp_level 5;
    }
--- request
GET /filter
--- must_die
--- error_log
"zstd_comp_level" directive is duplicate



=== TEST 15: Accept-Encoding, q=0 declines zstd
--- more_headers
Accept-Encoding: zstd;q=0
--- response_headers
!Content-Encoding




=== TEST 16: Accept-Encoding, zstdx is another coding
--- more_headers
Accept-Encoding: zstdx
--- response_headers
!Content-Encoding




=== TEST 17: Accept-Encoding, zstd after x-zstd
--- more_headers
Accept-Encoding: x-zstd, zstd
--- response_headers
Content-Encoding: zstd




=== TEST 18: Accept-Encoding, tab before zstd
--- more_headers eval
"Accept-Encoding: gzip,\tzstd"
--- response_headers
Content-Encoding: zstd




=== TEST 19: Accept-Encoding, junk after the coding name
--- more_headers
Accept-Encoding: zstd x
--- response_headers
!Content-Encoding




=== TEST 20: Accept-Encoding, quote after the coding name
--- more_headers
Accept-Encoding: zstd"x
--- response_headers
!Content-Encoding




=== TEST 21: Accept-Encoding, OWS before the parameter
--- more_headers
Accept-Encoding: zstd ;q=0
--- response_headers
!Content-Encoding




=== TEST 22: Accept-Encoding, OWS after the semicolon
--- more_headers
Accept-Encoding: zstd; q=0
--- response_headers
!Content-Encoding




=== TEST 23: Accept-Encoding, empty parameter is skipped
--- more_headers
Accept-Encoding: zstd;;q=1
--- response_headers
Content-Encoding: zstd




=== TEST 24: Accept-Encoding, q after an unknown parameter
--- more_headers
Accept-Encoding: zstd;foo=bar;q=0
--- response_headers
!Content-Encoding




=== TEST 25: Accept-Encoding, quoted parameter value with a comma and q
--- more_headers
Accept-Encoding: zstd;foo="a,b;q=1";q=0
--- response_headers
!Content-Encoding




=== TEST 26: Accept-Encoding, unterminated quoted string at the end
--- more_headers
Accept-Encoding: gzip;foo="bar, zstd
--- response_headers
!Content-Encoding




=== TEST 27: Accept-Encoding, quoted string in the coding position
--- more_headers
Accept-Encoding: "a,zstd ";q=1
--- response_headers
!Content-Encoding




=== TEST 28: Accept-Encoding, two q parameters
--- more_headers
Accept-Encoding: zstd;q=0.5;q=1
--- response_headers
!Content-Encoding




=== TEST 29: Accept-Encoding, q above 1
--- more_headers
Accept-Encoding: zstd;q=1.001
--- response_headers
!Content-Encoding




=== TEST 30: Accept-Encoding, quoted q value
--- more_headers
Accept-Encoding: zstd;q="1"
--- response_headers
!Content-Encoding




=== TEST 31: Accept-Encoding, coding and q in upper case
--- more_headers
Accept-Encoding: ZSTD;Q=0.001
--- response_headers
Content-Encoding: zstd




=== TEST 32: Accept-Encoding, a star does not select zstd
--- more_headers
Accept-Encoding: *
--- response_headers
!Content-Encoding




=== TEST 33: Accept-Encoding, the first occurrence wins
--- more_headers
Accept-Encoding: zstd;q=0, zstd
--- response_headers
!Content-Encoding




=== TEST 34: Accept-Encoding, zstd on a second line after 25 headers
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



=== TEST 35: q-values, gzip with a higher q wins
--- config
    location /t {
        zstd on;
        zstd_types text/plain;
        gzip on;
        gzip_types text/plain;
        alias ../../t/suite/test;
    }
--- more_headers
Accept-Encoding: zstd;q=0.5, gzip;q=0.9
--- response_headers
Content-Encoding: gzip



=== TEST 36: q-values, br with a higher q stops zstd
--- more_headers
Accept-Encoding: br;q=1, zstd;q=0.5
--- response_headers
!Content-Encoding



=== TEST 37: q-values, zstd wins a tie with gzip
--- config
    location /t {
        zstd on;
        zstd_types text/plain;
        gzip on;
        gzip_types text/plain;
        alias ../../t/suite/test;
    }
--- more_headers
Accept-Encoding: gzip, zstd
--- response_headers
Content-Encoding: zstd



=== TEST 38: q-values, zstd wins a tie with gzip and br
--- config
    location /t {
        zstd on;
        zstd_types text/plain;
        gzip on;
        gzip_types text/plain;
        alias ../../t/suite/test;
    }
--- more_headers
Accept-Encoding: br;q=0.9, gzip;q=0.9, zstd;q=0.9
--- response_headers
Content-Encoding: zstd



=== TEST 39: q-values, zstd with the higher q wins
--- config
    location /t {
        zstd on;
        zstd_types text/plain;
        gzip on;
        gzip_types text/plain;
        alias ../../t/suite/test;
    }
--- more_headers
Accept-Encoding: gzip;q=0.5, zstd;q=0.6
--- response_headers
Content-Encoding: zstd
