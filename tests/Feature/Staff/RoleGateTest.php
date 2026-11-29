<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Staff;

use PerfectConsign\Bootstrap\RoleGate;
use PHPUnit\Framework\TestCase;

final class RoleGateTest extends TestCase
{
    public function testACashierCanSellTakeRentAndCloseTheDrawer(): void
    {
        self::assertTrue(RoleGate::allows('cashier', '/pos', 'GET'));
        self::assertTrue(RoleGate::allows('cashier', '/pos/pay', 'POST'));
        self::assertTrue(RoleGate::allows('cashier', '/rent', 'GET'));
        self::assertTrue(RoleGate::allows('cashier', '/rent/collect', 'GET'));
        self::assertTrue(RoleGate::allows('cashier', '/rent/payment', 'POST'));
        self::assertTrue(RoleGate::allows('cashier', '/registers/01900000-0000-7000-8000-000000000d10/close', 'POST'));
        self::assertTrue(RoleGate::allows('cashier', '/registers/01900000-0000-7000-8000-000000000d10/open', 'POST'));
        self::assertTrue(RoleGate::allows('cashier', '/password', 'GET'));
        self::assertTrue(RoleGate::allows('cashier', '/password', 'POST'));
        self::assertTrue(RoleGate::allows('cashier', '/password/email', 'POST'));
        self::assertFalse(RoleGate::allows('cashier', '/staff', 'POST'));
    }

    public function testACashierIsRefusedFromBooksSettingsAndPayouts(): void
    {
        self::assertFalse(RoleGate::allows('cashier', '/book', 'GET'));
        self::assertFalse(RoleGate::allows('cashier', '/settings', 'GET'));
        self::assertFalse(RoleGate::allows('cashier', '/company', 'GET'));
        self::assertFalse(RoleGate::allows('cashier', '/company', 'POST'));
        self::assertFalse(RoleGate::allows('cashier', '/payouts/undo', 'POST'));
        self::assertFalse(RoleGate::allows('cashier', '/close', 'GET'));
        self::assertFalse(RoleGate::allows('cashier', '/rent/charge', 'POST'));
        self::assertFalse(RoleGate::allows('cashier', '/rent/late-fee', 'POST'));
        self::assertFalse(RoleGate::allows('cashier', '/rent/late-fees', 'POST'));
        self::assertFalse(RoleGate::allows('cashier', '/reports', 'GET'));
        self::assertFalse(RoleGate::allows('cashier', '/registers/new', 'GET'));
        self::assertFalse(RoleGate::allows('cashier', '/registers', 'POST'));
        self::assertFalse(RoleGate::allows('cashier', '/inventory/01900000-0000-7000-8000-000000000d10/buy', 'POST'));
        self::assertFalse(RoleGate::allows('cashier', '/inventory', 'GET'));
        self::assertFalse(RoleGate::allows('cashier', '/inventory/rows', 'GET'));
        self::assertFalse(RoleGate::allows('cashier', '/inventory', 'POST'));
        self::assertFalse(RoleGate::allows('books', '/inventory/rows', 'GET'));
    }

    public function testItemNameListsAreOpenToTheRegisterAndTheVendorForm(): void
    {
        foreach (['brands', 'colors', 'categories', 'sizes', 'conditions', 'departments'] as $catalog) {
            self::assertTrue(RoleGate::allows('cashier', '/inventory/' . $catalog . '.json', 'GET'));
            self::assertTrue(RoleGate::allows('cashier', '/inventory/' . $catalog, 'POST'));
            self::assertTrue(RoleGate::allows('vendor', '/inventory/' . $catalog . '.json', 'GET'));
            self::assertTrue(RoleGate::allows('vendor', '/inventory/' . $catalog, 'POST'));
            self::assertFalse(RoleGate::allows('cashier', '/inventory/' . $catalog, 'GET'));
            self::assertFalse(RoleGate::allows('vendor', '/inventory/' . $catalog, 'GET'));
            self::assertFalse(RoleGate::allows('vendor', '/inventory/' . $catalog . '.json', 'POST'));
            self::assertFalse(RoleGate::allows('books', '/inventory/' . $catalog . '.json', 'GET'));
            self::assertFalse(RoleGate::allows('books', '/inventory/' . $catalog, 'POST'));
        }
        self::assertTrue(RoleGate::allows('cashier', '/inventory/vendors.json', 'GET'));
        self::assertTrue(RoleGate::allows('cashier', '/inventory/consignors.json', 'GET'));
        self::assertFalse(RoleGate::allows('vendor', '/inventory/vendors.json', 'GET'));
        self::assertFalse(RoleGate::allows('vendor', '/inventory/consignors.json', 'GET'));
        self::assertFalse(RoleGate::allows('vendor', '/inventory', 'GET'));
        self::assertFalse(RoleGate::allows('vendor', '/brands', 'GET'));
        self::assertFalse(RoleGate::allows('cashier', '/brands', 'POST'));
    }

    public function testAVendorSeesOnlyTheirOwnPage(): void
    {
        self::assertTrue(RoleGate::allows('vendor', '/vendor', 'GET'));
        self::assertTrue(RoleGate::allows('vendor', '/vendor/labels', 'POST'));
        self::assertTrue(RoleGate::allows('vendor', '/vendor/sales', 'GET'));
        self::assertTrue(RoleGate::allows('vendor', '/vendor/inventory', 'GET'));
        self::assertTrue(RoleGate::allows('vendor', '/vendor/inventory/rows', 'GET'));
        self::assertFalse(RoleGate::allows('vendor', '/inventory/rows', 'GET'));
        self::assertTrue(RoleGate::allows('vendor', '/vendor/inventory/new', 'GET'));
        self::assertTrue(RoleGate::allows('vendor', '/vendor/inventory/new', 'POST'));
        $item = '/vendor/inventory/01900000-0000-7000-8000-000000000d10';
        self::assertTrue(RoleGate::allows('vendor', $item . '/edit', 'GET'));
        self::assertTrue(RoleGate::allows('vendor', $item, 'POST'));
        self::assertTrue(RoleGate::allows('vendor', $item . '/delete', 'POST'));
        self::assertFalse(RoleGate::allows('vendor', $item . '/buy', 'POST'));
        self::assertFalse(RoleGate::allows('cashier', '/vendor/inventory/new', 'GET'));
        self::assertTrue(RoleGate::allows('vendor', '/vendor/offers', 'GET'));
        self::assertTrue(RoleGate::allows('vendor', '/vendor/offers/new', 'GET'));
        self::assertTrue(RoleGate::allows('vendor', '/vendor/offers/items.json', 'GET'));
        self::assertFalse(RoleGate::allows('cashier', '/vendor/offers/items.json', 'GET'));
        self::assertFalse(RoleGate::allows('cashier', '/offers', 'GET'));
        self::assertFalse(RoleGate::allows('vendor', '/offers', 'GET'));
        self::assertTrue(RoleGate::allows('vendor', '/vendor/checks/01900000-0000-7000-8000-000000000d10', 'GET'));
        self::assertTrue(RoleGate::allows('vendor', '/password', 'GET'));
        self::assertTrue(RoleGate::allows('vendor', '/password', 'POST'));
        self::assertTrue(RoleGate::allows('vendor', '/password/email', 'POST'));
        self::assertFalse(RoleGate::allows('vendor', '/company', 'GET'));
        self::assertFalse(RoleGate::allows('vendor', '/pos', 'GET'));
        self::assertFalse(RoleGate::allows('vendor', '/book', 'GET'));
        self::assertFalse(RoleGate::allows('vendor', '/vendors/01900000-0000-7000-8000-000000000d10', 'GET'));
        $photo = '/inventory/01900000-0000-7000-8000-000000000d10/photo';
        self::assertTrue(RoleGate::allows('vendor', $photo, 'GET'));
        self::assertFalse(RoleGate::allows('vendor', $photo, 'POST'));
    }

    public function testABooksLoginReadsTheBooksAndMaySignOut(): void
    {
        self::assertTrue(RoleGate::allows('books', '/sales', 'GET'));
        self::assertTrue(RoleGate::allows('books', '/month', 'GET'));
        self::assertTrue(RoleGate::allows('books', '/rent', 'GET'));
        self::assertTrue(RoleGate::allows('books', '/payouts', 'GET'));
        self::assertTrue(RoleGate::allows('books', '/payouts/past', 'GET'));
        self::assertTrue(RoleGate::allows('books', '/journals', 'GET'));
        self::assertTrue(RoleGate::allows('books', '/activity', 'GET'));
        self::assertTrue(RoleGate::allows('books', '/activity.csv', 'GET'));
        self::assertFalse(RoleGate::allows('books', '/activity', 'POST'));
        self::assertTrue(RoleGate::allows('books', '/journals/01900000-0000-7000-8000-000000000d10', 'GET'));
        self::assertTrue(RoleGate::allows('books', '/rent/receipt/01900000-0000-7000-8000-000000000d10', 'GET'));
        self::assertTrue(RoleGate::allows('books', '/pos/receipt/01900000-0000-7000-8000-000000000d10', 'GET'));
        self::assertTrue(RoleGate::allows('books', '/dashboard', 'GET'));
        self::assertTrue(RoleGate::allows('books', '/reports', 'GET'));
        self::assertTrue(RoleGate::allows('books', '/reports/sales.csv', 'GET'));
        self::assertFalse(RoleGate::allows('books', '/reports/side-effect', 'GET'));
        self::assertFalse(RoleGate::allows('supervisor', '/sales', 'GET'));
        self::assertFalse(RoleGate::allows('books', '/reports', 'POST'));
        self::assertTrue(RoleGate::allows('books', '/password', 'GET'));
        self::assertTrue(RoleGate::allows('books', '/logout', 'POST'));
        self::assertTrue(RoleGate::allows('books', '/logout/confirm', 'POST'));
        self::assertTrue(RoleGate::allows('books', '/password', 'POST'));
        self::assertTrue(RoleGate::allows('books', '/password/email', 'POST'));
        self::assertFalse(RoleGate::allows('books', '/pos', 'GET'));
        self::assertFalse(RoleGate::allows('books', '/staff', 'PUT'));
        self::assertFalse(RoleGate::allows('books', '/settings', 'GET'));
        self::assertFalse(RoleGate::allows('books', '/inventory/01900000-0000-7000-8000-000000000d10/buy', 'POST'));
        self::assertFalse(RoleGate::allows('', '/sales', 'GET'));
    }

    public function testAManagerRunsTheFloorAndReadsMoney(): void
    {
        self::assertTrue(RoleGate::allows('manager', '/pos', 'GET'));
        self::assertTrue(RoleGate::allows('manager', '/pos/pay', 'POST'));
        self::assertTrue(RoleGate::allows('manager', '/rent/payment', 'POST'));
        self::assertTrue(RoleGate::allows('manager', '/parties', 'GET'));
        self::assertTrue(RoleGate::allows('manager', '/parties/rows', 'GET'));
        self::assertFalse(RoleGate::allows('cashier', '/parties/rows', 'GET'));
        self::assertFalse(RoleGate::allows('books', '/parties/rows', 'GET'));
        self::assertTrue(RoleGate::allows('manager', '/vendors/01900000-0000-7000-8000-000000000d10', 'GET'));
        self::assertTrue(RoleGate::allows('manager', '/consignors', 'GET'));
        self::assertTrue(RoleGate::allows('manager', '/consignors/01900000-0000-7000-8000-000000000d10', 'GET'));
        self::assertTrue(RoleGate::allows('manager', '/inventory', 'GET'));
        self::assertTrue(RoleGate::allows('manager', '/inventory/rows', 'GET'));
        self::assertTrue(RoleGate::allows('manager', '/inventory', 'POST'));
        self::assertTrue(RoleGate::allows('manager', '/inventory/01900000-0000-7000-8000-000000000d10/dispose', 'POST'));
        self::assertFalse(RoleGate::allows('manager', '/inventory/01900000-0000-7000-8000-000000000d10/buy', 'POST'));
        self::assertTrue(RoleGate::allows('owner', '/inventory/01900000-0000-7000-8000-000000000d10/buy', 'POST'));
        self::assertTrue(RoleGate::allows('manager', '/booths', 'GET'));
        self::assertTrue(RoleGate::allows('manager', '/customers', 'GET'));
        self::assertTrue(RoleGate::allows('manager', '/customers/new', 'GET'));
        self::assertTrue(RoleGate::allows('manager', '/customers', 'POST'));
        self::assertTrue(RoleGate::allows('manager', '/offers', 'GET'));
        self::assertTrue(RoleGate::allows('manager', '/letters', 'POST'));
        self::assertTrue(RoleGate::allows('manager', '/month', 'GET'));
        self::assertTrue(RoleGate::allows('manager', '/payouts', 'GET'));
        self::assertTrue(RoleGate::allows('manager', '/reports', 'GET'));
        self::assertTrue(RoleGate::allows('manager', '/journals', 'GET'));
        self::assertTrue(RoleGate::allows('manager', '/activity', 'GET'));
        self::assertTrue(RoleGate::allows('manager', '/activity.csv', 'GET'));
        self::assertFalse(RoleGate::allows('cashier', '/activity', 'GET'));
        self::assertFalse(RoleGate::allows('vendor', '/activity', 'GET'));
        self::assertFalse(RoleGate::allows('cashier', '/activity.csv', 'GET'));
        self::assertFalse(RoleGate::allows('vendor', '/activity.csv', 'GET'));
        self::assertFalse(RoleGate::allows('manager', '/payouts', 'POST'));
        self::assertFalse(RoleGate::allows('manager', '/settings', 'GET'));
        self::assertFalse(RoleGate::allows('manager', '/settings/money', 'GET'));
        self::assertFalse(RoleGate::allows('manager', '/company', 'GET'));
        self::assertFalse(RoleGate::allows('manager', '/staff', 'GET'));
        self::assertFalse(RoleGate::allows('manager', '/export', 'GET'));
        self::assertFalse(RoleGate::allows('manager', '/close', 'GET'));
        self::assertFalse(RoleGate::allows('manager', '/adjustment', 'GET'));
        self::assertFalse(RoleGate::allows('manager', '/rent/charge', 'POST'));
        self::assertFalse(RoleGate::allows('manager', '/registers/new', 'GET'));
        self::assertFalse(RoleGate::allows('manager', '/registers', 'POST'));
    }

    public function testAManagerPostsOnlyTheFloorAllowlistAndNeverMoneyTerms(): void
    {
        $id = '01900000-0000-7000-8000-000000000d10';
        foreach ([
            '/inventory',
            '/inventory/' . $id,
            '/inventory/' . $id . '/delete',
            '/inventory/' . $id . '/dispose',
            '/inventory/' . $id . '/photo',
            '/inventory/labels',
            '/inventory/import',
            '/inventory/brands',
            '/customers',
            '/customers/' . $id,
            '/wait-list',
            '/wait-list/' . $id,
            '/wait-list/' . $id . '/delete',
            '/letters',
            '/vendors/' . $id . '/customer-role',
            '/consignors/' . $id . '/customer-role',
        ] as $allowed) {
            self::assertTrue(RoleGate::allows('manager', $allowed, 'POST'), $allowed);
        }
        foreach ([
            '/vendors',
            '/consignors',
            '/vendors/' . $id,
            '/consignors/' . $id,
            '/vendors/' . $id . '/standing',
            '/vendors/' . $id . '/delete',
            '/vendors/' . $id . '/sign-in',
            '/consignors/' . $id . '/sign-in',
            '/booths',
            '/booths/' . $id,
            '/booths/' . $id . '/active',
            '/booths/' . $id . '/delete',
            '/offers',
            '/offers/' . $id,
            '/offers/' . $id . '/end',
            '/customers/' . $id . '/vendor-role',
            '/customers/' . $id . '/consignors-role',
            '/inventory/' . $id . '/buy',
            '/parties/' . $id,
            '/inventory/' . $id . '/edit',
        ] as $refused) {
            self::assertFalse(RoleGate::allows('manager', $refused, 'POST'), $refused);
            self::assertTrue(RoleGate::allows('owner', $refused, 'POST'), $refused);
        }
        foreach (['/vendors/new', '/consignors/new', '/vendors/' . $id . '/edit', '/booths/new', '/booths/' . $id . '/edit', '/offers/new', '/offers/' . $id] as $form) {
            self::assertFalse(RoleGate::allows('manager', $form, 'GET'), $form);
        }
        self::assertTrue(RoleGate::allows('manager', '/vendors/' . $id, 'GET'));
        self::assertTrue(RoleGate::allows('manager', '/inventory/' . $id . '/edit', 'GET'));
        self::assertTrue(RoleGate::allows('manager', '/inventory/expired', 'GET'));
        self::assertFalse(RoleGate::allows('manager', '/inventory/' . $id, 'PUT'));
        self::assertFalse(RoleGate::allows('manager', '/vendors/' . $id, 'DELETE'));
    }
}
