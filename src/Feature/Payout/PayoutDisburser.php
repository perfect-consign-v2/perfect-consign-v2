<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Payout;

use PerfectConsign\Bootstrap\JournalAudit;
use PerfectConsign\Ledger\DatabaseRefusal;
use PerfectConsign\Ledger\PostingFunctions;

final class PayoutDisburser
{
    public function __construct(
        private readonly PostingFunctions $postings,
        private readonly PayoutRunStore $runs,
        private readonly PayoutRunLines $lines,
        private readonly PayoutRunChecks $checks,
        private readonly JournalAudit $audit,
    ) {
    }

    public function pay(string $runId, string $postingDate, ?string $sessionId = null): void
    {
        $run = $this->runs->run($runId);
        if ($run['status'] !== 'settled') {
            throw new DatabaseRefusal('a check is written only while the run is settled');
        }
        $this->lines->guard($runId, true);
        foreach ($this->checks->checks($runId) as $line) {
            $this->disburse($runId, $line['vendor_id'], $postingDate, $run['tender'] === 'drawer_cash' ? $sessionId : null);
        }
        $this->lines->mark($runId, 'paid');
    }

    public function numberChecks(string $runId, int $start): int
    {
        $run = $this->runs->run($runId);
        if ($run['status'] !== 'paid' || $run['tender'] !== 'check') {
            throw new DatabaseRefusal('Those checks are not ready to print.');
        }

        return $this->checks->assignNumbers($runId, $start);
    }

    /**
     * The database pays the vendor: post_disbursement takes the run's stored
     * check amount, refuses it if the open payable changed after review, pays
     * from the drawer, the safe or the bank as the run's tender says, and links
     * the journal to the run. '' when the run pays them nothing.
     */
    public function disburse(string $runId, string $vendorId, string $postingDate, ?string $sessionId = null): string
    {
        return $this->postings->postOrNothing(
            $postingDate,
            'post_disbursement(?::uuid, ?::uuid, ?::date, ?::uuid)',
            [$runId, $vendorId, $postingDate, $sessionId],
            function (?string $journalId): void {
                if ($journalId !== null) {
                    $this->audit->record('payout.disburse', 'journal', $journalId);
                }
            },
        ) ?? '';
    }
}
