<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Shared\Http;

use PerfectConsign\Shared\Http\RequestRefused;
use PerfectConsign\Shared\Http\RequestText;
use PHPUnit\Framework\TestCase;

final class RequestTextTest extends TestCase
{
    public function testReadableTextIsValidUtf8WithoutNul(): void
    {
        self::assertTrue(RequestText::readable(''));
        self::assertTrue(RequestText::readable('plain ascii'));
        self::assertTrue(RequestText::readable("caf\u{e9} \u{2014} \u{1F600}"));
        self::assertTrue(RequestText::readable("tab\there\nnewline"));
        self::assertFalse(RequestText::readable("nul\0byte"));
        self::assertFalse(RequestText::readable("latin1 caf\xE9"));
        self::assertFalse(RequestText::readable("\xC0\xAF"));
        self::assertFalse(RequestText::readable("\xED\xA0\x80"));
    }

    public function testEveryKeyAndValueAtAnyDepthMustBeReadable(): void
    {
        RequestText::assertReadable([
            'name' => "Zo\u{eb}",
            'lines' => ['a' => ['b' => 'ok']],
            3 => 7,
            'none' => null,
        ], 'form');

        foreach ([
            ["bad\xFFkey" => 'value'],
            ['name' => "bad\xFF"],
            ['nested' => ['deeper' => ["nul\0"]]],
            ['nested' => ["k\xFE" => 'value']],
        ] as $values) {
            try {
                RequestText::assertReadable($values, 'form');
                self::fail('unreadable text was accepted');
            } catch (RequestRefused $error) {
                self::assertSame('the form is not UTF-8 text', $error->getMessage());
            }
        }
    }

    public function testATraceHeaderIsCleanedRatherThanRefused(): void
    {
        self::assertSame('', RequestText::trace(null, 10));
        self::assertSame('', RequestText::trace(['agent'], 10));
        self::assertSame('', RequestText::trace('', 10));
        self::assertSame('', RequestText::trace("\r\n\0", 10));
        self::assertSame('Mozilla/5.0', RequestText::trace("Mozilla/5.0\r\n", 100));
        self::assertSame('abcde', RequestText::trace('abcdefgh', 5));
        self::assertSame("caf\u{e9}", RequestText::trace("caf\u{e9}", 5));
    }

    public function testBytesThatAreNotUtf8BecomeQuestionMarks(): void
    {
        self::assertSame('caf?', RequestText::trace("caf\xE9", 100));
        self::assertSame("caf\u{e9}??", RequestText::trace("caf\u{e9}\xC0\xAF", 100));
        self::assertSame('caf?', RequestText::trace("caf\u{e9}", 4));
        self::assertSame("\u{2014}?", RequestText::trace("\u{2014}\xED\xA0\x80", 4));
        self::assertTrue(RequestText::readable(RequestText::trace("\xF8\x88\x80\x80\x80 end", 100)));
    }
}
