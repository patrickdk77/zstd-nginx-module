use Test::Nginx::Socket;
use File::Temp qw(tempfile);

sub window_size {
    my ($body) = @_;
    my ($fh, $file) = tempfile(UNLINK => 1);

    binmode($fh);
    print $fh $body;
    close($fh);

    my $out = `zstd -lv $file 2>&1`;

    return $out =~ /Window Size: .*?\((\d+) B\)/ ? $1 : "no window: $out";
}

sub content_size {
    my ($body) = @_;
    my ($fh, $file) = tempfile(UNLINK => 1);

    binmode($fh);
    print $fh $body;
    close($fh);

    my $out = `zstd -lv $file 2>&1`;

    return $out =~ /Decompressed Size: .*?\((\d+) B\)/ ? $1 : "unknown";
}

our $lines = CORE::join("", map { "line $_ of the window test\n" } 1 .. 40000);

srand(1);
our $letters = CORE::join("", map {
    sprintf("%08x %s\n", $_, CORE::join("", map { ("a" .. "z")[rand 26] }
                                               1 .. 60))
} 1 .. 20000);

sub largest_block {
    my ($frame) = @_;
    my ($fhd) = unpack('x4 C', $frame);
    my $single = ($fhd >> 5) & 1;
    my @fcs = ($single, 2, 4, 8);
    my @did = (0, 1, 2, 4);
    my $pos = 5 + ($single ? 0 : 1) + $did[$fhd & 3] + $fcs[$fhd >> 6];
    my $max = 0;

    return "not a zstd frame" if substr($frame, 0, 4) ne "\x28\xb5\x2f\xfd";

    while ($pos + 3 <= length $frame) {
        my ($b0, $b1, $b2) = unpack("x$pos C3", $frame);
        my $h = $b0 | ($b1 << 8) | ($b2 << 16);
        my $size = $h >> 3;

        $max = $size if (($h >> 1) & 3) == 2 && $size > $max;
        $pos += 3 + ((($h >> 1) & 3) == 1 ? 1 : $size);

        return $pos == length $frame ? $max : "bad frame end" if $h & 1;
    }

    return "truncated frame";
}

sub blocks_under_8k {
    my $max = largest_block($_[0]);

    return $max =~ /^\d+$/ && $max <= 8192 ? "ok" : "largest block: $max";
}

repeat_each(1);
no_shuffle();
plan tests => repeat_each() * 22;
run_tests();


__DATA__

=== TEST 1: $zstd_ratio after a complete response
--- http_config
    log_format ratio '$uri $sent_http_content_encoding [$zstd_ratio]';
--- config
    location /t {
        zstd on;
        zstd_types text/plain;
        access_log logs/access.log ratio;
        alias ../../t/suite/test;
    }
--- request
GET /t
--- more_headers
Accept-Encoding: zstd
--- response_headers
Content-Encoding: zstd
--- access_log eval
qr{^/t zstd \[\d+\.\d{3}\]$}



=== TEST 2: $zstd_ratio is not found when sending to the client fails
--- http_config
    log_format ratio '$uri $sent_http_content_encoding [$zstd_ratio]';
--- config
    location /big {
        zstd on;
        zstd_types text/plain;
        access_log logs/access.log ratio;
    }
    location = /ok {
        return 200 "ok\n";
    }
--- init
use IO::Socket::INET;

my $file = "$Test::Nginx::Util::HtmlDir/big";
my $len = 32 * 1024 * 1024;

open(my $in, '<:raw', '/dev/urandom') or die "urandom: $!\n";
read($in, my $data, $len) == $len or die "short read from urandom\n";
close($in);
open(my $out, '>:raw', $file) or die "$file: $!\n";
print $out $data;
close($out);

my $port = $Test::Nginx::Util::ServerPortForClient;
my $s = IO::Socket::INET->new(PeerAddr => '127.0.0.1', PeerPort => $port)
    or die "connect: $!\n";
print $s "GET /big HTTP/1.1\r\nHost: localhost\r\n"
         . "Accept-Encoding: zstd\r\nConnection: close\r\n\r\n";
close($s);

my $log = "$Test::Nginx::Util::LogDir/access.log";

for (1 .. 100) {
    my $fh;

    last if open($fh, '<', $log) && grep { m{^/big } } <$fh>;
    select(undef, undef, undef, 0.1);
}
--- request
GET /ok
--- access_log
/big zstd [-]



=== TEST 3: zstd_comp_level 19 inherited from http
--- http_config
    zstd_comp_level 19;
--- config
    location /t {
        zstd on;
        zstd_types text/plain;
    }
--- user_files eval
[[ "t" => CORE::join("",
              map { "line $_ of the window test\n" } 1 .. 40000) ]]
--- request
GET /t
--- more_headers
Accept-Encoding: zstd
--- response_headers
Content-Encoding: zstd
--- response_body_filters eval
\&main::window_size
--- response_body eval
length $::lines



=== TEST 4: zstd_comp_level -1 overrides an inherited level
--- http_config
    zstd_comp_level 19;
--- config
    location /t {
        zstd on;
        zstd_comp_level -1;
        zstd_types text/plain;
    }
--- user_files eval
[[ "t" => CORE::join("",
              map { "line $_ of the window test\n" } 1 .. 40000) ]]
--- request
GET /t
--- more_headers
Accept-Encoding: zstd
--- response_headers
Content-Encoding: zstd
--- response_body_filters eval
\&main::window_size
--- response_body chomp
524288



=== TEST 5: Content-Length becomes the frame content size
--- config
    location /t {
        zstd on;
        zstd_types text/plain;
    }
--- user_files eval
[[ "t" => $::lines ]]
--- request
GET /t
--- more_headers
Accept-Encoding: zstd
--- response_headers
Content-Encoding: zstd
--- response_body_filters eval
\&main::content_size
--- response_body eval
length $::lines



=== TEST 6: zstd_target_cblock_size keeps compressed blocks small
--- config
    location /t {
        zstd on;
        zstd_types text/plain;
        zstd_target_cblock_size 4k;
    }
--- user_files eval
[[ "t" => $::letters ]]
--- request
GET /t
--- more_headers
Accept-Encoding: zstd
--- response_headers
Content-Encoding: zstd
--- response_body_filters eval
\&main::blocks_under_8k
--- response_body chomp
ok



=== TEST 7: without zstd_target_cblock_size the blocks are larger
--- config
    location /t {
        zstd on;
        zstd_types text/plain;
    }
--- user_files eval
[[ "t" => $::letters ]]
--- request
GET /t
--- more_headers
Accept-Encoding: zstd
--- response_headers
Content-Encoding: zstd
--- response_body_filters eval
\&main::blocks_under_8k
--- response_body_like: ^largest block: \d+$



=== TEST 8: zstd_target_cblock_size below the libzstd minimum
--- config
    location /t {
        zstd on;
        zstd_target_cblock_size 100;
    }
--- request
GET /t
--- must_die
--- error_log
"zstd_target_cblock_size" must be 0 or between
