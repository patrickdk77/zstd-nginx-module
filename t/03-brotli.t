use Test::Nginx::Socket;
use File::Temp qw(tempdir);

sub nginx_accepts {
    my ($directive, $directives) = @_;
    my $dir = tempdir(CLEANUP => 1);
    my $nginx = $ENV{TEST_NGINX_BINARY} || 'nginx';
    my $load = '';

    for my $m (split ' ', $ENV{TEST_NGINX_LOAD_MODULES} || '') {
        $load .= "load_module $m;\n";
    }

    mkdir("$dir/logs") or die "mkdir $dir/logs: $!\n";
    open(my $fh, '>', "$dir/nginx.conf") or die "$dir/nginx.conf: $!\n";
    print $fh "${load}events {}\nhttp { $directives }\n";
    close($fh);

    my $out = `$nginx -q -t -p $dir/ -c $dir/nginx.conf 2>&1`;

    return 1 if $? == 0;
    return 0 if $out =~ /unknown directive "\Q$directive\E"/;

    die "nginx -t failed for \"$directives\":\n$out";
}

plan(skip_all => 'nginx has no ngx_brotli')
    unless nginx_accepts('brotli', 'brotli on; brotli_static on;');

our $no_gzip_static = !nginx_accepts('gzip_static', 'gzip_static on;');

repeat_each(2);
plan tests => repeat_each() * (blocks() * 2);
run_tests();


__DATA__

=== TEST 1: zstd and brotli filters, zstd runs first
--- config
    location /t {
        zstd on;
        zstd_types text/plain;
        brotli on;
        brotli_types text/plain;
        alias ../../t/suite/test;
    }
--- request
GET /t
--- more_headers
Accept-Encoding: br, zstd
--- response_headers
Content-Encoding: zstd



=== TEST 2: zstd and brotli filters, br alone gets br
--- config
    location /t {
        zstd on;
        zstd_types text/plain;
        brotli on;
        brotli_types text/plain;
        alias ../../t/suite/test;
    }
--- request
GET /t
--- more_headers
Accept-Encoding: br
--- response_headers
Content-Encoding: br



=== TEST 3: zstd_static and brotli_static, zstd_static runs first
--- config
    location /s.txt {
        zstd_static on;
        brotli_static on;
    }
--- user_files
>>> s.txt
plain
>>> s.txt.br
br
>>> s.txt.zst
zstd
--- request
GET /s.txt
--- more_headers
Accept-Encoding: br, zstd
--- response_headers
Content-Encoding: zstd



=== TEST 4: zstd_static and brotli_static, br alone gets br
--- config
    location /s.txt {
        zstd_static on;
        brotli_static on;
    }
--- user_files
>>> s.txt
plain
>>> s.txt.br
br
>>> s.txt.zst
zstd
--- request
GET /s.txt
--- more_headers
Accept-Encoding: br
--- response_headers
Content-Encoding: br



=== TEST 5: zstd_static runs before brotli_static and gzip_static
--- skip_eval: 2: $::no_gzip_static
--- config
    location /s.txt {
        zstd_static on;
        brotli_static on;
        gzip_static on;
    }
--- user_files
>>> s.txt
plain
>>> s.txt.br
br
>>> s.txt.gz
gzip
>>> s.txt.zst
zstd
--- request
GET /s.txt
--- more_headers
Accept-Encoding: gzip, br, zstd
--- response_headers
Content-Encoding: zstd



=== TEST 6: zstd and brotli filters, br with a higher q
--- config
    location /t {
        zstd on;
        zstd_types text/plain;
        brotli on;
        brotli_types text/plain;
        alias ../../t/suite/test;
    }
--- request
GET /t
--- more_headers
Accept-Encoding: br;q=1, zstd;q=0.5
--- response_headers
Content-Encoding: br



=== TEST 7: zstd_static and brotli_static, br with a higher q
--- config
    location /s.txt {
        zstd_static on;
        brotli_static on;
    }
--- user_files
>>> s.txt
plain
>>> s.txt.br
br
>>> s.txt.zst
zstd
--- request
GET /s.txt
--- more_headers
Accept-Encoding: br;q=1, zstd;q=0.5
--- response_headers
Content-Encoding: br
