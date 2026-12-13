<?php
namespace Kura\Connect;

function check($ok, $label) {
    if (!$ok) {
        throw new \RuntimeException($label);
    }
}

$_SERVER['HTTP_HOST'] = 'wp.invalid';
$_SERVER['HTTPS'] = 'on';
$_SERVER['SERVER_PROTOCOL'] = 'HTTP/1.1';
$_SERVER['REQUEST_URI'] = '/';
define('ABSPATH', '/usr/src/wordpress/');
define('DB_HOST', '127.0.0.1');
define('DB_NAME', 'kura_fixture');
define('DB_USER', 'root');
define('DB_PASSWORD', '');
define('DB_CHARSET', 'utf8mb4');
define('WP_INSTALLING', true);
define('WP_HTTP_BLOCK_EXTERNAL', true);
define('DISABLE_WP_CRON', true);
define('KURA_SITE', 'fixture');
define('KURA_CALLBACK', 'https://reader.invalid/login');
define('KURA_WP_ORIGIN', 'https://wp.invalid');
if (!isset($argv[1])) {
    $start = json_decode(fgets(STDIN), true, 8, JSON_THROW_ON_ERROR);
}
define('KURA_IDENTITY_KEY', getenv('PROOF_KEY') ?: $start['key']);
$table_prefix = 'proof_';
require ABSPATH . 'wp-settings.php';

add_filter('pre_wp_mail', '__return_true');

function redeem($input, $signed = true) {
    $request = new \WP_REST_Request('POST', '/kura/v1/redeem');
    $request->set_body(wp_json_encode($input));
    if ($signed) {
        $request->set_header('x-kura-signature', sign('redeem', $request->get_body()));
    }
    return rest_do_request($request);
}

if (isset($argv[1])) {
    require '/proof/kura-connect/kura-connect.php';
    if ($argv[1] === 'revoke') {
        // Leave another browser logged in. Pause after core commits the
        // session change but before the plugin's cleanup hook runs.
        add_action('updated_user_meta', static function ($meta, $id, $key) {
            if ($key === 'session_tokens') {
                echo "revoked\n";
                fgets(STDIN);
            }
        }, 1, 3);
        \WP_Session_Tokens::get_instance(1)->destroy(trim(fgets(STDIN)));
        exit;
    }
    $input = json_decode(stream_get_contents(STDIN), true);
    // Both independent sessions must reach the conditional delete before either proceeds.
    add_filter('query', static function ($sql) use ($argv) {
        if (str_starts_with($sql, 'DELETE c FROM')) {
            touch('/tmp/ready-' . $argv[1]);
            $deadline = microtime(true) + 10;
            while (!file_exists('/tmp/ready-' . (1 - $argv[1]))) {
                check(microtime(true) < $deadline, 'race barrier timed out');
                usleep(10000);
            }
        }
        return $sql;
    });
    $result = redeem($input);
    echo $result->get_status() === 200 && $result->get_data()['user_id'] === 1 ? 'won' :
        ($result->get_status() === 401 ? 'denied' : 'unexpected');
    exit;
}
require_once ABSPATH . 'wp-admin/includes/upgrade.php';
$password = wp_generate_password(32);
wp_install('Kura proof', 'fixture', 'fixture@example.invalid', false, '', $password);
require '/proof/kura-connect/kura-connect.php';
install();
$verifier = encode(random_bytes(32));
$base = ['started' => (int) (microtime(true)*1000000), 'site' => KURA_SITE, 'client' => 'kura-reader',
    'callback' => KURA_CALLBACK, 'nonce' => encode(random_bytes(32)), 'challenge' => encode(hash('sha256', $verifier, true))];
function state($data) {
    $payload = encode(wp_json_encode($data));
    return $payload . '.' . sign('start', $payload);
}
$state = state($base);
wp_set_current_user(0);
check(issue($state) === null, 'anonymous issuance');
$user = wp_authenticate('fixture', $password);
check($user instanceof \WP_User && $user->ID === 1, 'WordPress authentication');
wp_set_current_user($user->ID);

$_SERVER['REQUEST_METHOD'] = 'POST';
check(issue($state) === null, 'no browser cookie');
function fresh_browser() {
    wp_cache_delete(1, 'user_meta');
    $expires = time() + 600;
    $_COOKIE[LOGGED_IN_COOKIE] = wp_generate_auth_cookie(1, $expires, 'logged_in');
    check(wp_validate_auth_cookie('', 'logged_in') === 1, 'fresh browser cookie');
}
fresh_browser();

// Exercise the real confirmation handler. Intercept the redirect before
// leaving this isolated process and forward only the callback to ExUnit.
$_POST = $_REQUEST = ['state' => $start['state'], '_wpnonce' => wp_create_nonce('kura_' . $start['state'])];
add_filter('wp_redirect', static function ($url, $status) {
    check($status === 303 && str_starts_with($url, KURA_CALLBACK . '#'), 'fixed redirect');
    echo wp_json_encode(['callback' => $url]) . "\n";
    throw new \RuntimeException('redirected');
}, 10, 2);
try {
    do_action('admin_post_kura_authorize');
    check(false, 'missing redirect');
} catch (\RuntimeException $e) {
    check($e->getMessage() === 'redirected', 'confirmation');
}
$_POST = $_REQUEST = [];
$wire = json_decode(fgets(STDIN), true, 8, JSON_THROW_ON_ERROR);
$request = new \WP_REST_Request('POST', '/kura/v1/redeem');
$request->set_body($wire['body']);
$request->set_header('x-kura-signature', $wire['signature']);
$response = rest_do_request($request);
check($response->get_status() === 200, 'Kura signature and redemption');
echo wp_json_encode($response->get_data()) . "\n";
check(rest_do_request($request)->get_status() === 401, 'cross-runtime replay');
foreach (['site'=>'other','callback'=>'https://wrong.invalid','client'=>'wrong','started'=>1] as $key=>$value) {
    check(issue(state([$key=>$value] + $base)) === null, "invalid $key");
}
$input = ['code'=>issue($state), 'state'=>$state, 'verifier'=>$verifier, 'time'=>time()];
check(!empty($input['code']), 'issue');
check(redeem($input, false)->get_status() !== 200, 'unsigned');
foreach (['verifier'=>encode(random_bytes(32)), 'state'=>state(['nonce'=>encode(random_bytes(32))]+$base), 'time'=>1] as $key=>$value) {
    check(redeem([$key=>$value]+$input)->get_status() === 401, "wrong $key");
}
check(redeem($input)->get_data() === ['site'=>'fixture','user_id'=>1], 'verified subject');
check(redeem($input)->get_status() === 401, 'replay');
$input['code'] = issue($state);
$table = table();
check((int)$wpdb->get_var("SELECT expires-UNIX_TIMESTAMP() FROM $table") >= 89, '90 second lifetime');
$wpdb->query("UPDATE $table SET expires=UNIX_TIMESTAMP()");
check(redeem($input)->get_status() === 401, 'expiry');
$input['code'] = issue($state);
wp_set_password(wp_generate_password(32), 1);
check(redeem($input)->get_status() === 401, 'password reset');
wp_set_current_user(0);
wp_set_current_user(1);
fresh_browser();
$input['code'] = issue($state);
wp_update_user(['ID' => 1, 'display_name' => 'Updated fixture']);
check(redeem($input)->get_status() === 401, 'profile change');
$input['code'] = issue($state);
check(!empty($input['code']), 'pending code before revocation');
$sessions = \WP_Session_Tokens::get_instance(1);
$sessions->create(time() + 600);
$sessions->destroy_all();
check(redeem($input)->get_status() === 401, 'session revocation');
check(issue($state) === null, 'revoked browser cannot confirm');
putenv('PROOF_KEY=' . KURA_IDENTITY_KEY);
$sessions->create(time() + 600);
foreach (['INSERT INTO', 'DELETE c FROM'] as $boundary) {
    fresh_browser();
    $worker = proc_open([PHP_BINARY, __FILE__, 'revoke'], [['pipe','r'],['pipe','w'],STDERR], $pipes);
    $paused = false;
    $barrier = static function ($sql) use ($boundary, $worker, $pipes, &$paused) {
        if (!$paused && str_starts_with($sql, $boundary . ' ' . table())) {
            $paused = true;
            fwrite($pipes[0], wp_get_session_token() . "\n");
            stream_set_timeout($pipes[1], 5);
            check(fgets($pipes[1]) === "revoked\n", 'session write barrier');
            if ($boundary === 'INSERT INTO') {
                fclose($pipes[0]);
                check(proc_close($worker) === 0, 'cleanup before insert');
            }
        }
        return $sql;
    };
    add_filter('query', $barrier);
    $input['code'] = issue($state);
    $accepted = $input['code'] !== null && redeem($input)->get_status() === 200;
    remove_filter('query', $barrier);
    if ($boundary === 'DELETE c FROM') {
        fclose($pipes[0]);
        check(proc_close($worker) === 0, 'cleanup after redemption');
    }
    check($paused, 'race barrier reached');
    $outcomes[] = $accepted ? 'accepted' : 'denied';
}
fwrite(STDERR, 'Session lifecycle: confirmation ' . $outcomes[0] . ', pending redemption ' . $outcomes[1] . "\n");
check($outcomes === ['denied', 'denied'], 'revoked session lifecycle');
fresh_browser();
$input['code'] = issue($state);
check(!empty($input['code']), 'fresh browser after revocation');
foreach ([0,1] as $i) {
    $processes[$i] = proc_open([PHP_BINARY, __FILE__, (string)$i], [['pipe','r'],['pipe','w'],STDERR], $pipes);
    fwrite($pipes[0], wp_json_encode($input));
    fclose($pipes[0]);
    $outputs[$i] = $pipes[1];
}
foreach ($processes as $i=>$process) {
    $results[] = stream_get_contents($outputs[$i]);
    fclose($outputs[$i]);
    check(proc_close($process) === 0, 'worker exit');
}
sort($results);
check($results === ['denied','won'], 'single winner');
check((int)$wpdb->get_var("SELECT COUNT(*) FROM $table") === 0, 'no residual codes');
echo "WordPress proof passed. Two concurrent MariaDB connections, one verified identity, one denial, zero remaining codes.\n";
