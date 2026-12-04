<?php

declare(strict_types=1);

use PerfectConsign\Shared\Http\View;

/** @var string $slug */
/** @var bool $ownerOnly */
/** @var list<array{address: string, subject: string, at: string}> $held */

?>
<div class="page-head">
    <div class="titles">
        <h1 class="h1">Settings</h1>
        <p class="muted">Where this store's email goes.</p>
    </div>
</div>
<?php $settingsPart = 'mail'; require __DIR__ . '/settings-tabs.php'; ?>

<div class="card mt-6">
    <div class="card-head"><div class="h3">Who gets this store's email</div></div>
    <div class="card-body stack">
        <?php if ($ownerOnly): ?>
            <p>For now, this store's email goes only to you. Email to vendors, customers and anyone else is not sent. It is listed below so you can see what would have gone out.</p>
            <p class="muted text-sm">This is set while your store is moving to Perfect Consign. Ask Perfect Consign when you want your vendors and customers to get email.</p>
        <?php else: ?>
            <p>This store's email goes out to everyone it is meant for.</p>
        <?php endif; ?>
    </div>
</div>

<?php if ($held !== []): ?>
    <div class="card mt-6">
        <div class="card-head"><div class="h3">Email that was not sent</div></div>
        <div class="card-body">
            <p class="muted text-sm">Newest first. Only who it was for and what it was about are kept.</p>
            <table class="table">
                <thead>
                    <tr><th scope="col">When</th><th scope="col">To</th><th scope="col">About</th></tr>
                </thead>
                <tbody>
                    <?php foreach ($held as $mail): ?>
                        <tr>
                            <td><?= View::text($mail['at']) ?></td>
                            <td><?= View::text($mail['address']) ?></td>
                            <td><?= View::text($mail['subject']) ?></td>
                        </tr>
                    <?php endforeach; ?>
                </tbody>
            </table>
        </div>
    </div>
<?php elseif ($ownerOnly): ?>
    <p class="muted mt-4">No email has been held yet.</p>
<?php endif; ?>
