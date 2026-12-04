<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Rent;

use PerfectConsign\Feature\Mall\MallPayoutSettings;
use PerfectConsign\Feature\Payout\PayoutSettler;
use PerfectConsign\Feature\Payout\PayoutStore;
use PerfectConsign\Ledger\DatabaseRefusal;
use PerfectConsign\Ledger\PostingFunctions;
use PerfectConsign\Shared\Http\FormToken;

final class RentPosting
{
    public function __construct(
        private readonly PostingFunctions $postings,
        private readonly PayoutStore $payouts,
        private readonly PayoutSettler $settler,
        private readonly MallPayoutSettings $settings,
    ) {
    }

    /**
     * Posts a rent receipt from what was handed over. The database takes from
     * the bills only what is still owed after the card and the check, splits
     * the receipt over the vendor's stays (the oldest unpaid charge first),
     * refuses more than is owed, and links the shift, the check and the bills.
     *
     * @param array{cash: ?int, card: int, checks: int, handed: ?int, check: string} $paid
     */
    public function postReceipt(string $vendorId, string $today, string $sessionId, array $paid, string $token = ''): string
    {
        if ($this->settings->isRentPrepaid()) {
            $quote = $this->payouts->quotedRun($vendorId, $today);
            if ($quote === null) {
                throw new DatabaseRefusal('a rent receipt cannot exceed the open rent');
            }
            $this->settler->chargeMissing($quote['run_id'], $vendorId);
        }

        return $this->postings->post(
            'post_rent_payment(?::uuid, ?, ?, ?, ?::date, ?, ?::uuid, ?, ?)',
            [
                $vendorId,
                $paid['cash'],
                $paid['card'],
                $paid['checks'],
                $today,
                $token === '' ? null : FormToken::required($token),
                $sessionId,
                $paid['check'] === '' ? null : $paid['check'],
                $paid['handed'],
            ],
        );
    }
}
