<?php

declare(strict_types=1);

use PerfectConsign\Bootstrap\RoleGate;
use PerfectConsign\Feature\Vendor\VendorPreview;
use PerfectConsign\Shared\Http\View;

/** @var string $slug */
/** @var string $csrf */
/** @var string $base */
/** @var string|null $error */
/** @var list<array{id: string, name: string, scope: string, kind: string, threshold: int, deal_minor: int, funded_by: string, starts_on: string, ends_on: string, scope_label: string, ended: bool}> $offers */

// A vendor writes their own deals. On the staff list, deals are the owner's (terms.edit); a manager reads them.
$dealWrite = RoleGate::allows(
    is_string($actorRole ?? null) ? $actorRole : '',
    substr($base, strlen('/' . $slug)),
    'POST',
);
$scopeName = static function (string $scope, string $label): string {
    if ($scope === 'store') {
        return 'Whole store';
    }
    if ($scope === 'vendor') {
        return 'Vendor ' . $label;
    }

    return 'Item ' . $label;
};
$dealName = static function (string $kind, int $threshold, int $minor): string {
    $price = View::money($minor);
    if ($kind === 'unit_break') {
        return (string) $threshold . ' or more at ' . $price . ' each';
    }

    return (string) $threshold . ' for ' . $price;
};
$previewAs = is_string($previewAs ?? null) ? $previewAs : '';
$dealLink = static function (string $path) use ($previewAs): string {
    return VendorPreview::with($path, $previewAs);
};
?>
<div class="page-head">
    <div class="titles">
        <h1 class="h1">Deals</h1>
        <p class="muted">Buy a bunch for one price, or a lower price each once they buy enough. The sticker price does not change.</p>
    </div>
    <?php if ($dealWrite): ?>
    <a class="btn btn-primary" href="<?= View::text($dealLink($base . '/new')) ?>">New deal</a>
    <?php endif; ?>
</div>
<?php if ($offers === []): ?>
    <div class="card">
        <div class="empty">
            <p>No deals yet.</p>
        </div>
    </div>
<?php else: ?>
    <div class="table-wrap mt-6">
        <table class="table">
            <thead>
                <tr>
                    <th>Name</th>
                    <th>Applies to</th>
                    <th>Deal</th>
                    <th>Check uses</th>
                    <th>Dates</th>
                    <th></th>
                </tr>
            </thead>
            <tbody>
                <?php foreach ($offers as $offer): ?>
                    <tr>
                        <td>
                            <?php if ($dealWrite): ?>
                            <a href="<?= View::text($dealLink($base . '/' . $offer['id'])) ?>"><?= View::text($offer['name']) ?></a>
                            <?php else: ?>
                            <?= View::text($offer['name']) ?>
                            <?php endif; ?>
                            <?php if ($offer['ended']): ?><span class="badge">Ended</span><?php endif; ?>
                        </td>
                        <td><?= View::text($scopeName($offer['scope'], $offer['scope_label'])) ?></td>
                        <td><?= View::text($dealName($offer['kind'], $offer['threshold'], $offer['deal_minor'])) ?></td>
                        <td><?= View::text($offer['funded_by'] === 'store' ? 'Tag price' : 'Sale price') ?></td>
                        <td><?= View::text(View::date($offer['starts_on'])) ?><?php if ($offer['ends_on'] !== ''): ?> – <?= View::text(View::date($offer['ends_on'])) ?><?php endif; ?></td>
                        <td>
                            <?php if (!$offer['ended'] && $dealWrite): ?>
                                <form method="post" action="<?= View::text($dealLink($base . '/' . $offer['id'] . '/end')) ?>">
                                    <input type="hidden" name="csrf" value="<?= View::text($csrf) ?>">
                                    <button class="btn btn-sm" type="submit">End</button>
                                </form>
                            <?php endif; ?>
                        </td>
                    </tr>
                <?php endforeach; ?>
            </tbody>
        </table>
    </div>
<?php endif; ?>
