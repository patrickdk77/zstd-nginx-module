use Test::Nginx::Socket;

repeat_each(1);
no_shuffle();
plan tests => repeat_each() * 5;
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
