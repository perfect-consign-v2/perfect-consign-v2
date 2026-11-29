<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Unit\SignIn;

use PerfectConsign\Bootstrap\SignedInPerson;
use PerfectConsign\Ledger\DatabaseRefusal;
use PHPUnit\Framework\TestCase;

final class SignedInPersonTest extends TestCase
{
    public function testOnlyANameAndARoleTogetherAreASigner(): void
    {
        $cases = [
            'name and role' => ['Ada', 'owner', true],
            'one character each' => ['A', 'x', true],
            'no name' => ['', 'owner', false],
            'no role' => ['Ada', '', false],
            'neither' => ['', '', false],
        ];
        $outcomes = [];
        foreach ($cases as $label => [$name, $role]) {
            try {
                SignedInPerson::require($name, $role);
                $outcomes[$label] = true;
            } catch (DatabaseRefusal $error) {
                self::assertSame('the signed-in person is missing', $error->getMessage());
                $outcomes[$label] = false;
            }
        }

        self::assertSame(array_map(static fn (array $case): bool => $case[2], $cases), $outcomes);
    }
}
