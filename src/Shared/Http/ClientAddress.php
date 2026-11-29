<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Http;

/**
 * The one key every rate limit, lockout, and probe ban counts a client by.
 * An IPv4 address is itself. An IPv6 address is its /64 network, written
 * `2001:db8:1:2::/64`, because one subscriber is routinely handed a whole /64
 * and can rotate through it at will. An IPv4-mapped IPv6 address
 * (`::ffff:203.0.113.9`) is the IPv4 address it carries. An empty address
 * stays empty, and text that is not an address is returned as given so two
 * different junk values never collapse onto one key.
 */
final class ClientAddress
{
    private const MAPPED_PREFIX = "\0\0\0\0\0\0\0\0\0\0\xff\xff";

    public static function limitKey(string $address): string
    {
        if ($address === '' || !str_contains($address, ':')) {
            return $address;
        }
        $packed = inet_pton($address);
        if ($packed === false || strlen($packed) !== 16) {
            return $address;
        }
        if (str_starts_with($packed, self::MAPPED_PREFIX)) {
            $mapped = inet_ntop(substr($packed, 12));

            return $mapped === false ? $address : $mapped;
        }
        $network = inet_ntop(substr($packed, 0, 8) . str_repeat("\0", 8));

        return $network === false ? $address : $network . '/64';
    }
}
