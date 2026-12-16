<?php
namespace Kura\Connect;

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
check(classic_error('bacs') === '' && classic_error('fixture-card') === '', 'website chooses payment methods');
$payment = wc_get_order(WC()->checkout()->create_order(['payment_method' => 'bacs']));
$payment->set_customer_id(1);
check(blocks_error($payment, 'bacs') === null, 'registered Blocks checkout');
do_action('woocommerce_checkout_order_processed', $payment->get_id(), [], $payment);
wp_set_current_user(0);
check(classic_error('bacs') === SIGN_IN_REQUIRED && blocks_error($payment, 'bacs') === SIGN_IN_REQUIRED, 'guest rejected');
wp_set_current_user(1);
$payment->set_customer_id(2);
wc_clear_notices();
do_action('woocommerce_before_pay_action', $payment);
check(wc_has_notice(SIGN_IN_REQUIRED, 'error'), 'payment retry requires owner');
check(blocks_error($payment, 'bacs') === SIGN_IN_REQUIRED, 'Blocks requires owner');
try {
    do_action('woocommerce_checkout_order_processed', $payment->get_id(), [], $payment);
    check(false, 'classic requires owner');
} catch (\Exception $e) {
    check($e->getMessage() === SIGN_IN_REQUIRED, 'classic rejects wrong owner');
}
$payment->set_customer_id(1);
$subject = ['type' => 'order.changed', 'wp_order_id' => $payment->get_id()];
$requests = 0;
add_filter('pre_http_request', static function ($response) use (&$requests) {
    ++$requests;
    return new \WP_Error('offline');
}, 1);
foreach (['pending', 'on-hold', 'failed', 'cancelled', 'processing', 'completed'] as $status) {
    $payment->set_status($status);
    $payment->set_payment_method('bacs');
    $payment->save();
    $snapshot = canonical_snapshot($subject);
    check($snapshot['status'] === $status && $snapshot['paid'] === in_array($status, ['processing', 'completed'], true),
        'WooCommerce paid confirmation for ' . $status);
    $payment->set_payment_method('fixture-card');
    $payment->save();
    check(canonical_snapshot($subject) === $snapshot, 'method-independent snapshot for ' . $status);
}
check($requests === 0, 'order synchronization makes no payment requests');
echo "Protected checkout and WooCommerce order authority passed.\n";
