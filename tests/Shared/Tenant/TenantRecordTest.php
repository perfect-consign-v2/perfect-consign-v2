<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Shared\Tenant;

use InvalidArgumentException;
use PerfectConsign\Shared\Tenant\TenantRecord;
use PHPUnit\Framework\TestCase;

final class TenantRecordTest extends TestCase
{
    public function testEveryStorePostsAsTheRoleNamedForItsSchema(): void
    {
        self::assertSame(
            'poster_00000000000000000000000000000000',
            TenantRecord::roleFor('tenant_00000000000000000000000000000000')
        );
        $this->expectException(InvalidArgumentException::class);
        $this->expectExceptionMessage('schema name is not a tenant schema');
        TenantRecord::roleFor('public');
    }
}
