<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Shared\Http;

use PerfectConsign\Bootstrap\RegisterFeatures;
use PerfectConsign\Feature\Admin\TenantDeletePolicy;
use PerfectConsign\Shared\Http\AppEnvironment;
use PerfectConsign\Shared\Http\ErrorHandling;
use PHPUnit\Framework\TestCase;
use ReflectionMethod;

final class AppEnvironmentTest extends TestCase
{
    private string|false $previous = false;

    protected function setUp(): void
    {
        $this->previous = getenv('APP_ENV');
    }

    protected function tearDown(): void
    {
        if ($this->previous === false) {
            putenv('APP_ENV');
        } else {
            putenv('APP_ENV=' . $this->previous);
        }
    }

    public function testProductionIsReadTheSameWayWhateverItsCase(): void
    {
        foreach (['production', 'Production', 'PRODUCTION', ' prod ', 'Prod'] as $name) {
            self::assertTrue(AppEnvironment::productionLike($name), $name);
            self::assertFalse(ErrorHandling::exposeDetails($name, 'true'), $name . ' must hide error text even with APP_DEBUG');
            putenv('APP_ENV=' . $name);
            self::assertTrue(AppEnvironment::currentProductionLike(), $name);
            self::assertTrue((new TenantDeletePolicy())->requiresCountersign(), $name);
            self::assertTrue($this->useManifest(), $name . ' must load the built route manifest');
        }
        foreach (['local', 'Local', 'DEV', ' development '] as $name) {
            self::assertTrue(AppEnvironment::local($name), $name);
            self::assertTrue(ErrorHandling::exposeDetails($name, false), $name);
            putenv('APP_ENV=' . $name);
            self::assertFalse($this->useManifest(), $name);
        }
        foreach (['test', 'staging', '', null, false, ['production']] as $name) {
            self::assertFalse(AppEnvironment::productionLike($name));
            self::assertFalse(AppEnvironment::local($name));
        }
        self::assertSame('APP_ENV in .env must be one of: production, prod, local, development, dev, test, testing, coverage.', AppEnvironment::refusal());
        self::assertSame('production', AppEnvironment::name(' PRODUCTION '));
        self::assertSame('', AppEnvironment::name(null));
        putenv('APP_ENV');
        self::assertSame('', AppEnvironment::current());
        self::assertFalse(AppEnvironment::currentLocal());
    }

    public function testAMissingOrMisspelledNameIsRefusedAndKeepsEveryGuardOn(): void
    {
        foreach (['production', ' Prod ', 'local', 'DEV', 'development', 'test', 'testing', 'coverage'] as $name) {
            self::assertTrue(AppEnvironment::known($name), (string) $name);
        }
        foreach (['', 'staging', 'prodution', 'live', null, false, ['local']] as $name) {
            self::assertFalse(AppEnvironment::known($name));
            self::assertTrue(AppEnvironment::guarded($name), 'a missing or misspelled name must keep the guards on');
            self::assertFalse(AppEnvironment::productionLike($name), 'a missing or misspelled name must never send real mail');
            self::assertFalse(ErrorHandling::exposeDetails($name, 'true'), 'a missing or misspelled name must hide error text');
        }
        foreach (['local', 'test', 'coverage'] as $name) {
            self::assertFalse(AppEnvironment::guarded($name), $name);
        }
        self::assertTrue(AppEnvironment::guarded('production'));
        self::assertTrue(ErrorHandling::exposeDetails('test', 'true'));
        self::assertFalse(ErrorHandling::exposeDetails('test', false));
        putenv('APP_ENV');
        self::assertTrue(AppEnvironment::currentGuarded());
        self::assertTrue((new TenantDeletePolicy())->requiresCountersign(), 'an unset APP_ENV must still ask for the second admin');
        putenv('APP_ENV=staging');
        self::assertTrue((new TenantDeletePolicy())->requiresCountersign());
        putenv('APP_ENV=local');
        self::assertFalse(AppEnvironment::currentGuarded());
    }

    private function useManifest(): bool
    {
        $method = new ReflectionMethod(RegisterFeatures::class, 'useManifest');
        $result = $method->invoke(null);
        self::assertIsBool($result);

        return $result;
    }
}
