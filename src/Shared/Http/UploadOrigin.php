<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Http;

/**
 * Says whether a path is a file this request uploaded. A form that reads an upload asks this
 * before it opens the path, so a request cannot point the server at a file already on disk.
 */
interface UploadOrigin
{
    public function uploaded(string $path): bool;
}
