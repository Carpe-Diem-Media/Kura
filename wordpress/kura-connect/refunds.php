<?php
namespace Kura\Connect;

defined('ABSPATH') || exit;

// Return the native refund records, including unattributed and unverified entries.
// A missing or malformed record is unavailable evidence, never an empty refund list.
function refund_evidence($order): ?array {
    try {
        $records = $order->get_refunds();
        if (!is_array($records)) return null;
        $refunds = [];
        foreach ($records as $refund) {
            if (!$refund instanceof \WC_Order_Refund || $refund->get_id() <= 0) return null;
            $items = $refund->get_items(['line_item', 'fee', 'shipping']);
            if (!is_array($items)) return null;
            $lines = [];
            foreach ($items as $item) {
                $meta = $item->get_meta('_refunded_item_id', false, 'edit');
                $attribution = count($meta) === 1 ? $meta[0]->value : null;
                $valid_id = (is_int($attribution) || is_string($attribution))
                    && preg_match('/^[1-9][0-9]*$/D', (string) $attribution)
                    && (string) (int) $attribution === (string) $attribution;
                $lines[] = ['id' => $item->get_id(), 'type' => $item->get_type(),
                    'order_item_id' => $valid_id ? (int) $attribution : null,
                    'quantity' => $item->is_type('line_item') ? $item->get_quantity() : null,
                    'total' => (string) $item->get_total('edit'), 'tax' => (string) $item->get_total_tax('edit')];
            }
            usort($lines, static fn ($a, $b) => $a['id'] <=> $b['id']);
            $refunds[] = ['id' => $refund->get_id(), 'parent_id' => $refund->get_parent_id(),
                'amount' => (string) $refund->get_amount('edit'), 'currency' => $refund->get_currency(),
                'refunded_payment' => $refund->get_refunded_payment(), 'line_count' => count($lines), 'lines' => $lines];
        }
        usort($refunds, static fn ($a, $b) => $a['id'] <=> $b['id']);
        return ['complete' => true, 'currency' => $order->get_currency(), 'order_total' => (string) $order->get_total('edit'),
            'count' => count($refunds), 'items' => $refunds];
    } catch (\Throwable $failure) {
        return null;
    }
}
