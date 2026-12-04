use Test::Nginx::Socket;
use Cwd qw(realpath);
use Digest::SHA qw(sha256 sha256_hex);
use File::Temp qw(tempdir tempfile);
use MIME::Base64 qw(encode_base64);

sub write_file {
    my ($file, $data) = @_;

    open(my $fh, '>:raw', $file) or die "$file: $!\n";
    print $fh $data;
    close($fh);
}

sub item {
    return "<p class=\"item\">Item $_[0]: the following information is "
           . "available for this product, see the description and the "
           . "details below.</p>\n";
}

our $dir = realpath(tempdir(CLEANUP => 1));

our $dict = "<!DOCTYPE html>\n<html><head><title>a site page</title>"
    . "</head>\n<body>\n" . CORE::join('', map { item($_) } 100 .. 400)
    . "</body></html>\n";
our $hex = sha256_hex($dict);
our $file = "$dir/site-$hex.dict";
our $ad = ':' . encode_base64(pack('H*', $hex), '') . ':';
our $other = ':' . encode_base64(sha256('another dictionary'), '') . ':';
our $ae = 'gzip, deflate, br, zstd, dcz';

write_file($file, $dict);
write_file("$dir/upper-" . uc($hex) . ".dict", $dict);

our $claimed = sha256_hex('not the dictionary');

write_file("$dir/wrong-$claimed.dict", $dict);

our $big = CORE::join('', map { "window dictionary line $_\n" } 1 .. 600000);
our $big_hex = sha256_hex($big);
our $big_ad = ':' . encode_base64(pack('H*', $big_hex), '') . ':';

write_file("$dir/big-$big_hex.dict", $big);

our $page = "<!DOCTYPE html>\n<html><head><title>dcz test page</title>"
    . "</head>\n<body>\n" . CORE::join('', map { item($_) } 1 .. 40)
    . "</body></html>\n";

our $json = '{"items":[' . CORE::join(',', map {
    "{\"id\":$_,\"name\":\"item $_\",\"available\":true}"
} 1 .. 60) . "]}\n";

our $long = CORE::join('', map {
    "<li>entry $_ of the window test, with some more text</li>\n"
} 1 .. 4000);

our $items = CORE::join('', map { item($_ % 500) } 1 .. 1500);

srand(1);
our $letters = CORE::join("", map {
    sprintf("%08x %s\n", $_, CORE::join("", map { ("a" .. "z")[rand 26] }
                                               1 .. 60))
} 1 .. 20000);

our $mem_body = CORE::join('', map { "line $_ of the memory test\n" }
                                   1 .. 800);
our $mem_small = CORE::join('', map { "line $_ of the copy test\n" } 1 .. 400);
our $mem_dict = substr(CORE::join('', map { sha256($_) } 1 .. 262144),
                       length($mem_body)) . $mem_body;
our $mem_hex = sha256_hex($mem_dict);
our $mem_ad = ':' . encode_base64(pack('H*', $mem_hex), '') . ':';
our $no_mem = $Test::Nginx::Util::MasterProcessEnabled eq 'on'
              || $Test::Nginx::Util::DaemonEnabled eq 'off'
              || $ENV{TEST_NGINX_USE_VALGRIND}
              || !-r '/proc/self/status';

write_file("$dir/mem-$mem_hex.dict", $mem_dict);

sub words_page {
    my ($n, @w) = @_;

    return "<!DOCTYPE html>\n<html><head><title>page $n</title></head><body>\n"
           . CORE::join('', map {
                 "<p class=\"text\">"
                 . CORE::join(' ', map { $w[rand @w] } 1 .. 12) . "</p>\n"
             } 1 .. 30)
           . "</body></html>\n";
}

srand(7);
our @words = map { CORE::join('', map { ('a' .. 'z')[rand 26] }
                                      1 .. 3 + int(rand 6)) } 1 .. 400;

mkdir("$dir/samples") or die "mkdir $dir/samples: $!\n";
write_file("$dir/samples/$_.html", words_page($_, @words)) for 1 .. 200;
system("zstd --train -q --maxdict=16384 $dir/samples/*.html"
       . " -o $dir/trained.dict") == 0 or die "zstd --train failed\n";

our $trained = do {
    local $/;
    open(my $fh, '<:raw', "$dir/trained.dict") or die "trained.dict: $!\n";
    <$fh>;
};
our $trained_hex = sha256_hex($trained);
our $trained_ad = ':' . encode_base64(pack('H*', $trained_hex), '') . ':';
our $trained_page = words_page(201, @words);

die "zstd --train wrote no dictionary header\n"
    if substr($trained, 0, 4) ne "\x37\xa4\x30\xec";

write_file("$dir/trained-$trained_hex.dict", $trained);

# glibc's dynamic mmap threshold would keep a freed CCtx in VmRSS
$ENV{MALLOC_MMAP_THRESHOLD_} = 131072;

our $ratio;

sub unzstd {
    my ($data, $dict_file) = @_;
    my ($fh, $tmp) = tempfile(UNLINK => 1);

    binmode($fh);
    print $fh $data;
    close($fh);

    my $d = $dict_file ? "-D $dict_file" : "";
    my $out = `zstd -dcq $d $tmp 2>/dev/null`;

    return $? == 0 ? $out : undef;
}

sub frame {
    my ($data, $hash) = @_;

    return "too short" if length($data) < 40;
    return "bad magic"
        if substr($data, 0, 8) ne "\x5e\x2a\x4d\x18\x20\x00\x00\x00";
    return "bad hash" if substr($data, 8, 32) ne pack('H*', $hash);
    return "no zstd frame" if substr($data, 40, 4) ne "\x28\xb5\x2f\xfd";

    return (undef, substr($data, 40));
}

sub dcz_with {
    my ($data, $hash, $dict_file) = @_;
    my ($err, $frame) = frame($data, $hash);

    return $err if defined $err;
    return "no checksum" if !((ord(substr($frame, 4, 1)) >> 2) & 1);
    return "decodes without the dictionary" if defined unzstd($frame);

    my $out = unzstd($frame, $dict_file);

    return defined $out ? $out : "does not decode with the dictionary";
}

sub dcz {
    return dcz_with($_[0], $hex, $file);
}

sub dcz_raw {
    my ($err, $frame) = frame($_[0], $trained_hex);

    return $err if defined $err;

    my ($fh, $tmp) = tempfile(UNLINK => 1);

    binmode($fh);
    print $fh $frame;
    close($fh);

    my $out = `zstd -dcq --patch-from=$dir/trained-$trained_hex.dict $tmp 2>&1`;

    return $? == 0 ? $out : "not raw content: $out";
}

sub dcz_ratio {
    my ($data) = @_;
    my ($in, $out) = (length $page, length $data);

    $ratio = sprintf("%d.%03d", int($in / $out),
                     int($in * 1000 / $out) % 1000);

    return dcz($data);
}

sub window_size {
    my ($data) = @_;
    my ($fh, $tmp) = tempfile(UNLINK => 1);

    binmode($fh);
    print $fh $data;
    close($fh);

    my $out = `zstd -lv $tmp 2>&1`;

    return $out =~ /Window Size: .*?\((\d+) B\)/ ? $1 : "no window: $out";
}

sub dcz_window_size {
    my ($err, $frame) = frame($_[0], $hex);

    return defined $err ? $err : window_size($frame);
}

sub big_window_size {
    my ($err, $frame) = frame($_[0], $big_hex);

    return defined $err ? $err : window_size($frame);
}

sub dcz_check {
    my ($err, $frame) = frame($_[0], $hex);

    return $err if defined $err;

    my ($fh, $tmp) = tempfile(UNLINK => 1);

    binmode($fh);
    print $fh $frame;
    close($fh);

    my $out = `zstd -lv $tmp 2>&1`;

    return $out =~ /^Check: (\S+)/m ? $1 : "no check line: $out";
}

sub largest_block {
    my ($err, $frame) = frame($_[0], $hex);

    return $err if defined $err;

    my ($fhd) = unpack('x4 C', $frame);
    my $single = ($fhd >> 5) & 1;
    my $check = ($fhd >> 2) & 1 ? 4 : 0;
    my @fcs = ($single, 2, 4, 8);
    my @did = (0, 1, 2, 4);
    my $pos = 5 + ($single ? 0 : 1) + $did[$fhd & 3] + $fcs[$fhd >> 6];
    my $max = 0;

    while ($pos + 3 <= length $frame) {
        my ($b0, $b1, $b2) = unpack("x$pos C3", $frame);
        my $h = $b0 | ($b1 << 8) | ($b2 << 16);
        my $size = $h >> 3;

        $max = $size if (($h >> 1) & 3) == 2 && $size > $max;
        $pos += 3 + ((($h >> 1) & 3) == 1 ? 1 : $size);

        if ($h & 1) {
            return "bad frame end" if $pos + $check != length $frame;
            return $max <= 8192 ? "ok" : "largest block: $max";
        }
    }

    return "truncated frame";
}

sub fillers {
    return CORE::join('', map { "X-Filler-$_: $_\n" } 1 .. 25);
}

sub nginx_kb {
    my ($field) = @_;
    my ($pid, $kb);

    open(my $pf, '<', $Test::Nginx::Util::PidFile) or return 0;
    $pid = <$pf>;
    close($pf);
    chomp $pid;

    open(my $fh, '<', "/proc/$pid/status") or return 0;

    while (<$fh>) {
        $kb = $1 if /^$field:\s+(\d+) kB/;
    }

    close($fh);

    return $kb || 0;
}

sub mem_decoded {
    my ($data, $body) = @_;
    my $out = dcz_with($data, $mem_hex, "$dir/mem-$mem_hex.dict");

    return $out eq $body ? "decoded" : "not decoded";
}

sub mem_rss {
    my $rss = nginx_kb('VmRSS');

    return mem_decoded($_[0], $mem_body)
           . ($rss < 160 * 1024 ? ", VmRSS below 160 MB" : ", VmRSS $rss kB");
}

sub mem_peak {
    my $peak = nginx_kb('VmHWM') - nginx_kb('VmRSS');

    return mem_decoded($_[0], $mem_body)
           . ($peak < 32 * 1024 ? ", peak within 32 MB of VmRSS"
                                : ", peak $peak kB above VmRSS");
}

sub mem_copy {
    my $peak = nginx_kb('VmHWM') - nginx_kb('VmRSS');

    return mem_decoded($_[0], $mem_small)
           . ($peak > 256 ? ", peak more than 256 kB above VmRSS"
                          : ", peak $peak kB above VmRSS");
}

sub mem_attach {
    my $peak = nginx_kb('VmHWM') - nginx_kb('VmRSS');

    return mem_decoded($_[0], $mem_body)
           . ($peak < 1024 ? ", peak less than 1 MB above VmRSS"
                           : ", peak $peak kB above VmRSS");
}

repeat_each(2);
no_shuffle();
plan tests => repeat_each() * (blocks() * 3 + 9);
run_tests();


__DATA__

=== TEST 1: dcz with the site's dictionary
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;
--- user_files eval
[[ "page.html" => $::page ]]
--- request
GET /page.html
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::ad\n"
--- response_headers
Content-Encoding: dcz
Vary: Accept-Encoding, Available-Dictionary
--- response_body_filters eval
\&main::dcz
--- response_body eval
$::page



=== TEST 2: $zstd_ratio counts the 40-byte header once
--- http_config eval
"zstd_dcz_dictionary $::file;
    log_format ratio '\$uri \$sent_http_content_encoding [\$zstd_ratio]';"
--- config
    zstd on;
    access_log logs/access.log ratio;
--- user_files eval
[[ "page.html" => $::page ]]
--- request
GET /page.html
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::ad\n"
--- response_headers
Content-Encoding: dcz
--- response_body_filters eval
\&main::dcz_ratio
--- response_body eval
$::page
--- access_log eval
qr{^/page\.html dcz \[(??{ $::ratio })\]$}



=== TEST 3: Accept-Encoding with dcz alone
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;
--- user_files eval
[[ "page.html" => $::page ]]
--- request
GET /page.html
--- more_headers eval
"Accept-Encoding: dcz\nAvailable-Dictionary: $::ad\n"
--- response_headers
Content-Encoding: dcz
--- response_body_filters eval
\&main::dcz
--- response_body eval
$::page



=== TEST 4: Available-Dictionary after 25 other headers
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;
--- user_files eval
[[ "page.html" => $::page ]]
--- request
GET /page.html
--- more_headers eval
"Accept-Encoding: $::ae\n" . main::fillers()
. "Available-Dictionary: $::ad\n"
--- response_headers
Content-Encoding: dcz
--- response_body_filters eval
\&main::dcz
--- response_body eval
$::page



=== TEST 5: no Available-Dictionary gets zstd
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;
--- user_files eval
[[ "page.html" => $::page ]]
--- request
GET /page.html
--- more_headers eval
"Accept-Encoding: $::ae\n"
--- response_headers
Content-Encoding: zstd
Vary: Accept-Encoding, Available-Dictionary
--- response_body_filters eval
\&main::unzstd
--- response_body eval
$::page



=== TEST 6: a wrong hash gets zstd
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;
--- user_files eval
[[ "page.html" => $::page ]]
--- request
GET /page.html
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::other\n"
--- response_headers
Content-Encoding: zstd
--- response_body_filters eval
\&main::unzstd
--- response_body eval
$::page



=== TEST 7: a hash without the colons gets zstd
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;
--- user_files eval
[[ "page.html" => $::page ]]
--- request
GET /page.html
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: "
. substr($::ad, 1, 44) . "\n"
--- response_headers
Content-Encoding: zstd
--- response_body_filters eval
\&main::unzstd
--- response_body eval
$::page



=== TEST 8: two Available-Dictionary lines get zstd
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;
--- user_files eval
[[ "page.html" => $::page ]]
--- request
GET /page.html
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::ad\n"
. "Available-Dictionary: $::ad\n"
--- response_headers
Content-Encoding: zstd
--- response_body_filters eval
\&main::unzstd
--- response_body eval
$::page



=== TEST 9: dcz;q=0 gets zstd
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;
--- user_files eval
[[ "page.html" => $::page ]]
--- request
GET /page.html
--- more_headers eval
"Accept-Encoding: zstd, dcz;q=0\nAvailable-Dictionary: $::ad\n"
--- response_headers
Content-Encoding: zstd
--- response_body_filters eval
\&main::unzstd
--- response_body eval
$::page



=== TEST 10: a lower q for dcz than for zstd gets zstd
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;
--- user_files eval
[[ "page.html" => $::page ]]
--- request
GET /page.html
--- more_headers eval
"Accept-Encoding: zstd, dcz;q=0.5\nAvailable-Dictionary: $::ad\n"
--- response_headers
Content-Encoding: zstd
--- response_body_filters eval
\&main::unzstd
--- response_body eval
$::page



=== TEST 11: zstd_dcz off gets zstd and a Vary without Available-Dictionary
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;

    location /page.html {
        zstd_dcz off;
    }
--- user_files eval
[[ "page.html" => $::page ]]
--- request
GET /page.html
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::ad\n"
--- response_headers
Content-Encoding: zstd
Vary: Accept-Encoding
--- response_body_filters eval
\&main::unzstd
--- response_body eval
$::page



=== TEST 12: Sec-Fetch-Site same-origin gets dcz
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;
--- user_files eval
[[ "page.html" => $::page ]]
--- request
GET /page.html
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::ad\n"
. "Sec-Fetch-Site: same-origin\nSec-Fetch-Mode: cors\n"
--- response_headers
Content-Encoding: dcz
--- response_body_filters eval
\&main::dcz
--- response_body eval
$::page



=== TEST 13: cross-site without Sec-Fetch-Mode gets dcz
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;
--- user_files eval
[[ "page.html" => $::page ]]
--- request
GET /page.html
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::ad\n"
. "Sec-Fetch-Site: cross-site\n"
--- response_headers
Content-Encoding: dcz
--- response_body_filters eval
\&main::dcz
--- response_body eval
$::page



=== TEST 14: cross-site navigate gets dcz
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;
--- user_files eval
[[ "page.html" => $::page ]]
--- request
GET /page.html
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::ad\n"
. "Sec-Fetch-Site: cross-site\nSec-Fetch-Mode: navigate\n"
--- response_headers
Content-Encoding: dcz
--- response_body_filters eval
\&main::dcz
--- response_body eval
$::page



=== TEST 15: same-site with Sec-Fetch-Mode same-origin gets dcz
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;
--- user_files eval
[[ "page.html" => $::page ]]
--- request
GET /page.html
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::ad\n"
. "Sec-Fetch-Site: same-site\nSec-Fetch-Mode: same-origin\n"
--- response_headers
Content-Encoding: dcz
--- response_body_filters eval
\&main::dcz
--- response_body eval
$::page



=== TEST 16: cross-site no-cors gets zstd
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;
--- user_files eval
[[ "page.html" => $::page ]]
--- request
GET /page.html
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::ad\n"
. "Sec-Fetch-Site: cross-site\nSec-Fetch-Mode: no-cors\n"
--- response_headers
Content-Encoding: zstd
--- response_body_filters eval
\&main::unzstd
--- response_body eval
$::page



=== TEST 17: cross-site cors without Access-Control-Allow-Origin gets zstd
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;
--- user_files eval
[[ "page.html" => $::page ]]
--- request
GET /page.html
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::ad\n"
. "Sec-Fetch-Site: cross-site\nSec-Fetch-Mode: cors\n"
. "Origin: https://a.example\n"
--- response_headers
Content-Encoding: zstd
--- response_body_filters eval
\&main::unzstd
--- response_body eval
$::page



=== TEST 18: cross-site cors with "*" and no Origin gets zstd
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;
    add_header Access-Control-Allow-Origin "*";
--- user_files eval
[[ "page.html" => $::page ]]
--- request
GET /page.html
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::ad\n"
. "Sec-Fetch-Site: cross-site\nSec-Fetch-Mode: cors\n"
--- response_headers
Content-Encoding: zstd
--- response_body_filters eval
\&main::unzstd
--- response_body eval
$::page



=== TEST 19: cross-site cors with "*" and an Origin gets dcz
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;
    add_header Access-Control-Allow-Origin "*";
--- user_files eval
[[ "page.html" => $::page ]]
--- request
GET /page.html
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::ad\n"
. "Sec-Fetch-Site: cross-site\nSec-Fetch-Mode: cors\n"
. "Origin: https://a.example\n"
--- response_headers
Content-Encoding: dcz
--- response_body_filters eval
\&main::dcz
--- response_body eval
$::page



=== TEST 20: cross-site cors with a matching origin gets dcz
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;
    add_header Access-Control-Allow-Origin "https://a.example";
--- user_files eval
[[ "page.html" => $::page ]]
--- request
GET /page.html
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::ad\n"
. "Sec-Fetch-Site: cross-site\nSec-Fetch-Mode: cors\n"
. "Origin: https://a.example\n"
--- response_headers
Content-Encoding: dcz
--- response_body_filters eval
\&main::dcz
--- response_body eval
$::page



=== TEST 21: cross-site cors with another origin gets zstd
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;
    add_header Access-Control-Allow-Origin "https://a.example";
--- user_files eval
[[ "page.html" => $::page ]]
--- request
GET /page.html
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::ad\n"
. "Sec-Fetch-Site: cross-site\nSec-Fetch-Mode: cors\n"
. "Origin: https://b.example\n"
--- response_headers
Content-Encoding: zstd
--- response_body_filters eval
\&main::unzstd
--- response_body eval
$::page



=== TEST 22: two Sec-Fetch-Site lines get zstd
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;
--- user_files eval
[[ "page.html" => $::page ]]
--- request
GET /page.html
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::ad\n"
. "Sec-Fetch-Site: same-origin\nSec-Fetch-Site: cross-site\n"
. "Sec-Fetch-Mode: no-cors\n"
--- response_headers
Content-Encoding: zstd
--- response_body_filters eval
\&main::unzstd
--- response_body eval
$::page



=== TEST 23: a second Sec-Fetch-Site line after 25 other headers gets zstd
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;
--- user_files eval
[[ "page.html" => $::page ]]
--- request
GET /page.html
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::ad\n"
. "Sec-Fetch-Site: same-origin\n" . main::fillers()
. "Sec-Fetch-Site: cross-site\nSec-Fetch-Mode: no-cors\n"
--- response_headers
Content-Encoding: zstd
--- response_body_filters eval
\&main::unzstd
--- response_body eval
$::page



=== TEST 24: two Sec-Fetch-Mode lines get zstd
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;
--- user_files eval
[[ "page.html" => $::page ]]
--- request
GET /page.html
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::ad\n"
. "Sec-Fetch-Site: cross-site\nSec-Fetch-Mode: navigate\n"
. "Sec-Fetch-Mode: no-cors\n"
--- response_headers
Content-Encoding: zstd
--- response_body_filters eval
\&main::unzstd
--- response_body eval
$::page



=== TEST 25: two Origin lines get zstd
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;
    add_header Access-Control-Allow-Origin "https://a.example";
--- user_files eval
[[ "page.html" => $::page ]]
--- request
GET /page.html
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::ad\n"
. "Sec-Fetch-Site: cross-site\nSec-Fetch-Mode: cors\n"
. "Origin: https://a.example\nOrigin: https://b.example\n"
--- response_headers
Content-Encoding: zstd
--- response_body_filters eval
\&main::unzstd
--- response_body eval
$::page



=== TEST 26: a type outside zstd_types is left alone
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;
    zstd_types application/json;
--- user_files eval
[[ "page.txt" => $::page ]]
--- request
GET /page.txt
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::ad\n"
--- response_headers
!Content-Encoding
!Vary
--- response_body eval
$::page



=== TEST 27: zstd at level 1 with an unknown length has a 512 KiB window
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;
    ssi on;
    sendfile off;
    output_buffers 2 32k;
--- user_files eval
[[ "long.html" => $::long ]]
--- request
GET /long.html
--- more_headers eval
"Accept-Encoding: $::ae\n"
--- response_headers
Content-Encoding: zstd
--- response_body_filters eval
\&main::window_size
--- response_body chomp
524288



=== TEST 28: dcz at level 1 with an unknown length has a 512 KiB window
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;
    ssi on;
    sendfile off;
    output_buffers 2 32k;
--- user_files eval
[[ "long.html" => $::long ]]
--- request
GET /long.html
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::ad\n"
--- response_headers
Content-Encoding: dcz
--- response_body_filters eval
\&main::dcz_window_size
--- response_body chomp
524288



=== TEST 29: dcz at level 19 with an unknown length has an 8 MiB window
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;
    zstd_comp_level 19;
    ssi on;
    sendfile off;
    output_buffers 2 32k;
--- user_files eval
[[ "long.html" => $::long ]]
--- request
GET /long.html
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::ad\n"
--- response_headers
Content-Encoding: dcz
--- response_body_filters eval
\&main::dcz_window_size
--- response_body chomp
8388608



=== TEST 30: dcz at level 22 keeps the window at 8 MiB
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;
    zstd_comp_level 22;
    ssi on;
    sendfile off;
    output_buffers 2 32k;
--- user_files eval
[[ "long.html" => $::long ]]
--- request
GET /long.html
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::ad\n"
--- response_headers
Content-Encoding: dcz
--- response_body_filters eval
\&main::dcz_window_size
--- response_body chomp
8388608



=== TEST 31: a 17.9 MB file at level 1 has a 16 MiB window
--- http_config eval
"zstd_dcz_dictionary $::dir/big-$::big_hex.dict;"
--- config
    zstd on;
    ssi on;
    sendfile off;
    output_buffers 2 32k;
--- user_files eval
[[ "long.html" => $::long ]]
--- request
GET /long.html
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::big_ad\n"
--- response_headers
Content-Encoding: dcz
--- response_body_filters eval
\&main::big_window_size
--- response_body chomp
16777216



=== TEST 32: a dcz body in several buffers decodes in full
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;
    ssi on;
    sendfile off;
    output_buffers 2 32k;
--- user_files eval
[[ "long.html" => $::items ]]
--- request
GET /long.html
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::ad\n"
--- response_headers
Content-Encoding: dcz
--- response_body_filters eval
\&main::dcz
--- response_body eval
$::items



=== TEST 33: zstd_target_cblock_size with dcz
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;
    zstd_target_cblock_size 4k;
--- user_files eval
[[ "t.html" => $::letters ]]
--- request
GET /t.html
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::ad\n"
--- response_headers
Content-Encoding: dcz
--- response_body_filters eval
\&main::largest_block
--- response_body chomp
ok



=== TEST 34: every type in zstd_types gets dcz, JSON too
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;
    zstd_types application/json;
    default_type application/json;
--- user_files eval
[[ "data.json" => $::json ]]
--- request
GET /data.json
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::ad\n"
--- response_headers
Content-Encoding: dcz
Vary: Accept-Encoding, Available-Dictionary
--- response_body_filters eval
\&main::dcz
--- response_body eval
$::json



=== TEST 35: a dcz frame has a checksum
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;
--- user_files eval
[[ "page.html" => $::page ]]
--- request
GET /page.html
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::ad\n"
--- response_headers
Content-Encoding: dcz
--- response_body_filters eval
\&main::dcz_check
--- response_body chomp
XXH64



=== TEST 36: an upper case name gives dcz for the lower case hash
--- http_config eval
"zstd_dcz_dictionary $::dir/upper-" . uc($::hex) . ".dict;"
--- config
    zstd on;
--- user_files eval
[[ "page.html" => $::page ]]
--- request
GET /page.html
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::ad\n"
--- response_headers
Content-Encoding: dcz
--- response_body_filters eval
\&main::dcz
--- response_body eval
$::page



=== TEST 37: a wrong name gives zstd to a client with the real hash
--- http_config eval
"zstd_dcz_dictionary $::dir/wrong-$::claimed.dict;"
--- config
    zstd on;
--- user_files eval
[[ "page.html" => $::page ]]
--- request
GET /page.html
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::ad\n"
--- response_headers
Content-Encoding: zstd
--- response_body_filters eval
\&main::unzstd
--- response_body eval
$::page



=== TEST 38: without a file a client with a hash gets zstd and no dcz Vary
--- config
    zstd on;
--- user_files eval
[[ "page.html" => $::page ]]
--- request
GET /page.html
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::ad\n"
--- response_headers
Content-Encoding: zstd
Vary: Accept-Encoding
--- response_body_filters eval
\&main::unzstd
--- response_body eval
$::page



=== TEST 39: zstd on only in a location gets zstd and no dcz Vary
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    location /page.html {
        zstd on;
    }
--- user_files eval
[[ "page.html" => $::page ]]
--- request
GET /page.html
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::ad\n"
--- response_headers
Content-Encoding: zstd
Vary: Accept-Encoding
--- response_body_filters eval
\&main::unzstd
--- response_body eval
$::page



=== TEST 40: zstd_dcz on only in a location gets zstd and no dcz Vary
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;
    zstd_dcz off;

    location /page.html {
        zstd_dcz on;
    }
--- user_files eval
[[ "page.html" => $::page ]]
--- request
GET /page.html
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::ad\n"
--- response_headers
Content-Encoding: zstd
Vary: Accept-Encoding
--- response_body_filters eval
\&main::unzstd
--- response_body eval
$::page



=== TEST 41: an 8 MiB file at level 22 uses level 19's tables
--- skip_eval: 3: $::no_mem
--- http_config eval
"zstd_dcz_dictionary $::dir/mem-$::mem_hex.dict;"
--- config
    zstd on;

    location /mem.txt {
        zstd_comp_level 22;
        zstd_types text/plain;
    }
--- user_files eval
[[ "mem.txt" => $::mem_body ]]
--- request
GET /mem.txt
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::mem_ad\n"
--- timeout: 10
--- response_headers
Content-Encoding: dcz
--- response_body_filters eval
\&main::mem_rss
--- response_body chomp
decoded, VmRSS below 160 MB



=== TEST 42: a known length does not copy a CDict above 1.125 MiB at level 19
--- skip_eval: 3: $::no_mem
--- http_config eval
"zstd_dcz_dictionary $::dir/mem-$::mem_hex.dict;"
--- config
    zstd on;

    location /mem.txt {
        zstd_comp_level 19;
        zstd_types text/plain;
    }
--- user_files eval
[[ "mem.txt" => $::mem_body ]]
--- request
GET /mem.txt
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::mem_ad\n"
--- timeout: 10
--- response_headers
Content-Encoding: dcz
--- response_body_filters eval
\&main::mem_peak
--- response_body chomp
decoded, peak within 32 MB of VmRSS



=== TEST 43: a known length copies a CDict of at most 1.125 MiB
--- skip_eval: 3: $::no_mem
--- http_config eval
"zstd_dcz_dictionary $::dir/mem-$::mem_hex.dict;"
--- config
    zstd on;

    location /mem.txt {
        zstd_comp_level 1;
        zstd_types text/plain;
    }
--- user_files eval
[[ "mem.txt" => $::mem_small ]]
--- request
GET /mem.txt
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::mem_ad\n"
--- timeout: 10
--- response_headers
Content-Encoding: dcz
--- response_body_filters eval
\&main::mem_copy
--- response_body chomp
decoded, peak more than 256 kB above VmRSS



=== TEST 44: a known length does not copy a CDict above 1.125 MiB at level 4
--- skip_eval: 3: $::no_mem
--- http_config eval
"zstd_dcz_dictionary $::dir/mem-$::mem_hex.dict;"
--- config
    zstd on;

    location /mem.txt {
        zstd_comp_level 4;
        zstd_types text/plain;
    }
--- user_files eval
[[ "mem.txt" => $::mem_body ]]
--- request
GET /mem.txt
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::mem_ad\n"
--- timeout: 10
--- response_headers
Content-Encoding: dcz
--- response_body_filters eval
\&main::mem_attach
--- response_body chomp
decoded, peak less than 1 MB above VmRSS



=== TEST 45: a dictionary from zstd --train is used as raw content
--- http_config eval
"zstd_dcz_dictionary $::dir/trained-$::trained_hex.dict;"
--- config
    zstd on;
--- user_files eval
[[ "page.html" => $::trained_page ]]
--- request
GET /page.html
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::trained_ad\n"
--- response_headers
Content-Encoding: dcz
--- response_body_filters eval
\&main::dcz_raw
--- response_body eval
$::trained_page



=== TEST 46: two Access-Control-Allow-Origin lines get zstd
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;
    add_header Access-Control-Allow-Origin "https://a.example";
    add_header Access-Control-Allow-Origin "https://a.example";
--- user_files eval
[[ "page.html" => $::page ]]
--- request
GET /page.html
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::ad\n"
. "Sec-Fetch-Site: cross-site\nSec-Fetch-Mode: cors\n"
. "Origin: https://a.example\n"
--- response_headers
Content-Encoding: zstd
--- response_body_filters eval
\&main::unzstd
--- response_body eval
$::page



=== TEST 47: Access-Control-Allow-Origin from the upstream gets dcz
--- http_config eval
"zstd_dcz_dictionary $::file;"
--- config
    zstd on;

    location /up/ {
        proxy_pass http://127.0.0.1:$TEST_NGINX_SERVER_PORT/backend/;
    }

    location /backend/ {
        zstd off;
        add_header access-control-allow-origin "https://a.example";
        alias html/;
    }
--- user_files eval
[[ "page.html" => $::page ]]
--- request
GET /up/page.html
--- more_headers eval
"Accept-Encoding: $::ae\nAvailable-Dictionary: $::ad\n"
. "Sec-Fetch-Site: cross-site\nSec-Fetch-Mode: cors\n"
. "Origin: https://a.example\n"
--- response_headers
Content-Encoding: dcz
--- response_body_filters eval
\&main::dcz
--- response_body eval
$::page
