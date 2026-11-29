<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Shared\Http;

use PerfectConsign\Shared\Http\ServerUploadOrigin;
use PHPUnit\Framework\TestCase;

final class ServerUploadOriginTest extends TestCase
{
    public function testAFileAlreadyOnDiskIsNotAnUpload(): void
    {
        $origin = new ServerUploadOrigin();

        self::assertFalse($origin->uploaded(__FILE__));
        self::assertFalse($origin->uploaded(sys_get_temp_dir() . DIRECTORY_SEPARATOR . 'pc-not-uploaded.csv'));
    }
}
