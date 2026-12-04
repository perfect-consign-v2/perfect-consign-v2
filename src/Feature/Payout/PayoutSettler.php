<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Payout;

use PerfectConsign\Bootstrap\JournalAudit;
use PerfectConsign\Ledger\PostingFunctions;

final class PayoutSettler
{
    public function __construct(
        private readonly PostingFunctions $postings,
        private readonly PayoutStore $payouts,
        private readonly PayoutRunStore $runs,
        private readonly PayoutRunLines $lines,
        private readonly JournalAudit $audit,
        private readonly VendorClawback $clawback,
    ) {
    }

    /**
     * @return list<string>
     */
    public function chargeMissing(string $runId, string $vendorId): array
    {
        $posted = [];
        foreach ($this->payouts->missingCharges($runId, $vendorId) as $charge) {
            $posted[] = $this->postings->post(
                $charge['posting_date'],
                'post_rent_charge(?::uuid, ?::date, ?::date)',
                [$charge['assignment_id'], $charge['month_start'], $charge['posting_date']],
            );
        }

        return $posted;
    }

    public function close(string $runId, string $today): void
    {
        $this->lines->guard($runId, false);
        foreach ($this->runs->pack($runId) as $row) {
            foreach ($this->chargeMissing($runId, $row['vendor_id']) as $journalId) {
                $this->lines->link($runId, $journalId, 'rent_charge');
            }
            $applied = $this->clawback->apply($row['vendor_id'], $today, $runId);
            if ($applied !== '') {
                $this->lines->link($runId, $applied, 'clawback_apply');
            }
        }
        $this->lines->materialize($runId);
        foreach ($this->runs->stored($runId) as $row) {
            if ($row['mode'] !== 'pay' || $row['settled'] <= 0) {
                continue;
            }
            $this->settle($runId, $row['vendor_id'], $today);
        }
        $this->lines->mark($runId, 'settled');
    }

    /**
     * The database posts the settlement: post_settlement takes the run's stored
     * settled amount for the vendor, splits it over their stays, and links the
     * journal to the run. '' when the run settles nothing for them.
     */
    public function settle(string $runId, string $vendorId, string $postingDate): string
    {
        return $this->postings->postOrNothing(
            $postingDate,
            'post_settlement(?::uuid, ?::uuid, ?::date)',
            [$runId, $vendorId, $postingDate],
            function (?string $journalId): void {
                if ($journalId !== null) {
                    $this->audit->record('payout.settle', 'journal', $journalId);
                }
            },
        ) ?? '';
    }
}
