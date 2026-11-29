<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Shared\Http;

use PerfectConsign\Shared\Http\ClientAddress;
use PerfectConsign\Shared\Http\Request;
use PHPUnit\Framework\TestCase;

final class ClientAddressTest extends TestCase
{
    public function testAnIpv4AddressIsItsOwnKey(): void
    {
        self::assertSame('203.0.113.9', ClientAddress::limitKey('203.0.113.9'));
        self::assertSame('', ClientAddress::limitKey(''));
    }

    public function testEveryAddressInOneIpv6Slash64SharesOneKey(): void
    {
        $keys = array_unique(array_map(
            static fn (string $address): string => ClientAddress::limitKey($address),
            [
                '2001:db8:1:2::1',
                '2001:db8:1:2:ffff:ffff:ffff:ffff',
                '2001:0DB8:0001:0002:aaaa:bbbb:cccc:dddd',
                '2001:db8:1:2:dead:beef::7',
            ],
        ));
        self::assertSame(['2001:db8:1:2::/64'], array_values($keys));
        self::assertSame('2001:db8:1:3::/64', ClientAddress::limitKey('2001:db8:1:3::1'));
        self::assertSame('2001:db8::/64', ClientAddress::limitKey('2001:db8::abcd'));
        self::assertSame('::/64', ClientAddress::limitKey('::1'));
    }

    public function testAnIpv4MappedAddressIsTheIpv4ItCarries(): void
    {
        self::assertSame('203.0.113.9', ClientAddress::limitKey('::ffff:203.0.113.9'));
        self::assertNotSame(ClientAddress::limitKey('::ffff:203.0.113.9'), ClientAddress::limitKey('::ffff:203.0.113.10'));
    }

    public function testTextThatIsNotAnAddressStaysAsGivenAndAListedKeyIsStable(): void
    {
        self::assertSame('zz:zz', ClientAddress::limitKey('zz:zz'));
        self::assertSame('2001:db8:1:2::/64', ClientAddress::limitKey('2001:db8:1:2::/64'));
        self::assertSame('2001:db8:1:2::/64', ClientAddress::limitKey(ClientAddress::limitKey('2001:db8:1:2::9')));
        self::assertLessThanOrEqual(64, strlen(ClientAddress::limitKey('ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff')));
    }

    public function testTheRequestKeepsTheExactAddressAndOffersTheLimitKey(): void
    {
        $request = new Request('POST', '/', [], [], '', '', '2001:db8:1:2::42');
        self::assertSame('2001:db8:1:2::42', $request->address);
        self::assertSame('2001:db8:1:2::/64', $request->limitAddress());
    }
}
