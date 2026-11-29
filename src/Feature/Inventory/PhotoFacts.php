<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Inventory;

use PerfectConsign\Shared\Http\UploadOrigin;

interface PhotoFacts extends UploadOrigin
{
    public function ini(string $key): string;
}
