<?php
namespace Kura\Connect;

defined('ABSPATH') || exit;

function account_table(): string {
    global $wpdb;
    return $wpdb->prefix . 'kura_accounts';
}

function install_accounts(): void {
    require_once ABSPATH . 'wp-admin/includes/upgrade.php';
    $table = account_table();
    dbDelta("CREATE TABLE $table (
        user_id bigint unsigned NOT NULL,
        revision bigint unsigned NOT NULL,
        reactivated bigint unsigned NOT NULL DEFAULT 0,
        state varchar(12) NOT NULL,
        fingerprint char(64) NOT NULL,
        tracked tinyint NOT NULL DEFAULT 0,
        PRIMARY KEY  (user_id),
        KEY readers (tracked,user_id)
    ) ENGINE=InnoDB;");
    update_option('kura_accounts_version', 1, false);
}
add_action('init', static function () {
    if (fixture_enabled() && (int) get_option('kura_accounts_version') !== 1) install_accounts();
}, 15);

function snapshot_account(int $id): ?array {
    global $wpdb;
    if (!fixture_enabled() || $id <= 0 || is_multisite()) return null;
    $table = account_table();
    // Read the version first. A competing writer invalidates this observation.
    for ($attempt = 0; $attempt < 3; $attempt++) {
        $prior = $wpdb->get_row($wpdb->prepare("SELECT * FROM $table WHERE user_id=%d", $id));
        if ($wpdb->last_error) return null;
        $user = $wpdb->get_row($wpdb->prepare(
            "SELECT user_email,display_name,user_status,SHA2(user_pass,256) credential,
             (SELECT SHA2(meta_value,256) FROM $wpdb->usermeta WHERE user_id=%d AND meta_key='session_tokens') sessions
             FROM $wpdb->users WHERE ID=%d", $id, $id));
        if ($wpdb->last_error || (!$user && !$prior)) return null;
        if ($user && $prior?->state === 'deleted') return null;

        $state = 'deleted';
        if ($user) {
            // Require a current decision. Losing the policy must never lift a restriction.
            $allowed = apply_filters('kura_store_access', null, $id);
            if (!is_bool($allowed)) return null;
            $state = $allowed && (int) $user->user_status === 0 ? 'active' : 'disabled';
        }
        $fingerprint = hash('sha256', serialize([KURA_SITE, $state, $user]));
        $revision = (int) ($prior->revision ?? 0);
        $reactivated = (int) ($prior->reactivated ?? 0);
        if ($fingerprint !== ($prior->fingerprint ?? null)) {
            $revision++;
            if ($prior?->state === 'disabled' && $state === 'active') $reactivated = $revision;
            $values = ['revision' => $revision, 'reactivated' => $reactivated,
                'state' => $state, 'fingerprint' => $fingerprint];
            $written = $prior
                ? $wpdb->update($table, $values, ['user_id' => $id, 'revision' => $prior->revision])
                : $wpdb->query($wpdb->prepare("INSERT IGNORE INTO $table (user_id,revision,state,fingerprint)
                    VALUES (%d,1,%s,%s)", $id, $state, $fingerprint));
            if ($written === false) return null;
            if (!$written) continue;
        }
        return ['wp_user_id' => $id, 'email' => $user->user_email ?? '', 'display_name' => $user->display_name ?? '',
            'security_revision' => $revision, 'access' => $state === 'active' ? 'active' : 'disabled',
            'reactivated_at_revision' => $reactivated];
    }
    return null;
}

function remember_reader(int $id, ?array $expected = null): bool {
    global $wpdb;
    $current = snapshot_account($id);
    if (!$current || ($expected && $expected !== $current)) return false;
    return $wpdb->update(account_table(), ['tracked' => 1], ['user_id' => $id]) !== false;
}

function notify_account(int $id): void {
    global $wpdb;
    if (!fixture_enabled()) return;
    $table = account_table();
    $tracked = $wpdb->get_var($wpdb->prepare("SELECT tracked FROM $table WHERE user_id=%d", $id));
    if ($tracked === null) return;
    $account = snapshot_account($id);
    if (!$account || !$tracked || !event_configured()) return;
    $key = 'kura_account_marker_' . $id;
    $marker = (string) $account['security_revision'];
    if (get_option($key) !== $marker && queue_event('account.changed', $id)) update_option($key, $marker, false);
}

foreach (['profile_update', 'deleted_user', 'kura_store_access_changed'] as $hook) {
    add_action($hook, __NAMESPACE__ . '\\notify_account', 20);
}
add_action('wp_set_password', static function ($ignored, $id) { notify_account($id); }, 20, 2);
foreach (['added_user_meta', 'updated_user_meta', 'deleted_user_meta'] as $hook) {
    add_action($hook, static function ($meta, $id, $key) {
        if ($key === 'session_tokens') notify_account($id);
    }, 20, 3);
}
