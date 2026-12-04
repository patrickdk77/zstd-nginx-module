use Test::Nginx::Socket;

add_block_preprocessor(sub {
    my $block = shift;

    if (!defined $block->config) {
        $block->set_value("config", <<'END');
    location /t {
        zstd on;
        zstd_types text/plain;
        zstd_bypass $arg_nozstd $http_x_no_zstd;
        alias ../../t/suite/test;
    }
END
    }
});

repeat_each(2);
plan tests => repeat_each() * (blocks() * 3);
run_tests();


__DATA__

=== TEST 1: zstd_bypass with no value set compresses
--- request
GET /t
--- more_headers
Accept-Encoding: zstd
--- response_headers
Content-Encoding: zstd
Vary: Accept-Encoding



=== TEST 2: zstd_bypass with an argument set sends identity with Vary
--- request
GET /t?nozstd=1
--- more_headers
Accept-Encoding: zstd
--- response_headers
!Content-Encoding
Vary: Accept-Encoding



=== TEST 3: zstd_bypass with a request header set sends identity
--- request
GET /t
--- more_headers
Accept-Encoding: zstd
X-No-Zstd: yes
--- response_headers
!Content-Encoding
Vary: Accept-Encoding



=== TEST 4: zstd_bypass treats "0" as not set
--- request
GET /t?nozstd=0
--- more_headers
Accept-Encoding: zstd
--- response_headers
Content-Encoding: zstd
Vary: Accept-Encoding



=== TEST 5: zstd_bypass leaves gzip to the gzip filter
--- config
    location /t {
        zstd on;
        zstd_types text/plain;
        zstd_bypass $arg_nozstd;
        gzip on;
        gzip_types text/plain;
        alias ../../t/suite/test;
    }
--- request
GET /t?nozstd=1
--- more_headers
Accept-Encoding: gzip, zstd
--- response_headers
Content-Encoding: gzip
Vary: Accept-Encoding
