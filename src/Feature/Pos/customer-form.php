<?php

declare(strict_types=1);

use PerfectConsign\Bootstrap\Permission;
use PerfectConsign\Shared\Http\View;

/** @var string $slug */
/** @var string $csrf */
/** @var array{id: string, name: string, phone: string, email: string} $customer */
/** @var string|null $error */
/** @var string $sellerList */
/** @var string $sellerRoleAction */
/** @var array{reason: string, number: string, expires_on: string, current: bool}|null $exemption */
/** @var list<string> $exemptReasons */

$creating = $customer['id'] === '';
$sellerList = is_string($sellerList ?? null) ? $sellerList : '';
$sellerRoleAction = is_string($sellerRoleAction ?? null) ? $sellerRoleAction : '';
$sellerIsConsignor = ($consignmentOnly ?? false) === true;
if (!$creating && $sellerRoleAction === '') {
    $sellerRoleAction = '/' . $slug . '/customers/' . $customer['id'] . '/'
        . ($sellerIsConsignor ? 'consignors-role' : 'vendor-role');
}
$sellerRoleLabel = $sellerIsConsignor ? 'Add consignor role' : 'Add vendor role';
$action = $creating
    ? '/' . $slug . '/customers'
    : '/' . $slug . '/customers/' . $customer['id'];
$crumb = $creating ? 'New' : $customer['name'];
$heading = $creating ? 'New customer' : 'Customer';
$submit = $creating ? 'Create customer' : 'Save customer';
$exemption = is_array($exemption ?? null) ? $exemption : null;
$exemptReasons = is_array($exemptReasons ?? null) ? $exemptReasons : [];
?>
<div class="page-head">
    <div class="titles">
        <nav class="crumbs" aria-label="Breadcrumb">
            <a href="/<?= View::text($slug) ?>/customers">Customers</a><span class="sep">/</span>
            <span><?= View::text($crumb) ?></span>
        </nav>
        <h1 class="h1"><?= View::text($heading) ?></h1>
        <p class="muted"><?= $creating
            ? 'Creates a party with the customer role. The same name, phone, and email as an existing customer opens that person.'
            : 'Contact on the party. Add a vendor/consignor role without cloning this person.' ?></p>
    </div>
</div>
<?php if (is_string($error) && $error !== ''): ?>
    <p class="flash flash-error mt-4"><?= View::text($error) ?></p>
<?php endif; ?>
<form class="stack card mt-6" method="post" action="<?= View::text($action) ?>">
    <input type="hidden" name="csrf" value="<?= View::text($csrf) ?>">
    <div class="field">
        <label for="customer_name">Name</label>
        <input class="input" id="customer_name" name="customer_name" value="<?= View::text($customer['name']) ?>" required>
    </div>
    <div class="field">
        <label for="customer_phone">Phone</label>
        <input class="input" id="customer_phone" name="customer_phone" type="tel" inputmode="tel" autocomplete="tel" data-phone maxlength="14" value="<?= View::text(View::phone($customer['phone'])) ?>">
    </div>
    <div class="field">
        <label for="customer_email">Email</label>
        <input class="input" id="customer_email" name="customer_email" value="<?= View::text($customer['email']) ?>">
    </div>
    <button class="btn btn-primary" type="submit"><?= View::text($submit) ?></button>
</form>
<?php if (!$creating): ?>
<form class="stack card mt-6" method="post" action="/<?= View::text($slug) ?>/customers/<?= View::text($customer['id']) ?>/tax-exempt" id="tax-exempt">
    <input type="hidden" name="csrf" value="<?= View::text($csrf) ?>">
    <h2 class="h3">Tax exempt</h2>
    <?php if ($exemption === null): ?>
        <p class="muted text-sm">This customer pays sales tax. If they have a tax-exempt permit or certificate, fill this in and their sales will be tax-free automatically.</p>
    <?php elseif ($exemption['current']): ?>
        <p><span class="badge badge-accent">Tax exempt</span> Their sales are tax-free (<?= View::text($exemption['reason']) ?>, permit <?= View::text($exemption['number']) ?>).</p>
    <?php else: ?>
        <p class="flash flash-error">Their permit ran out on <?= View::text($exemption['expires_on']) ?>, so they pay sales tax until it is renewed.</p>
    <?php endif; ?>
    <div class="field">
        <label for="exempt_reason">Why no sales tax</label>
        <select class="select" id="exempt_reason" name="exempt_reason" required>
            <option value="">Pick one</option>
            <?php foreach ($exemptReasons as $reason): ?>
                <option value="<?= View::text($reason) ?>"<?= $exemption !== null && $exemption['reason'] === $reason ? ' selected' : '' ?>><?= View::text($reason) ?></option>
            <?php endforeach; ?>
        </select>
    </div>
    <div class="field">
        <label for="exempt_number">Permit or certificate number</label>
        <input class="input" id="exempt_number" name="exempt_number" maxlength="100" required value="<?= View::text($exemption['number'] ?? '') ?>">
    </div>
    <div class="field">
        <label for="exempt_expires_on">Runs out on</label>
        <input class="input" id="exempt_expires_on" name="exempt_expires_on" type="date" value="<?= View::text($exemption['expires_on'] ?? '') ?>">
        <p class="muted text-sm">Leave empty if it does not run out.</p>
    </div>
    <div class="field">
        <label for="override_user">Second person</label>
        <input class="input" id="override_user" name="override_user" autocomplete="off">
        <label for="override_password">Their password</label>
        <?php View::passwordField(id: 'override_password', name: 'override_password', autocomplete: 'off'); ?>
        <p class="muted text-sm">Only needed if your sign-in cannot make a sale tax-free.</p>
    </div>
    <div class="row gap-2">
        <button class="btn btn-primary" type="submit" name="exempt_action" value="save">Save tax exempt</button>
        <?php if ($exemption !== null): ?>
            <button class="btn" type="submit" name="exempt_action" value="remove" formnovalidate>Charge sales tax again</button>
        <?php endif; ?>
    </div>
</form>
<?php endif; ?>
<?php if (!$creating && Permission::allows(is_string($actorRole ?? null) ? $actorRole : '', 'terms.edit')): ?>
<form class="stack card mt-6" method="post" action="<?= View::text($sellerRoleAction) ?>">
    <input type="hidden" name="csrf" value="<?= View::text($csrf) ?>">
    <h2 class="h3">Also a seller</h2>
    <p class="muted text-sm">Attaches the seller role on this same party. Use <a href="<?= View::text($sellerList) ?>">the seller list</a> after.</p>
    <div class="field">
        <label for="code">Seller code</label>
        <input class="input" id="code" name="code" required>
    </div>
    <button class="btn" type="submit"><?= View::text($sellerRoleLabel) ?></button>
</form>
<?php endif; ?>
