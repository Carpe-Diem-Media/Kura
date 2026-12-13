<?php
namespace Kura\Connect;

use Automattic\WooCommerce\Utilities\OrderUtil;

function check($ok, $label) {
    if (!$ok) {
        throw new \RuntimeException($label);
    }
}

$_SERVER['HTTP_HOST'] = 'wp.invalid';
$_SERVER['HTTPS'] = 'on';
$_SERVER['SERVER_PROTOCOL'] = 'HTTP/1.1';
$_SERVER['REQUEST_URI'] = '/';
$_SERVER['REQUEST_METHOD'] = 'GET';
define('ABSPATH', '/usr/src/wordpress/');
define('DB_HOST', '127.0.0.1');
define('DB_NAME', 'kura_fixture');
define('DB_USER', 'root');
define('DB_PASSWORD', '');
define('DB_CHARSET', 'utf8mb4');
define('WP_INSTALLING', $argv[1] === 'install');
define('WP_HTTP_BLOCK_EXTERNAL', true);
define('DISABLE_WP_CRON', true);
define('KURA_SITE', 'fixture');
define('KURA_MAPPING_KEY', bin2hex(random_bytes(32)));
define('KURA_API_ORIGIN', 'https://kura.invalid');
$table_prefix = 'proof_';
require ABSPATH . 'wp-settings.php';
add_filter('pre_wp_mail', '__return_true');
if (WP_INSTALLING) {
    require_once ABSPATH . 'wp-admin/includes/upgrade.php';
    wp_install('Kura proof', 'fixture', 'fixture@example.invalid', false, '', wp_generate_password(32));
    require '/proof/kura-connect/kura-connect.php';
    install();
    update_option('woocommerce_custom_orders_table_enabled', 'yes');
    update_option('woocommerce_custom_orders_table_data_sync_enabled', 'no');
    require_once WP_PLUGIN_DIR . '/woocommerce/woocommerce.php';
    \WC_Install::create_tables();
    update_option('active_plugins', ['woocommerce/woocommerce.php']);
    exit;
}
require '/proof/kura-connect/kura-connect.php';
check(WC_VERSION === '11.3.1' && OrderUtil::custom_orders_table_usage_is_enabled()
    && get_option('woocommerce_custom_orders_table_data_sync_enabled') === 'no', 'HPOS only');
wp_set_current_user(1);
wc_load_cart();
echo "WooCommerce " . WC_VERSION . " HPOS ready\n";

function product($class, $virtual = true, $parent = 0) {
    $item = new $class();
    $item->set_name('Synthetic');
    $item->set_status('publish');
    $item->set_regular_price('10');
    $item->set_virtual($virtual);
    $item->set_parent_id($parent);
    $item->save();
    return $item;
}

function first_item($id) {
    $items = wc_get_order($id)->get_items();
    return reset($items);
}

$simple = product(\WC_Product_Simple::class);
$id = $simple->get_id();
$physical = product(\WC_Product_Simple::class, false);
$parent = product(\WC_Product_Variable::class);
$child = product(\WC_Product_Variation::class, true, $parent->get_id());
$pid = $parent->get_id();
$vid = $child->get_id();
check(exact_offer($id, 0) && exact_offer($pid, $vid) && !exact_offer($id, $vid)
    && !exact_offer($pid, 0), 'exact Woo identity');
$a = wp_generate_uuid4();
$b = wp_generate_uuid4();
$bundle = [$a, $b];
sort($bundle);
check(publish_offer($id, 0, 1, $bundle), 'approve bundle');
$remote = 0;
add_filter('pre_http_request', static function ($response, $args, $url) use (&$remote) {
    if (str_starts_with($url, KURA_API_ORIGIN)) {
        $remote++;
        return new \WP_Error('offline');
    }
    return $response;
}, 10, 3);
WC()->cart->add_to_cart($id, 2);
WC()->cart->calculate_totals();
$order_id = WC()->checkout()->create_order(['payment_method' => '']);
check(!is_wp_error($order_id), 'classic creation');
$item = first_item($order_id);
$sold = purchase_snapshot($item);
check($sold['state'] === 'reader' && $sold['quantity'] === 2 && $sold['revision'] === 1
    && $sold['scope_ids'] === $bundle, 'classic HPOS bundle');
check(publish_offer($id, 0, 2, [$a]) && !publish_offer($id, 0, 1, $bundle), 'monotonic projection');
wc_get_order($order_id)->update_status('failed');
WC()->session->set('order_awaiting_payment', $order_id);
$retry = WC()->checkout()->create_order(['payment_method' => '']);
check($retry === $order_id && first_item($retry)->get_id() !== $item->get_id()
    && purchase_snapshot(first_item($retry)) === $sold, 'classic rebuilt retry');
WC()->session->set('order_awaiting_payment', null);
WC()->cart->empty_cart();
WC()->cart->add_to_cart($id);
$controller = new \Automattic\WooCommerce\StoreApi\Utilities\OrderController();
$draft = $controller->create_order_from_cart();
do_action('woocommerce_store_api_checkout_update_order_meta', $draft);
check(!$draft->meta_exists(SOLD), 'draft remains mutable');
WC()->cart->empty_cart();
WC()->cart->add_to_cart($pid, 1, $vid);
$controller->update_order_from_cart($draft);
check(first_item($draft->get_id())->get_variation_id() === $vid, 'updated draft');
check(publish_offer($pid, 0, 1, [$a]) && sold_offer($pid, $vid)['state'] === 'review', 'no parent fallback');
check(publish_offer($pid, $vid, 1, [$b]), 'approve variation');
do_action('woocommerce_store_api_checkout_update_order_meta', $draft);
$draft->update_status('pending');
do_action('woocommerce_store_api_checkout_order_processed', $draft);
check(publish_offer($pid, $vid, 2, []), 'withdraw');
do_action('woocommerce_store_api_checkout_order_processed', wc_get_order($draft->get_id()));
check(purchase_snapshot(first_item($draft->get_id()))['scope_ids'] === [$b], 'Blocks retry');
check(sold_offer($pid, $vid)['state'] === 'review', 'withdrawn review');
check(sold_offer($physical->get_id(), 0)['state'] === 'non_reader', 'ordinary physical');
$manual = wc_create_order();
$manual->add_product($simple);
$manual->save();
do_action('woocommerce_store_api_checkout_order_processed', wc_get_order($manual->get_id()));
check(purchase_snapshot(first_item($manual->get_id()))['state'] === 'review', 'no manual or historical backfill');
// A pending Store API retry with a changed cart must not pick up today's mapping.
$submitted = wc_get_order($draft->get_id());
$original = $submitted->get_meta(SOLD);
WC()->cart->empty_cart();
WC()->cart->add_to_cart($id);
$controller->update_order_from_cart($submitted);
do_action('woocommerce_store_api_checkout_update_order_meta', $submitted);
do_action('woocommerce_store_api_checkout_order_processed', $submitted);
check(purchase_snapshot(first_item($submitted->get_id()))['state'] === 'review'
    && wc_get_order($submitted->get_id())->get_meta(SOLD) === $original, 'changed retry needs review');
$unknown = product(\WC_Product_Simple::class);
WC()->cart->empty_cart();
WC()->cart->add_to_cart($unknown->get_id());
WC()->cart->add_to_cart($physical->get_id());
WC()->cart->calculate_totals();
$mixed = WC()->checkout()->create_order(['payment_method' => '']);
check(!is_wp_error($mixed), 'missing mappings do not block checkout');
$states = [];
foreach (wc_get_order($mixed)->get_items() as $line) {
    $states[$line->get_product_id()] = purchase_snapshot($line)['state'];
}
check($states[$unknown->get_id()] === 'review' && $states[$physical->get_id()] === 'non_reader', 'mixed checkout');
check(!$remote, 'checkout made no Kura request');
echo "WooCommerce capture passed.\n";

// Simulate a lost response after Kura commits. Recovery must use the approved
// revision from inspection, even when the browser still submits an older set.
check(!current_user_can(MAP_CAP), 'no implicit mapping permission');
wp_get_current_user()->add_cap(MAP_CAP);
$_GET = ['product' => (string) $id, 'variation' => '0'];
$_SERVER['REQUEST_METHOD'] = 'POST';
$_REQUEST['_wpnonce'] = wp_create_nonce("kura_offer_$id:0");
$_POST = ['complete' => '1', 'replace' => '1', 'revision' => '2', 'scopes' => [$b], 'reason' => 'correction'];
$commands = [];
$pending = true;
add_filter('pre_http_request', static function ($result, $args, $url) use ($id, $b, &$commands, &$pending) {
    check($url === KURA_API_ORIGIN . '/v1/staff/offer', 'staff route');
    check(hash_equals(hash_hmac('sha256', $args['body'], KURA_MAPPING_KEY), $args['headers']['X-Kura-Mapping']), 'staff signature');
    $request = json_decode($args['body'], true);
    check($request['staff_id'] === 1 && $request['site'] === KURA_SITE, 'operator and source');
    $commands[] = $request['command'];
    if ($request['command'] === 'replace') {
        check($request['offer']['scope_ids'] === [$b] && $request['offer']['expected_revision'] === 2, 'whole replacement');
        return new \WP_Error('timeout');
    }
    if ($request['command'] === 'confirm') {
        check($request['offer']['expected_revision'] === 3 && $request['offer']['scope_ids'] === [$b]
            && local_offer($id, 0) === ['revision' => 3, 'scope_ids' => [$b]], 'confirm only after local readback');
        if (array_count_values($commands)['confirm'] === 1) {
            return new \WP_Error('timeout');
        }
        $pending = false;
    }
    return ['response' => ['code' => 200], 'body' => wp_json_encode([
        'withdrawal_pending' => $pending,
        'wp_product_id' => $id, 'wp_variation_id' => 0, 'revision' => 3, 'scope_ids' => [$b],
        'source_site' => KURA_SITE, 'options' => [['id' => $b, 'title' => 'Fixture', 'key' => 'book', 'format' => 'pdf']],
    ])];
}, 20, 3);
ob_start();
mapping_page();
$html = ob_get_clean();
check(str_contains($html, 'Publication unconfirmed') && str_contains($html, 'Kura revision 3. Checkout revision 2.')
    && local_offer($id, 0)['scope_ids'] === [$a], 'previous revision stays effective');
$_POST = ['complete' => '1', 'retry' => '1', 'revision' => '3', 'scopes' => [$a]];
ob_start();
mapping_page();
$html = ob_get_clean();
check(str_contains($html, 'Kura revision 3. Checkout revision 3.') && local_offer($id, 0)['scope_ids'] === [$b]
    && $commands === ['replace', 'inspect', 'inspect', 'confirm', 'inspect'], 'retry authoritative revision');
check(str_contains($html, 'Withdrawal pending') && str_contains($html, 'Publish approved revision again'),
    'incomplete confirmation visible even when revisions match');
ob_start();
mapping_page();
$html = ob_get_clean();
check(!$pending && !str_contains($html, 'Withdrawal pending') && !str_contains($html, 'Publish approved revision again'),
    'successful confirmation clears pending notice');
check(purchase_snapshot(first_item($retry)) === $sold, 'historical bundle survives confirmed removal');
echo "WooCommerce administration recovery passed.\n";
