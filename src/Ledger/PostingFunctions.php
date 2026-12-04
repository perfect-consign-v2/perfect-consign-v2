<?php

declare(strict_types=1);

namespace PerfectConsign\Ledger;

use PDO;
use PDOException;

/**
 * Posts through the database's posting functions, which work out their own
 * amounts and refuse what the rules do not allow. PHP opens the period, calls
 * the function, links the drawer and check in the same transaction, then has
 * every deferred rule checked before the commit.
 *
 * Open for a test double. Production code constructs this class; it does not extend it.
 */
class PostingFunctions
{
    /** A call is one function name and bound placeholders: no user text, no nesting. */
    private const CALL = '/^([a-z_]+)\((\?(::[a-z]+)?(, )?)*\)$/';

    /**
     * The store's posting functions, the only ones this door calls. Each is
     * SECURITY DEFINER in the store's schema and granted to its poster role.
     */
    private const POSTING = [
        'assign_booth', 'booth_correction', 'cancel_reservation', 'charge_rent', 'clawback_apply',
        'clawback_reclass', 'close_register', 'drop_cash', 'issue_stored_value', 'layaway_cancel', 'layaway_hold', 'move_to_unclaimed', 'post_adjustment', 'post_booth_charge', 'post_booth_deposit', 'post_disbursement',
        'post_expired_buy', 'post_late_fees', 'post_missed_sale', 'post_opening', 'post_period_close', 'post_rent_charge',
        'post_rent_payment', 'post_sale', 'post_settlement', 'post_store_use', 'post_tax_payment', 'post_vendor_memo',
        'recognize_rent_paid_in_advance', 'return_check', 'return_item', 'unclaimed_pay', 'unclaimed_remit', 'void_journal',
        'waive_late_fee', 'write_off', 'write_off_recover',
    ];

    public function __construct(
        private readonly PDO $pdo,
        private readonly LedgerPeriods $periods,
        private readonly JournalCash $cash,
    ) {
    }

    /**
     * Posts one journal and returns its id. The call is a fixed SQL expression
     * from the caller, never user text; every value a person chose is bound.
     *
     * @param list<string|int|null> $values
     * @param (callable(string): void)|null $beforeCommit
     */
    public function post(
        string $postingDate,
        string $call,
        array $values,
        ?string $sessionId = null,
        ?string $checkNumber = null,
        ?int $tenderedMinor = null,
        ?callable $beforeCommit = null,
    ): string {
        $journalId = $this->run([$postingDate], $call, $values, function (mixed $posted) use ($sessionId, $checkNumber, $tenderedMinor, $beforeCommit): void {
            if (!is_string($posted) || $posted === '') {
                throw new DatabaseRefusal('the posting function returned no journal');
            }
            $this->cash->linkDrawer($posted, $sessionId, $checkNumber);
            $this->cash->storeTendered($posted, $tenderedMinor);
            if ($beforeCommit !== null) {
                $beforeCommit($posted);
            }
        });

        return is_string($journalId) ? $journalId : '';
    }

    /**
     * Runs a posting function whose answer is not one journal: closing a
     * register returns the shift it closed, whether or not it posted an over
     * or short. Returns the function's answer as text.
     *
     * @param list<string|int|null> $values
     * @param (callable(string): void)|null $beforeCommit
     */
    public function perform(string $postingDate, string $call, array $values, ?callable $beforeCommit = null): string
    {
        $answer = $this->run([$postingDate], $call, $values, static function (mixed $answer) use ($beforeCommit): void {
            if (!is_string($answer) || $answer === '') {
                throw new DatabaseRefusal('the posting function gave no answer');
            }
            if ($beforeCommit !== null) {
                $beforeCommit($answer);
            }
        });

        return is_string($answer) ? $answer : '';
    }

    /**
     * Posts through a function that may find nothing to post (closing a year
     * with no movement closes it quietly). Returns the journal id, or null
     * when the function posted none. The before-commit step runs either way.
     *
     * @param list<string|int|null> $values
     * @param (callable(?string): void)|null $beforeCommit
     */
    public function postOrNothing(string $postingDate, string $call, array $values, ?callable $beforeCommit = null): ?string
    {
        $posted = $this->run([$postingDate], $call, $values, static function (mixed $posted) use ($beforeCommit): void {
            if ($posted !== null && (!is_string($posted) || $posted === '')) {
                throw new DatabaseRefusal('the posting function returned no journal');
            }
            if ($beforeCommit !== null) {
                $beforeCommit($posted);
            }
        });

        return is_string($posted) ? $posted : null;
    }

    /**
     * Runs a posting function that may post several journals (late fees), each
     * on its own date, and returns how many it posted.
     *
     * @param list<string> $postingDates
     * @param list<string|int|null> $values
     */
    public function postBatch(array $postingDates, string $call, array $values): int
    {
        $posted = $this->run($postingDates, $call, $values, null);

        return is_int($posted) ? $posted : (int) (is_string($posted) ? $posted : 0);
    }

    /**
     * @param list<string> $postingDates
     * @param list<string|int|null> $values
     * @param (callable(mixed): void)|null $linked
     */
    private function run(array $postingDates, string $call, array $values, ?callable $linked): mixed
    {
        if (preg_match(self::CALL, $call, $named) !== 1 || !in_array($named[1], self::POSTING, true)) {
            throw new DatabaseRefusal('that posting function is not one the books use');
        }
        $own = !$this->pdo->inTransaction();
        try {
            if ($own) {
                $this->pdo->beginTransaction();
            }
            $book = $this->periods->defaultBookId();
            foreach (array_unique($postingDates) as $postingDate) {
                $this->periods->idFor($book, $postingDate);
            }
            $statement = $this->pdo->prepare('SELECT ' . $call . ' AS posted');
            $statement->execute($values);
            $posted = $statement->fetchColumn();
            if ($linked !== null) {
                $linked($posted);
            }
            $this->pdo->exec('SET CONSTRAINTS ALL IMMEDIATE');
            if ($own) {
                $this->pdo->commit();
            }

            return $posted;
        } catch (PDOException $error) {
            $this->abort($own);

            throw DatabaseRefusal::fromPdo($error);
        } catch (DatabaseRefusal $error) {
            $this->abort($own);

            throw $error;
        }
    }

    private function abort(bool $own): void
    {
        if ($own && $this->pdo->inTransaction()) {
            $this->pdo->rollBack();
        }
    }
}
