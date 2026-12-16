<?php
/**
 * Plugin Name: Kura Connect
 * Description: Kura publication administration, store ownership claims, WooCommerce offer mapping and purchased scopes.
 * Version: 0.2.0
 * Requires PHP: 8.2
 */
namespace Kura\Connect;

defined('ABSPATH') || exit;
require_once __DIR__ . '/offers.php';
require_once __DIR__ . '/delivery.php';
require_once __DIR__ . '/purchases.php';
require_once __DIR__ . '/checkout.php';
require_once __DIR__ . '/refunds.php';
require_once __DIR__ . '/accounts.php';
require_once __DIR__ . '/events.php';
require_once __DIR__ . '/admin.php';
require_once __DIR__ . '/publications.php';
require_once __DIR__ . '/entitlements.php';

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
    if (fixture_enabled()) install_accounts();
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
        && KURA_WP_ORIGIN === home_url();
}

function configured(): bool {
    return defined('KURA_IDENTITY_KEY') && strlen(KURA_IDENTITY_KEY) >= 32
        && defined('KURA_SITE') && KURA_SITE !== ''
        && defined('KURA_WP_ORIGIN') && KURA_WP_ORIGIN === home_url()
        && (KURA_WP_ORIGIN === 'https://wp.invalid' || development_fixture());
}

function encode(string $bytes): string {
    return rtrim(strtr(base64_encode($bytes), '+/', '-_'), '=');
}

function sign(string $purpose, string $data): string {
    return encode(hash_hmac('sha256', "$purpose.$data", KURA_IDENTITY_KEY, true));
}

function binding(string $email, \WP_User $user, string $sessions, ?array $account): ?string {
    // Account notifications can lag behind the store. A later reactivation
    // must not make a claim from an earlier security revision usable again.
    $revision = $account['security_revision'] ?? null;
    if (($account['wp_user_id'] ?? null) !== $user->ID || ($account['access'] ?? null) !== 'active'
        || !is_int($revision) || $revision < 1) {
        return null;
    }
    return hash_hmac('sha256', $email . ':' . $user->ID . ':' . $user->user_pass . ':' . $sessions . ':' . $revision, KURA_IDENTITY_KEY);
}

function issue(string $email, ?string $attempt = null): ?string {
    global $wpdb;
    $email = normalize_email($email);
    if (!configured() || !is_user_logged_in() || !$email) {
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
    $binding = binding($email, $user, $snapshot, snapshot_account($user->ID));
    if ($binding === null) return null;
    $code = $attempt === null ? encode(random_bytes(32)) : sign("browser", $attempt);
    $table = table();
    $wpdb->query("DELETE FROM $table WHERE expires <= UNIX_TIMESTAMP() LIMIT 100");
    $count = $wpdb->query($wpdb->prepare(
        "INSERT INTO $table (digest,binding,user_id,expires)
         SELECT UNHEX(%s),UNHEX(%s),user_id,LEAST(UNIX_TIMESTAMP()+90,%d)
         FROM $wpdb->usermeta
         WHERE user_id=%d AND meta_key='session_tokens' AND SHA2(meta_value,256)=%s
         AND UNIX_TIMESTAMP()<%d",
        hash('sha256', $code), $binding, $expiration,
        $user->ID, $snapshot, $expiration
    ));
    return $count === 1 ? $code : null;
}

function normalize_email(string $email): ?string {
    $email = strtolower(trim($email));
    return is_email($email) ? $email : null;
}

// Keep legacy manual claims in the isolated compatibility fixture.
add_action('woocommerce_account_dashboard', static function () {
    if (!configured() || development_fixture() || !is_user_logged_in()) return;
    echo '<h2>Connect your Kura account</h2><form method="post" action="' . esc_url(admin_url('admin-post.php')) . '">';
    echo '<input type="hidden" name="action" value="kura_authorize">';
    wp_nonce_field('kura_claim', '_wpnonce', false);
    echo '<label for="kura-email">Kura account email</label> <input id="kura-email" name="email" type="email" required>';
    echo ' <button type="submit">Create one-time code</button></form>';
});

function authorize(): void {
    nocache_headers();
    header('Referrer-Policy: no-referrer');
    header("Content-Security-Policy: frame-ancestors 'none'");
    if (development_fixture() || $_SERVER['REQUEST_METHOD'] !== 'POST' || !is_user_logged_in()) {
        wp_die('Claim unavailable.', '', 403);
    }
    check_admin_referer('kura_claim');
    $email = $_POST['email'] ?? null;
    $code = is_string($email) ? issue(wp_unslash($email)) : null;
    if (!$code) wp_die('Claim unavailable.', '', 403);
    echo '<!doctype html><meta charset="utf-8"><title>Kura ownership claim</title>';
    echo '<p>Copy this one-time code into Kura. It expires in 90 seconds.</p><code>' . esc_html($code) . '</code>';
}
add_action('admin_post_kura_authorize', __NAMESPACE__ . '\\authorize');

function consume(array $input): ?array {
    global $wpdb;
    $code = $input['code'] ?? null;
    $email = $input['email'] ?? null;
    if (!is_string($code) || !is_string($email) || !($email = normalize_email($email))
        || !preg_match('/^[A-Za-z0-9_-]{43}$/D', $code)
        || !is_int($input['time'] ?? null) || abs(time() - $input['time']) > 30) {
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
    $account = snapshot_account((int) $id);
    $binding = binding($email, $user, $candidate->snapshot, $account);
    if ($binding === null) return null;
    $accounts = account_table();
    // The read only identifies a candidate. Recheck current credentials and
    // expiry in the winning statement, even if WP's user cache was stale.
    $count = $wpdb->query($wpdb->prepare(
        "DELETE c FROM $table c JOIN $wpdb->users u ON u.ID=c.user_id
         JOIN $accounts a ON a.user_id=c.user_id AND a.revision=%d AND a.state='active'
         JOIN $wpdb->usermeta m ON m.user_id=c.user_id
         WHERE m.meta_key='session_tokens' AND SHA2(m.meta_value,256)=%s
         AND c.digest=UNHEX(%s) AND c.binding=UNHEX(%s) AND c.user_id=%d
         AND c.expires>UNIX_TIMESTAMP() AND u.user_status=0 AND SHA2(u.user_pass,256)=%s",
        $account['security_revision'], $candidate->snapshot, $digest, $binding, $id, hash('sha256', $user->user_pass)
    ));
    if ($count !== 1) return null;
    return remember_reader((int) $id, $account) ? $account : null;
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
            $account = is_array($params) ? consume($params) : null;
            return new \WP_REST_Response($account ? ['site' => KURA_SITE, 'user_id' => $account['wp_user_id'], 'account' => $account] : ['error' => 'denied'],
                $account ? 200 : 401, ['Cache-Control' => 'private, no-store', 'Referrer-Policy' => 'no-referrer']);
        },
    ]);
});

function browser_ticket($ticket): ?array {
    if (!configured() || !is_string($ticket) || strlen($ticket) > 1024) return null;
    $bytes = base64_decode(strtr($ticket, '-_', '+/'), true);
    if (!$bytes || strlen($bytes) <= 28) return null;
    $plain = openssl_decrypt(substr($bytes, 28), 'aes-256-gcm', hash('sha256', KURA_IDENTITY_KEY, true),
        OPENSSL_RAW_DATA, substr($bytes, 0, 12), substr($bytes, 12, 16), 'connect.' . KURA_SITE);
    $data = $plain ? json_decode($plain, true) : null;
    return ($data['expires'] ?? 0) > time() ? $data : null;
}

function browser_confirm(): void {
    $ticket = $_GET['ticket'] ?? '';
    nocache_headers();
    header('Referrer-Policy: no-referrer');
    header("Content-Security-Policy: default-src 'none'; form-action 'self'; frame-ancestors 'none'");
    $data = browser_ticket($ticket);
    if (!$data) wp_die('Connection expired. Return to Kura. / Koppeling het verval. Gaan terug na Kura.', '', 403);
    if (!is_user_logged_in()) {
        wp_safe_redirect(wp_login_url(KURA_WP_ORIGIN . '/wp-admin/admin-post.php?action=kura_connect&ticket=' . rawurlencode($ticket)));
        exit;
    }
    echo '<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Kura</title>';
    if ($_SERVER['REQUEST_METHOD'] === 'POST') {
        check_admin_referer('kura_connect_' . $ticket);
        if (!issue($data['email'], $data['id'])) {
            wp_die('Unable to confirm. Return to Kura. / Bevestiging het misluk. Gaan terug na Kura.', '', 403);
        }
        echo '<p>Return to Kura and confirm within 90 seconds. / Gaan terug na Kura en bevestig binne 90 sekondes.</p>';
        return;
    }
    echo '<h1>Connect Voelgoed purchases / Koppel Voelgoed-aankope</h1>';
    echo '<p>Voelgoed: ' . esc_html(wp_get_current_user()->user_email) . '</p><p>Kura: ' . esc_html($data['email']) . '</p>';
    echo '<p>Only continue if both accounts are yours and you started this in Kura. / Gaan net voort as albei rekeninge joune is en jy in Kura begin het.</p>';
    echo '<form method="post">';
    wp_nonce_field('kura_connect_' . $ticket, '_wpnonce', false);
    echo '<button>Confirm / Bevestig</button></form><p>To cancel, return to Kura. / Gaan terug na Kura om te kanselleer.</p>';
}
add_action('admin_post_kura_connect', __NAMESPACE__ . '\\browser_confirm');
add_action('admin_post_nopriv_kura_connect', __NAMESPACE__ . '\\browser_confirm');
