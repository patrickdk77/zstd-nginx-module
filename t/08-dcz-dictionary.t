use Test::Nginx::Socket;
use Compress::Zlib qw(crc32);
use Cwd qw(realpath);
use Digest::SHA qw(sha256_hex);
use File::Temp qw(tempdir tempfile);
use IO::Socket::INET;

sub write_file {
    my ($file, $data) = @_;

    open(my $fh, '>:raw', $file) or die "$file: $!\n";
    print $fh $data;
    close($fh);
}

our $dir = realpath(tempdir(CLEANUP => 1));

our $dict = CORE::join('', map { "line $_ of the dictionary that t/08 serves\n" }
                                1 .. 2000);
our $hex = sha256_hex($dict);
our $len = length $dict;
our $etag = '"' . substr($hex, 0, 16) . '"';
our $file = "$dir/site-$hex.dict";

write_file($file, $dict);

our $no_brotli = system('brotli --version >/dev/null 2>&1') != 0;

if ($no_brotli) {
    write_file("$file.br", "stands in for brotli\n");

} else {
    system('brotli', '-q', '11', '-w', '24', '-k', '-f', $file) == 0
        or die "brotli failed\n";
}

our $br_body = do {
    local $/;
    open(my $fh, '<:raw', "$file.br") or die "$file.br: $!\n";
    <$fh>;
};
our $br_len = length $br_body;
our $br_etag = sprintf('"%s-%08x"', substr($hex, 0, 16), crc32($br_body));

sub digest {
    return sha256_hex($_[0]) . ' ' . length($_[0]);
}

sub hex_body {
    return unpack('H*', $_[0]);
}

sub unzstd {
    my ($data) = @_;
    my ($fh, $tmp) = tempfile(UNLINK => 1);

    binmode($fh);
    print $fh $data;
    close($fh);

    my $out = `zstd -dcq $tmp 2>/dev/null`;

    return $? == 0 ? $out : undef;
}

sub fetch {
    my ($method, $headers) = @_;
    my $s = IO::Socket::INET->new(
        PeerAddr => '127.0.0.1',
        PeerPort => $Test::Nginx::Util::ServerPortForClient)
        or return ('no connection', 'no ETag', '');

    print $s "$method /zstd-dcz-dictionary HTTP/1.0\r\nHost: localhost\r\n"
             . $headers . "\r\n";

    local $/;
    my $res = <$s>;
    close($s);

    my ($head, $body) = split /\r\n\r\n/, $res // '', 2;
    my ($status) = ($head // '') =~ m{^HTTP/1\.\d (\d+)};
    my ($etag) = ($head // '') =~ /\r\nETag: ("[^"]*")/i;

    return ($status // 'no status', $etag // 'no ETag', $body // '');
}

sub zst {
    my ($data) = @_;
    my $raw = unzstd($data);

    return "does not decode" if !defined $raw;

    my (undef, $etag) = fetch('HEAD', "Accept-Encoding: zstd\r\n");
    my $want = sprintf('"%s-%08x"', substr($hex, 0, 16), crc32($data));

    return sprintf("%s %d, %s than the file, ETag %s", sha256_hex($raw),
                   length($raw),
                   length($data) < length($raw) ? "smaller" : "not smaller",
                   $etag eq $want ? "names these bytes" : "$etag, not $want");
}

sub inm {
    my (undef, $zst) = fetch('HEAD', "Accept-Encoding: zstd\r\n");
    my @status;

    for my $h ("Accept-Encoding: zstd\r\nIf-None-Match: $zst\r\n",
               "Accept-Encoding: zstd\r\nIf-None-Match: $etag\r\n",
               "If-None-Match: $zst\r\n",
               "If-None-Match: $etag\r\n")
    {
        my ($status) = fetch('GET', $h);
        push @status, $status;
    }

    return "@status";
}

sub br_file {
    return $_[0] eq $br_body ? "the .br file" : length($_[0]) . " other bytes";
}

sub unbrotli {
    my ($fh, $tmp) = tempfile(UNLINK => 1);

    binmode($fh);
    print $fh $_[0];
    close($fh);

    my $raw = `brotli -dc $tmp 2>/dev/null`;

    return sha256_hex($raw) . ' ' . length($raw);
}

sub inm_br {
    my (undef, $zst) = fetch('HEAD', "Accept-Encoding: zstd\r\n");
    my @status;

    for my $h ("Accept-Encoding: br\r\nIf-None-Match: $br_etag\r\n",
               "Accept-Encoding: br\r\nIf-None-Match: $zst\r\n",
               "Accept-Encoding: br\r\nIf-None-Match: $etag\r\n",
               "Accept-Encoding: zstd\r\nIf-None-Match: $br_etag\r\n",
               "If-None-Match: $br_etag\r\n")
    {
        my ($status) = fetch('GET', $h);
        push @status, $status;
    }

    return "@status";
}

sub nginx_t {
    my ($http) = @_;
    my $prefix = tempdir(CLEANUP => 1);
    my $nginx = $ENV{TEST_NGINX_BINARY} || 'nginx';
    my $load = '';

    for my $m (split ' ', $ENV{TEST_NGINX_LOAD_MODULES} || '') {
        $load .= "load_module $m;\n";
    }

    mkdir("$prefix/logs") or die "mkdir $prefix/logs: $!\n";
    open(my $fh, '>', "$prefix/nginx.conf") or die "$prefix/nginx.conf: $!\n";
    print $fh "${load}events {}\nhttp {\n$http\n}\n";
    close($fh);

    my $out = `timeout -k 1 10 $nginx -t -p $prefix/ -c $prefix/nginx.conf 2>&1`;

    return ($? >> 8, $out);
}

my ($rc, $out);

($rc, $out) = nginx_t("set_real_ip_from 127.0.0.1; server {}");
our $no_realip = $rc != 0;

die "nginx -t failed for set_real_ip_from:\n$out"
    if $no_realip && $out !~ /unknown directive "set_real_ip_from"/;

repeat_each(2);
no_shuffle();
plan tests => repeat_each() * 134 + 19;

($rc, $out) = nginx_t("zstd on; zstd_dcz_dictionary_uri dict; server {}");
is($rc, 1, 'a relative zstd_dcz_dictionary_uri fails nginx -t');
like($out, qr/"zstd_dcz_dictionary_uri" directive must start with "\/"/,
     'zstd_dcz_dictionary_uri must start with a slash');

($rc, $out) = nginx_t("zstd on; zstd_dcz_dictionary_uri /; server {}");
is($rc, 1, 'zstd_dcz_dictionary_uri / fails nginx -t');
like($out, qr/"zstd_dcz_dictionary_uri" directive must not be "\/"/,
     'zstd_dcz_dictionary_uri cannot take the home page');

($rc, $out) = nginx_t("zstd on; zstd_dcz_dictionary_uri /d?x; server {}");
is($rc, 1, 'a URI with a query fails nginx -t');
like($out, qr/"zstd_dcz_dictionary_uri" directive has a character/,
     'zstd_dcz_dictionary_uri takes path characters only');

for my $uri ('/a//d', '/a/./d', '/a/../d', '/d/.', '/d/..') {
    ($rc, $out) = nginx_t("zstd on; zstd_dcz_dictionary_uri $uri; server {}");
    is($rc, 1, "zstd_dcz_dictionary_uri $uri fails nginx -t");
    like($out, qr/"zstd_dcz_dictionary_uri" directive must be a normalized path/,
         "zstd_dcz_dictionary_uri $uri is not normalized");
}

($rc, $out) = nginx_t("zstd on; zstd_dcz_dictionary_uri /.d/..d/d./; server {}");
is($rc, 0, 'segments that only start or end with dots pass nginx -t');

($rc, $out) = nginx_t("server { location / { zstd_dcz_dictionary_uri /d; } }");
is($rc, 1, 'zstd_dcz_dictionary_uri in a location fails nginx -t');
like($out, qr/"zstd_dcz_dictionary_uri" directive is not allowed here/,
     'zstd_dcz_dictionary_uri is an http or server directive');

run_tests();


__DATA__

=== TEST 1: zstd on at http level serves the file
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file;"
--- config
--- request
GET /zstd-dcz-dictionary
--- response_headers eval
"Content-Type: application/octet-stream
Content-Length: $::len
ETag: $::etag
Use-As-Dictionary: match=\"/*\"
Cache-Control: public, max-age=31536000
Accept-Ranges: bytes
Vary: Accept-Encoding
!Content-Encoding"
--- response_body_filters eval
\&main::digest
--- response_body eval
"$::hex $::len"



=== TEST 2: HEAD gets the headers and no body
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file;"
--- config
--- request
HEAD /zstd-dcz-dictionary
--- response_headers eval
"Content-Length: $::len
ETag: $::etag
Use-As-Dictionary: match=\"/*\""
--- response_body



=== TEST 3: a query string does not change the answer
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file;"
--- config
--- request eval
"GET /zstd-dcz-dictionary?h=" . substr($::hex, 0, 16)
--- response_headers eval
"ETag: $::etag"
--- response_body_filters eval
\&main::digest
--- response_body eval
"$::hex $::len"



=== TEST 4: a location for the same URI never sees the request
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file;"
--- config
    location = /zstd-dcz-dictionary {
        return 404;
    }
--- request
GET /zstd-dcz-dictionary
--- response_body_filters eval
\&main::digest
--- response_body eval
"$::hex $::len"



=== TEST 5: zstd on at server level serves it too
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;
--- request
GET /zstd-dcz-dictionary
--- response_body_filters eval
\&main::digest
--- response_body eval
"$::hex $::len"



=== TEST 6: a second server serves its own copy
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file;

    server {
        listen \$TEST_NGINX_SERVER_PORT;
        server_name other.test;

        location / {
            return 404;
        }
    }"
--- config
--- request
GET /zstd-dcz-dictionary
--- more_headers
Host: other.test
--- response_body_filters eval
\&main::digest
--- response_body eval
"$::hex $::len"



=== TEST 7: POST gets 405
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file;"
--- config
--- request
POST /zstd-dcz-dictionary
hello
--- error_code: 405
--- response_body_like: 405 Not Allowed



=== TEST 8: a GET with a body is served
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file;"
--- config
--- request
GET /zstd-dcz-dictionary
hello
--- response_body_filters eval
\&main::digest
--- response_body eval
"$::hex $::len"



=== TEST 9: If-None-Match with the ETag gets 304
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file;"
--- config
--- request
GET /zstd-dcz-dictionary
--- more_headers eval
"If-None-Match: $::etag"
--- error_code: 304
--- response_body



=== TEST 10: a range request gets 206
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file;"
--- config
--- request
GET /zstd-dcz-dictionary
--- more_headers
Range: bytes=0-9
--- error_code: 206
--- response_headers eval
"Content-Range: bytes 0-9/$::len"
--- response_body_filters eval
\&main::hex_body
--- response_body eval
unpack('H*', substr($::dict, 0, 10))



=== TEST 11: expires at server level replaces Cache-Control
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file;"
--- config
    expires 1h;
--- request
GET /zstd-dcz-dictionary
--- response_headers
Cache-Control: max-age=3600
--- response_body_filters eval
\&main::digest
--- response_body eval
"$::hex $::len"



=== TEST 12: a longer URI is not the dictionary
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file;"
--- config
--- request
GET /zstd-dcz-dictionaryx
--- error_code: 404
--- response_body_like: 404 Not Found



=== TEST 13: zstd on only in a location does not serve it
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    location /zstd {
        zstd on;
    }
--- request
GET /zstd-dcz-dictionary
--- error_code: 404
--- response_body_like: 404 Not Found



=== TEST 14: zstd_dcz off at server level does not serve it
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file;"
--- config
    zstd_dcz off;
--- request
GET /zstd-dcz-dictionary
--- error_code: 404
--- response_body_like: 404 Not Found



=== TEST 15: zstd_dcz_dictionary_uri moves it
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file;"
--- config
    zstd_dcz_dictionary_uri /dict/d.bin;
--- request
GET /dict/d.bin
--- response_headers eval
"ETag: $::etag"
--- response_body_filters eval
\&main::digest
--- response_body eval
"$::hex $::len"



=== TEST 16: the default URI is free after zstd_dcz_dictionary_uri
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file;"
--- config
    zstd_dcz_dictionary_uri /dict/d.bin;
--- request
GET /zstd-dcz-dictionary
--- error_code: 404
--- response_body_like: 404 Not Found



=== TEST 17: realip runs before the dictionary is served
--- skip_eval: 2: $::no_realip
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file;
    log_format realip '\$remote_addr \$uri \$status';"
--- config
    set_real_ip_from 127.0.0.1;
    real_ip_header X-Forwarded-For;
    access_log logs/access.log realip;
--- request
GET /zstd-dcz-dictionary
--- more_headers
X-Forwarded-For: 192.0.2.7
--- error_code: 200
--- access_log
192.0.2.7 /zstd-dcz-dictionary 200



=== TEST 18: a server-level return does not stop it
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file;"
--- config
    return 404;
--- request
GET /zstd-dcz-dictionary
--- response_body_filters eval
\&main::digest
--- response_body eval
"$::hex $::len"



=== TEST 19: a subrequest for the URI goes to its location
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file;"
--- config
    location = /zstd-dcz-dictionary {
        return 200 "from the location\n";
    }

    location = /page.html {
        ssi on;
    }
--- user_files
>>> page.html
<!--# include virtual="/zstd-dcz-dictionary" -->
--- request
GET /page.html
--- response_body eval
"from the location\n\n"



=== TEST 20: error_page with the URI gives the normal 404
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file;"
--- config
    error_page 404 /zstd-dcz-dictionary;
--- request
GET /missing
--- error_code: 404
--- response_headers
!ETag
!Use-As-Dictionary
--- response_body_like: 404 Not Found



=== TEST 21: without a file nothing is served
--- http_config
    zstd on;
--- config
--- request
GET /zstd-dcz-dictionary
--- error_code: 404
--- response_body_like: 404 Not Found



=== TEST 22: without a file the URI reaches the locations
--- http_config
    zstd on;
--- config
    location = /zstd-dcz-dictionary {
        return 200 "the site's own page\n";
    }
--- request
GET /zstd-dcz-dictionary
--- response_headers
!Use-As-Dictionary
--- response_body
the site's own page



=== TEST 23: a client that accepts zstd gets the file compressed
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file;"
--- config
--- request
GET /zstd-dcz-dictionary
--- more_headers
Accept-Encoding: gzip, deflate, zstd
--- response_headers_like eval
"Content-Type: application/octet-stream
Content-Encoding: zstd
Content-Length: \\d+
ETag: \"" . substr($::hex, 0, 16) . "-[0-9a-f]{8}\"
Use-As-Dictionary: match=\"/\\*\"
Cache-Control: public, max-age=31536000
Accept-Ranges: bytes
Vary: Accept-Encoding"
--- response_body_filters eval
\&main::zst
--- response_body eval
"$::hex $::len, smaller than the file, ETag names these bytes"



=== TEST 24: any q above 0 for zstd gets the compressed copy
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file;"
--- config
--- request
GET /zstd-dcz-dictionary
--- more_headers
Accept-Encoding: gzip, zstd;q=0.1
--- response_headers
Content-Encoding: zstd
--- response_body_filters eval
\&main::zst
--- response_body eval
"$::hex $::len, smaller than the file, ETag names these bytes"



=== TEST 25: zstd;q=0 gets the raw bytes
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file;"
--- config
--- request
GET /zstd-dcz-dictionary
--- more_headers
Accept-Encoding: gzip, zstd;q=0
--- response_headers eval
"!Content-Encoding
Content-Length: $::len
ETag: $::etag
Vary: Accept-Encoding"
--- response_body_filters eval
\&main::digest
--- response_body eval
"$::hex $::len"



=== TEST 26: HEAD with zstd gets the compressed copy's headers
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file;"
--- config
--- request
HEAD /zstd-dcz-dictionary
--- more_headers
Accept-Encoding: zstd
--- response_headers_like eval
"Content-Encoding: zstd
ETag: \"" . substr($::hex, 0, 16) . "-[0-9a-f]{8}\""
--- response_body



=== TEST 27: If-None-Match matches only its own representation
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file;"
--- config
--- request
GET /zstd-dcz-dictionary
--- response_body_filters eval
\&main::inm
--- response_body chomp
304 200 200 304



=== TEST 28: a range of the compressed copy
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file;"
--- config
--- request
GET /zstd-dcz-dictionary
--- more_headers
Accept-Encoding: zstd
Range: bytes=0-3
--- error_code: 206
--- response_headers_like
Content-Encoding: zstd
Content-Range: bytes 0-3/\d+
--- response_body_filters eval
\&main::hex_body
--- response_body chomp
28b52ffd



=== TEST 29: gzip_vary on gives one Vary line
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file; gzip_vary on;"
--- config
--- request
GET /zstd-dcz-dictionary
--- more_headers
Accept-Encoding: zstd
--- raw_response_headers_like: ^(?!.*\r\nVary:.*\r\nVary:).*\r\nVary: Accept-Encoding\r\n
--- response_body_filters eval
\&main::zst
--- response_body eval
"$::hex $::len, smaller than the file, ETag names these bytes"



=== TEST 30: a client that accepts br gets the .br file
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file;"
--- config
--- request
GET /zstd-dcz-dictionary
--- more_headers
Accept-Encoding: gzip, deflate, br, zstd
--- response_headers eval
"Content-Type: application/octet-stream
Content-Encoding: br
Content-Length: $::br_len
ETag: $::br_etag
Use-As-Dictionary: match=\"/*\"
Cache-Control: public, max-age=31536000
Accept-Ranges: bytes
Vary: Accept-Encoding"
--- response_body_filters eval
\&main::br_file
--- response_body chomp
the .br file



=== TEST 31: the brotli copy decodes to the file
--- skip_eval: 3: $::no_brotli
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file;"
--- config
--- request
GET /zstd-dcz-dictionary
--- more_headers
Accept-Encoding: br
--- response_headers
Content-Encoding: br
--- response_body_filters eval
\&main::unbrotli
--- response_body eval
"$::hex $::len"



=== TEST 32: a lower q for br than for zstd gets the zstd copy
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file;"
--- config
--- request
GET /zstd-dcz-dictionary
--- more_headers
Accept-Encoding: br;q=0.5, zstd
--- response_headers
Content-Encoding: zstd
--- response_body_filters eval
\&main::zst
--- response_body eval
"$::hex $::len, smaller than the file, ETag names these bytes"



=== TEST 33: br;q=0 gets the zstd copy
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file;"
--- config
--- request
GET /zstd-dcz-dictionary
--- more_headers
Accept-Encoding: br;q=0, zstd
--- response_headers
Content-Encoding: zstd
--- response_body_filters eval
\&main::zst
--- response_body eval
"$::hex $::len, smaller than the file, ETag names these bytes"



=== TEST 34: gzip alone gets the raw bytes
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file;"
--- config
--- request
GET /zstd-dcz-dictionary
--- more_headers
Accept-Encoding: gzip
--- response_headers eval
"!Content-Encoding
Content-Length: $::len
ETag: $::etag
Vary: Accept-Encoding"
--- response_body_filters eval
\&main::digest
--- response_body eval
"$::hex $::len"



=== TEST 35: br alone gets the .br file
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file;"
--- config
--- request
GET /zstd-dcz-dictionary
--- more_headers
Accept-Encoding: br
--- response_headers eval
"Content-Encoding: br
ETag: $::br_etag"
--- response_body_filters eval
\&main::br_file
--- response_body chomp
the .br file



=== TEST 36: HEAD with br gets the brotli copy's headers
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file;"
--- config
--- request
HEAD /zstd-dcz-dictionary
--- more_headers
Accept-Encoding: br, zstd
--- response_headers eval
"Content-Encoding: br
Content-Length: $::br_len
ETag: $::br_etag"
--- response_body



=== TEST 37: the brotli copy's ETag matches only the brotli copy
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file;"
--- config
--- request
GET /zstd-dcz-dictionary
--- response_body_filters eval
\&main::inm_br
--- response_body chomp
304 200 200 200 200



=== TEST 38: a range of the brotli copy
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file;"
--- config
--- request
GET /zstd-dcz-dictionary
--- more_headers
Accept-Encoding: br
Range: bytes=0-9
--- error_code: 206
--- response_headers eval
"Content-Encoding: br
Content-Range: bytes 0-9/$::br_len"
--- response_body_filters eval
\&main::hex_body
--- response_body eval
unpack('H*', substr($::br_body, 0, 10))
