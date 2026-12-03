<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Tenant;

final class TenantRecord
{
    public function __construct(
        public readonly string $id,
        public readonly string $slug,
        public readonly string $schema,
        public readonly string $role,
        public readonly string $displayName,
    ) {
    }

    /** Every store's poster role is named from its schema: tenant_<hex> posts as poster_<hex>. */
    public static function roleFor(string $schema): string
    {
        if (preg_match('/^tenant_[0-9a-f]{32}$/', $schema) !== 1) {
            throw new \InvalidArgumentException('schema name is not a tenant schema');
        }

        return 'poster_' . substr($schema, strlen('tenant_'));
    }
}
