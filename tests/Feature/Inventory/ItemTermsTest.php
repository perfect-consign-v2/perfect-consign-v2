<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Inventory;

use InvalidArgumentException;
use PerfectApp\Session\Session;
use PerfectConsign\Bootstrap\Actor;
use PerfectConsign\Feature\Inventory\ItemTerms;
use PerfectConsign\Feature\Inventory\StoreTake;
use PHPUnit\Framework\TestCase;

final class ItemTermsTest extends TestCase
{
    public function testAnOwnerSetsTheStoreTakeAndTheTaxExemptMark(): void
    {
        $terms = $this->terms('owner');

        self::assertTrue($terms->editable());
        self::assertSame(
            ['store_take' => '35', 'tax_exempt' => '1'],
            $terms->kept('35', '1', ['commission_bps' => 2000, 'tax_exempt' => false]),
        );
    }

    public function testAManagerKeepsTheStoredTerms(): void
    {
        $terms = $this->terms('manager');

        self::assertFalse($terms->editable());
        self::assertSame(
            ['store_take' => '20', 'tax_exempt' => '1'],
            $terms->kept('', '', ['commission_bps' => 2000, 'tax_exempt' => true]),
        );
        self::assertSame(
            ['store_take' => '', 'tax_exempt' => ''],
            $terms->kept('', '', ['commission_bps' => null, 'tax_exempt' => false]),
        );
        self::assertSame(['store_take' => '', 'tax_exempt' => ''], $terms->kept('', '', null));
    }

    public function testAManagerPostingAStoreTakeIsRefused(): void
    {
        $this->expectException(InvalidArgumentException::class);
        $this->expectExceptionMessage('Only an owner sets the store take or the tax exempt mark.');
        $this->terms('manager')->kept('10', '', ['commission_bps' => 2000, 'tax_exempt' => false]);
    }

    public function testAManagerPostingTheTaxExemptMarkIsRefused(): void
    {
        $this->expectException(InvalidArgumentException::class);
        $this->expectExceptionMessage('Only an owner sets the store take or the tax exempt mark.');
        $this->terms('manager')->kept('', '1', null);
    }

    private function terms(string $role): ItemTerms
    {
        return new ItemTerms(new Actor($this->session(['actor_role' => $role])), new StoreTake());
    }

    /**
     * @param array<string, mixed> $bag
     */
    private function session(array $bag): Session
    {
        return new class ($bag) extends Session {
            /** @param array<string, mixed> $bag */
            public function __construct(private array $bag)
            {
            }

            public function get(string $key): mixed
            {
                return $this->bag[$key] ?? null;
            }

            public function set(string $key, mixed $value): void
            {
                $this->bag[$key] = $value;
            }

            public function delete(string $key): void
            {
                unset($this->bag[$key]);
            }

            public function destroy(): void
            {
                $this->bag = [];
            }
        };
    }
}
