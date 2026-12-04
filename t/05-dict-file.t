use Test::Nginx::Socket;

repeat_each(1);
plan tests => repeat_each() * blocks() * 2;
run_tests();


__DATA__

=== TEST 1: zstd_dict_file fails the configuration
--- http_config
    zstd on;
    zstd_dict_file ../html/dict.txt;
--- config
    location /t {
        zstd_types text/plain;
    }
--- user_files eval
[[ "dict.txt" => "dictionary line\n" x 1000 ], [ "t" => "hello\n" x 100 ]]
--- request
GET /t
--- must_die
--- error_log
"zstd_dict_file" directive is removed because browsers cannot decode zstd responses made with a dictionary, use zstd_dcz_dictionary
