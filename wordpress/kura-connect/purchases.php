<?php
namespace Kura\Connect;

defined('ABSPATH') || exit;

const SOLD = '_kura_sold_v1';

// Request-local proof of first submission. Pay-for-order also fires the Store API
// processed action, but never prepares a draft through the cart checkout route.
function submissions(): \WeakMap {
    static $orders;
    return $orders ??= new \WeakMap();
}

add_action('woocommerce_checkout_create_order', static function ($order) {
    if (!$order->get_id()) {
        submissions()[$order] = true;
    }
});
add_action('woocommerce_store_api_checkout_update_order_meta', static function ($order) {
    if ($order->has_status('checkout-draft') && $order->get_created_via() === 'store-api') {
        submissions()[$order] = true;
    }
});
add_action('woocommerce_checkout_order_created', __NAMESPACE__ . '\\capture', 1);
add_action('woocommerce_store_api_checkout_order_processed', __NAMESPACE__ . '\\capture', 1);

function line_identity($item): array {
    return ['product' => $item->get_product_id(), 'variation' => $item->get_variation_id(),
        'quantity' => $item->get_quantity()];
}

function sold_offer(int $product, int $variation): array {
    $offer = local_offer($product, $variation);
    if ($offer && $offer['revision'] > 0 && $offer['scope_ids'] && exact_offer($product, $variation)) {
        return ['state' => 'reader'] + $offer;
    }
    $item = wc_get_product($variation ?: $product);
    $physical = $offer === null && $item && exact_offer($product, $variation)
        && !$item->is_virtual() && !$item->is_downloadable();
    return ['state' => $physical ? 'non_reader' : 'review', 'revision' => $offer['revision'] ?? null, 'scope_ids' => []];
}

function capture($order): void {
    if (!$order->has_status(['pending', 'failed']) || !defined('KURA_SITE') || KURA_SITE === '') {
        return;
    }
    try {
        $items = $order->get_items('line_item');
        $manifest = $order->get_meta(SOLD, true, 'edit');
        if (!$order->meta_exists(SOLD) && isset(submissions()[$order])) {
            unset(submissions()[$order]);
            $manifest = ['order' => $order->get_id(), 'site' => KURA_SITE, 'lines' => []];
            $offers = [];
            foreach ($items as $item) {
                $line = line_identity($item);
                $key = $line['product'] . ':' . $line['variation'];
                $offers[$key] ??= sold_offer($line['product'], $line['variation']);
                $manifest['lines'][] = $line + $offers[$key];
            }
            // Classic resume and Store API cart changes can delete all line IDs.
            $order->add_meta_data(SOLD, $manifest, true);
            $order->save_meta_data();
        }
        if (count($order->get_meta(SOLD, false, 'edit')) !== 1 || !is_array($manifest['lines'] ?? null) ||
            ($manifest['order'] ?? null) !== $order->get_id() || ($manifest['site'] ?? null) !== KURA_SITE) {
            return;
        }
        $lines = $manifest['lines'];
        if (count($items) !== count($lines)) {
            return;
        }
        $identities = array_map(__NAMESPACE__ . '\\identity_fields', $lines);
        $matches = [];
        foreach ($items as $item) {
            $index = array_search(line_identity($item), $identities, true);
            if ($index === false) {
                return;
            }
            $matches[] = [$item, $lines[$index]];
            unset($identities[$index]);
        }
        foreach ($matches as [$item, $line]) {
            if (!$item->meta_exists(SOLD)) {
                $item->add_meta_data(SOLD, $line + ['site' => KURA_SITE, 'order' => $order->get_id()], true);
                $item->save_meta_data();
            }
        }
    } catch (\Throwable $failure) {
        // Missing evidence is a review case. Do not interrupt WooCommerce payment.
        error_log('Kura purchase capture requires review for order ' . $order->get_id());
    }
}

function identity_fields(array $line): array {
    return array_intersect_key($line, array_flip(['product', 'variation', 'quantity']));
}

function purchase_snapshot($item): array {
    $line = $item->get_meta(SOLD, true, 'edit');
    if (count($item->get_meta(SOLD, false, 'edit')) !== 1 || !is_array($line) || !defined('KURA_SITE') || ($line['site'] ?? null) !== KURA_SITE ||
        ($line['order'] ?? null) !== $item->get_order_id() || identity_fields($line) !== line_identity($item) ||
        !valid_scopes($line['scope_ids'] ?? null) ||
        !((($line['state'] ?? null) === 'reader' && $line['scope_ids'] && is_int($line['revision'] ?? null) && $line['revision'] > 0)
            || (($line['state'] ?? null) === 'non_reader' && !$line['scope_ids']))) {
        return ['state' => 'review'];
    }
    $order = wc_get_order($item->get_order_id());
    $manifest = $order ? $order->get_meta(SOLD, true, 'edit') : null;
    $evidence = array_diff_key($line, ['site' => true, 'order' => true]);
    if (($manifest['order'] ?? null) !== $line['order'] || ($manifest['site'] ?? null) !== KURA_SITE ||
        count($order->get_meta(SOLD, false, 'edit')) !== 1 || !is_array($manifest['lines'] ?? null) ||
        !in_array($evidence, $manifest['lines'], true)) {
        return ['state' => 'review'];
    }
    return $line;
}
