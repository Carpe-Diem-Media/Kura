<?php
namespace Kura\Connect;

require_once WC_ABSPATH . 'includes/admin/class-wc-admin-meta-boxes.php';
$product_object = wc_get_product($id);
$GLOBALS['product_object'] = $product_object;
ob_start();
do_action('woocommerce_product_options_general_product_data');
$html = ob_get_clean();
check(str_contains($html, 'Deliver through Kura') && str_contains($html, 'Approved checkout revision 3')
    && str_contains($html, 'Fixture / book (pdf)') && str_contains($html, 'page=kura-scopes'), 'native product fields');
ob_start();
do_action('woocommerce_product_after_variable_attributes', 0, [], get_post($vid));
$html = ob_get_clean();
check(str_contains($html, "kura_delivery[$vid]") && str_contains($html, 'Withdrawn'), 'exact variation fields');

foreach ([$simple, $child] as $target) {
    $edit = wc_get_product($target->get_id());
    $edit->set_virtual(false);
    try {
        $edit->save();
        check(false, 'reject nonvirtual CRUD edit');
    } catch (\WC_Data_Exception $error) {
        check($error->getErrorCode() === 'kura_delivery_conflict', 'specific delivery conflict');
    }
    $edit->set_virtual(true);
    $edit->set_downloadable(true);
    $edit->set_downloads([$file]);
    $_POST = ['kura_delivery' => [$edit->get_id() => 'yes']];
    do_action($edit->is_type('variation') ? 'woocommerce_admin_process_variation_object' : 'woocommerce_admin_process_product_object', $edit, 0);
    $edit->save();
    check(compatible_delivery(wc_get_product($edit->get_id())), 'reject later Woo file edit');
}
$_POST = ['kura_delivery' => [$download->get_id() => 'yes']];
do_action('woocommerce_admin_process_product_object', $download);
$download->save();
check(!kura_enabled($download) && count($download->get_downloads()) === 1, 'retain ordinary download');
$_GET = ['product' => $download->get_id(), 'variation' => 0];
$_REQUEST['_wpnonce'] = wp_create_nonce('kura_offer_' . $download->get_id() . ':0');
$_POST = ['complete' => '1', 'replace' => '1', 'revision' => '0', 'scopes' => [$a]];
ob_start();
mapping_page();
$html = ob_get_clean();
check(str_contains($html, DELIVERY_ERROR) && local_offer($download->get_id(), 0) === null, 'reject mapping before approval');
foreach ([$unknown, product(\WC_Product_Variation::class, true, $pid)] as $ordinary) {
    check(sold_offer(...delivery_ids($ordinary))['state'] === 'non_reader', 'ordinary offer');
    $_POST = ['kura_delivery' => [$ordinary->get_id() => 'yes']];
    do_action($ordinary->is_type('variation') ? 'woocommerce_admin_process_variation_object' : 'woocommerce_admin_process_product_object', $ordinary, 0);
    $ordinary->save();
    check(kura_enabled(wc_get_product($ordinary->get_id())) && !$ordinary->is_purchasable(), 'enable exact offer before approval');
}
check(!eligible_order(wc_get_order($mixed)), 'ordinary order stays outside reconciliation after product edits');
$_POST = [];
echo "Native product and variation fields, approval and edit validation passed.\n";
