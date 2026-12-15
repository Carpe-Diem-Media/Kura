<?php
namespace Kura\Connect;

defined('ABSPATH') || exit;

const PAYFAST_RECEIPT = '_kura_payfast_receipt';

// Compare exact two-decimal totals without rounding a discrepancy into a match.
function cents($amount): ?int {
    if (!is_string($amount) && !is_int($amount) && !is_float($amount)) return null;
    if (!preg_match('/^(\d{1,14})(?:\.(\d{1,2})0*)?$/D', (string) $amount, $parts)) return null;
    return (int) $parts[1] * 100 + (int) str_pad($parts[2] ?? '', 2, '0');
}

function payfast_receipt($order, string $merchant): string {
    return hash_hmac('sha256', serialize(['kura-payfast-v1', KURA_SITE, $merchant,
        $order->get_id(), $order->get_order_key(), $order->get_customer_id(),
        $order->get_transaction_id(), $order->get_currency(), cents($order->get_total('edit'))]), wp_salt('auth'));
}

function payfast_matches($order, array $itn, string $merchant): bool {
    return $merchant !== '' && ($itn['merchant_id'] ?? null) === $merchant
        && ($itn['payment_status'] ?? null) === 'COMPLETE'
        && ($itn['custom_str3'] ?? null) === (string) $order->get_id()
        && ($itn['custom_str1'] ?? null) === $order->get_order_key()
        && ($itn['m_payment_id'] ?? null) === ltrim((string) $order->get_order_number(), '#')
        && $order->get_currency() === 'ZAR' && ($itn['currency'] ?? 'ZAR') === 'ZAR'
        && cents($order->get_total('edit')) > 0 && cents($itn['amount_gross'] ?? '') === cents($order->get_total('edit'))
        && $order->get_transaction_id() !== '' && ($itn['pf_payment_id'] ?? null) === $order->get_transaction_id();
}

// This gateway-specific hook runs after the plugin validates the ITN with Payfast.
// The generic payment-complete event can arrive earlier and cannot attest settlement.
add_action('woocommerce_payfast_handle_itn_payment_complete', static function ($itn, $order) {
    if (!event_configured() || $order->get_payment_method() !== 'payfast' || !eligible_order($order)) return;
    $gateway = sandbox_gateway('payfast');
    if (!$gateway) return;
    $merchant = (string) $gateway->get_option('merchant_id');
    if (!payfast_matches($order, $itn, $merchant)) return;
    $order->update_meta_data(PAYFAST_RECEIPT, payfast_receipt($order, $merchant));
    $order->save_meta_data();
    notify_order($order->get_id());
}, 10, 2);

function sandbox_gateway(string $method) {
    $gateway = WC()->payment_gateways()->payment_gateways()[$method] ?? null;
    if (!$gateway || $gateway->get_option('testmode') !== 'yes') return null;
    return match ($method) {
        'payfast' => $gateway instanceof \WC_Gateway_PayFast && defined('WC_GATEWAY_PAYFAST_VERSION')
            && in_array(WC_GATEWAY_PAYFAST_VERSION, ['1.7.6', '1.7.11'], true) ? $gateway : null,
        'paystack' => $gateway instanceof \WC_Gateway_Paystack && defined('WC_PAYSTACK_VERSION')
            && WC_PAYSTACK_VERSION === '5.9.0' ? $gateway : null,
        default => null,
    };
}

// A transport failure is retryable. A contradictory response is not a payment.
function provider_read(string $url, string $key): ?array {
    $response = wp_remote_get($url, [
        'redirection' => 0, 'timeout' => 3, 'headers' => ['Authorization' => 'Bearer ' . $key],
    ]);
    if (is_wp_error($response) || wp_remote_retrieve_response_code($response) !== 200) return null;
    $body = json_decode(wp_remote_retrieve_body($response), true);
    return is_array($body) ? $body : null;
}

function paystack_settled($order, string $key): ?bool {
    $ref = $order->get_transaction_id();
    if (!str_starts_with($key, 'sk_test_') || !preg_match('/^' . $order->get_id() . '_[0-9]+$/D', $ref)
        || $order->get_meta('_paystack_txn_ref') !== $ref) return false;
    $result = provider_read('https://api.paystack.co/transaction/verify/' . $ref, $key);
    if ($result === null) return null;
    $data = $result['data'] ?? [];
    return ($result['status'] ?? null) === true && ($data['status'] ?? null) === 'success'
        && ($data['domain'] ?? null) === 'test' && ($data['reference'] ?? null) === $ref
        && ($data['currency'] ?? null) === $order->get_currency()
        && ($data['amount'] ?? null) === cents($order->get_total('edit'));
}

// Payflex Order does not report a currency. Require explicit confirmation that
// this UAT merchant accepts digital delivery and settles exclusively in ZAR.
function payflex_gateway() {
    if (!fixture_enabled() || !defined('KURA_PAYFLEX_DIGITAL_ZAR_CLIENT_ID')
        || !is_string(KURA_PAYFLEX_DIGITAL_ZAR_CLIENT_ID) || KURA_PAYFLEX_DIGITAL_ZAR_CLIENT_ID === '') return null;
    $gateway = WC()->payment_gateways()->payment_gateways()['payflex'] ?? null;
    return $gateway instanceof \WC_Gateway_PartPay && $gateway->get_option('testmode') === 'develop'
        && $gateway->get_option('client_id') === KURA_PAYFLEX_DIGITAL_ZAR_CLIENT_ID
        && $gateway->getOrderUrl() === 'https://api.uat.payflex.co.za/order' ? $gateway : null;
}

function payflex_settled($order): ?bool {
    $gateway = payflex_gateway();
    $id = $order->get_transaction_id();
    if (!$gateway || $order->get_currency() !== 'ZAR' || $order->get_meta('_payflex_environment') !== 'develop'
        || !wp_is_uuid($id) || $order->get_meta('_payflex_order_id') !== $id) return false;
    $token = $gateway->get_payflex_authorization_code();
    if (!is_string($token) || $token === '') return null;
    $data = provider_read($gateway->getOrderUrl() . '/' . $id, $token);
    if ($data === null) return null;
    return ($data['orderStatus'] ?? null) === 'Approved' && ($data['orderId'] ?? null) === $id
        && ($data['merchantReference'] ?? null) === (string) $order->get_order_number()
        && ($data['currency'] ?? 'ZAR') === 'ZAR' && cents($data['amount'] ?? '') === cents($order->get_total('edit'));
}

// A completed PayFast order skips the ITN completion hook on retry. Without a
// valid receipt, reconciliation can still report refunds but cannot prove payment.
function verified_payfast_receipt($order): bool {
    $gateway = sandbox_gateway('payfast');
    if (!$gateway) return false;
    $merchant = (string) $gateway->get_option('merchant_id');
    return $merchant !== '' && hash_equals(payfast_receipt($order, $merchant), (string) $order->get_meta(PAYFAST_RECEIPT));
}

// Called only by the signed canonical read, never by checkout or an order-save hook.
function settled_order($order): ?bool {
    if (!fixture_enabled() || !$order->get_customer_id() || !$order->is_paid()
        || !$order->has_status(['processing', 'completed']) || cents($order->get_total('edit')) <= 0) return false;
    $method = $order->get_payment_method();
    if ($method === '') return fixture_settled($order);
    if ($method === 'payflex') return payflex_settled($order);
    if ($method === 'payfast') return verified_payfast_receipt($order);
    if ($method !== 'paystack') return false;
    $gateway = sandbox_gateway('paystack');
    return $gateway ? paystack_settled($order, (string) $gateway->test_secret_key) : false;
}
