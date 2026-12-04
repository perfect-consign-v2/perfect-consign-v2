<?php

declare(strict_types=1);

use PerfectConsign\Shared\Http\View;

/** @var string $slug */
/** @var string $csrf */
/** @var int $openTax */
/** @var string $today */
?>
<h1>Sales tax</h1>
<p>Open tax <?= View::text(View::money($openTax)) ?></p>
<form method="post" action="/<?= View::text($slug) ?>/tax">
    <input type="hidden" name="csrf" value="<?= View::text($csrf) ?>">
    <label for="source_reference">Source reference</label>
    <input id="source_reference" name="source_reference" required>
    <label for="amount">Amount</label>
    <input id="amount" name="amount" inputmode="decimal" required value="<?= View::text($amount ?? '') ?>">
    <p>This payment comes from the bank. It does not come out of the drawer.</p>
    <label for="posting_date">Posting date</label>
    <input id="posting_date" name="posting_date" type="date" value="<?= View::text($today) ?>" max="<?= View::text($today) ?>" required>
    <label for="backdate_reason">If this is dated before today, why? Only the owner can do this.</label>
    <input id="backdate_reason" name="backdate_reason" maxlength="500">
    <p><button type="submit">Post tax payment</button></p>
</form>
