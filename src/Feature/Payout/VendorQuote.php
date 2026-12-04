<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Payout;

use PDO;
use PerfectConsign\Shared\Database\Statements;

/**
 * An active vendor's payable and rent from the payout quote the database owns (payout_quote), the
 * same figures the vendor's check page and the staff vendor page show. The quote packs every active vendor.
 */
final class VendorQuote
{
    private readonly PayoutStore $payouts;

    public function __construct(PDO $pdo, Statements $statements)
    {
        $this->payouts = new PayoutStore(
            $pdo,
            $statements,
            new PayoutRunStore($statements, new OccupiedPack($statements)),
            new PayoutWindow($statements),
        );
    }

    /**
     * @return array{payable: int, rent: int}
     */
    public function active(string $vendorId, string $today): array
    {
        $quoted = $this->payouts->quote($vendorId, $today);
        if ($quoted === null) {
            throw new \RuntimeException('an active vendor has no payout quote');
        }

        return ['payable' => $quoted['payable'], 'rent' => $quoted['rent']];
    }
}
