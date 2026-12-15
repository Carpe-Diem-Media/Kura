<?php
namespace Kura\Connect;

defined('ABSPATH') || exit;

const MAP_CAP = 'kura_manage_mappings';

function install_offers(): void {
    global $wpdb;
    dbDelta("CREATE TABLE {$wpdb->prefix}kura_offers (
        offer_key char(64) NOT NULL,
        revision bigint unsigned NOT NULL,
        scopes longtext NOT NULL,
        PRIMARY KEY  (offer_key)
    ) ENGINE=InnoDB;");
}

function offer_key(int $product, int $variation): string {
    return hash('sha256', KURA_SITE . ":$product:$variation");
}

function valid_scopes($ids): bool {
    if (!is_array($ids) || !array_is_list($ids)) {
        return false;
    }
    foreach ($ids as $id) {
        if (!is_string($id) || !wp_is_uuid($id)) {
            return false;
        }
    }
    return count($ids) === count(array_unique($ids));
}

// A missing row differs from a withdrawal, an unreadable row or a failed first approval.
function local_offer(int $product, int $variation): ?array {
    global $wpdb;
    $row = $wpdb->get_row($wpdb->prepare(
        "SELECT revision, scopes FROM {$wpdb->prefix}kura_offers WHERE offer_key = %s",
        offer_key($product, $variation)
    ));
    if (!$row) {
        return $wpdb->last_error ? [] : null;
    }
    $ids = json_decode($row->scopes, true);
    return valid_scopes($ids) ? ['revision' => (int) $row->revision, 'scope_ids' => $ids] : [];
}

function publish_offer(int $product, int $variation, int $revision, array $ids): bool {
    global $wpdb;
    // A delayed response must never supersede a newer approval.
    $result = $wpdb->query($wpdb->prepare(
        "INSERT INTO {$wpdb->prefix}kura_offers (offer_key, revision, scopes) VALUES (%s, %d, %s)
         ON DUPLICATE KEY UPDATE scopes = IF(revision < VALUES(revision), VALUES(scopes), scopes),
         revision = GREATEST(revision, VALUES(revision))",
        offer_key($product, $variation), $revision, wp_json_encode($ids)
    ));
    return $result !== false && local_offer($product, $variation) === ['revision' => $revision, 'scope_ids' => $ids];
}

function exact_offer(int $product, int $variation): bool {
    $parent = wc_get_product($product);
    if (!$parent || $parent->get_status() !== 'publish') {
        return false;
    }
    if (!$variation) {
        return $parent->is_type('simple');
    }
    $child = wc_get_product($variation);
    return $parent->is_type('variable') && $child && $child->is_type('variation')
        && $child->get_parent_id() === $product && $child->get_status() === 'publish';
}

function staff_request(string $command, array $offer): ?array {
    if (!defined('KURA_MAPPING_KEY') || strlen(KURA_MAPPING_KEY) < 32 ||
        !defined('KURA_API_ORIGIN') || wp_parse_url(KURA_API_ORIGIN, PHP_URL_SCHEME) !== 'https') {
        return null;
    }
    $body = wp_json_encode(['site' => KURA_SITE, 'time' => time(), 'staff_id' => get_current_user_id(),
        'command' => $command, 'offer' => $offer]);
    $response = wp_remote_post(rtrim(KURA_API_ORIGIN, '/') . '/v1/staff/offer', [
        'timeout' => 8, 'redirection' => 0, 'body' => $body,
        'headers' => ['Content-Type' => 'application/json',
            'X-Kura-Mapping' => hash_hmac('sha256', $body, KURA_MAPPING_KEY)],
    ]);
    if (wp_remote_retrieve_response_code($response) !== 200) {
        return null;
    }
    $data = json_decode(wp_remote_retrieve_body($response), true);
    if (($data['source_site'] ?? null) !== KURA_SITE ||
        ($data['wp_product_id'] ?? null) !== $offer['wp_product_id'] ||
        ($data['wp_variation_id'] ?? null) !== $offer['wp_variation_id'] ||
        !is_int($data['revision'] ?? null) || $data['revision'] < 0 || !valid_scopes($data['scope_ids'] ?? null)) {
        return null;
    }
    if ($command === 'replace') {
        sort($offer['scope_ids']);
        if ($data['revision'] !== $offer['expected_revision'] + 1 || $data['scope_ids'] !== $offer['scope_ids']) {
            return null;
        }
    }
    return $data;
}

add_action('admin_menu', static function () {
    add_submenu_page('woocommerce', 'Kura scopes', 'Kura scopes', MAP_CAP, 'kura-scopes', __NAMESPACE__ . '\\mapping_page');
});

function mapping_page(): void {
    if (!current_user_can(MAP_CAP)) {
        wp_die('Mapping permission required.');
    }
    echo '<div class="wrap"><h1>Kura publication scopes</h1>
        <form method="get"><input type="hidden" name="page" value="kura-scopes">
        <label>Product ID <input type="number" min="1" name="product" required></label>
        <label>Variation ID (0 for simple) <input type="number" min="0" name="variation" value="0" required></label>
        <button class="button">Load offer</button></form></div>';
    if (!isset($_GET['product'])) {
        return;
    }
    $product = filter_var($_GET['product'], FILTER_VALIDATE_INT);
    $variation = filter_var($_GET['variation'] ?? '', FILTER_VALIDATE_INT);
    if (!$product || $product < 1 || $variation === false || $variation < 0 || !exact_offer($product, $variation)
        || !defined('KURA_SITE') || KURA_SITE === '') {
        echo '<p>Check the site and published product or variation.</p>';
        return;
    }
    $offer = ['wp_product_id' => $product, 'wp_variation_id' => $variation];
    $nonce = "kura_offer_$product:$variation";
    if ($_SERVER['REQUEST_METHOD'] === 'POST') {
        check_admin_referer($nonce);
        $revision = filter_var($_POST['revision'] ?? '', FILTER_VALIDATE_INT);
        $ids = wp_unslash($_POST['scopes'] ?? []);
        if ($revision === false || $revision < 0 || !valid_scopes($ids) || !isset($_POST['complete'])) {
            wp_die('Incomplete selection. Reload the offer.');
        }
        $item = wc_get_product($variation ?: $product);
        $ready = kura_enabled($item) && compatible_delivery($item);
        if (isset($_POST['replace']) && $ids && !$ready) {
            echo '<p role="alert">Enable delivery in the product editor. ' . esc_html(DELIVERY_ERROR) . '</p>';
            return;
        }
        if (isset($_POST['replace'])) {
            if (local_offer($product, $variation) === null && !publish_offer($product, $variation, 0, [])) {
                wp_die('Cannot prepare the checkout projection.');
            }
            $approved = staff_request('replace', $offer + ['expected_revision' => $revision,
                'scope_ids' => $ids, 'reason' => sanitize_text_field(wp_unslash($_POST['reason'] ?? ''))]);
        } else {
            // Retry reads authority again. Never publish browser-supplied IDs.
            $approved = staff_request('inspect', $offer);
            if (!$approved || $approved['revision'] !== $revision || !$revision ||
                array_diff($approved['scope_ids'], array_column($approved['options'] ?? [], 'id'))) {
                $approved = null;
            }
        }
        if (!$approved || ($approved['scope_ids'] && !$ready) || !publish_offer($product, $variation, $approved['revision'], $approved['scope_ids'])) {
            echo '<p role="alert">Publication unconfirmed. Reload and compare revisions before retrying.</p>';
        } elseif (!empty($approved['withdrawal_pending'])) {
            // publish_offer verified the complete local row, including an empty withdrawal.
            $receipt = staff_request('confirm', $offer + [
                'expected_revision' => $approved['revision'], 'scope_ids' => $approved['scope_ids'],
            ]);
            if (!$receipt || ($receipt['withdrawal_pending'] ?? true)) {
                echo '<p role="alert">Kura has not confirmed withdrawal. Reload and retry.</p>';
            }
        }
    }
    $data = staff_request('inspect', $offer);
    if (!$data || !is_array($data['options'] ?? null)) {
        echo '<p role="alert">Cannot load Kura approvals. Checkout still uses its local copy.</p>';
        return;
    }
    $local = local_offer($product, $variation);
    $revision = $data['revision'];
    printf('<h2>%s (product %d, variation %d)</h2><p>Kura revision %d. Checkout revision %d.</p>',
        esc_html(wc_get_product($variation ?: $product)->get_name()), $product, $variation, $revision, $local['revision'] ?? 0);
    echo '<form method="post">';
    wp_nonce_field($nonce);
    printf('<input type="hidden" name="revision" value="%d">', $revision);
    foreach ($data['options'] as $scope) {
        printf('<label><input type="checkbox" name="scopes[]" value="%s" %s> %s</label><br>',
            esc_attr($scope['id']), checked(in_array($scope['id'], $data['scope_ids'], true), true, false),
            esc_html($scope['title'] . ' / ' . $scope['key'] . ' (' . $scope['format'] . ')'));
    }
    foreach (array_diff($data['scope_ids'], array_column($data['options'], 'id')) as $id) {
        echo '<p>Unavailable scope removed on replacement: ' . esc_html($id) . '</p>';
    }
    echo '<input type="hidden" name="complete" value="1">
        <p>Replacing with no selections withdraws this reader offer.</p>
        <label>Reason <input name="reason" required maxlength="500"></label>
        <button class="button button-primary" name="replace">Replace complete bundle</button>';
    if (!empty($data['withdrawal_pending'])) {
        echo '<p role="alert">Withdrawal pending. Archival is blocked until checkout confirms this revision.</p>';
    }
    if (!empty($data['withdrawal_pending']) || $revision > ($local['revision'] ?? 0)) {
        echo '<button class="button" name="retry" formnovalidate>Publish approved revision again</button>';
    }
    echo '</form>';
}
