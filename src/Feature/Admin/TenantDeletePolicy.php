<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Admin;

use PerfectConsign\Shared\Http\AppEnvironment;

final class TenantDeletePolicy
{
    public function requiresCountersign(): bool
    {
        return AppEnvironment::currentProductionLike();
    }
}
