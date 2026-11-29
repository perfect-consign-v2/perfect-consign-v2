<?php

declare(strict_types=1);

use PerfectConsign\Bootstrap\Permission;
use PerfectConsign\Shared\Http\View;
use PerfectConsign\Shared\Web\ListTable;

/** @var string $slug */
/** @var string $csrf */
/** @var string $query */
/** @var string $standing */
/** @var string $visibility */
/** @var int $activeCount */
/** @var int $inactiveCount */
/** @var int $mallTotal */
/** @var array{available: int, occupied: int, ending: int, incoming: int} $counts */
/** @var string $confirm */
/** @var int $total */
/** @var list<array{id: string, code: string, name: string, location: ?string, width: int, depth: int, status: string, status_label: string, vendor_id: ?string, vendor_name: ?string, status_tip: ?string, incoming_vendor_id: ?string, incoming_vendor_code: ?string, incoming_tip: ?string, rent_minor: ?int, open_minor: ?int, placed: bool, deletable: bool}> $booths */

$blank = '—';
// A booth's rent and whether it is offered are the owner's (terms.edit). A manager reads this list.
$ownerTerms = Permission::allows(is_string($actorRole ?? null) ? $actorRole : '', 'terms.edit');
$list = '/' . $slug . '/booths';
$sellerPrefix = is_string($sellerPrefix ?? null) && $sellerPrefix !== '' ? $sellerPrefix : 'vendors';
$sellerBase = '/' . $slug . '/' . $sellerPrefix;
$listKeep = [];
if ($visibility === 'inactive') {
    $listKeep['visibility'] = 'inactive';
}
if ($query !== '') {
    $listKeep['q'] = $query;
}
$allHref = $list . ($listKeep === [] ? '' : '?' . http_build_query($listKeep));
$emptyNote = $query !== '' || $standing !== ''
    ? 'No booths match.'
    : ($visibility === 'inactive' ? 'No inactive booths.' : 'No active booths.');
$legend = [
    'available' => 'Available',
    'occupied' => 'Occupied',
    'ending' => 'Ending',
    'incoming' => 'Incoming',
];
?>
<div class="page-head">
    <div class="titles">
        <h1 class="h1">Booths</h1>
        <p class="muted">Who holds each booth, what it costs, and whether it sits on the map.</p>
    </div>
    <?php if ($ownerTerms): ?>
    <a class="btn btn-primary" href="/<?= View::text($slug) ?>/booths/new"><svg aria-hidden="true"><use href="#i-plus"></use></svg> New booth</a>
    <?php endif; ?>
</div>

<?php if ($mallTotal === 0): ?>
    <div class="card">
        <div class="empty">
            <svg aria-hidden="true"><use href="#i-booth"></use></svg>
            <p>No booths yet.</p>
        </div>
    </div>
<?php else: ?>
    <div class="list-show mt-6">
        <p class="muted">Show</p>
        <div class="segmented" role="navigation" aria-label="Show">
            <?php
            $activeParams = $query !== '' ? ['q' => $query] : [];
            $activeHref = $list . ($activeParams === [] ? '' : '?' . http_build_query($activeParams));
            $inactiveParams = ['visibility' => 'inactive'];
            if ($query !== '') {
                $inactiveParams['q'] = $query;
            }
            $inactiveHref = $list . '?' . http_build_query($inactiveParams);
            ?>
            <a class="seg-btn<?= $visibility === 'active' ? ' is-selected' : '' ?>" href="<?= View::text($activeHref) ?>"<?= $visibility === 'active' ? ' aria-current="page"' : '' ?>>Active (<?= View::text($activeCount) ?>)</a>
            <a class="seg-btn<?= $visibility === 'inactive' ? ' is-selected' : '' ?>" href="<?= View::text($inactiveHref) ?>"<?= $visibility === 'inactive' ? ' aria-current="page"' : '' ?>>Inactive (<?= View::text($inactiveCount) ?>)</a>
        </div>
    </div>
    <p class="occupancy-summary mt-4" aria-label="Booth standing">
        <a class="occupancy-pill all" href="<?= View::text($allHref) ?>"<?= $standing === '' && $query === '' ? ' aria-current="page"' : '' ?>>All (<?= View::text($total) ?>)</a>
        <?php foreach ($legend as $status => $label): ?>
            <?php
            $count = $counts[$status];
            $text = $label . ' (' . $count . ')';
            $params = $listKeep;
            if ($standing !== $status && $count > 0) {
                $params['standing'] = $status;
            }
            $href = $list . ($params === [] ? '' : '?' . http_build_query($params));
            ?>
            <?php if ($count < 1): ?>
                <span class="occupancy-pill <?= View::text($status) ?>"><?= View::text($text) ?></span>
            <?php else: ?>
                <a class="occupancy-pill <?= View::text($status) ?>" href="<?= View::text($href) ?>"<?= $standing === $status ? ' aria-current="page"' : '' ?>><?= View::text($text) ?></a>
            <?php endif; ?>
        <?php endforeach; ?>
    </p>

    <div class="card table-wrap list-dt-wrap mt-4">
        <?php if ($booths === []): ?>
            <div class="empty"><p><?= View::text($emptyNote) ?></p></div>
        <?php else: ?>
            <?php
            ListTable::open(['id' => 'booths', 'export' => 'booths']);
            ListTable::head([
                ['label' => 'Custom ID'],
                ['label' => 'Name'],
                ['label' => 'Location'],
                ['label' => 'Size'],
                ['label' => 'Status'],
                ['label' => 'Vendor'],
                ['label' => 'Monthly rent', 'sort' => 'num'],
                ['label' => 'Open rent', 'sort' => 'num'],
                ['label' => 'Map'],
                ['label' => '', 'actions' => true],
            ]);
            ?>
                <tbody>
                <?php foreach ($booths as $booth): ?>
                    <?php
                    $keep = $listKeep;
                    if ($standing !== '') {
                        $keep['standing'] = $standing;
                    }
                    $cancel = $list;
                    if ($keep !== []) {
                        $cancel .= '?' . http_build_query($keep);
                    }
                    $ask = $keep;
                    $ask['confirm'] = $booth['id'];
                    $delete = $list . '?' . http_build_query($ask);
                    ?>
                    <tr id="booth-<?= View::text($booth['id']) ?>">
                        <?php if ($ownerTerms): ?>
                        <td><a class="strong" href="/<?= View::text($slug) ?>/booths/<?= View::text($booth['id']) ?>/edit"><?= View::text($booth['code']) ?></a></td>
                        <?php else: ?>
                        <td class="strong"><?= View::text($booth['code']) ?></td>
                        <?php endif; ?>
                        <td><?= View::text($booth['name']) ?></td>
                        <td>
                            <?php if (($booth['location'] ?? '') === ''): ?>
                                <span class="muted"><?= $blank ?></span>
                            <?php else: ?>
                                <?= View::text($booth['location']) ?>
                            <?php endif; ?>
                        </td>
                        <td class="tnum"><?= View::text($booth['width']) ?> × <?= View::text($booth['depth']) ?> ft</td>
                        <td>
                            <?php
                            $statusTip = is_string($booth['status_tip'] ?? null) ? $booth['status_tip'] : null;
                            $statusAttrs = $statusTip === null || $statusTip === ''
                                ? ''
                                : ' data-tip="' . View::text($statusTip) . '" aria-label="' . View::text($booth['status_label'] . ': ' . $statusTip) . '"';
                            ?>
                            <?php if ($booth['status'] === 'incoming' && $booth['vendor_id'] !== null): ?>
                                <a class="occupancy-pill incoming" href="<?= View::text($sellerBase) ?>/<?= View::text($booth['vendor_id']) ?>"<?= $statusAttrs ?>><?= View::text($booth['status_label']) ?></a>
                            <?php else: ?>
                                <span class="occupancy-pill <?= View::text($booth['status']) ?>"<?= $statusAttrs ?>><?= View::text($booth['status_label']) ?></span>
                            <?php endif; ?>
                            <?php if ($booth['incoming_vendor_id'] !== null && $booth['incoming_vendor_code'] !== null): ?>
                                <?php
                                $incomingTip = is_string($booth['incoming_tip'] ?? null) ? $booth['incoming_tip'] : null;
                                $incomingAttrs = $incomingTip === null || $incomingTip === ''
                                    ? ''
                                    : ' data-tip="' . View::text($incomingTip) . '" aria-label="Incoming: ' . View::text($incomingTip) . '"';
                                ?>
                                <a class="occupancy-pill incoming" href="<?= View::text($sellerBase) ?>/<?= View::text($booth['incoming_vendor_id']) ?>"<?= $incomingAttrs ?>>Incoming (<?= View::text($booth['incoming_vendor_code']) ?>)</a>
                            <?php endif; ?>
                        </td>
                        <td>
                            <?php if ($booth['vendor_id'] === null || $booth['vendor_name'] === null): ?>
                                <span class="muted"><?= $blank ?></span>
                            <?php else: ?>
                                <a class="strong" href="<?= View::text($sellerBase) ?>/<?= View::text($booth['vendor_id']) ?>"><?= View::text($booth['vendor_name']) ?></a>
                            <?php endif; ?>
                        </td>
                        <td class="num"><?= $booth['rent_minor'] === null ? $blank : View::text(View::money($booth['rent_minor'])) ?></td>
                        <td class="num"><?= $booth['open_minor'] === null ? $blank : View::text(View::money($booth['open_minor'])) ?></td>
                        <td>
                            <?php if ($booth['placed']): ?>
                                <a href="/<?= View::text($slug) ?>/map#booth-<?= View::text($booth['id']) ?>">On the map</a>
                            <?php else: ?>
                                <span class="muted">Not on the map</span>
                            <?php endif; ?>
                        </td>
                        <td class="row gap-2">
                            <?php if ($ownerTerms): ?>
                            <a class="btn btn-sm btn-ghost" href="/<?= View::text($slug) ?>/booths/<?= View::text($booth['id']) ?>/edit"><svg aria-hidden="true"><use href="#i-edit"></use></svg> Edit</a>
                            <?php if ($visibility === 'inactive'): ?>
                                <form class="row" method="post" action="/<?= View::text($slug) ?>/booths/<?= View::text($booth['id']) ?>/active">
                                    <input type="hidden" name="csrf" value="<?= View::text($csrf) ?>">
                                    <input type="hidden" name="active" value="1">
                                    <button class="btn btn-sm" type="submit">Make active</button>
                                </form>
                            <?php elseif ($booth['status'] === 'available'): ?>
                                <form class="row" method="post" action="/<?= View::text($slug) ?>/booths/<?= View::text($booth['id']) ?>/active">
                                    <input type="hidden" name="csrf" value="<?= View::text($csrf) ?>">
                                    <input type="hidden" name="active" value="0">
                                    <button class="btn btn-sm" type="submit">Make inactive</button>
                                </form>
                            <?php endif; ?>
                            <?php if ($confirm === $booth['id']): ?>
                                <span>Delete this booth?</span>
                                <a class="btn btn-sm btn-ghost" href="<?= View::text($cancel) ?>">Cancel</a>
                                <form method="post" action="/<?= View::text($slug) ?>/booths/<?= View::text($booth['id']) ?>/delete<?= $visibility === 'inactive' ? '?visibility=inactive' : '' ?>">
                                    <input type="hidden" name="csrf" value="<?= View::text($csrf) ?>">
                                    <button class="btn btn-sm" type="submit"><svg aria-hidden="true"><use href="#i-trash"></use></svg> Delete</button>
                                </form>
                            <?php elseif ($booth['deletable']): ?>
                                <a class="btn btn-sm" href="<?= View::text($delete) ?>"><svg aria-hidden="true"><use href="#i-trash"></use></svg> Delete</a>
                            <?php endif; ?>
                            <?php endif; ?>
                        </td>
                    </tr>
                <?php endforeach; ?>
                </tbody>
            </table>
        <?php endif; ?>
    </div>
    <?php ListTable::assets(); ?>
<?php endif; ?>
