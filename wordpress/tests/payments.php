<?php
namespace Kura\Connect;

// Only the isolated HPOS process loads these gateway doubles. No network or provider SDK.
class FixtureGateway {
    public string $test_secret_key;
    public function __construct(public string $id, public array $options) {}
    public function get_option($name) { return $this->options[$name] ?? ''; }
    public function getOrderUrl() { return 'https://api.uat.payflex.co.za/order'; }
    public function get_payflex_authorization_code() { return 'fixture'; }
}
class_alias(FixtureGateway::class, 'WC_Gateway_PayFast');
class_alias(FixtureGateway::class, 'WC_Gateway_Paystack');
class_alias(FixtureGateway::class, 'WC_Gateway_PartPay');
define('WC_GATEWAY_PAYFAST_VERSION', '1.7.11');
define('WC_PAYSTACK_VERSION', '5.9.0');

function classic_error(string $method): string {
    $errors = new \WP_Error();
    do_action('woocommerce_after_checkout_validation', ['payment_method' => $method], $errors);
    return $errors->get_error_message('kura_payment');
}

function blocks_error($order, string $method): ?string {
    $order->set_payment_method($method);
    try {
        do_action('woocommerce_store_api_checkout_update_order_from_request', $order, new \WP_REST_Request('POST'));
        return null;
    } catch (\Automattic\WooCommerce\StoreApi\Exceptions\RouteException $e) {
        return $e->getMessage();
    }
}

wp_set_current_user(1);
WC()->cart->empty_cart();
WC()->cart->add_to_cart($download->get_id());
check(classic_error('bacs') === '' && !protected_order(wc_get_order($mixed)), 'ordinary downloads and historical ordinary sale');
$protected = product(\WC_Product_Simple::class);
$protected->update_meta_data(DELIVERY, 'yes');
$protected->save();
check(publish_offer($protected->get_id(), 0, 1, [wp_generate_uuid4()]), 'payment fixture mapping');
check(WC()->cart->add_to_cart($protected->get_id()) !== false, 'add protected product');
WC()->cart->calculate_totals();
foreach (['bacs', 'manual_eft', 'cod', 'payflex', ''] as $method) {
    check(classic_error($method) === PAYMENT_REQUIRED, 'mixed cart payment policy');
}
check(classic_error('payfast') === '' && classic_error('paystack') === '', 'approved methods');
$payment = wc_get_order(WC()->checkout()->create_order(['payment_method' => 'payfast']));
check(eligible_order($payment), 'captured payment order');
$payment->set_customer_id(1);
check(blocks_error($payment, 'bacs') === PAYMENT_REQUIRED && blocks_error($payment, 'paystack') === null, 'Blocks payment policy');
check(blocks_error(wc_get_order($mixed), 'bacs') === null, 'ordinary Blocks');
try {
    do_action('woocommerce_checkout_order_processed', $payment->get_id(), ['payment_method'=>'bacs'], $payment);
    check(false, 'classic retry must enforce payment method');
} catch (\Exception $e) {
    check($e->getMessage() === PAYMENT_REQUIRED, 'classic retry rejects manual payment');
}
wp_set_current_user(0);
check(classic_error('payfast') === SIGN_IN_REQUIRED && blocks_error($payment, 'paystack') === SIGN_IN_REQUIRED, 'guest rejected');
wp_set_current_user(1);
$_POST = ['payment_method' => 'bacs'];
wc_clear_notices();
do_action('woocommerce_before_pay_action', $payment);
check(wc_has_notice(PAYMENT_REQUIRED, 'error'), 'order pay checks submitted gateway');
wc_clear_notices();
do_action('woocommerce_before_pay_action', wc_get_order($mixed));
check(!wc_notice_count('error'), 'ordinary pay remains available');

$interruptedId = WC()->checkout()->create_order(['payment_method' => 'payfast']);
$fast = new FixtureGateway('payfast', ['testmode'=>'yes', 'merchant_id'=>'synthetic']);
$stack = new FixtureGateway('paystack', ['testmode'=>'yes']);
$stack->test_secret_key = 'sk_test_' . bin2hex(random_bytes(16));
$flex = new FixtureGateway('payflex', ['testmode'=>'develop', 'client_id'=>'fixture']);
array_push(WC()->payment_gateways()->payment_gateways, $fast, $stack, $flex);
// PayFast 1.7.6 and 1.7.11 skip an already completed order. Model a stop
// after WooCommerce saves payment, before the verified ITN hook ever runs.
function interrupted_payfast_order(int $id): void {
    global $wpdb;
    $order = wc_get_order($id);
    $order->set_customer_id(1);
    $order->set_currency('ZAR');
    $order->set_payment_method('payfast');
    $order->update_meta_data('payfast_amount_fee', '1.00');
    $order->update_meta_data('payfast_amount_net', '19.00');
    $order->save();
    $completed = static fn () => 'completed';
    add_filter('woocommerce_payment_complete_order_status', $completed);
    $order->payment_complete('902');
    remove_filter('woocommerce_payment_complete_order_status', $completed);
    $order = wc_get_order($id);
    check($order->has_status('completed') && $order->get_transaction_id() === '902'
        && !$order->meta_exists(PAYFAST_RECEIPT), 'completed before PayFast receipt');

    $count = static fn () => (int) $wpdb->get_var('SELECT COUNT(*) FROM ' . event_table());
    $before = $count();
    notify_order($id);
    notify_order($id);
    check($count() === $before, 'duplicate completed order notification is stable');
    $raw = $wpdb->get_var($wpdb->prepare('SELECT body FROM ' . event_table() .
        " WHERE JSON_EXTRACT(body, '$.wp_order_id')=%d LIMIT 1", $id));
    check((bool) $raw, 'interrupted order queued');
    $request = new \WP_REST_Request('POST', '/kura/v1/snapshot');
    $request->set_body($raw);
    $time = (string) time();
    $request->set_header('x-kura-time', $time);
    $request->set_header('x-kura-signature', hash_hmac('sha256', 'snapshot.' . $time . '.' . $raw, KURA_SNAPSHOT_KEY));
    $snapshot = rest_do_request($request)->get_data();
    check($snapshot['paid'] && $snapshot['settled'] === false && rest_do_request($request)->get_data() === $snapshot,
        'signed retries cannot reconstruct PayFast settlement');

    remove_all_filters('pre_http_request');
    add_filter('pre_http_request', static fn () => new \WP_Error('offline'));
    $_SERVER['REQUEST_METHOD'] = 'GET';
    $_GET = ['order' => $id];
    ob_start();
    integration_page();
    $html = ob_get_clean();
    check(str_contains($html, 'PayFast settlement requires review'), 'operator sees missing receipt even when status is offline');

    $refund = new \WC_Order_Refund();
    $refund->set_parent_id($id);
    $refund->set_currency('ZAR');
    $refund->set_amount($order->get_total());
    $refund->set_total(wc_format_refund_total($order->get_total()));
    $refund->set_refunded_payment(true);
    $refund->save();
    $order->update_status('refunded');
    $after = rest_do_request($request)->get_data();
    check(!$after['settled'] && $after['status'] === 'refunded' && $after['refunds']['count'] === 1
        && $after['refunds']['items'][0]['refunded_payment'] && $after['lines'] === $snapshot['lines'],
        'missing PayFast receipt preserves confirmed refund and original lines');
}
interrupted_payfast_order($interruptedId);

$payment->set_payment_method('payfast');
$payment->set_currency('ZAR');
$payment->set_transaction_id('901');
$payment->set_status('processing');
$payment->save();
$itn = ['merchant_id'=>'synthetic', 'custom_str1'=>$payment->get_order_key(), 'custom_str3'=>(string)$payment->get_id(),
    'payment_status'=>'COMPLETE', 'm_payment_id'=>(string)$payment->get_order_number(),
    'pf_payment_id'=>'901', 'amount_gross'=>$payment->get_total()];
check(!settled_order($payment), 'paid status and transaction do not attest settlement');
foreach (['payment_status'=>'PENDING','amount_gross'=>'0.01','currency'=>'USD','merchant_id'=>'wrong',
    'custom_str1'=>'wrong','custom_str3'=>'0','m_payment_id'=>'0','pf_payment_id'=>'902'] as $field=>$bad) {
    do_action('woocommerce_payfast_handle_itn_payment_complete', [$field=>$bad]+$itn, $payment);
    check(!settled_order($payment), 'contradictory ITN ' . $field);
}
do_action('woocommerce_payfast_handle_itn_payment_complete', $itn, $payment);
check(settled_order(wc_get_order($payment->get_id())), 'verified ITN receipt survives reload');
$paymentEvent = ['type'=>'order.changed', 'wp_order_id'=>$payment->get_id()];
check(canonical_snapshot($paymentEvent)['settled'] === true, 'canonical read uses Payfast receipt');
$marker = get_option('kura_order_marker_' . $payment->get_id());
do_action('woocommerce_payfast_handle_itn_payment_complete', $itn, $payment);
check(get_option('kura_order_marker_' . $payment->get_id()) === $marker, 'duplicate ITN leaves marker unchanged');
$payment->set_transaction_id('902');
check(!settled_order($payment), 'receipt bound to transaction');
$payment->set_transaction_id('901');
foreach (['pending','failed','cancelled','on-hold'] as $state) {
    $payment->set_status($state);
    check(!settled_order($payment), 'unpaid order ' . $state);
}
$payment->set_status('processing');
$payment->set_payment_method('bacs');
$payment->update_meta_data('_kura_fixture_settlement', 'verified');
check(!settled_order($payment), 'manual method cannot use fixture authority');

remove_all_filters('pre_http_request');
add_filter('pre_http_request', static function ($response, $args, $url) use (&$expected, &$reply, &$auth) {
    check($url === $expected && $args['method'] === 'GET' && !$args['redirection']
        && $args['headers']['Authorization'] === 'Bearer ' . $auth, 'merchant-authenticated read');
    if ($reply === null) return new \WP_Error('offline');
    return ['response'=>['code'=>200], 'body'=>wp_json_encode($reply)];
}, 10, 3);
$payment->set_payment_method('paystack');
$ref = $payment->get_id() . '_1700000000';
$payment->set_transaction_id($ref);
$payment->update_meta_data('_paystack_txn_ref', $ref);
$expected = 'https://api.paystack.co/transaction/verify/' . $ref;
$auth = $stack->test_secret_key;
check(settled_order($payment) === null, 'temporary verification failure');
$data = ['status'=>'success','reference'=>$ref,'domain'=>'test','currency'=>'ZAR','amount'=>cents($payment->get_total())];
$reply = ['status'=>true, 'data'=>$data];
check(settled_order($payment), 'verified Paystack amount in minor units');
foreach ([['status'=>'pending'], ['status'=>'failed'], ['status'=>'reversed'], ['currency'=>'USD'],
          ['reference'=>'other'], ['amount'=>1], ['domain'=>'live']] as $bad) {
    $reply['data'] = $bad + $data;
    check(!settled_order($payment), 'Paystack mismatch ' . array_key_first($bad));
}
$payment->set_payment_method('payflex');
$flexId = wp_generate_uuid4();
$payment->set_transaction_id($flexId);
$payment->update_meta_data('_payflex_order_id', $flexId);
$payment->update_meta_data('_payflex_environment', 'develop');
check(!settled_order($payment), 'no digital merchant authority');
define('KURA_PAYFLEX_DIGITAL_ZAR_CLIENT_ID', 'fixture');
$expected = $flex->getOrderUrl() . '/' . $flexId;
$auth = 'fixture';
$approved = ['orderStatus'=>'Approved','orderId'=>$flexId,'merchantReference'=>(string)$payment->get_order_number(),'amount'=>(float)$payment->get_total()];
$reply = $approved;
check(settled_order($payment) && payment_error('payflex', 1) === null, 'approved Payflex digital fixture');
foreach (['orderStatus'=>'Declined','orderId'=>'other','merchantReference'=>'other','amount'=>1,'currency'=>'USD'] as $field=>$bad) {
    $reply = [$field=>$bad]+$approved;
    check(!settled_order($payment), 'Payflex mismatch ' . $field);
}
$reply = $approved;
$flex->options['client_id'] = 'other';
check(!settled_order($payment), 'Payflex merchant mismatch');
$flex->options['client_id'] = 'fixture';
$payment->set_total(0);
check(!settled_order($payment), 'free order is not a payment');
echo "Protected checkout and synthetic gateway contracts passed.\n";
