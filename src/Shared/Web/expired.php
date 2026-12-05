<?php

declare(strict_types=1);

use PerfectConsign\Shared\Http\View;

/** @var string $slug */
/** @var string $path */

// A form that sat open too long (or from before a sign-out) cannot be sent:
// its safety token no longer matches. Nothing was saved. One way forward:
// the store's dashboard when someone is signed in, otherwise sign in.
$home = is_string($slug ?? null) && preg_match('/\A[a-z][a-z0-9-]{0,62}\z/', $slug) === 1 ? $slug : '';
// The signup forms open again at their own address; nobody there has an
// account to sign in to yet.
$signup = $home === '' && is_string($path ?? null)
    && preg_match('#\A/signup(?:/verify/[A-Za-z0-9_-]{43})?\z#', $path) === 1 ? $path : '';
?>
<?php if ($home === ''): ?>
<div class="login-wrap">
    <div class="panel">
<?php endif; ?>
        <div class="card">
            <div class="card-head"><h1>This page sat open too long</h1></div>
            <div class="card-body grid" data-style-prop="gap:var(--space-4)">
                <p>For your safety, a page left open for a long time cannot be sent. Nothing was saved.</p>
                <?php if ($home !== ''): ?>
                    <p>Go back to the dashboard and do it again.</p>
                <?php elseif ($signup !== ''): ?>
                    <p>Open the form again and fill it in.</p>
                <?php else: ?>
                    <p>Sign in again, then do it again.</p>
                <?php endif; ?>
                <div class="row gap-3">
                    <?php if ($home !== ''): ?>
                        <a class="btn btn-primary" href="/<?= View::text($home) ?>/dashboard">Go to the dashboard</a>
                    <?php elseif ($signup !== ''): ?>
                        <a class="btn btn-primary" href="<?= View::text($signup) ?>">Start again</a>
                    <?php else: ?>
                        <a class="btn btn-primary" href="/">Sign in</a>
                    <?php endif; ?>
                </div>
            </div>
        </div>
<?php if ($home === ''): ?>
    </div>
</div>
<?php endif; ?>
