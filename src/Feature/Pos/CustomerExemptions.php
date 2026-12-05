<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Pos;

use PerfectConsign\Bootstrap\SaleCeiling;
use PerfectConsign\Feature\Party\PartyIdentity;
use PerfectConsign\Feature\Party\PartyRoleType;
use PerfectConsign\Ledger\DatabaseRefusal;
use PerfectConsign\Shared\Database\Statements;
use PerfectConsign\Shared\Scalar\RowValue;

/**
 * A customer the store does not charge sales tax (customer_tax_exemptions):
 * the reason, their permit or certificate number, and when it runs out.
 * Adding them to a sale makes it tax-free with that number while it is
 * current; the database applies it. Recording one needs the tax-free sign-off
 * (the signed-in account's, or a second person's); removing one does not.
 */
final class CustomerExemptions
{
    public const array REASONS = ['resale', 'charity', 'government or school', 'other'];

    public function __construct(
        private readonly Statements $statements,
        private readonly PartyIdentity $identity,
        private readonly SaleCeiling $ceiling,
    ) {
    }

    /**
     * @return array{reason: string, number: string, expires_on: string, current: bool}|null
     */
    public function find(string $partyId): ?array
    {
        $rows = $this->statements->bound(
            'SELECT reason, number, COALESCE(expires_on::text, \'\') AS expires_on,
                    (expires_on IS NULL OR expires_on >= business_date())::text AS current
             FROM customer_tax_exemptions WHERE party_id = ?::uuid',
            [$partyId]
        );
        $row = $rows[0] ?? null;
        if (!is_array($row)) {
            return null;
        }

        return [
            'reason' => RowValue::string($row['reason'] ?? null),
            'number' => RowValue::string($row['number'] ?? null),
            'expires_on' => RowValue::string($row['expires_on'] ?? null),
            'current' => RowValue::string($row['current'] ?? null) === 'true',
        ];
    }

    public function save(
        string $partyId,
        string $reason,
        string $number,
        string $expiresOn,
        string $overrideUser,
        #[\SensitiveParameter] string $overridePassword,
    ): void {
        $number = trim($number);
        $expiresOn = trim($expiresOn);
        if (!in_array($reason, self::REASONS, true)) {
            throw new DatabaseRefusal('Pick why this customer pays no sales tax.');
        }
        if ($number === '') {
            throw new DatabaseRefusal('Enter the number on their tax-exempt permit or certificate.');
        }
        if ($expiresOn !== '' && preg_match('/^\d{4}-\d{2}-\d{2}$/', $expiresOn) !== 1) {
            throw new DatabaseRefusal('Enter the date the permit runs out, or leave it empty.');
        }
        $this->requireCustomer($partyId);
        $this->ceiling->exempted($partyId, $overrideUser, $overridePassword, function () use ($partyId, $reason, $number, $expiresOn): void {
            $this->statements->change(
                'INSERT INTO customer_tax_exemptions (party_id, reason, number, expires_on)
                 VALUES (?::uuid, ?, ?, NULLIF(?, \'\')::date)
                 ON CONFLICT (party_id) DO UPDATE
                    SET reason = EXCLUDED.reason, number = EXCLUDED.number, expires_on = EXCLUDED.expires_on',
                [$partyId, $reason, $number, $expiresOn]
            );
            $this->ceiling->note('customer.tax_exempt', 'customer', $partyId);
        });
    }

    public function remove(string $partyId): void
    {
        $this->requireCustomer($partyId);
        $this->statements->transaction(function () use ($partyId): void {
            $this->statements->change('DELETE FROM customer_tax_exemptions WHERE party_id = ?::uuid', [$partyId]);
            $this->ceiling->note('customer.tax_exempt_removed', 'customer', $partyId);
        });
    }

    private function requireCustomer(string $partyId): void
    {
        if (!$this->identity->hasActiveRole($partyId, PartyRoleType::CUSTOMER)) {
            throw new DatabaseRefusal('that customer is not in this mall');
        }
    }
}
