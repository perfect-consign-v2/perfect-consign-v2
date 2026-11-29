<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Staff;

use PerfectConsign\Bootstrap\Permission;
use PHPUnit\Framework\TestCase;

final class PermissionTest extends TestCase
{
    public function testTheOwnerCanWaiveAndACashierCanPost(): void
    {
        self::assertTrue(Permission::allows('owner', 'rent.waive'));
        self::assertTrue(Permission::allows('cashier', 'sale.post'));
        self::assertTrue(Permission::allows('cashier', 'sale.void'));
        self::assertFalse(Permission::allows('cashier', 'rent.waive'));
        self::assertFalse(Permission::allows('cashier', 'settings.edit'));
        self::assertTrue(Permission::allows('books', 'report.read'));
        self::assertFalse(Permission::allows('books', 'sale.post'));
        self::assertFalse(Permission::allows('cashier', 'report.read'));
        self::assertFalse(Permission::allows('vendor', 'sale.post'));
        self::assertTrue(Permission::allows('manager', 'sale.post'));
        self::assertTrue(Permission::allows('manager', 'report.read'));
        self::assertFalse(Permission::allows('manager', 'settings.edit'));
        self::assertFalse(Permission::allows('manager', 'payout.disburse'));
        self::assertFalse(Permission::allows('supervisor', 'sale.post'));
        self::assertContains('sale.discount', Permission::VERBS);
        self::assertTrue(Permission::allows('manager', 'floor.edit'));
        self::assertFalse(Permission::allows('manager', 'terms.edit'));
        self::assertFalse(Permission::allows('manager', 'item.buy'));
        self::assertTrue(Permission::allows('owner', 'terms.edit'));
        self::assertTrue(Permission::allows('owner', 'item.buy'));
        self::assertFalse(Permission::allows('cashier', 'floor.edit'));
        self::assertFalse(Permission::allows('owner', 'not.a.verb'));
    }
}
