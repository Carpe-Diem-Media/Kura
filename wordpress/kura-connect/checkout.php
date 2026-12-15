<?php
namespace Kura\Connect;

defined('ABSPATH') || exit;

const SIGN_IN_REQUIRED = 'Sign in with your WooCommerce account to buy Kura publications.';
const PAYMENT_REQUIRED = 'Choose PayFast or Paystack for an order containing Kura publications.';

// A saved sale survives withdrawal or a later change to the product. Check new
// lines too, since WooCommerce can rebuild a pending order with a changed cart.
function protected_order($order): bool {
    $manifest = $order->get_meta(SOLD, true, 'edit');
    $lines = is_array($manifest['lines'] ?? null) ? $manifest['lines'] : [];
    foreach ($lines as $line) {
        if (($line['state'] ?? '') === 'reader') return true;
    }
    foreach ($order->get_items() as $item) {
        $saved = $item->get_meta(SOLD, true, 'edit');
        if (($saved['state'] ?? '') === 'reader') return true;
        $identity = line_identity($item);
        foreach ($lines as $line) {
            if (($line['state'] ?? '') === 'non_reader' && identity_fields($line) === $identity) continue 2;
        }
        $product = $item->get_product();
        if ($product && kura_enabled($product)) return true;
    }
    return false;
}

function payment_error(string $method, int $customer): ?string {
    if (!$customer || $customer !== get_current_user_id()) return SIGN_IN_REQUIRED;
    if ($method === 'payflex' && payflex_gateway()) return null;
    return in_array($method, ['payfast', 'paystack'], true) ? null : PAYMENT_REQUIRED;
}

add_action('woocommerce_after_checkout_validation', static function ($data, $errors) {
    if (!defined('KURA_SITE')) return;
    foreach (WC()->cart->get_cart() as $line) {
        if (!kura_enabled($line['data'])) continue;
        $error = payment_error($data['payment_method'] ?? '', get_current_user_id());
        if ($error) $errors->add('kura_payment', $error);
        break;
    }
}, 10, 2);

add_action('woocommerce_checkout_order_processed', static function ($id, $data, $order) {
    if (!defined('KURA_SITE') || !protected_order($order)) return;
    $error = payment_error($data['payment_method'] ?? '', $order->get_customer_id());
    if ($error) throw new \Exception($error);
}, 1, 3);

// Both Store API checkout routes set the selected gateway before this hook.
// PATCH requests only update a draft and must remain possible before sign-in.
add_action('woocommerce_store_api_checkout_update_order_from_request', static function ($order, $request) {
    if (!defined('KURA_SITE') || $request->get_method() !== 'POST' || !protected_order($order)) return;
    $error = payment_error($order->get_payment_method(), $order->get_customer_id());
    if ($error) throw new \Automattic\WooCommerce\StoreApi\Exceptions\RouteException('kura_payment', $error, 400);
}, 10, 2);

add_action('woocommerce_before_pay_action', static function ($order) {
    if (!defined('KURA_SITE') || !protected_order($order)) return;
    // WooCommerce has verified the order key and nonce but has not set the new gateway yet.
    $method = wc_clean(wp_unslash($_POST['payment_method'] ?? ''));
    $error = payment_error(is_string($method) ? $method : '', $order->get_customer_id());
    if ($error) wc_add_notice($error, 'error');
});
