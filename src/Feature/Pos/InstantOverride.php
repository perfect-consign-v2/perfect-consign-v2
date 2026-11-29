<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Pos;

final class InstantOverride
{
    public function __construct(
        public readonly string $user = '',
        #[\SensitiveParameter] public readonly string $password = '',
    ) {
    }
}
