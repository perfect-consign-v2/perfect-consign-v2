<?php

declare(strict_types=1);

use PerfectConsign\Feature\Catalog\NameList;
use PerfectConsign\Shared\Http\View;

/** @var string $slug */
/** @var string $csrf */
/** @var string $floorDays */
/** @var string $vendorsUrl */
/** @var string $brandsUrl */
/** @var string $brandCreateUrl */
/** @var bool $sold */
/** @var array{id: string, code: string, barcode: string, description: string, price: string, quantity: string, vendor_id: string, vendor_label: string, brand_id: string, brand_label: string, attributes: array<string, array{id: string, label: string}>, store_take: string, default_take: string, overridden: bool, intake_on: string, expires_on: string, expire_dirty: bool, placement: string, tax_exempt: bool} $item */
/** @var list<NameList> $attributeLists */
/** @var string $labelStock */
/** @var string $printId */
/** @var list<array{key: string, label: string}> $stocks */

$sold = ($sold ?? false) === true;
$termsEditable = ($termsEditable ?? true) === true;
$placement = $item['placement'];
$showBrand = ($showBrand ?? true) === true;
$sellerWord = ($consignmentOnly ?? false) === true ? 'consignor' : 'vendor';
$sellerLabel = ($consignmentOnly ?? false) === true ? 'Consignor' : 'Vendor';
$photoRule = is_string($photoRule ?? null) && $photoRule !== '' ? $photoRule : 'JPEG, PNG, or WebP. 2 MB or smaller.';

$editing = $item['id'] !== '';
$action = $editing ? '/' . $slug . '/inventory/' . $item['id'] : '/' . $slug . '/inventory';
$heading = $editing ? 'Edit item' : 'New item';
$crumb = $editing && $item['code'] !== '' ? $item['code'] : 'New';
$expireHint = $floorDays === ''
    ? 'No days-on-the-floor default. Leave this empty and the item does not expire.'
    : 'Defaults to ' . $floorDays . ' days after intake. Clear it and this item does not expire.';
?>
<div class="page-head">
    <div class="titles">
        <nav class="breadcrumb">
            <a href="/<?= View::text($slug) ?>/inventory">Items</a><span class="sep">/</span>
            <span><?= View::text($crumb) ?></span>
        </nav>
        <h1 class="h1"><?= View::text($heading) ?></h1>
    </div>
    <a class="btn" href="/<?= View::text($slug) ?>/inventory"><svg aria-hidden="true"><use href="#i-arrow-left"></use></svg> Back</a>
</div>

<?php if (!$editing && $item['vendor_label'] !== ''): ?>
    <p class="muted">Adding items for <?= View::text($item['vendor_label']) ?>.</p>
<?php endif; ?>

<?php
$printId = $editing ? $item['id'] : $printId;
if ($printId !== '') {
    $lead = $editing ? 'Print stickers for this item.' : 'Print stickers for the item you just saved.';
    require __DIR__ . '/sticker-job.php';
}
?>

<form method="post" action="<?= View::text($action) ?>" id="item-form" class="vendor-edit" enctype="multipart/form-data"
    data-vendors="<?= View::text($vendorsUrl) ?>"
    data-floor-days="<?= View::text($floorDays) ?>"
    data-default-take="<?= View::text($item['default_take']) ?>"
    data-take-dirty="<?= $item['overridden'] ? '1' : '0' ?>"
    data-expire-dirty="<?= $item['expire_dirty'] ? '1' : '0' ?>"
    data-sold="<?= $sold ? '1' : '0' ?>">
    <div class="record-cards item-cards">
        <div class="item-col">
        <section class="card item-card-identity" aria-labelledby="item-identity">
            <div class="card-head"><div class="h3" id="item-identity">Item</div></div>
            <div class="card-body stack">
                <div class="field combo" id="vendor_field"<?= $placement === 'store' ? ' hidden' : '' ?>>
                    <label for="vendor_label"><?= View::text($sellerLabel) ?></label>
                    <input class="input" id="vendor_label" name="vendor_label" value="<?= View::text($item['vendor_label']) ?>" autocomplete="off"<?= $placement === 'store' ? '' : ' required' ?><?= $sold ? ' readonly' : '' ?>>
                    <input type="hidden" id="vendor_id" name="vendor_id" value="<?= View::text($item['vendor_id']) ?>">
                    <div class="suggest" id="vendor_suggest" hidden></div>
                    <p class="field-error" id="vendor_client_error" hidden>Choose a <?= View::text($sellerWord) ?> from the list.</p>
                    <?php if ($sold): ?><p class="muted text-sm">This <?= View::text($sellerWord) ?> is on a sale and cannot be changed.</p><?php endif; ?>
                </div>
                <div class="field">
                    <label for="description">Description</label>
                    <input class="input" id="description" name="description" value="<?= View::text($item['description']) ?>" required>
                </div>
                <div class="vendor-pair">
                    <div class="field">
                        <label for="price">Asking price</label>
                        <input class="input" id="price" name="price" inputmode="decimal" value="<?= View::text($item['price']) ?>" required<?= $sold ? ' readonly' : '' ?>>
                        <?php if ($sold): ?><p class="muted text-sm">This price is on a sale and cannot be changed.</p><?php endif; ?>
                    </div>
                    <div class="field">
                        <label for="quantity">Qty</label>
                        <input class="input" id="quantity" name="quantity" inputmode="numeric" value="<?= View::text($item['quantity']) ?>" required>
                    </div>
                </div>
            </div>
        </section>

        <?php if ($showBrand || $attributeLists !== []): ?>
        <section class="card item-card-details" aria-labelledby="item-details">
            <div class="card-head"><div class="h3" id="item-details">Details</div></div>
            <div class="card-body stack">
                <?php if ($showBrand): ?>
                <div class="field combo" data-name-list data-search="<?= View::text($brandsUrl) ?>" data-create="<?= View::text($brandCreateUrl) ?>">
                    <label for="brand_label">Brand</label>
                    <input class="input" id="brand_label" name="brand_label" value="<?= View::text($item['brand_label']) ?>" autocomplete="off" placeholder="Search or type a new one">
                    <input type="hidden" id="brand_id" name="brand_id" value="<?= View::text($item['brand_id']) ?>">
                    <div class="suggest" hidden></div>
                    <div class="row gap-2" hidden data-create-row>
                        <span class="muted text-sm">Add brand <strong data-create-name></strong>?</span>
                        <button class="btn btn-sm" type="button" data-create-button>Add brand</button>
                    </div>
                    <p class="field-error" hidden></p>
                </div>
                <?php endif; ?>
                <?php foreach ($attributeLists as $attribute): ?>
                    <?php $field = $item['attributes'][$attribute->key] ?? ['id' => '', 'label' => '']; ?>
                    <div class="field combo" data-name-list data-search="/<?= View::text($slug) ?>/inventory/<?= View::text($attribute->path) ?>.json" data-create="/<?= View::text($slug) ?>/inventory/<?= View::text($attribute->path) ?>">
                        <label for="<?= View::text($attribute->key) ?>_label"><?= View::text(ucfirst($attribute->singular)) ?></label>
                        <input class="input" id="<?= View::text($attribute->key) ?>_label" name="<?= View::text($attribute->key) ?>_label" value="<?= View::text($field['label']) ?>" autocomplete="off" placeholder="Search or type a new one">
                        <input type="hidden" id="<?= View::text($attribute->key) ?>_id" name="<?= View::text($attribute->key) ?>_id" value="<?= View::text($field['id']) ?>">
                        <div class="suggest" hidden></div>
                        <div class="row gap-2" hidden data-create-row>
                            <span class="muted text-sm">Add <?= View::text($attribute->singular) ?> <strong data-create-name></strong>?</span>
                            <button class="btn btn-sm" type="button" data-create-button>Add <?= View::text($attribute->singular) ?></button>
                        </div>
                        <p class="field-error" hidden></p>
                    </div>
                <?php endforeach; ?>
            </div>
        </section>
        <?php endif; ?>
        <?php if (!$editing): ?>
        <section class="card item-card-photo" aria-labelledby="item-photo">
            <div class="card-head"><div class="h3" id="item-photo">Photo</div></div>
            <div class="card-body">
                <div class="field">
                    <label for="photo">Photo</label>
                    <input class="input" id="photo" name="photo" type="file" accept="image/jpeg,image/png,image/webp">
                    <p class="muted text-sm">Optional. <?= View::text($photoRule) ?> It shows on this item and on the <?= View::text($sellerWord) ?>'s sale line.</p>
                </div>
            </div>
        </section>
        <?php endif; ?>
        </div>

        <div class="item-col">
        <section class="card item-card-take" aria-labelledby="item-take">
            <div class="card-head"><div class="h3" id="item-take">Take and tax</div></div>
            <div class="card-body stack">
                <?php if ($termsEditable): ?>
                <div class="field" id="store_take_field"<?= $placement === 'store' ? ' hidden' : '' ?>>
                    <label for="store_take">Store take <span class="badge badge-warning" id="store_take_badge"<?= $item['overridden'] ? '' : ' hidden' ?>>Overridden</span></label>
                    <input class="input" id="store_take" name="store_take" inputmode="decimal" value="<?= View::text($item['store_take']) ?>">
                    <p class="muted text-sm">This <?= View::text($sellerWord) ?>'s split is <span id="store_take_default"><?= View::text($item['default_take']) ?></span>%. A different amount is marked overridden.</p>
                </div>
                <label class="row gap-2" for="tax_exempt">
                    <input id="tax_exempt" name="tax_exempt" type="checkbox" value="1"<?= !empty($item['tax_exempt']) ? ' checked' : '' ?>>
                    Tax exempt
                </label>
                <p class="muted text-sm">This piece is not taxed at the register, on the receipt, or on the sales-tax worksheet. A tax-exempt <?= View::text($sellerWord) ?> still zeros tax on every piece.</p>
                <?php else: ?>
                <p>Store take <?= View::text($placement === 'store' ? 'none' : $item['store_take'] . '%') ?><?= $item['overridden'] ? ' (overridden)' : '' ?></p>
                <p><?= !empty($item['tax_exempt']) ? 'Tax exempt' : 'Taxed at the mall rate' ?></p>
                <p class="muted text-sm">Only an owner changes the store take or the tax exempt mark.</p>
                <?php endif; ?>
            </div>
        </section>

        <section class="card item-card-floor" aria-labelledby="item-floor">
            <div class="card-head"><div class="h3" id="item-floor">Floor</div></div>
            <div class="card-body stack">
                <div class="field">
                    <label for="placement">Where it sits</label>
                    <select class="input" id="placement" name="placement">
                        <?php if (!empty($boothRentals) || $placement === 'booth'): ?>
                            <option value="booth"<?= $placement === 'booth' ? ' selected' : '' ?>>Booth</option>
                        <?php endif; ?>
                        <?php if (!empty($consignmentEnabled) || $placement === 'consigned'): ?>
                            <option value="consigned"<?= $placement === 'consigned' || $placement === '' ? ' selected' : '' ?>>Consigned</option>
                        <?php endif; ?>
                        <?php if (!empty($storeStockEnabled) || $placement === 'store'): ?>
                            <option value="store"<?= $placement === 'store' ? ' selected' : '' ?>>Store</option>
                        <?php endif; ?>
                    </select>
                </div>
                <div class="vendor-pair">
                    <div class="field">
                        <label for="intake_on">Intake date</label>
                        <input class="input" id="intake_on" name="intake_on" type="date" value="<?= View::text($item['intake_on']) ?>" required>
                    </div>
                    <?php if (!empty($consignmentEnabled)): ?>
                    <div class="field">
                        <label for="expires_on">Expire date</label>
                        <input class="input" id="expires_on" name="expires_on" type="date" value="<?= View::text($item['expires_on']) ?>"<?= $item['intake_on'] !== '' ? ' min="' . View::text($item['intake_on']) . '"' : '' ?>>
                        <p class="muted text-sm"><?= View::text($expireHint) ?></p>
                    </div>
                    <?php endif; ?>
                </div>
            </div>
        </section>

        <section class="card item-card-marks" aria-labelledby="item-marks">
            <div class="card-head"><div class="h3" id="item-marks">Tag</div></div>
            <div class="card-body stack">
                <div class="field">
                    <label for="code">Tag</label>
                    <input class="input" id="code" name="code" value="<?= View::text($item['code']) ?>" maxlength="40">
                    <p class="muted text-sm">Leave blank and a tag is generated.</p>
                </div>
                <div class="field">
                    <label for="barcode">Barcode</label>
                    <input class="input" id="barcode" name="barcode" value="<?= View::text($item['barcode']) ?>" maxlength="100">
                    <p class="muted text-sm">Leave blank and a barcode is generated.</p>
                </div>
            </div>
        </section>
        </div>
    </div>
    <?php if (($countWas ?? '') !== ''): ?>
        <?php $countNow = $item['quantity']; require __DIR__ . '/count-why.php'; ?>
    <?php endif; ?>
    <div class="vendor-save">
        <button class="btn btn-primary" type="submit"><svg aria-hidden="true"><use href="#i-check"></use></svg> <?= $editing ? 'Save changes' : 'Create item' ?></button>
        <a class="btn btn-ghost" href="/<?= View::text($slug) ?>/inventory">Cancel</a>
    </div>
    <input type="hidden" name="csrf" value="<?= View::text($csrf) ?>">
</form>
<?php if ($item['id'] !== ''): ?>
<?php $hasPhoto = ($hasPhoto ?? false) === true; ?>
<form class="card mt-6" method="post" action="/<?= View::text($slug) ?>/inventory/<?= View::text($item['id']) ?>/photo" enctype="multipart/form-data">
    <div class="card-head"><div class="h3">Photo</div></div>
    <div class="card-body stack">
        <input type="hidden" name="csrf" value="<?= View::text($csrf) ?>">
        <?php if ($hasPhoto): ?>
            <img src="/<?= View::text($slug) ?>/inventory/<?= View::text($item['id']) ?>/photo" alt="" width="160" height="160">
        <?php endif; ?>
        <div class="field">
            <label for="photo">One photo</label>
            <input class="input" id="photo" name="photo" type="file" accept="image/jpeg,image/png,image/webp">
            <p class="muted text-sm"><?= View::text($photoRule) ?> Stored with this mall. It shows on this item and on the <?= View::text($sellerWord) ?>'s sale line.</p>
        </div>
    </div>
    <div class="card-foot">
        <button class="btn btn-primary" type="submit">Save photo</button>
    </div>
</form>
<?php endif; ?>
<?php $departed = $departed ?? null; require __DIR__ . '/item-departed.php'; ?>
<?php $countHistory = $countHistory ?? []; require __DIR__ . '/count-history.php'; ?>
<script src="<?= View::asset('/assets/js/name-list.js') ?>" defer></script>
<script src="<?= View::asset('/assets/js/inventory-intake.js') ?>" defer></script>
