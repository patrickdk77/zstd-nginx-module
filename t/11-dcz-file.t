use Test::Nginx::Socket;
use Compress::Zlib qw(crc32);
use Cwd qw(realpath);
use Digest::SHA qw(sha256_hex);
use File::Temp qw(tempdir);
use POSIX qw(mkfifo);

sub write_file {
    my ($file, $data) = @_;

    open(my $fh, '>:raw', $file) or die "$file: $!\n";
    print $fh $data;
    close($fh);
}

our $dir = realpath(tempdir(CLEANUP => 1));

our $dict = CORE::join('', map { "dictionary line $_ of the dcz file test\n" }
                                1 .. 3000);
our $hex = sha256_hex($dict);
our $HEX = uc $hex;
our $mixed = CORE::join('', map { $_ % 2 ? uc substr($hex, $_, 1)
                                          : substr($hex, $_, 1) } 0 .. 63);
our $etag = '"' . substr($hex, 0, 16) . '"';

die "the test hash has no mixed case form\n"
    if $mixed eq $hex || $mixed eq $HEX;

write_file("$dir/site-$_.dict", $dict) for ($hex, $HEX, $mixed);
symlink("site-$hex.dict", "$dir/current.dict") or die "symlink: $!\n";

our $other = CORE::join('', map { "other line $_ of the dcz file test\n" }
                                 1 .. 3000);
our $other_hex = sha256_hex($other);
our $other_etag = '"' . substr($other_hex, 0, 16) . '"';

write_file("$dir/other-$other_hex.dict", $other);

our $claimed = sha256_hex('not the dictionary');

write_file("$dir/wrong-$claimed.dict", $dict);

our $br_dict = CORE::join('', map { "brotli line $_ of the dcz file test\n" }
                                   1 .. 3000);
our $br_hex = sha256_hex($br_dict);

mkdir("$dir/store") or die "mkdir $dir/store: $!\n";
mkdir("$dir/links") or die "mkdir $dir/links: $!\n";
write_file("$dir/store/site-$br_hex.dict", $br_dict);
write_file("$dir/store/site-$br_hex.dict.br", "the sibling of the target\n");
symlink("../store/site-$br_hex.dict", "$dir/links/current.dict")
    or die "symlink: $!\n";
write_file("$dir/links/current.dict.br", "not the sibling of the target\n");

our $br_etag = sprintf('"%s-%08x"', substr($br_hex, 0, 16),
                       crc32("the sibling of the target\n"));

sub digest {
    return sha256_hex($_[0]) . ' ' . length($_[0]);
}

sub re {
    my $s = CORE::join('', @_);

    return qr/$s/;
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

    my $cmd = "timeout -k 1 10 $nginx -t -p $prefix/ -c $prefix/nginx.conf";
    my $out = `$cmd 2>&1`;
    my $rc = $? >> 8;

    if (open(my $log, '<', "$prefix/logs/error.log")) {
        local $/;
        $out .= <$log>;
        close($log);
    }

    return ($rc, $out);
}

repeat_each(2);
no_shuffle();
plan tests => repeat_each() * (blocks() * 3 + 3) + 36;

my ($rc, $out, @lines);
my $len = length $dict;
my $bad = realpath(tempdir(CLEANUP => 1));
my $empty_hex = sha256_hex('');

($rc, $out) = nginx_t("zstd on; zstd_dcz_dictionary $dir/site-$HEX.dict;"
                      . " server {}");
is($rc, 0, 'an upper case name passes nginx -t');
like($out, re(qr/zstd_dcz_dictionary "\Q$dir\E\/site-$HEX\.dict": $len bytes,/,
              qr/ SHA-256 $hex, 1 CDicts of \d+ bytes in total$/m),
     'the log line gives the hash in lower case and the CDicts');

($rc, $out) = nginx_t("zstd on; zstd_dcz_dictionary $dir/links/current.dict;"
                      . " server {}");
is($rc, 0, 'a symlink to a file with a .br sibling passes nginx -t');
like($out, re(qr/zstd_dcz_dictionary "\Q$dir\E\/store\/site-$br_hex\.dict": /,
              qr/.*, br copy "\Q$dir\E\/store\/site-$br_hex\.dict\.br" of /,
              qr/26 bytes$/m),
     'the log line gives the .br next to the target and its size');

($rc, $out) = nginx_t("zstd on; zstd_dcz_dictionary $dir/current.dict;"
                      . " server {}");
is($rc, 0, 'a symlink to a hashed name passes nginx -t');
like($out, qr/zstd_dcz_dictionary "\Q$dir\E\/site-$hex\.dict": /,
     'the log line names the resolved path');

($rc, $out) = nginx_t("zstd on; zstd_dcz_dictionary $dir/current.dict;\n"
                      . "zstd_comp_level 3;\n"
                      . "server { server_name a; }\n"
                      . "server { server_name b;"
                      . " zstd_dcz_dictionary $dir/site-$hex.dict;"
                      . " location /a { zstd_comp_level 5; } }");
@lines = $out =~ /(zstd_dcz_dictionary "[^"]*": .*)/g;
is($rc, 0, 'one file named twice passes nginx -t');
is(scalar(@lines), 1, 'a file named twice is loaded once');
like($lines[0] // '', qr/, 2 CDicts of \d+ bytes in total/,
     'a file named twice has one CDict per level');

($rc, $out) = nginx_t("zstd_dcz_dictionary $dir/site-$hex.dict;\n"
                      . "server { location / { zstd on; } }");
is($rc, 0, 'a file on a server that does not serve it passes nginx -t');
like($out, qr/ SHA-256 $hex, 0 CDicts of 0 bytes in total$/m,
     'a server that does not serve the file builds no CDict');

write_file("$bad/nohash.dict", $dict);
($rc, $out) = nginx_t("zstd_dcz_dictionary $bad/nohash.dict; server {}");
is($rc, 1, 'a name without a hash fails nginx -t');
like($out, re(qr/zstd_dcz_dictionary "\Q$bad\E\/nohash\.dict" resolves to /,
              qr/"\Q$bad\E\/nohash\.dict", whose name must have exactly one /,
              qr/run of 64 hex digits, the SHA-256 of the file/),
     'a name without a hash names the rule');

symlink("nohash.dict", "$bad/link.dict") or die "symlink: $!\n";
($rc, $out) = nginx_t("zstd_dcz_dictionary $bad/link.dict; server {}");
is($rc, 1, 'a symlink to a name without a hash fails nginx -t');
like($out, qr/"\Q$bad\E\/link\.dict" resolves to "\Q$bad\E\/nohash\.dict",/,
     'a symlink to a name without a hash names both paths');

write_file("$bad/two-$hex-$other_hex.dict", $dict);
($rc, $out) = nginx_t("zstd_dcz_dictionary $bad/two-$hex-$other_hex.dict;"
                      . " server {}");
is($rc, 1, 'a name with two hashes fails nginx -t');
like($out, re(qr/has more than one run of 64 hex digits in its name, it must /,
              qr/have exactly one, the SHA-256 of the file/),
     'a name with two hashes names the rule');

write_file("$bad/a$hex.dict", $dict);
($rc, $out) = nginx_t("zstd_dcz_dictionary $bad/a$hex.dict; server {}");
is($rc, 1, 'a run of 65 hex digits fails nginx -t');
like($out, qr/whose name must have exactly one run of 64 hex digits/,
     'a run of 65 hex digits is not a hash');

write_file("$bad/empty-$empty_hex.dict", '');
($rc, $out) = nginx_t("zstd_dcz_dictionary $bad/empty-$empty_hex.dict;"
                      . " server {}");
is($rc, 1, 'an empty file fails nginx -t');
like($out, qr/zstd_dcz_dictionary "\Q$bad\E\/empty-$empty_hex\.dict" is empty/,
     'an empty file is rejected');

mkfifo("$bad/fifo-$hex.dict", 0600) or die "mkfifo: $!\n";
($rc, $out) = nginx_t("zstd_dcz_dictionary $bad/fifo-$hex.dict; server {}");
is($rc, 1, 'a FIFO fails nginx -t at once');
like($out, re(qr/zstd_dcz_dictionary "\Q$bad\E\/fifo-$hex\.dict" is not a /,
              qr/regular file/),
     'a FIFO is not a regular file');

open(my $fh, '>', "$bad/big-$hex.dict") or die "$bad/big-$hex.dict: $!\n";
truncate($fh, 100 * 1024 * 1024 + 1) or die "truncate: $!\n";
close($fh);
($rc, $out) = nginx_t("zstd_dcz_dictionary $bad/big-$hex.dict; server {}");
is($rc, 1, 'a file over 100 MiB fails nginx -t');
like($out, re(qr/zstd_dcz_dictionary "\Q$bad\E\/big-$hex\.dict" is /,
              qr/larger than 104857600 bytes/),
     'a file over 100 MiB is rejected');

write_file("$bad/ebr-$hex.dict", $dict);
write_file("$bad/ebr-$hex.dict.br", '');
($rc, $out) = nginx_t("zstd_dcz_dictionary $bad/ebr-$hex.dict; server {}");
is($rc, 1, 'an empty .br sibling fails nginx -t');
like($out, qr/zstd_dcz_dictionary "\Q$bad\E\/ebr-$hex\.dict\.br" is empty/,
     'an empty .br sibling is named');

write_file("$bad/fbr-$hex.dict", $dict);
mkfifo("$bad/fbr-$hex.dict.br", 0600) or die "mkfifo: $!\n";
($rc, $out) = nginx_t("zstd_dcz_dictionary $bad/fbr-$hex.dict; server {}");
is($rc, 1, 'a FIFO as the .br sibling fails nginx -t at once');
like($out, re(qr/zstd_dcz_dictionary "\Q$bad\E\/fbr-$hex\.dict\.br" is not /,
              qr/a regular file/),
     'a FIFO as the .br sibling is named');

($rc, $out) = nginx_t("zstd_dcz_dictionary $bad/missing.dict; server {}");
is($rc, 1, 'a missing file fails nginx -t');
like($out, qr/realpath\(\) "\Q$bad\E\/missing\.dict" failed/,
     'a missing file without a hash fails in realpath()');

($rc, $out) = nginx_t("server { location / {"
                      . " zstd_dcz_dictionary $dir/site-$hex.dict; } }");
is($rc, 1, 'zstd_dcz_dictionary in a location fails nginx -t');
like($out, qr/"zstd_dcz_dictionary" directive is not allowed here/,
     'zstd_dcz_dictionary is an http or server directive');

($rc, $out) = nginx_t("zstd_dcz_dictionary $dir/site-$hex.dict;"
                      . " zstd_dcz_dictionary $dir/site-$hex.dict; server {}");
is($rc, 1, 'two zstd_dcz_dictionary lines fail nginx -t');
like($out, qr/"zstd_dcz_dictionary" directive is duplicate/,
     'zstd_dcz_dictionary is not repeated');

($rc, $out) = nginx_t("zstd on; zstd_dcz_dictionary $dir/wrong-$claimed.dict;"
                      . " server {}");
is($rc, 0, 'a name with the wrong hash passes nginx -t');

run_tests();


__DATA__

=== TEST 1: a lower case name serves the file
--- http_config eval
"zstd on; zstd_dcz_dictionary $::dir/site-$::hex.dict;"
--- config
--- request
GET /zstd-dcz-dictionary
--- response_headers eval
"ETag: $::etag
Vary: Accept-Encoding
!Content-Encoding"
--- response_body_filters eval
\&main::digest
--- response_body eval
"$::hex " . length($::dict)



=== TEST 2: an upper case name gives the same lower case ETag
--- http_config eval
"zstd on; zstd_dcz_dictionary $::dir/site-$::HEX.dict;"
--- config
--- request
GET /zstd-dcz-dictionary
--- response_headers eval
"ETag: $::etag"
--- response_body_filters eval
\&main::digest
--- response_body eval
"$::hex " . length($::dict)



=== TEST 3: a mixed case name gives the same lower case ETag
--- http_config eval
"zstd on; zstd_dcz_dictionary $::dir/site-$::mixed.dict;"
--- config
--- request
GET /zstd-dcz-dictionary
--- response_headers eval
"ETag: $::etag"
--- response_body_filters eval
\&main::digest
--- response_body eval
"$::hex " . length($::dict)



=== TEST 4: a symlink to a hashed name serves the file
--- http_config eval
"zstd on; zstd_dcz_dictionary $::dir/current.dict;"
--- config
--- request
GET /zstd-dcz-dictionary
--- response_headers eval
"ETag: $::etag"
--- response_body_filters eval
\&main::digest
--- response_body eval
"$::hex " . length($::dict)



=== TEST 5: a name with the wrong hash serves the file under that hash
--- http_config eval
"zstd on; zstd_dcz_dictionary $::dir/wrong-$::claimed.dict;"
--- config
--- request
GET /zstd-dcz-dictionary
--- response_headers eval
"ETag: \"" . substr($::claimed, 0, 16) . "\""
--- response_body_filters eval
\&main::digest
--- response_body eval
"$::hex " . length($::dict)



=== TEST 6: a file at server level is served on that server
--- http_config
    zstd on;

    server {
        listen $TEST_NGINX_SERVER_PORT;
        server_name other.test;

        location / {
            return 404;
        }
    }
--- config eval
"zstd_dcz_dictionary $::dir/site-$::hex.dict;"
--- request
GET /zstd-dcz-dictionary
--- response_headers eval
"ETag: $::etag"
--- response_body_filters eval
\&main::digest
--- response_body eval
"$::hex " . length($::dict)



=== TEST 7: a server without a file serves nothing
--- http_config
    zstd on;

    server {
        listen $TEST_NGINX_SERVER_PORT;
        server_name other.test;
    }
--- config eval
"zstd_dcz_dictionary $::dir/site-$::hex.dict;"
--- request
GET /zstd-dcz-dictionary
--- more_headers
Host: other.test
--- error_code: 404
--- response_body_like: 404 Not Found



=== TEST 8: a file at server level replaces the one at http level
--- http_config eval
"zstd on; zstd_dcz_dictionary $::dir/other-$::other_hex.dict;

    server {
        listen \$TEST_NGINX_SERVER_PORT;
        server_name other.test;
    }"
--- config eval
"zstd_dcz_dictionary $::dir/site-$::hex.dict;"
--- request
GET /zstd-dcz-dictionary
--- response_headers eval
"ETag: $::etag"
--- response_body_filters eval
\&main::digest
--- response_body eval
"$::hex " . length($::dict)



=== TEST 9: another server keeps the file from http level
--- http_config eval
"zstd on; zstd_dcz_dictionary $::dir/other-$::other_hex.dict;

    server {
        listen \$TEST_NGINX_SERVER_PORT;
        server_name other.test;
    }"
--- config eval
"zstd_dcz_dictionary $::dir/site-$::hex.dict;"
--- request
GET /zstd-dcz-dictionary
--- more_headers
Host: other.test
--- response_headers eval
"ETag: $::other_etag"
--- response_body_filters eval
\&main::digest
--- response_body eval
"$::other_hex " . length($::other)



=== TEST 10: a symlinked name takes the .br next to the target
--- http_config eval
"zstd on; zstd_dcz_dictionary $::dir/links/current.dict;"
--- config
--- request
GET /zstd-dcz-dictionary
--- more_headers
Accept-Encoding: br, zstd
--- response_headers eval
"Content-Encoding: br
ETag: $::br_etag"
--- response_body
the sibling of the target



=== TEST 11: a file without a .br sibling serves zstd to br, zstd
--- http_config eval
"zstd on; zstd_dcz_dictionary $::dir/site-$::hex.dict;"
--- config
--- request
GET /zstd-dcz-dictionary
--- more_headers
Accept-Encoding: br, zstd
--- response_headers_like eval
"Content-Encoding: zstd
ETag: \"" . substr($::hex, 0, 16) . "-[0-9a-f]{8}\""
--- response_body_filters eval
sub { unpack('H*', substr($_[0], 0, 4)) }
--- response_body chomp
28b52ffd
