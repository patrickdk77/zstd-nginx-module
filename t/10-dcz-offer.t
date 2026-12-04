use Test::Nginx::Socket;
use Cwd qw(realpath);
use Digest::SHA qw(sha256 sha256_hex);
use File::Temp qw(tempdir);
use MIME::Base64 qw(encode_base64);

our $dir = realpath(tempdir(CLEANUP => 1));
our $dict = "a dictionary file for the offer tests\n" x 200;
our $hex = sha256_hex($dict);
our $file = "$dir/site-$hex.dict";
our $upper = "$dir/site-" . uc($hex) . ".dict";
our $link = "Link: </zstd-dcz-dictionary?h=" . substr($hex, 0, 16)
            . ">; rel=\"compression-dictionary\"";
our $ad = ':' . encode_base64(pack('H*', $hex), '') . ':';
our $other = ':' . encode_base64(sha256('another dictionary'), '') . ':';

for my $f ($file, $upper) {
    open(my $fh, '>:raw', $f) or die "$f: $!\n";
    print $fh $dict;
    close($fh);
}

our $page = "a page that the zstd filter may compress\n" x 20;

repeat_each(2);
no_shuffle();
plan tests => repeat_each() * (blocks() * 3);
run_tests();


__DATA__

=== TEST 1: a zstd response offers the dictionary
--- http_config eval
"zstd on; zstd_types text/plain; zstd_dcz_dictionary $::file;"
--- config
--- user_files eval
[[ "page.txt" => $::page ]]
--- request
GET /page.txt
--- more_headers
Accept-Encoding: zstd
--- response_headers eval
"Content-Encoding: zstd
$::link"



=== TEST 2: an identity response offers it too
--- http_config eval
"zstd on; zstd_types text/plain; zstd_dcz_dictionary $::file;"
--- config
--- user_files eval
[[ "page.txt" => $::page ]]
--- request
GET /page.txt
--- response_headers eval
"!Content-Encoding
$::link"



=== TEST 3: a response below zstd_min_length offers it
--- http_config eval
"zstd on; zstd_types text/plain; zstd_dcz_dictionary $::file;"
--- config
--- user_files
>>> small.txt
hi
--- request
GET /small.txt
--- more_headers
Accept-Encoding: zstd
--- response_headers eval
"!Content-Encoding
$::link"



=== TEST 4: a .zst served by zstd_static offers it
--- http_config eval
"zstd on; zstd_types text/plain; zstd_dcz_dictionary $::file;"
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
--- response_headers eval
"Content-Encoding: zstd
$::link"



=== TEST 5: HEAD offers it
--- http_config eval
"zstd on; zstd_types text/plain; zstd_dcz_dictionary $::file;"
--- config
--- user_files eval
[[ "page.txt" => $::page ]]
--- request
HEAD /page.txt
--- response_headers eval
$::link
--- response_body



=== TEST 6: another hash in Available-Dictionary gets the offer
--- http_config eval
"zstd on; zstd_types text/plain; zstd_dcz_dictionary $::file;"
--- config
--- user_files eval
[[ "page.txt" => $::page ]]
--- request
GET /page.txt
--- more_headers eval
"Accept-Encoding: zstd, dcz\nAvailable-Dictionary: $::other\n"
--- response_headers eval
"Content-Encoding: zstd
$::link"



=== TEST 7: the dictionary's hash in Available-Dictionary gets the offer
--- http_config eval
"zstd on; zstd_types text/plain; zstd_dcz_dictionary $::file;"
--- config
--- user_files eval
[[ "page.txt" => $::page ]]
--- request
GET /page.txt
--- more_headers eval
"Accept-Encoding: zstd, dcz\nAvailable-Dictionary: $::ad\n"
--- response_headers eval
"Content-Encoding: dcz
$::link"



=== TEST 8: a type outside zstd_types gets no offer
--- http_config eval
"zstd on; zstd_types application/json; zstd_dcz_dictionary $::file;"
--- config
--- user_files eval
[[ "page.txt" => $::page ]]
--- request
GET /page.txt
--- more_headers
Accept-Encoding: zstd
--- response_headers
!Content-Encoding
!Link



=== TEST 9: a 404 gets no offer
--- http_config eval
"zstd on; zstd_types text/plain text/html; zstd_dcz_dictionary $::file;"
--- config
--- request
GET /missing.txt
--- error_code: 404
--- response_headers
!Link
--- response_body_like: 404 Not Found



=== TEST 10: zstd on only in a location gets no offer
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    location /page.txt {
        zstd on;
        zstd_types text/plain;
    }
--- user_files eval
[[ "page.txt" => $::page ]]
--- request
GET /page.txt
--- more_headers
Accept-Encoding: zstd
--- response_headers
Content-Encoding: zstd
!Link



=== TEST 11: zstd_dcz_offer off gets no offer
--- http_config eval
"zstd on; zstd_types text/plain; zstd_dcz_dictionary $::file;
    zstd_dcz_offer off;"
--- config
--- user_files eval
[[ "page.txt" => $::page ]]
--- request
GET /page.txt
--- more_headers
Accept-Encoding: zstd
--- response_headers
Content-Encoding: zstd
!Link



=== TEST 12: zstd_dcz off in the location gets no offer
--- http_config eval
"zstd on; zstd_types text/plain; zstd_dcz_dictionary $::file;"
--- config
    location /page.txt {
        zstd_dcz off;
    }
--- user_files eval
[[ "page.txt" => $::page ]]
--- request
GET /page.txt
--- more_headers
Accept-Encoding: zstd
--- response_headers
Content-Encoding: zstd
!Link



=== TEST 13: the offer names zstd_dcz_dictionary_uri
--- http_config eval
"zstd on; zstd_types text/plain; zstd_dcz_dictionary $::file;"
--- config
    zstd_dcz_dictionary_uri /assets/site.dict;
--- user_files eval
[[ "page.txt" => $::page ]]
--- request
GET /page.txt
--- more_headers
Accept-Encoding: zstd
--- response_headers eval
"Content-Encoding: zstd
Link: </assets/site.dict?h=" . substr($::hex, 0, 16)
. ">; rel=\"compression-dictionary\""



=== TEST 14: without a file there is no offer
--- http_config
    zstd on;
    zstd_types text/plain;
--- config
--- user_files eval
[[ "page.txt" => $::page ]]
--- request
GET /page.txt
--- more_headers
Accept-Encoding: zstd
--- response_headers
Content-Encoding: zstd
!Link



=== TEST 15: an upper case name gets the hash in lower case
--- http_config eval
"zstd on; zstd_types text/plain; zstd_dcz_dictionary $::upper;"
--- config
--- user_files eval
[[ "page.txt" => $::page ]]
--- request
GET /page.txt
--- more_headers
Accept-Encoding: zstd
--- response_headers eval
"Content-Encoding: zstd
$::link"



=== TEST 16: $sent_http_link holds the offer
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file;"
--- config
    ssi on;
--- user_files
>>> page.html
<!--# echo var="sent_http_link" encoding="none" -->
--- request
GET /page.html
--- response_headers eval
$::link
--- response_body eval
substr($::link, length("Link: ")) . "\n"



=== TEST 17: $sent_http_link holds an add_header Link and the offer
--- http_config eval
"zstd on; zstd_dcz_dictionary $::file;"
--- config
    ssi on;
    add_header Link "</style.css>; rel=preload; as=style";
--- user_files
>>> page.html
<!--# echo var="sent_http_link" encoding="none" -->
--- request
GET /page.html
--- response_headers
!Content-Encoding
--- response_body eval
"</style.css>; rel=preload; as=style, "
. substr($::link, length("Link: ")) . "\n"
