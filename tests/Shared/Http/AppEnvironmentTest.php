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
        self::assertSame('production', AppEnvironment::name(' PRODUCTION '));
        self::assertSame('', AppEnvironment::name(null));
        putenv('APP_ENV');
        self::assertSame('', AppEnvironment::current());
        self::assertFalse(AppEnvironment::currentLocal());
    }

    private function useManifest(): bool
    {
        $method = new ReflectionMethod(RegisterFeatures::class, 'useManifest');
        $result = $method->invoke(null);
        self::assertIsBool($result);

        return $result;
    }
}
