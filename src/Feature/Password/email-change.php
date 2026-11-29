<?php

declare(strict_types=1);

use PerfectConsign\Shared\Http\View;

/** @var string $slug */
/** @var string $csrf */
/** @var string $token */
/** @var ?string $pendingEmail */
?>
<div class="page-head">
    <div class="titles">
        <h1 class="h1">Confirm sign-in email</h1>
    </div>
</div>
<div class="card">
    <?php if ($pendingEmail !== null): ?>
        <form class="card-body stack" method="post" action="/<?= View::text($slug) ?>/email-change/<?= View::text($token) ?>">
            <input type="hidden" name="csrf" value="<?= View::text($csrf) ?>">
            <p>Use <strong><?= View::text($pendingEmail) ?></strong> as your sign-in email. Every browser signed in to this account signs out, and you sign in again with the new email.</p>
            <p><button class="btn btn-primary" type="submit">Use this email</button></p>
        </form>
    <?php else: ?>
        <div class="card-body stack">
            <p><a href="/<?= View::text($slug) ?>/password">Ask for the change again</a></p>
        </div>
    <?php endif; ?>
</div>
