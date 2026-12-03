<?php

declare(strict_types=1);

use PerfectConsign\Shared\Http\View;

/** @var string $csrf */
/** @var \PerfectConsign\Feature\Admin\AdminPath $adminPath */
/** @var string|null $error */
/** @var string $storeName */
/** @var string $email */
/** @var string $timeZone */
/** @var list<array{zone: string, label: string}> $timeZones */
$timeZone = is_string($timeZone ?? null) ? $timeZone : '';
$timeZones = is_array($timeZones ?? null) ? $timeZones : [];
?>
<div class="page-head">
    <div class="titles">
        <h1 class="h1">Create store</h1>
        <p class="muted">The worker builds the store in about a minute. The owner's email counts as confirmed, and the owner gets an email when the store is ready.</p>
    </div>
</div>
<form class="card mt-6" method="post" action="<?= View::text($adminPath->url('/tenants/create')) ?>">
    <input type="hidden" name="csrf" value="<?= View::text($csrf) ?>">
    <div class="card-body stack">
        <?php if ($error !== null && $error !== ''): ?>
            <p role="alert"><?= View::text($error) ?></p>
        <?php endif; ?>
        <div class="field">
            <label for="store_name">Store name</label>
            <input class="input" id="store_name" name="store_name" required maxlength="120" value="<?= View::text($storeName) ?>">
        </div>
        <div class="field">
            <label for="email">Owner email</label>
            <input class="input" id="email" name="email" type="email" required maxlength="200" value="<?= View::text($email) ?>">
        </div>
        <div class="field">
            <label for="time_zone">Time zone</label>
            <select class="input" id="time_zone" name="time_zone" required>
                <option value=""<?= $timeZone === '' ? ' selected' : '' ?>>Choose the store's time zone</option>
                <?php foreach ($timeZones as $choice): ?>
                    <option value="<?= View::text($choice['zone']) ?>"<?= $timeZone === $choice['zone'] ? ' selected' : '' ?>><?= View::text($choice['label']) ?></option>
                <?php endforeach; ?>
            </select>
        </div>
        <div class="field">
            <label for="password">Password</label>
            <?php View::requiredPasswordField(id: 'password', name: 'password', minlength: 8, autocomplete: 'new-password'); ?>
        </div>
        <div class="field">
            <label for="password_confirm">Confirm password</label>
            <?php View::requiredPasswordField(id: 'password_confirm', name: 'password_confirm', minlength: 8, autocomplete: 'new-password'); ?>
        </div>
        <p class="row gap-2">
            <button class="btn btn-primary" type="submit">Create store</button>
            <a class="btn" href="<?= View::text($adminPath->url('/tenants')) ?>">Cancel</a>
        </p>
    </div>
</form>
