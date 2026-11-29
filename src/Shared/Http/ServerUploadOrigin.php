<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Http;

final class ServerUploadOrigin implements UploadOrigin
{
    public function uploaded(string $path): bool
    {
        return is_uploaded_file($path);
    }
}
