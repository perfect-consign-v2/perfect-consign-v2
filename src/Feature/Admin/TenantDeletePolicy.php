<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Admin;

use PerfectConsign\Shared\Http\AppEnvironment;

final class TenantDeletePolicy
{
    /**
     * Only a local or test machine skips the second admin. A missing or
     * misspelled APP_ENV still asks for one.
     */
    public function requiresCountersign(): bool
    {
        return AppEnvironment::currentGuarded();
    }
}
