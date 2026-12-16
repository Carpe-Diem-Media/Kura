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
define('WP_ENVIRONMENT_TYPE', 'local');
define('KURA_TEST_FIXTURE', true);
$bridge = !WP_INSTALLING && getenv('KURA_BRIDGE') === '1';
$config = $bridge ? json_decode(fgets(STDIN), true, 8, JSON_THROW_ON_ERROR) : [];
define('KURA_EVENT_KEY', $config['event_key'] ?? bin2hex(random_bytes(32)));
define('KURA_SNAPSHOT_KEY', $config['snapshot_key'] ?? bin2hex(random_bytes(32)));
define('KURA_MAPPING_KEY', bin2hex(random_bytes(32)));
define('KURA_OPERATOR_KEY', bin2hex(random_bytes(32)));
define('KURA_PUBLICATION_KEY', bin2hex(random_bytes(32)));
define('KURA_ENTITLEMENT_KEY', bin2hex(random_bytes(32)));
define('KURA_API_ORIGIN', 'https://kura.invalid');
$table_prefix = 'proof_';
require ABSPATH . 'wp-settings.php';
require __DIR__ . '/store-policy.php';
add_filter('pre_wp_mail', '__return_true');
if (WP_INSTALLING) {
    require_once ABSPATH . 'wp-admin/includes/upgrade.php';
    wp_install('Kura proof', 'fixture', 'fixture@example.invalid', false, '', wp_generate_password(32));
    // Populate the predecessor before Kura has any native account rows or orders.
    foreach (['linked', 'restricted', 'unknown'] as $name) {
        $legacy[$name] = wp_create_user($name, wp_generate_password(32), "$name@example.invalid");
        check(is_int($legacy[$name]), 'legacy user created');
    }
    update_option('proof_legacy', $legacy);
    require '/proof/kura-connect/kura-connect.php';
    // Simulate the reviewed version having initialized one reader before cutover.
    install_accounts();
    check(snapshot_account($legacy['restricted'])['security_revision'] === 1, 'version one native row');
    update_option('kura_accounts_version', 1, false);
    foreach ([1, ...array_values($legacy)] as $reader) update_user_meta($reader, '_kura_reader', KURA_SITE);
    foreach ([1, $legacy['linked'], $legacy['restricted']] as $reader) {
        update_user_meta($reader, '_kura_fixture_revision', 12);
        update_user_meta($reader, '_kura_fixture_access', $reader === $legacy['restricted'] ? 'disabled' : 'active');
        if ($reader !== $legacy['linked']) update_user_meta($reader, '_kura_fixture_reactivated', 8);
    }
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
$legacy = get_option('proof_legacy');
$linked = $legacy['linked'];
$restricted = $legacy['restricted'];
$unknown = $legacy['unknown'];
$accounts = account_table();
check(!wc_get_orders(['customer_id' => $linked, 'limit' => 1]), 'linked before any purchase');
repair_events();
check(get_option('kura_account_marker_' . $linked) === '13', 'repair includes linked reader without orders');
check(snapshot_account($linked)['reactivated_at_revision'] === 0, 'no prior reactivation');
$held = snapshot_account($restricted);
check($held['security_revision'] === 13 && $held['access'] === 'disabled' && $held['reactivated_at_revision'] === 8, 'native default cannot reinstate');
wp_update_user(['ID' => $restricted, 'display_name' => 'Still restricted']);
check(snapshot_account($restricted)['access'] === 'disabled', 'profile change preserves restriction');
check(snapshot_account($unknown) === null && !remember_reader($unknown)
    && $wpdb->get_var("SELECT state FROM $accounts WHERE user_id=$unknown") === 'review', 'missing history requires review');
$prior = $wpdb->get_results("SELECT * FROM $accounts ORDER BY user_id", ARRAY_A);
install_accounts();
check($wpdb->get_results("SELECT * FROM $accounts ORDER BY user_id", ARRAY_A) === $prior, 'repeat upgrade preserves all rows');
// Restore the missing evidence from a known fixture record, then repeat the transition.
update_user_meta($unknown, '_kura_fixture_revision', 24);
update_user_meta($unknown, '_kura_fixture_access', 'disabled');
update_user_meta($unknown, '_kura_fixture_reactivated', 19);
install_accounts();
$recovered = snapshot_account($unknown);
check($recovered['security_revision'] === 25 && $recovered['access'] === 'disabled'
    && $recovered['reactivated_at_revision'] === 19, 'review recovery preserves restriction and history');
notify_account($unknown);
suspend_customer($restricted, true);
suspend_customer($restricted, false);
$restored = snapshot_account($restricted);
check($restored['access'] === 'active' && $restored['reactivated_at_revision'] === $restored['security_revision']
    && $restored['security_revision'] > $held['security_revision'], 'confirmed reinstatement');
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
$simple->update_meta_data(DELIVERY, 'yes');
$simple->save();
check(!$simple->is_purchasable() && sold_offer($id, 0)['state'] === 'review', 'missing Kura mapping');
check(publish_offer($id, 0, 0, []) && !$simple->is_purchasable(), 'unconfirmed mapping');
check(publish_offer($id, 0, 1, $bundle), 'approve bundle');
$remote = 0;
add_filter('pre_http_request', static function ($response, $args, $url) use (&$remote) {
    if (str_starts_with($url, KURA_API_ORIGIN)) {
        $remote++;
        return new \WP_Error('offline');
    }
    return $response;
}, 10, 3);
$download = product(\WC_Product_Simple::class);
$file = new \WC_Product_Download();
$file->set_id(wp_generate_uuid4());
$file->set_name('Ordinary fixture');
$path = wp_upload_dir()['basedir'] . '/ordinary.txt';
check(file_put_contents($path, 'Synthetic ordinary download') !== false, 'create ordinary fixture');
$file->set_file($path);
$download->set_downloadable(true);
$download->set_downloads([$file]);
$download->save();
WC()->cart->add_to_cart($id, 2);
WC()->cart->add_to_cart($download->get_id());
WC()->cart->add_to_cart($physical->get_id());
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
$child->update_meta_data(DELIVERY, 'yes');
$child->save();
check(!$child->is_purchasable(), 'missing exact variation mapping');
check(publish_offer($pid, 0, 1, [$a]) && sold_offer($pid, $vid)['state'] === 'review', 'no parent fallback');
check(publish_offer($pid, $vid, 1, [$b]), 'approve variation');
do_action('woocommerce_store_api_checkout_update_order_meta', $draft);
$draft->update_status('pending');
do_action('woocommerce_store_api_checkout_order_processed', $draft);
check(publish_offer($pid, $vid, 2, []), 'withdraw');
do_action('woocommerce_store_api_checkout_order_processed', wc_get_order($draft->get_id()));
check(purchase_snapshot(first_item($draft->get_id()))['scope_ids'] === [$b], 'Blocks retry');
check(!$child->is_purchasable() && sold_offer($pid, $vid)['state'] === 'review', 'withdrawn review');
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
WC()->cart->add_to_cart($download->get_id());
WC()->cart->add_to_cart($physical->get_id());
WC()->cart->calculate_totals();
$mixed = WC()->checkout()->create_order(['payment_method' => '']);
check(!is_wp_error($mixed), 'ordinary checkout');
$states = [];
foreach (wc_get_order($mixed)->get_items() as $line) {
    $states[$line->get_product_id()] = purchase_snapshot($line)['state'];
}
check($states[$unknown->get_id()] === 'non_reader' && $states[$download->get_id()] === 'non_reader' && $states[$physical->get_id()] === 'non_reader', 'mixed checkout');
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
require __DIR__ . '/delivery.php';
echo "WooCommerce administration recovery passed.\n";

$paid = wc_get_order($retry);
$paid->set_customer_id(1);
$paid->set_billing_email('fixture@example.invalid');
update_option('woocommerce_downloads_grant_access_after_payment', 'yes');
$paid->set_date_paid(time());
$paid->set_payment_method('fixture-bank');
$paid->set_status('processing');
$paid->save();
$paid = wc_get_order($retry);
check(count($paid->get_items()) === 3 && $paid->needs_processing(), 'mixed physical fulfillment');
$permissions = \WC_Data_Store::load('customer-download')->get_downloads(['order_id' => $retry]);
check(count($permissions) === 1 && reset($permissions)->get_product_id() === $download->get_id(), 'only ordinary permission');
$downloads = wc_get_customer_available_downloads(1);
check(array_column($downloads, 'product_id') === [$download->get_id()], 'only ordinary account download');
check(array_column($paid->get_downloadable_items(), 'product_id') === [$download->get_id()], 'only ordinary order link');
ob_start();
WC()->customer = new \WC_Customer(1);
woocommerce_account_downloads();
$account = ob_get_clean();
$email = WC()->mailer()->get_emails()['WC_Email_Customer_Processing_Order'];
$email->object = $paid;
$body = $email->get_content_html();
foreach (['account' => $account, 'email' => $body] as $kind => $output) {
    check(str_contains($output, 'download_file=' . $download->get_id() . '&')
        && !str_contains($output, 'download_file=' . $id . '&'), $kind . ' shows only the ordinary link');
}
echo "Mixed fulfillment, account and processing email passed.\n";
remove_all_filters('pre_http_request');
$event_id = queue_event('order.changed', $retry);
check(is_string($event_id), 'event persisted');
global $wpdb;
$raw = $wpdb->get_var($wpdb->prepare('SELECT body FROM ' . event_table() . ' WHERE event_id=%s', $event_id));
$attempts = [];
add_filter('pre_http_request', static function ($response, $args, $url) use (&$attempts) {
    $attempts[] = $args['body'];
    check(hash_equals(hash_hmac('sha256', 'event.' . $args['headers']['X-Kura-Time'] . '.' . $args['body'], KURA_EVENT_KEY), $args['headers']['X-Kura-Signature']), 'event signature');
    $event = json_decode($args['body'], true);
    $ack = ['event_id' => $event['event_id'], 'payload_hash' => hash('sha256', $args['body']), 'status' => 'received'];
    if (count($attempts) === 1) $ack['payload_hash'] = str_repeat('0', 64);
    return ['response' => ['code' => 202], 'body' => wp_json_encode($ack)];
}, 10, 3);
deliver_event($event_id);
check($wpdb->get_var($wpdb->prepare('SELECT state FROM ' . event_table() . ' WHERE event_id=%s', $event_id)) === 'pending', 'bad acknowledgement retries');
$wpdb->update(event_table(), ['next_attempt' => 0], ['event_id' => $event_id]);
deliver_event($event_id);
check($attempts === [$raw, $raw] && $wpdb->get_var($wpdb->prepare('SELECT state FROM ' . event_table() . ' WHERE event_id=%s', $event_id)) === 'accepted', 'stable retry accepted');
$event = json_decode($raw, true);
$snapshot = canonical_snapshot($event);
check($snapshot['paid'] && $snapshot['account']['security_revision'] === 13 && $snapshot['account']['reactivated_at_revision'] === 8
    && $snapshot['lines'][0]['scope_ids'] === $bundle, 'canonical fixture snapshot');
do_action('rest_api_init');
$request = new \WP_REST_Request('POST', '/kura/v1/snapshot');
$request->set_body($raw);
$time = (string) time();
$request->set_header('x-kura-time', $time);
$request->set_header('x-kura-signature', hash_hmac('sha256', 'snapshot.' . $time . '.' . $raw, KURA_SNAPSHOT_KEY));
$result = rest_do_request($request);
check($result->get_status() === 200 && $result->get_data() === $snapshot, 'signed snapshot route');
$request->set_header('x-kura-signature', str_repeat('0', 64));
check(rest_do_request($request)->get_status() >= 400, 'bad snapshot signature');
if ($bridge) {
    echo 'BRIDGE ' . wp_json_encode(['product' => $id, 'scopes' => $bundle]) . "\n";
    check(trim(fgets(STDIN)) === 'ready', 'Kura fixture ready');
    remove_all_filters('pre_http_request');
    add_filter('pre_http_request', static function ($response, $args, $url) {
        if ($url !== KURA_API_ORIGIN . '/v1/integrations/woocommerce/events') return new \WP_Error('offline');
        echo 'BRIDGE ' . wp_json_encode(['body' => $args['body'], 'headers' => $args['headers']]) . "\n";
        return ['response' => ['code' => 202], 'body' => trim(fgets(STDIN))];
    }, 10, 3);
    $before = $wpdb->get_col('SELECT event_id FROM ' . event_table());
    $paid->update_status('completed');
    bridge_delivery($before, $request, 'order.changed');
}

function bridge_delivery(array $before, $request, string $type): void {
    global $wpdb;
    $added = array_diff($wpdb->get_col('SELECT event_id FROM ' . event_table()), $before);
    $added = array_filter($added, static function ($id) use ($wpdb, $type) {
        $raw = $wpdb->get_var($wpdb->prepare('SELECT body FROM ' . event_table() . ' WHERE event_id=%s', $id));
        return json_decode($raw, true)['type'] === $type;
    });
    check(count($added) === 1, 'one automatic ' . $type . ' event, observed ' . count($added));
    $delivery = reset($added);
    $action = as_get_scheduled_actions(['hook' => 'kura_deliver_event', 'args' => [$delivery], 'status' => 'pending']);
    check(count($action) === 1, 'one scheduled delivery');
    reset($action)->execute();
    check($wpdb->get_var($wpdb->prepare('SELECT state FROM ' . event_table() . ' WHERE event_id=%s', $delivery)) === 'accepted', 'Phoenix acknowledged');
    $read = json_decode(fgets(STDIN), true, 8, JSON_THROW_ON_ERROR);
    $request->set_body($read['body']);
    $request->set_header('x-kura-time', $read['time']);
    $request->set_header('x-kura-signature', $read['signature']);
    $response = rest_do_request($request);
    check($response->get_status() === 200, 'canonical read from Kura');
    echo 'BRIDGE ' . wp_json_encode($response->get_data()) . "\n";
}

$before = $wpdb->get_col('SELECT event_id FROM ' . event_table());
wp_update_user(['ID' => 1, 'user_email' => 'changed@example.invalid', 'display_name' => 'Changed']);
if ($bridge) bridge_delivery($before, $request, 'account.changed');
check(snapshot_account(1)['email'] === 'changed@example.invalid', 'current WordPress contact');
$before = $wpdb->get_col('SELECT event_id FROM ' . event_table());
suspend_customer(1, true);
if ($bridge) {
    bridge_delivery($before, $request, 'account.changed');
    // Refund only the Kura line before refunding the remaining order balance.
    $original_line = first_item($retry);
    $partial = new \WC_Order_Refund();
    $partial->set_parent_id($retry);
    $partial->set_currency($paid->get_currency());
    $partial->set_amount($original_line->get_total());
    $partial->set_refunded_payment(true);
    $returned = new \WC_Order_Item_Product($original_line);
    $returned->set_id(0);
    $returned->add_meta_data('_refunded_item_id', $original_line->get_id(), true);
    $returned->set_quantity(-$original_line->get_quantity());
    $returned->set_total(-$original_line->get_total());
    $partial->add_item($returned);
    $before = $wpdb->get_col('SELECT event_id FROM ' . event_table());
    $partial->save();
    do_action('woocommerce_order_refunded', $retry, $partial->get_id());
    bridge_delivery($before, $request, 'order.changed');
    check(array_column(wc_get_customer_available_downloads(1), 'product_id') === [$download->get_id()],
        'Kura line refund preserves ordinary download');
    $paid = wc_get_order($retry);
    $balance = $paid->get_remaining_refund_amount();
    // Create only a synthetic HPOS refund. No gateway request is made.
    check((float) $paid->get_total() > 0, 'synthetic order has positive total');
    $refund = new \WC_Order_Refund();
    $refund->set_parent_id($retry);
    $refund->set_currency($paid->get_currency());
    $refund->set_amount($balance);
    $refund->set_total(wc_format_refund_total($balance));
    $refund->set_refunded_payment(true);
    $refund->save();
    $before = $wpdb->get_col('SELECT event_id FROM ' . event_table());
    $paid->update_status('refunded');
    bridge_delivery($before, $request, 'order.changed');
    $events = $wpdb->get_results('SELECT * FROM ' . event_table() . ' ORDER BY event_id', ARRAY_A);
    install_accounts();
    check($wpdb->get_results('SELECT * FROM ' . event_table() . ' ORDER BY event_id', ARRAY_A) === $events,
        'upgrade preserves accepted notifications and pending work');
}
check(snapshot_account(1)['security_revision'] === 15 && snapshot_account(1)['access'] === 'disabled', 'fixture disable revision');
$before = $wpdb->get_col('SELECT event_id FROM ' . event_table());
add_filter('kura_store_access', '__return_null', 99);
check(snapshot_account(1) === null, 'unavailable policy cannot reactivate');
remove_filter('kura_store_access', '__return_null', 99);
suspend_customer(1, false);
if ($bridge) bridge_delivery($before, $request, 'account.changed');
check(snapshot_account(1)['security_revision'] === 16 && snapshot_account(1)['reactivated_at_revision'] === 16, 'fixture explicit reactivation revision');
$before = (int) $wpdb->get_var('SELECT COUNT(*) FROM ' . event_table());
notify_order($retry);
$after_first = (int) $wpdb->get_var('SELECT COUNT(*) FROM ' . event_table());
notify_order($retry);
check((int) $wpdb->get_var('SELECT COUNT(*) FROM ' . event_table()) === $after_first && $after_first >= $before, 'unchanged order does not bypass retry budget');
wp_set_password(wp_generate_password(32), 1);
check(snapshot_account(1)['security_revision'] === 17, 'credential change advances authority');
$last = (int) $wpdb->get_var('SELECT COUNT(*) FROM ' . event_table());
$before = $wpdb->get_col('SELECT event_id FROM ' . event_table());
remove_all_actions('wp_set_password');
wp_set_password(wp_generate_password(32), 1);
repair_events();
check((int) $wpdb->get_var('SELECT COUNT(*) FROM ' . event_table()) === $last + 1, 'repair notices missed credential change');
repair_events();
check((int) $wpdb->get_var('SELECT COUNT(*) FROM ' . event_table()) === $last + 1, 'duplicate account repair is idempotent');
if ($bridge) bridge_delivery($before, $request, 'account.changed');
echo "WooCommerce credential recovery passed.\n";

$failed_id = queue_event('order.changed', $retry);
$wpdb->update(event_table(), ['attempts' => 5, 'next_attempt' => 0], ['event_id' => $failed_id]);
remove_all_filters('pre_http_request');
add_filter('pre_http_request', static fn () => new \WP_Error('offline'));
deliver_event($failed_id);
check($wpdb->get_var($wpdb->prepare('SELECT state FROM ' . event_table() . ' WHERE event_id=%s', $failed_id)) === 'exhausted', 'bounded delivery exhaustion');
echo "WooCommerce event checks passed.\n";
$lost_id = queue_event('order.changed', $retry);
$wpdb->update(event_table(), ['next_attempt' => 0], ['event_id' => $lost_id]);
as_unschedule_all_actions('kura_deliver_event', [$lost_id], 'kura');
repair_events();
check((bool) as_has_scheduled_action('kura_deliver_event', [$lost_id], 'kura'), 'repair schedules missed delivery');
$last = (int) $wpdb->get_var('SELECT COUNT(*) FROM ' . event_table());
repair_events();
check((int) $wpdb->get_var('SELECT COUNT(*) FROM ' . event_table()) === $last, 'repair does not recreate unchanged events');
echo "WooCommerce repair checks passed.\n";

// Model a missed purchase hook on a captured order. Repair must discover it
// without reinterpreting the now-withdrawn offer.
delete_option('kura_order_marker_' . $retry);
$last = (int) $wpdb->get_var('SELECT COUNT(*) FROM ' . event_table());
repair_events();
check((int) $wpdb->get_var('SELECT COUNT(*) FROM ' . event_table()) === $last + 1
    && get_option('kura_order_marker_' . $retry), 'scan discovers missing order notification');

// Synthetic CRUD records exercise precise attribution and source marker changes.
$proof_order = wc_create_order(['customer_id' => 1]);
$proof_order->add_product($simple, 2);
$proof_order->calculate_totals();
$proof_order->save();
$proof_line = first_item($proof_order->get_id());
$proof_refund = new \WC_Order_Refund();
$proof_refund->set_parent_id($proof_order->get_id());
$proof_refund->set_currency($proof_order->get_currency());
$proof_refund->set_amount('10');
$refund_line = new \WC_Order_Item_Product($proof_line);
$refund_line->set_id(0);
$refund_line->add_meta_data('_refunded_item_id', $proof_line->get_id(), true);
$refund_line->set_quantity(-1);
$refund_line->set_total('-10');
$proof_refund->add_item($refund_line);
$proof_refund->save();
$evidence = refund_evidence(wc_get_order($proof_order->get_id()));
check($evidence['count'] === 1 && $evidence['items'][0]['line_count'] === 1
    && $evidence['items'][0]['refunded_payment'] === false
    && $evidence['items'][0]['lines'][0]['order_item_id'] === $proof_line->get_id()
    && $evidence['items'][0]['lines'][0]['quantity'] === -1, 'native partial refund evidence');
$proof_refund->set_refunded_payment(true);
$proof_refund->save();
$confirmed = refund_evidence(wc_get_order($proof_order->get_id()));
check($confirmed['items'][0]['refunded_payment'] === true, 'native gateway confirmation evidence');
check($confirmed['order_total'] === (string) $proof_order->get_total(), 'exact order amount');
$refund_line->set_quantity(0);
$refund_line->save();
$adjusted = refund_evidence(wc_get_order($proof_order->get_id()));
check($adjusted['items'][0]['lines'][0]['quantity'] === 0
    && $adjusted['items'][0]['lines'][0]['total'] === (string) $refund_line->get_total('edit'),
    'HPOS retains the monetary adjustment without returning a unit');
echo "WooCommerce refund evidence passed.\n";

// Same refund amount with different attribution must schedule a fresh change.
$tracked = wc_get_order($retry);
$tracked_refund = new \WC_Order_Refund();
$tracked_refund->set_parent_id($retry);
$tracked_refund->set_currency($tracked->get_currency());
$tracked_refund->set_amount('1');
$tracked_item = new \WC_Order_Item_Product(first_item($retry));
$tracked_item->set_id(0);
$tracked_item->add_meta_data('_refunded_item_id', first_item($retry)->get_id(), true);
$tracked_item->set_quantity(-1);
$tracked_item->set_total('-1');
$tracked_refund->add_item($tracked_item);
$tracked_refund->save();
notify_order($retry);
$old_marker = get_option('kura_order_marker_' . $retry);
$changed_items = $tracked_refund->get_items('line_item');
$changed = reset($changed_items);
$changed->update_meta_data('_refunded_item_id', 999999);
$changed->save();
update_option('kura_repair_page', 1, false);
repair_events();
check(get_option('kura_order_marker_' . $retry) !== $old_marker, 'repair detects same amount changed attribution');
$changed->update_meta_data('_refunded_item_id', '1e3');
$changed->save();
$bad = refund_evidence(wc_get_order($retry));
$entry = end($bad['items']);
check($entry['lines'][0]['order_item_id'] === null, 'noncanonical attribution is unknown');
$changed->update_meta_data('_refunded_item_id', first_item($retry)->get_id());
$changed->add_meta_data('_refunded_item_id', first_item($retry)->get_id());
$changed->save();
$bad = refund_evidence(wc_get_order($retry));
$entry = end($bad['items']);
check($entry['lines'][0]['order_item_id'] === null, 'duplicate attribution is unknown');
echo "WooCommerce refund marker passed.\n";
require __DIR__ . '/admin.php';

// A tracked order with missing sold evidence must still surface for review.
$missing = first_item($retry);
$missing->delete_meta_data(SOLD);
$missing->save_meta_data();
$previous = get_option('kura_order_marker_' . $retry);
repair_events();
check(get_option('kura_order_marker_' . $retry) !== $previous && canonical_snapshot($event) === null,
    'lost sold evidence is visible and cannot authorize a change');
echo "WooCommerce order reconciliation passed.\n";
require __DIR__ . '/publications.php';
require __DIR__ . '/entitlements.php';
require __DIR__ . '/payments.php';

$customer = wc_create_new_customer('native@example.invalid', 'native', wp_generate_password(32));
check(is_int($customer), 'WooCommerce customer created');
wp_update_user(['ID' => $customer, 'display_name' => 'Unlinked']);
check(!$wpdb->get_var('SELECT COUNT(*) FROM ' . account_table() . ' WHERE user_id=' . $customer), 'unrelated customer ignored');
remember_reader($customer);
$sessions = \WP_Session_Tokens::get_instance($customer);
$token = $sessions->create(time() + 600);
check(snapshot_account($customer)['security_revision'] === 2, 'native session created');
$sessions->destroy($token);
check(snapshot_account($customer)['security_revision'] === 3, 'native session removed');
require_once ABSPATH . 'wp-admin/includes/user.php';
check(wp_delete_user($customer), 'native deletion');
$deleted = snapshot_account($customer);
check($deleted['access'] === 'disabled' && $deleted['security_revision'] > 3 && $deleted['email'] === '', 'deleted reader restricted');
repair_events();
check(snapshot_account($customer) === $deleted && snapshot_account(999999) === null, 'durable deletion and unknown source');
