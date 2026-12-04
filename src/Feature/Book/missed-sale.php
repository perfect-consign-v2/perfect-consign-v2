<?php

declare(strict_types=1);

use PerfectConsign\Shared\Http\View;

/** @var string $slug */
/** @var string $csrf */
/** @var string|null $error */
/** @var array{piece: string, vendor: string, share: string}|null $quote */
/** @var string $itemCode */
/** @var string $price */
/** @var string $memo */
/** @var string $postingDate */
/** @var string $today */
/** @var string $backdateReason */
$seller = !empty($consignmentOnly) ? 'consignor' : 'vendor';
$dateValue = $postingDate !== '' ? $postingDate : $today;
?>
<h1>Sold but not rung up</h1>
<p>Use this only when the store made the mistake: the customer paid for a tagged piece, and it was never rung up. The store has the money, so the <?= $seller ?> is paid their usual share.</p>
<p class="muted">Lost, stolen or damaged pieces are the <?= $seller ?>'s loss, not the store's. For those, open the item and lower its count with "Lost or stolen" or "Damaged". No money moves.</p>
<?php if ($error !== null && $error !== '') { ?>
    <p class="error"><?= View::text($error) ?></p>
<?php } ?>
<form method="post" action="/<?= View::text($slug) ?>/missed-sale">
    <input type="hidden" name="form_token" value="<?= View::text($formToken ?? '') ?>">
    <input type="hidden" name="csrf" value="<?= View::text($csrf) ?>">
    <label for="item_code">Tag of the piece</label>
    <input id="item_code" name="item_code" required maxlength="40" value="<?= View::text($itemCode) ?>">
    <label for="price">Price the customer paid</label>
    <input id="price" name="price" inputmode="decimal" required value="<?= View::text($price) ?>">
    <label for="memo">What happened</label>
    <input id="memo" name="memo" required maxlength="200" placeholder="For example: paid cash at the counter, the piece was not scanned" value="<?= View::text($memo) ?>">
    <label for="posting_date">Day it was sold</label>
    <input id="posting_date" name="posting_date" type="date" value="<?= View::text($dateValue) ?>" max="<?= View::text($today) ?>" required>
    <label for="backdate_reason">If this is dated before today, why? Only the owner can do this.</label>
    <input id="backdate_reason" name="backdate_reason" maxlength="500" value="<?= View::text($backdateReason) ?>">
    <?php if ($quote !== null) { ?>
        <p><strong><?= View::text($quote['piece']) ?></strong> belongs to <?= View::text($quote['vendor']) ?>. Their share is <?= View::text($quote['share']) ?>. The piece leaves the count.</p>
        <input type="hidden" name="post" value="1">
        <p><button type="submit">Pay the <?= $seller ?> for this piece</button></p>
    <?php } else { ?>
        <p><button type="submit">Find the piece</button></p>
    <?php } ?>
</form>
