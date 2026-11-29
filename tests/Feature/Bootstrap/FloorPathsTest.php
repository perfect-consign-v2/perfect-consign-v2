<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Bootstrap;

use PerfectConsign\Bootstrap\FloorPaths;
use PHPUnit\Framework\TestCase;

final class FloorPathsTest extends TestCase
{
    private const ID = '01900000-0000-7000-8000-0000000000aa';

    public function testBuyingKeepingAndWriteOffsStayTheOwners(): void
    {
        self::assertTrue(FloorPaths::ownerOnly('/inventory/' . self::ID . '/buy', 'POST'));
        self::assertFalse(FloorPaths::ownerOnly('/inventory/' . self::ID . '/buy', 'GET'));
        self::assertTrue(FloorPaths::ownerOnly('/vendors/' . self::ID . '/close-out/keep', 'POST'));
        self::assertTrue(FloorPaths::ownerOnly('/vendors/' . self::ID . '/write-off', 'GET'));
        self::assertTrue(FloorPaths::ownerOnly('/consignors/' . self::ID . '/unclaimed/pay', 'POST'));
        self::assertFalse(FloorPaths::ownerOnly('/vendors/' . self::ID . '/close-out/count', 'POST'));
        self::assertTrue(FloorPaths::floorWrite('/vendors/' . self::ID . '/close-out/count'));
        self::assertTrue(FloorPaths::floorWrite('/inventory/' . self::ID . '/hold'));
    }

    public function testTheFloorWritesAManagerMayPostAreNamed(): void
    {
        foreach (['/inventory', '/inventory/labels', '/inventory/import', '/customers', '/wait-list', '/letters'] as $path) {
            self::assertTrue(FloorPaths::floorWrite($path), $path);
        }
        foreach ([
            '/inventory/' . self::ID,
            '/inventory/' . self::ID . '/delete',
            '/inventory/' . self::ID . '/dispose',
            '/inventory/' . self::ID . '/photo',
            '/customers/' . self::ID,
            '/wait-list/' . self::ID,
            '/wait-list/' . self::ID . '/delete',
            '/vendors/' . self::ID . '/customer-role',
            '/consignors/' . self::ID . '/customer-role',
        ] as $path) {
            self::assertTrue(FloorPaths::floorWrite($path), $path);
        }
    }

    public function testEveryOtherFloorPostIsATermsWrite(): void
    {
        foreach ([
            '/vendors',
            '/vendors/new',
            '/booths/' . self::ID . '/edit',
            '/inventory/' . self::ID . '/buy',
            '/inventory/' . self::ID . '/photo/extra',
            '/inventory/not-an-id',
            '/customers/' . self::ID . '/delete',
            '/wait-list/' . self::ID . '/edit',
            '/vendors/' . self::ID,
            '/booths/' . self::ID . '/customer-role',
            '/letters/' . self::ID,
            'inventory',
            '/inventory/',
        ] as $path) {
            self::assertFalse(FloorPaths::floorWrite($path), $path);
        }
    }

    public function testTheTermsFormsAreTheSellerBoothAndDealPages(): void
    {
        foreach (['/vendors/new', '/consignors/new', '/booths/new', '/offers/new'] as $path) {
            self::assertTrue(FloorPaths::termsForm($path), $path);
        }
        foreach ([
            '/vendors/' . self::ID . '/edit',
            '/consignors/' . self::ID . '/edit',
            '/booths/' . self::ID . '/edit',
            '/offers/' . self::ID,
        ] as $path) {
            self::assertTrue(FloorPaths::termsForm($path), $path);
        }
        foreach ([
            '/vendors',
            '/customers/new',
            '/inventory/new',
            '/vendors/' . self::ID,
            '/offers/' . self::ID . '/edit',
            '/customers/' . self::ID . '/edit',
            '/booths/short/edit',
            '/offers/new/extra',
        ] as $path) {
            self::assertFalse(FloorPaths::termsForm($path), $path);
        }
    }
}
