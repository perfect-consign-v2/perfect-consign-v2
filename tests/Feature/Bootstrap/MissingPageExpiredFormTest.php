<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Bootstrap;

use PerfectConsign\Bootstrap\MissingPage;
use PerfectConsign\Shared\Http\Request;
use PerfectConsign\Shared\Http\ResponseSent;
use PerfectConsign\Shared\Http\View;
use PHPUnit\Framework\TestCase;
use ReflectionClass;
use ReflectionProperty;

final class MissingPageExpiredFormTest extends TestCase
{
    public function testExpiredFormRendersTheLayoutAndStops(): void
    {
        $page = (new ReflectionClass(MissingPage::class))->newInstanceWithoutConstructor();
        (new ReflectionProperty(MissingPage::class, 'view'))->setValue(
            $page,
            new View(dirname(__DIR__, 3) . '/src')
        );
        (new ReflectionProperty(MissingPage::class, 'request'))->setValue(
            $page,
            new Request('POST', '/demo/logout', [], [])
        );

        ob_start();
        try {
            $page->expiredForm('csrf-token', 'demo');
            self::fail('expired form must stop the response');
        } catch (ResponseSent $sent) {
            $body = ob_get_clean();
            self::assertSame('csrf', $sent->getMessage());
            self::assertIsString($body);
            self::assertSame(400, http_response_code());
            self::assertStringContainsString('This page sat open too long', $body);
            self::assertStringContainsString('Nothing was saved.', $body);
            self::assertStringContainsString('href="/demo/dashboard">Go to the dashboard', $body);
            self::assertStringNotContainsString('href="/demo/logout"', $body);
            self::assertStringContainsString('<title>Form expired', $body);
        }
    }

    public function testExpiredFormShowsMallNavOnlyWhenHomeIsSet(): void
    {
        $page = (new ReflectionClass(MissingPage::class))->newInstanceWithoutConstructor();
        (new ReflectionProperty(MissingPage::class, 'view'))->setValue(
            $page,
            new View(dirname(__DIR__, 3) . '/src')
        );
        (new ReflectionProperty(MissingPage::class, 'request'))->setValue(
            $page,
            new Request('POST', '/demo/logout', [], [])
        );

        ob_start();
        try {
            $page->expiredForm('csrf-token', 'demo');
            self::fail('expired form must stop the response');
        } catch (ResponseSent) {
            $withHome = ob_get_clean();
            self::assertIsString($withHome);
            self::assertStringContainsString('class="app"', $withHome);
        }

        ob_start();
        try {
            $page->expiredForm('csrf-token', '');
            self::fail('expired form must stop the response');
        } catch (ResponseSent) {
            $withoutHome = ob_get_clean();
            self::assertIsString($withoutHome);
            self::assertStringNotContainsString('class="app"', $withoutHome);
            self::assertStringContainsString('href="/">Sign in', $withoutHome);
            self::assertStringContainsString('class="login-wrap"', $withoutHome);
            self::assertStringNotContainsString('Go to the dashboard', $withoutHome);
        }
    }
}
