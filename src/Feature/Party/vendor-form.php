<?php

declare(strict_types=1);

use PerfectConsign\Shared\Http\View;

/** @var string $slug */
/** @var string $csrf */
/** @var array<string, mixed>|null $vendor */
/** @var string $storeTake */
/** @var string $defaultStoreTake */
/** @var bool $overridden */

$id = is_array($vendor) ? ($vendor['id'] ?? null) : null;
$code = is_array($vendor) ? ($vendor['code'] ?? '') : '';
$firstName = is_array($vendor) ? ($vendor['first_name'] ?? '') : '';
$lastName = is_array($vendor) ? ($vendor['last_name'] ?? '') : '';
$phone = is_array($vendor) ? ($vendor['phone'] ?? '') : '';
$email = is_array($vendor) ? ($vendor['email'] ?? '') : '';
$address = is_array($vendor) ? ($vendor['address'] ?? '') : '';
$city = is_array($vendor) ? ($vendor['city'] ?? '') : '';
$state = is_array($vendor) ? ($vendor['state'] ?? '') : '';
$postal = is_array($vendor) ? ($vendor['postal'] ?? '') : '';
$phones = is_array($vendor) && is_array($vendor['phones'] ?? null) ? $vendor['phones'] : [];
$emails = is_array($vendor) && is_array($vendor['emails'] ?? null) ? $vendor['emails'] : [];
$mailingAddress = is_array($vendor) ? ($vendor['mailing_address'] ?? '') : '';
$mailingCity = is_array($vendor) ? ($vendor['mailing_city'] ?? '') : '';
$mailingState = is_array($vendor) ? ($vendor['mailing_state'] ?? '') : '';
$mailingPostal = is_array($vendor) ? ($vendor['mailing_postal'] ?? '') : '';
$mailingSame = is_array($vendor) && (
    ($vendor['mailing_same'] ?? false) === true
    || ($vendor['mailing_same'] ?? '') === '1'
    || ($vendor['mailing_same'] ?? '') === 'true'
);
$editing = is_string($id) && $id !== '';
$consignmentOnly = ($consignmentOnly ?? false) === true;
$sellerPrefix = is_string($sellerPrefix ?? null) && $sellerPrefix !== ''
    ? $sellerPrefix
    : ($consignmentOnly ? 'consignors' : 'vendors');
$sellerBase = '/' . $slug . '/' . $sellerPrefix;
$action = $editing ? $sellerBase . '/' . $id : $sellerBase;
$crumb = $editing && is_string($code) && $code !== '' ? $code : 'New';
$codeText = is_string($code) ? $code : '';
$firstText = is_string($firstName) ? $firstName : '';
$lastText = is_string($lastName) ? $lastName : '';
$phoneText = is_string($phone) ? $phone : '';
$emailText = is_string($email) ? $email : '';
$addressText = is_string($address) ? $address : '';
$cityText = is_string($city) ? $city : '';
$stateText = is_string($state) ? $state : '';
$postalText = is_string($postal) ? $postal : '';
$mailingAddressText = is_string($mailingAddress) ? $mailingAddress : '';
$mailingCityText = is_string($mailingCity) ? $mailingCity : '';
$mailingStateText = is_string($mailingState) ? $mailingState : '';
$mailingPostalText = is_string($mailingPostal) ? $mailingPostal : '';
$extraPhones = [];
foreach ($phones as $extraPhone) {
    if (is_string($extraPhone) && $extraPhone !== '') {
        $extraPhones[] = $extraPhone;
    }
}
$extraEmails = [];
foreach ($emails as $extraEmail) {
    if (is_string($extraEmail) && $extraEmail !== '') {
        $extraEmails[] = $extraEmail;
    }
}
$display = $firstText !== '' && $firstText === $lastText ? $firstText : trim($firstText . ' ' . $lastText);
$partyOne = $consignmentOnly ? 'consignor' : 'vendor';
$partyLabel = $consignmentOnly ? 'Consignors' : 'Vendors';
$heading = $editing && $display !== '' ? $display : ($editing ? 'Edit ' . $partyOne : 'New ' . $partyOne);
$agreementStart = is_array($vendor) && is_string($vendor['agreement_starts_on'] ?? null) ? $vendor['agreement_starts_on'] : '';
$agreementEnd = is_array($vendor) && is_string($vendor['agreement_ends_on'] ?? null) ? $vendor['agreement_ends_on'] : '';
$taxId = is_array($vendor) && is_string($vendor['tax_id'] ?? null) ? $vendor['tax_id'] : '';
$discountBy = is_array($vendor) && is_string($vendor['discount_by'] ?? null) ? $vendor['discount_by'] : 'staff';
$keepDays = is_array($vendor) && (is_string($vendor['keep_days'] ?? null) || is_int($vendor['keep_days'] ?? null)) ? (string) $vendor['keep_days'] : '';
$expiryAction = is_array($vendor) && is_string($vendor['expiry_action'] ?? null) ? $vendor['expiry_action'] : 'return';
$notes = is_array($vendor) && is_string($vendor['notes'] ?? null) ? $vendor['notes'] : '';
$taxExemptNumber = is_array($vendor) && is_string($vendor['tax_exempt_number'] ?? null) ? $vendor['tax_exempt_number'] : '';
$taxFlag = is_array($vendor) ? ($vendor['tax_exempt'] ?? false) : false;
$taxExempt = $taxFlag === true || $taxFlag === 1 || $taxFlag === '1' || $taxFlag === 't' || $taxFlag === 'true';
$active = !is_array($vendor) || ($vendor['active'] ?? true) === true || ($vendor['active'] ?? null) === 't' || ($vendor['active'] ?? null) === '1' || ($vendor['active'] ?? null) === 'true';
$payoutMode = is_array($vendor) && is_string($vendor['payout_mode'] ?? null) ? $vendor['payout_mode'] : 'pay';
$standing = $active ? 'Active' : 'Inactive';
$standingBadge = $active ? 'badge-success' : 'badge-warning';
?>
<div class="page-head">
    <div class="titles">
        <nav class="breadcrumb">
            <a href="<?= View::text($sellerBase) ?>"><?= View::text($partyLabel) ?></a><span class="sep">/</span>
            <?php if ($editing): ?>
                <a href="<?= View::text($sellerBase) ?>/<?= View::text($id) ?>"><?= View::text($crumb) ?></a><span class="sep">/</span>
            <?php endif; ?>
            <span><?= $editing ? 'Edit' : 'New' ?></span>
        </nav>
        <h1 class="h1"><?= View::text($heading) ?></h1>
        <?php if ($editing): ?>
            <ul class="vendor-pills">
                <li><span class="badge badge-accent"><?= View::text($codeText) ?></span></li>
                <li><span class="badge <?= View::text($standingBadge) ?>"><?= View::text($standing) ?></span></li>
                <?php if ($overridden): ?>
                    <li><span class="badge badge-warning">Overridden</span></li>
                <?php endif; ?>
            </ul>
        <?php endif; ?>
    </div>
</div>

<form method="post" action="<?= View::text($action) ?>" class="vendor-edit">
    <div class="record-cards">
        <section class="card" aria-labelledby="vendor-account">
            <div class="card-head"><div class="h3" id="vendor-account">Account</div></div>
            <div class="card-body stack">
                <div class="field">
                    <label for="code">Code</label>
                    <input class="input" id="code" name="code" value="<?= View::text($codeText) ?>" required>
                    <p class="muted text-sm"><?= $consignmentOnly ? 'The code is how this store finds the consignor.' : 'The code is how this mall finds the vendor.' ?> A code is never used twice<?= $editing ? '' : ', so the next free number is filled in' ?>.</p>
                </div>
                <div class="field">
                    <label for="business_name">Business name</label>
                    <input class="input" id="business_name" name="business_name" value="<?= View::text(is_string($vendor['business_name'] ?? null) ? $vendor['business_name'] : '') ?>">
                    <p class="muted text-sm"><?= $consignmentOnly ? 'Shown on the list and the receipt when this consignor is a shop or a couple.' : 'Shown on the list and the receipt when this vendor is a shop or a couple.' ?></p>
                </div>
                <div class="vendor-pair">
                    <div class="field">
                        <label for="first_name">First name</label>
                        <input class="input" id="first_name" name="first_name" value="<?= View::text($firstText) ?>" required>
                    </div>
                    <div class="field">
                        <label for="last_name">Last name</label>
                        <input class="input" id="last_name" name="last_name" value="<?= View::text($lastText) ?>" required>
                    </div>
                </div>
            </div>
        </section>

        <section class="card" aria-labelledby="vendor-contact">
            <div class="card-head"><div class="h3" id="vendor-contact">Contact</div></div>
            <div class="card-body stack">
                <div class="field">
                    <label for="phone">Primary phone</label>
                    <input class="input" id="phone" name="phone" type="tel" inputmode="tel" autocomplete="tel" data-phone maxlength="14" value="<?= View::text(View::phone($phoneText)) ?>">
                </div>
                <?php foreach ($extraPhones as $index => $extraPhone): ?>
                    <div class="field">
                        <label for="phones_<?= View::text((string) $index) ?>">Another phone</label>
                        <input class="input" id="phones_<?= View::text((string) $index) ?>" name="phones[]" type="tel" inputmode="tel" data-phone maxlength="14" value="<?= View::text(View::phone($extraPhone)) ?>">
                    </div>
                <?php endforeach; ?>
                <div class="field">
                    <label for="phones_new">Add another phone</label>
                    <input class="input" id="phones_new" name="phones[]" type="tel" inputmode="tel" data-phone maxlength="14" value="">
                </div>
                <div class="field">
                    <label for="email">Primary email</label>
                    <input class="input" id="email" name="email" type="email" value="<?= View::text($emailText) ?>">
                </div>
                <?php foreach ($extraEmails as $index => $extraEmail): ?>
                    <div class="field">
                        <label for="emails_<?= View::text((string) $index) ?>">Another email</label>
                        <input class="input" id="emails_<?= View::text((string) $index) ?>" name="emails[]" type="email" value="<?= View::text($extraEmail) ?>">
                    </div>
                <?php endforeach; ?>
                <div class="field">
                    <label for="emails_new">Add another email</label>
                    <input class="input" id="emails_new" name="emails[]" type="email" value="">
                </div>
            </div>
        </section>

        <section class="card" aria-labelledby="vendor-physical">
            <div class="card-head"><div class="h3" id="vendor-physical">Physical address</div></div>
            <div class="card-body stack">
                <div class="field">
                    <label for="address">Street</label>
                    <input class="input" id="address" name="address" maxlength="200" value="<?= View::text($addressText) ?>">
                </div>
                <div class="vendor-pair">
                    <div class="field">
                        <label for="city">City</label>
                        <input class="input" id="city" name="city" maxlength="80" value="<?= View::text($cityText) ?>">
                    </div>
                    <div class="field">
                        <label for="state">State</label>
                        <input class="input" id="state" name="state" maxlength="40" value="<?= View::text($stateText) ?>">
                    </div>
                </div>
                <div class="field">
                    <label for="postal">ZIP</label>
                    <input class="input" id="postal" name="postal" maxlength="20" value="<?= View::text($postalText) ?>">
                </div>
            </div>
        </section>

        <section class="card" aria-labelledby="vendor-mailing">
            <div class="card-head"><div class="h3" id="vendor-mailing">Mailing address</div></div>
            <div class="card-body stack">
                <label class="check">
                    <input type="checkbox" name="mailing_same" value="1"<?= $mailingSame ? ' checked' : '' ?>>
                    Same as physical
                </label>
                <div class="field">
                    <label for="mailing_address">Street</label>
                    <input class="input" id="mailing_address" name="mailing_address" maxlength="200" value="<?= View::text($mailingAddressText) ?>">
                </div>
                <div class="vendor-pair">
                    <div class="field">
                        <label for="mailing_city">City</label>
                        <input class="input" id="mailing_city" name="mailing_city" maxlength="80" value="<?= View::text($mailingCityText) ?>">
                    </div>
                    <div class="field">
                        <label for="mailing_state">State</label>
                        <input class="input" id="mailing_state" name="mailing_state" maxlength="40" value="<?= View::text($mailingStateText) ?>">
                    </div>
                </div>
                <div class="field">
                    <label for="mailing_postal">ZIP</label>
                    <input class="input" id="mailing_postal" name="mailing_postal" maxlength="20" value="<?= View::text($mailingPostalText) ?>">
                </div>
            </div>
        </section>

        <section class="card" aria-labelledby="vendor-split">
            <div class="card-head"><div class="h3" id="vendor-split">Store take override</div></div>
            <div class="card-body">
                <div class="field">
                    <label for="store_take">Store take override<?php if ($overridden): ?> <span class="badge badge-warning">Overridden</span><?php endif; ?></label>
                    <input class="input" id="store_take" name="store_take" inputmode="decimal" value="<?= View::text($storeTake) ?>">
                    <p class="muted text-sm"><?= $consignmentOnly
                        ? 'Optional. Leave blank or match the store default (' . View::text($defaultStoreTake) . '%) to follow Settings. A different amount is an override for this consignor only.'
                        : 'Optional. Leave blank or match the mall default (' . View::text($defaultStoreTake) . '%) to follow Settings. A different amount is an override for this vendor only.' ?></p>
                </div>
            </div>
        </section>

        <section class="card" aria-labelledby="vendor-agreement">
            <div class="card-head"><div class="h3" id="vendor-agreement">Agreement and tax</div></div>
            <div class="card-body stack">
                <div class="vendor-pair">
                    <div class="field">
                        <label for="agreement_starts_on">Agreement start</label>
                        <input class="input" id="agreement_starts_on" name="agreement_starts_on" type="date" value="<?= View::text($agreementStart) ?>">
                    </div>
                    <div class="field">
                        <label for="agreement_ends_on">Agreement end</label>
                        <input class="input" id="agreement_ends_on" name="agreement_ends_on" type="date" value="<?= View::text($agreementEnd) ?>"<?= $agreementStart !== '' ? ' min="' . View::text($agreementStart) . '"' : '' ?>>
                    </div>
                </div>
                <div class="field">
                    <label for="tax_id">Tax id</label>
                    <input class="input" id="tax_id" name="tax_id" maxlength="40" value="<?= View::text($taxId) ?>">
                </div>
                <div class="field">
                    <label for="discount_by">Who may discount</label>
                    <select class="select" id="discount_by" name="discount_by">
                        <option value="staff"<?= $discountBy === 'staff' ? ' selected' : '' ?>>Staff</option>
                        <option value="owner"<?= $discountBy === 'owner' ? ' selected' : '' ?>>Owner</option>
                    </select>
                </div>
                <div class="field">
                    <label for="keep_days">How long goods stay (days)</label>
                    <input class="input" id="keep_days" name="keep_days" inputmode="numeric" value="<?= View::text($keepDays) ?>">
                </div>
                <div class="field">
                    <label for="expiry_action">At expiry</label>
                    <select class="select" id="expiry_action" name="expiry_action">
                        <option value="return"<?= $expiryAction === 'return' ? ' selected' : '' ?>>Return</option>
                        <option value="donate"<?= $expiryAction === 'donate' ? ' selected' : '' ?>>Donate</option>
                        <option value="buy"<?= $expiryAction === 'buy' ? ' selected' : '' ?>>Buy</option>
                    </select>
                </div>
                <div class="field">
                    <label class="row gap-2" for="tax_exempt">
                        <input id="tax_exempt" name="tax_exempt" type="checkbox" value="1"<?= $taxExempt ? ' checked' : '' ?>>
                        Tax exempt
                    </label>
                    <p class="muted text-sm">When checked, a certificate or resale ID is required.</p>
                </div>
                <div class="field">
                    <label for="tax_exempt_number">Tax exempt / resale number</label>
                    <input class="input" id="tax_exempt_number" name="tax_exempt_number" maxlength="100" value="<?= View::text($taxExemptNumber) ?>">
                </div>
            </div>
        </section>

        <section class="card record-span" aria-labelledby="vendor-notes">
            <div class="card-head"><div class="h3" id="vendor-notes">Notes</div></div>
            <div class="card-body">
                <div class="field">
                    <label class="sr-only" for="notes">Notes</label>
                    <textarea class="textarea" id="notes" name="notes" maxlength="2000"><?= View::text($notes) ?></textarea>
                </div>
            </div>
        </section>

        <section class="card record-span" aria-labelledby="vendor-payout">
            <div class="card-head"><div class="h3" id="vendor-payout">How they get paid</div></div>
            <div class="card-body">
                <div class="field">
                    <label class="sr-only" for="payout_mode">How they get paid</label>
                    <select class="select" id="payout_mode" name="payout_mode">
                        <option value="pay"<?= $payoutMode === 'pay' ? ' selected' : '' ?>>Check</option>
                        <option value="credit_only"<?= $payoutMode === 'credit_only' ? ' selected' : '' ?>>Store credit only</option>
                        <option value="hold"<?= $payoutMode === 'hold' ? ' selected' : '' ?>>Hold</option>
                    </select>
                    <p class="muted text-sm">Check pays them on the payout run. Store credit only and Hold stay off that run.</p>
                </div>
            </div>
        </section>
    </div>

    <div class="vendor-save">
        <button class="btn btn-primary" type="submit"><svg aria-hidden="true"><use href="#i-check"></use></svg> <?= $editing ? 'Save changes' : 'Create ' . View::text($partyOne) ?></button>
        <?php if (!$editing && !$consignmentOnly): ?>
            <p class="muted text-sm">After you create them, assign a booth.</p>
        <?php endif; ?>
    </div>
    <input type="hidden" name="csrf" value="<?= View::text($csrf) ?>">
</form>

<?php if ($editing): ?>
    <div class="card vendor-danger">
        <div class="card-head"><div class="h3">Standing</div></div>
        <div class="card-body stack">
            <p class="muted text-sm"><?= $consignmentOnly
                ? 'A consignor who is still owed cannot be made inactive. Delete is refused once this consignor has a posted line.'
                : 'A vendor who is still owed, or who still owes rent, cannot be made inactive. Delete is refused once this vendor has a booth assignment or a posted line.' ?></p>
            <?php $writeOffWarning = is_array($vendor) && is_string($vendor['write_off_warning'] ?? null) ? $vendor['write_off_warning'] : ''; ?>
            <?php if (!$active && $writeOffWarning !== ''): ?>
                <p class="alert alert-warning" role="status"><?= View::text($writeOffWarning) ?> Making them active again is allowed.</p>
            <?php endif; ?>
            <div class="row gap-3 wrap">
                <form method="post" action="<?= View::text($sellerBase) ?>/<?= View::text($id) ?>/standing">
                    <input type="hidden" name="csrf" value="<?= View::text($csrf) ?>">
                    <input type="hidden" name="standing" value="<?= $active ? 'inactive' : 'active' ?>">
                    <button class="btn btn-sm" type="submit"><?= $active ? 'Make inactive' : 'Make active' ?></button>
                </form>
                <form method="post" action="<?= View::text($sellerBase) ?>/<?= View::text($id) ?>/delete">
                    <input type="hidden" name="csrf" value="<?= View::text($csrf) ?>">
                    <button class="btn btn-danger btn-sm" type="submit"><svg aria-hidden="true"><use href="#i-trash"></use></svg> Delete</button>
                </form>
            </div>
        </div>
    </div>
<?php endif; ?>
