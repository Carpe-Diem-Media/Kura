<?php
/**
 * Plugin Name: Kura Connect
 * Description: Kura reader sign-in, WooCommerce offer mapping and purchased scopes.
 * Version: 0.2.0
 * Requires PHP: 8.2
 */
namespace Kura\Connect;

defined('ABSPATH') || exit;
require_once __DIR__ . '/offers.php';
require_once __DIR__ . '/purchases.php';
require_once __DIR__ . '/refunds.php';
require_once __DIR__ . '/events.php';
require_once __DIR__ . '/admin.php';

add_action('before_woocommerce_init', static function () {
    if (class_exists(\Automattic\WooCommerce\Utilities\FeaturesUtil::class)) {
        \Automattic\WooCommerce\Utilities\FeaturesUtil::declare_compatibility('custom_order_tables', __FILE__, true);
    }
});

function table(): string {
    global $wpdb;
    return $wpdb->prefix . 'kura_codes';
}

function install(): void {
    global $wpdb;
    require_once ABSPATH . 'wp-admin/includes/upgrade.php';
    install_offers();
    if (event_configured()) install_events();
    $table = table();
    dbDelta("CREATE TABLE $table (
        digest binary(32) NOT NULL,
        binding binary(32) NOT NULL,
        user_id bigint unsigned NOT NULL,
        expires bigint unsigned NOT NULL,
        PRIMARY KEY  (digest),
        KEY user_id (user_id),
        KEY expires (expires)
    ) ENGINE=InnoDB;");
}
register_activation_hook(__FILE__, __NAMESPACE__ . '\\install');

function development_fixture(): bool {
    return defined('KURA_04D') && KURA_04D === true
        && defined('KURA_TEST_FIXTURE') && KURA_TEST_FIXTURE === true
        && defined('WP_HTTP_BLOCK_EXTERNAL') && WP_HTTP_BLOCK_EXTERNAL
        && wp_get_environment_type() === 'local'
        && defined('KURA_SITE') && KURA_SITE === 'fixture'
        && defined('KURA_API_ORIGIN') && KURA_API_ORIGIN === 'https://kura-04d-api.voelgoed.co.za'
        && defined('KURA_WP_ORIGIN') && KURA_WP_ORIGIN === 'https://kura-04d-wp.voelgoed.co.za'
        && KURA_WP_ORIGIN === home_url()
        && defined('KURA_CALLBACK') && KURA_CALLBACK === 'https://kura-04d-link.voelgoed.co.za/login';
}

function configured(): bool {
    return defined('KURA_IDENTITY_KEY') && strlen(KURA_IDENTITY_KEY) >= 32
        && defined('KURA_SITE') && KURA_SITE !== ''
        && defined('KURA_CALLBACK') && (KURA_CALLBACK === 'https://reader.invalid/login' || development_fixture())
        && defined('KURA_WP_ORIGIN') && KURA_WP_ORIGIN === home_url()
        && str_starts_with(KURA_WP_ORIGIN, 'https://');
}

function encode(string $bytes): string {
    return rtrim(strtr(base64_encode($bytes), '+/', '-_'), '=');
}

function sign(string $purpose, string $data): string {
    return encode(hash_hmac('sha256', "$purpose.$data", KURA_IDENTITY_KEY, true));
}

function transaction(string $state): ?array {
    if (!configured() || strlen($state) > 2048 || substr_count($state, '.') !== 1) {
        return null;
    }
    [$payload, $signature] = explode('.', $state);
    if (!hash_equals(sign('start', $payload), $signature)) {
        return null;
    }
    $data = json_decode(base64_decode(strtr($payload, '-_', '+/'), true), true);
    $age = microtime(true) - ($data['started'] ?? 0) / 1000000;
    return $age >= -5 && $age <= 600 && $data['site'] === KURA_SITE
        && $data['callback'] === KURA_CALLBACK && $data['client'] === 'kura-reader'
        && preg_match('/^[A-Za-z0-9_-]{43}$/D', $data['challenge']) ? $data : null;
}

function binding(string $state, \WP_User $user, string $sessions): string {
    return hash_hmac('sha256', $state . ':' . $user->ID . ':' . $user->user_pass . ':' . $sessions, KURA_IDENTITY_KEY);
}

function issue(string $state): ?string {
    global $wpdb;
    if (!is_user_logged_in() || !transaction($state)) {
        return null;
    }
    $user = wp_get_current_user();
    if (!$user->exists() || (int) $user->user_status !== 0) {
        return null;
    }
    // Core stores all browser sessions in one user-meta value. Bind the
    // same snapshot that contains this browser, even if WP cached it.
    $token = wp_get_session_token();
    if (!$token || wp_validate_auth_cookie('', 'logged_in') !== $user->ID) {
        return null;
    }
    $sessions = get_user_meta($user->ID, 'session_tokens', true);
    $expiration = $sessions[hash('sha256', $token)]['expiration'] ?? 0;
    if (!$expiration) {
        return null;
    }
    $snapshot = hash('sha256', maybe_serialize($sessions));
    $code = encode(random_bytes(32));
    $table = table();
    $wpdb->query("DELETE FROM $table WHERE expires <= UNIX_TIMESTAMP() LIMIT 100");
    $count = $wpdb->query($wpdb->prepare(
        "INSERT INTO $table (digest,binding,user_id,expires)
         SELECT UNHEX(%s),UNHEX(%s),user_id,LEAST(UNIX_TIMESTAMP()+90,%d)
         FROM $wpdb->usermeta
         WHERE user_id=%d AND meta_key='session_tokens' AND SHA2(meta_value,256)=%s
         AND UNIX_TIMESTAMP()<%d",
        hash('sha256', $code), binding($state, $user, $snapshot), $expiration,
        $user->ID, $snapshot, $expiration
    ));
    return $count === 1 ? $code : null;
}

function authorize(): void {
    nocache_headers();
    header('Referrer-Policy: no-referrer');
    header("Content-Security-Policy: frame-ancestors 'none'");
    $state = $_POST['state'] ?? $_GET['state'] ?? '';
    if (!is_string($state) || !transaction($state)) {
        wp_die('Invalid sign-in.', '', 400);
    }
    if (!is_user_logged_in()) {
        $return = add_query_arg(['action' => 'kura_authorize', 'state' => $state], admin_url('admin-post.php'));
        wp_safe_redirect(wp_login_url($return));
        exit;
    }
    if ($_SERVER['REQUEST_METHOD'] === 'POST') {
        check_admin_referer('kura_' . $state);
        $code = issue($state);
        if (!$code) {
            wp_die('Sign-in unavailable.', '', 403);
        }
        // Only the fixed, signed, configured callback can receive the code.
        wp_redirect(KURA_CALLBACK . '#code=' . $code . '&state=' . $state, 303);
        exit;
    }
    echo '<!doctype html><meta charset="utf-8"><title>Kura</title><form method="post" action="' . esc_url(admin_url('admin-post.php')) . '">';
    echo '<input type="hidden" name="action" value="kura_authorize"><input type="hidden" name="state" value="' . esc_attr($state) . '">';
    wp_nonce_field('kura_' . $state, '_wpnonce', false);
    echo '<p>' . esc_html(wp_get_current_user()->display_name) . '</p><button>Continue to Kura</button></form>';
    exit;
}
add_action('admin_post_kura_authorize', __NAMESPACE__ . '\\authorize');
add_action('admin_post_nopriv_kura_authorize', __NAMESPACE__ . '\\authorize');

function consume(array $input): ?int {
    global $wpdb;
    $state = $input['state'] ?? null;
    $code = $input['code'] ?? null;
    $verifier = $input['verifier'] ?? null;
    if (!is_string($state) || !is_string($code) || !is_string($verifier)
        || !preg_match('/^[A-Za-z0-9_-]{43}$/D', $code)
        || !preg_match('/^[A-Za-z0-9._~-]{43,128}$/D', $verifier)
        || !is_int($input['time'] ?? null) || abs(time() - $input['time']) > 30
        || !($tx = transaction($state))
        || !hash_equals($tx['challenge'], encode(hash('sha256', $verifier, true)))) {
        return null;
    }
    $table = table();
    $digest = hash('sha256', $code);
    $candidate = $wpdb->get_row($wpdb->prepare(
        "SELECT c.user_id, SHA2(m.meta_value,256) AS snapshot
         FROM $table c JOIN $wpdb->usermeta m ON m.user_id=c.user_id
         WHERE c.digest=UNHEX(%s) AND m.meta_key='session_tokens'", $digest
    ));
    $id = $candidate->user_id ?? null;
    $user = $id ? get_userdata((int) $id) : false;
    if (!$user) {
        return null;
    }
    // The read only identifies a candidate. Recheck current credentials and
    // expiry in the winning statement, even if WP's user cache was stale.
    $count = $wpdb->query($wpdb->prepare(
        "DELETE c FROM $table c JOIN $wpdb->users u ON u.ID=c.user_id
         JOIN $wpdb->usermeta m ON m.user_id=c.user_id
         WHERE m.meta_key='session_tokens' AND SHA2(m.meta_value,256)=%s
         AND c.digest=UNHEX(%s) AND c.binding=UNHEX(%s) AND c.user_id=%d
         AND c.expires>UNIX_TIMESTAMP() AND u.user_status=0 AND SHA2(u.user_pass,256)=%s",
        $candidate->snapshot, $digest, binding($state, $user, $candidate->snapshot), $id, hash('sha256', $user->user_pass)
    ));
    if ($count !== 1) return null;
    remember_reader((int) $id);
    return (int) $id;
}

function invalidate(int $id): void {
    global $wpdb;
    $wpdb->delete(table(), ['user_id' => $id], ['%d']);
}
foreach (['profile_update', 'deleted_user', 'wp_logout', 'remove_user_from_blog'] as $hook) {
    add_action($hook, __NAMESPACE__ . '\\invalidate');
}
// Core stores browser sessions in user meta. Invalidate pending handoffs
// when a session is removed even without a foreground logout.
foreach (['updated_user_meta', 'deleted_user_meta'] as $hook) {
    add_action($hook, static function ($meta_id, $id, $key) {
        if ($key === 'session_tokens') {
            invalidate($id);
        }
    }, 10, 3);
}
add_action('wp_set_password', static function ($password, $id) { invalidate($id); }, 10, 2);

add_action('rest_api_init', static function () {
    register_rest_route('kura/v1', '/redeem', [
        'methods' => 'POST',
        'permission_callback' => static function (\WP_REST_Request $request) {
            $body = $request->get_body();
            return configured() && strlen($body) <= 4096
                && hash_equals(sign('redeem', $body), (string) $request->get_header('x-kura-signature'));
        },
        'callback' => static function (\WP_REST_Request $request) {
            $params = json_decode($request->get_body(), true);
            $id = is_array($params) ? consume($params) : null;
            return new \WP_REST_Response($id ? ['site' => KURA_SITE, 'user_id' => $id] : ['error' => 'denied'],
                $id ? 200 : 401, ['Cache-Control' => 'private, no-store', 'Referrer-Policy' => 'no-referrer']);
        },
    ]);
});
