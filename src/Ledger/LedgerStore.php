<?php

declare(strict_types=1);

namespace PerfectConsign\Ledger;

use PDO;
use PerfectConsign\Shared\Database\Statements;

/**
 * Open for a test double. Production code constructs this class; it does not extend it.
 */
class LedgerStore
{
    public function __construct(
        private readonly PDO $pdo,
        private readonly Statements $statements,
        private readonly LedgerPeriods $periods,
    ) {
    }

    /**
     * @return list<array<string, mixed>>
     */
    public function accounts(): array
    {
        return $this->statements->rows(
            'SELECT account.id, account.code, account.name, account.account_type,
                    COALESCE(sum(line.debit_minor), 0) AS debit_minor,
                    COALESCE(sum(line.credit_minor), 0) AS credit_minor
             FROM accounts AS account
             LEFT JOIN journal_lines AS line ON line.account_id = account.id
             GROUP BY account.id, account.code, account.name, account.account_type
             ORDER BY account.code'
        );
    }

    /**
     * @return list<array<string, mixed>>
     */
    public function periods(): array
    {
        return $this->statements->rows(
            'SELECT id, starts_on, ends_on, status FROM accounting_periods ORDER BY starts_on'
        );
    }

    /**
     * @return list<array<string, mixed>>
     */
    public function journals(): array
    {
        return $this->statements->rows(
            'SELECT id, journal_no, posting_date, posting_key, source_type, description, is_reversal
             FROM journals
             ORDER BY posting_date, journal_no'
        );
    }

    /**
     * @return array<string, mixed>|null
     */
    public function journal(string $id): ?array
    {
        $statement = $this->pdo->prepare(
            'SELECT id, journal_no, posting_date, posting_key, source_type, source_reference, description,
                    is_reversal, reverses_journal_id, debit_total_minor
             FROM journals WHERE id = ?'
        );
        $statement->execute([$id]);
        return $this->statements->assoc($statement->fetch());
    }

    /**
     * @return list<array<string, mixed>>
     */
    public function lines(string $journalId): array
    {
        $statement = $this->pdo->prepare(
            'SELECT line.line_no, line.account_id, account.code, account.name, line.debit_minor, line.credit_minor,
                    line.subledger_type, line.subledger_ref
             FROM journal_lines AS line
             JOIN accounts AS account ON account.id = line.account_id
             WHERE line.journal_id = ?
             ORDER BY line.line_no'
        );
        $statement->execute([$journalId]);

        return $this->statements->all($statement);
    }

    public function reversed(string $journalId): bool
    {
        $statement = $this->pdo->prepare('SELECT 1 FROM journals WHERE reverses_journal_id = ?');
        $statement->execute([$journalId]);

        return $statement->fetchColumn() !== false;
    }

    /**
     * @return list<array<string, mixed>>
     */
    public function postableAccounts(bool $nonControlOnly): array
    {
        $sql = 'SELECT account.id, account.code, account.name, role.role
                FROM accounts AS account
                JOIN chart_roles AS role ON role.account_id = account.id
                WHERE account.is_postable = true';
        if ($nonControlOnly) {
            $sql .= " AND role.role IN (SELECT rule.role FROM chart_source_rules AS rule WHERE rule.source_type = 'adjustment')";
        }
        $sql .= ' ORDER BY account.code';

        return $this->statements->rows($sql);
    }

    public function roleAccount(string $role): string
    {
        $statement = $this->pdo->prepare('SELECT account_id FROM chart_roles WHERE role = ?');
        $statement->execute([$role]);
        $id = $statement->fetchColumn();
        if (!is_string($id) || $id === '') {
            throw new DatabaseRefusal('the chart has no ' . $role . ' account');
        }

        return $id;
    }

    public function newId(): string
    {
        $statement = $this->pdo->query('SELECT uuidv7() AS id');
        if ($statement === false) {
            throw new DatabaseRefusal('could not create an id');
        }
        $id = $statement->fetchColumn();
        if (!is_string($id)) {
            throw new DatabaseRefusal('could not create an id');
        }

        return $id;
    }

    public function addPeriod(string $startsOn, string $endsOn): void
    {
        $book = $this->periods->defaultBookId();
        $this->statements->change(
            'INSERT INTO accounting_periods (book_id, starts_on, ends_on, status) VALUES (?::uuid, ?::date, ?::date, ?)',
            [$book, $startsOn, $endsOn, 'open']
        );
    }
}
