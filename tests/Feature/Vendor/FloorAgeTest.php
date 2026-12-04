<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Vendor;

use PerfectConsign\Feature\Vendor\FloorAge;
use PerfectConsign\Shared\Database\Statements;
use PHPUnit\Framework\TestCase;

/**
 * FloorAge only reads item_floor_ages and item_age_bands; the counting and
 * the bands themselves are proved by sql/prove_item_age.sql.
 */
final class FloorAgeTest extends TestCase
{
    public function testItAsksForTheListedItemsAndKeysThemById(): void
    {
        $asked = [];
        $statements = $this->createStub(Statements::class);
        $statements->method('bound')->willReturnCallback(static function (string $sql, array $params) use (&$asked): array {
            $asked[] = [$sql, $params];

            return [
                ['item_id' => '01900000-0000-7000-8000-0000000000a1', 'days_on_floor' => '12', 'age_band' => 0],
                ['item_id' => '01900000-0000-7000-8000-0000000000a2', 'days_on_floor' => null, 'age_band' => null],
            ];
        });

        $ages = (new FloorAge($statements))->of(['01900000-0000-7000-8000-0000000000a1', 'not-an-id', '01900000-0000-7000-8000-0000000000a2']);

        self::assertSame(['days' => 12, 'band' => 0], $ages['01900000-0000-7000-8000-0000000000a1']);
        self::assertSame(['days' => null, 'band' => null], $ages['01900000-0000-7000-8000-0000000000a2']);
        self::assertSame(
            [['SELECT item_id::text AS item_id, days_on_floor, age_band FROM item_floor_ages(?::uuid[])', ['{01900000-0000-7000-8000-0000000000a1,01900000-0000-7000-8000-0000000000a2}']]],
            $asked
        );
        self::assertSame([], (new FloorAge($statements))->of(['not-an-id']));
    }

    public function testTheLegendIsWrittenFromTheBands(): void
    {
        $statements = $this->createStub(Statements::class);
        $statements->method('bound')->willReturn([
            ['band' => 0, 'up_to_days' => 30],
            ['band' => 1, 'up_to_days' => '60'],
            ['band' => 2, 'up_to_days' => 90],
            ['band' => 3, 'up_to_days' => null],
        ]);

        self::assertSame([
            ['band' => 0, 'words' => '0–30 days'],
            ['band' => 1, 'words' => '31–60 days'],
            ['band' => 2, 'words' => '61–90 days'],
            ['band' => 3, 'words' => '91 or more days'],
        ], (new FloorAge($statements))->legend());
    }
}
