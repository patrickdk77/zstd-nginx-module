use Test::Nginx::Socket;
use File::Temp qw(tempfile);
use IO::Select;
use IO::Socket::INET;
use POSIX ();

our $page = "<html><head><title>hello</title></head><body>\n"
            . ("zstd test line\n" x 150) . "</body></html>\n";
our $chunks = CORE::join('', map { "chunk $_\n" x 20 } 0 .. 2);
our $big = substr(CORE::join('', map { "line $_ of the long file\n" }
                                     1 .. 20000), 0, 300200);

sub unzstd {
    my ($data) = @_;
    my ($fh, $file) = tempfile(UNLINK => 1);

    binmode($fh);
    print $fh $data;
    close($fh);

    return `zstd -dcq $file 2>/dev/null`;
}

sub window_size {
    my ($data) = @_;
    my ($fh, $file) = tempfile(UNLINK => 1);

    binmode($fh);
    print $fh $data;
    close($fh);

    my $out = `zstd -lv $file 2>&1`;

    return $out =~ /Window Size: .*?\((\d+) B\)/ ? $1 : "no window: $out";
}

sub nap {
    select(undef, undef, undef, $_[0]);
}

sub chunk {
    my ($c, $data) = @_;
    printf $c "%x\r\n%s\r\n", length($data), $data;
}

sub reply {
    my ($c, $path) = @_;
    my $head = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n";

    if ($path eq '/cl') {
        print $c $head, "Content-Length: ", length($page), "\r\n\r\n";
        nap(0.5);
        print $c $page;

    } elsif ($path eq '/chunked') {
        print $c $head, "Transfer-Encoding: chunked\r\n\r\n";
        for my $i (0 .. 2) {
            nap(0.3);
            chunk($c, "chunk $i\n" x 20);
        }
        print $c "0\r\n\r\n";

    } elsif ($path eq '/short') {
        print $c $head, "Content-Length: ", length($page) + 100, "\r\n\r\n";
        nap(0.3);
        print $c $page;

    } elsif ($path eq '/empty') {
        print $c $head, "Transfer-Encoding: chunked\r\n\r\n";
        nap(0.3);
        print $c "0\r\n\r\n";

    } elsif ($path eq '/one') {
        print $c $head, "Transfer-Encoding: chunked\r\n\r\n";
        nap(0.3);
        chunk($c, "x");
        print $c "0\r\n\r\n";

    } elsif ($path eq '/window') {
        print $c $head, "Transfer-Encoding: chunked\r\n\r\n";
        for my $i (0 .. 1) {
            nap(0.2);
            chunk($c, CORE::join('', map { "window $i line $_\n" }
                                         1 .. 4000));
        }
        print $c "0\r\n\r\n";

    } elsif ($path eq '/sse') {
        print $c "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n"
                 . "Transfer-Encoding: chunked\r\n\r\n";
        nap(0.3);
        chunk($c, "data: event 0\n\n");
        nap(3);
        chunk($c, "data: event 1\n\n");
        print $c "0\r\n\r\n";
    }
}

my $parent = $$;
my $backend;

sub start_backend {
    my $l = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => 0,
                                  Listen => 16, ReuseAddr => 1)
        or die "backend listen: $!\n";
    my $pid = fork();

    die "fork: $!\n" unless defined $pid;

    if ($pid == 0) {
        my $sel = IO::Select->new($l);

        $SIG{PIPE} = 'IGNORE';
        $SIG{CHLD} = 'IGNORE';

        while (getppid() == $parent) {
            next unless $sel->can_read(0.5);

            my $c = $l->accept or next;

            if (fork() == 0) {
                my $req = '';

                $c->autoflush(1);

                while ($req !~ /\r\n\r\n/) {
                    last unless sysread($c, $req, 4096, length $req);
                }

                reply($c, $1) if $req =~ m{^GET (\S+)};
                close($c);
                POSIX::_exit(0);
            }

            close($c);
        }

        POSIX::_exit(0);
    }

    $ENV{TEST_NGINX_BACKEND_PORT} = $l->sockport;
    close($l);

    return $pid;
}

$backend = start_backend();

END {
    local $?;

    if ($$ == $parent && $backend) {
        kill('KILL', $backend);
        waitpid($backend, 0);
    }
}

repeat_each(2);
plan tests => repeat_each() * (blocks() * 3 + 1);
run_tests();


__DATA__

=== TEST 1: proxy_buffering off, Content-Length body after a pause
--- config
    location /cl {
        zstd on;
        proxy_pass http://127.0.0.1:$TEST_NGINX_BACKEND_PORT;
        proxy_buffering off;
    }
--- request
GET /cl
--- more_headers
Accept-Encoding: zstd
--- timeout: 5
--- response_headers
Content-Encoding: zstd
--- response_body_filters eval
\&main::unzstd
--- response_body eval
$::page



=== TEST 2: proxy_buffering off, chunked body with pauses
--- config
    location /chunked {
        zstd on;
        proxy_pass http://127.0.0.1:$TEST_NGINX_BACKEND_PORT;
        proxy_buffering off;
    }
--- request
GET /chunked
--- more_headers
Accept-Encoding: zstd
--- timeout: 5
--- response_headers
Content-Encoding: zstd
--- response_body_filters eval
\&main::unzstd
--- response_body eval
$::chunks



=== TEST 3: proxy_buffering off, upstream body shorter than Content-Length
--- config
    location /short {
        zstd on;
        proxy_pass http://127.0.0.1:$TEST_NGINX_BACKEND_PORT;
        proxy_buffering off;
    }
--- request
GET /short HTTP/1.0
--- more_headers
Accept-Encoding: zstd
--- timeout: 5
--- response_headers
Content-Encoding: zstd
--- response_body_filters eval
\&main::unzstd
--- response_body eval
$::page
--- error_log
upstream prematurely closed connection



=== TEST 4: proxy_buffering off, empty chunked body
--- config
    location /empty {
        zstd on;
        proxy_pass http://127.0.0.1:$TEST_NGINX_BACKEND_PORT;
        proxy_buffering off;
    }
--- request
GET /empty
--- more_headers
Accept-Encoding: zstd
--- timeout: 5
--- response_headers
Content-Encoding: zstd
--- response_body_filters eval
\&main::unzstd
--- response_body eval
""



=== TEST 5: proxy_buffering off, 1-byte chunked body
--- config
    location /one {
        zstd on;
        proxy_pass http://127.0.0.1:$TEST_NGINX_BACKEND_PORT;
        proxy_buffering off;
    }
--- request
GET /one
--- more_headers
Accept-Encoding: zstd
--- timeout: 5
--- response_headers
Content-Encoding: zstd
--- response_body_filters eval
\&main::unzstd
--- response_body eval
"x"



=== TEST 6: SSE events reach the client before the upstream closes
--- config
    location /sse {
        zstd on;
        zstd_types text/event-stream;
        proxy_pass http://127.0.0.1:$TEST_NGINX_BACKEND_PORT;
        proxy_buffering off;
    }
--- request
GET /sse HTTP/1.0
--- more_headers
Accept-Encoding: zstd
--- timeout: 1.5
--- abort
--- response_headers
Content-Encoding: zstd
--- response_body_filters eval
\&main::unzstd
--- response_body eval
"data: event 0\n\n"



=== TEST 7: a 300 KB file in one buffer decodes in full
--- config
    location /big.html {
        zstd on;
        sendfile off;
        output_buffers 1 1m;
    }
--- user_files eval
[[ "big.html" => $::big ]]
--- request
GET /big.html
--- more_headers
Accept-Encoding: zstd
--- timeout: 5
--- response_headers
Content-Encoding: zstd
--- response_body_filters eval
\&main::unzstd
--- response_body eval
$::big



=== TEST 8: level 22 keeps the window at 8 MiB
--- config
    location /window {
        zstd on;
        zstd_comp_level 22;
        proxy_pass http://127.0.0.1:$TEST_NGINX_BACKEND_PORT;
    }
--- request
GET /window
--- more_headers
Accept-Encoding: zstd
--- timeout: 10
--- response_headers
Content-Encoding: zstd
--- response_body_filters eval
\&main::window_size
--- response_body chomp
8388608
