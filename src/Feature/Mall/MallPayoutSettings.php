<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Mall;

use PerfectConsign\Shared\Database\PgBool;
use PerfectConsign\Shared\Database\Statements;
use PerfectConsign\Shared\Scalar\RowValue;

final class MallPayoutSettings
{
    public function __construct(private readonly Statements $statements)
    {
    }

    public function getOperatingMode(): string
    {
        return RowValue::string($this->row()['operating_mode'] ?? null);
    }

    /**
     * @return array{rentals: bool, consignment: bool}
     */
    public static function getCapabilities(string $operatingMode): array
    {
        return match ($operatingMode) {
            'consignor' => ['rentals' => false, 'consignment' => true],
            'booth_mall' => ['rentals' => true, 'consignment' => false],
            'both' => ['rentals' => true, 'consignment' => true],
            default => throw new \InvalidArgumentException('the operating mode is not recognized'),
        };
    }

    public static function getPostedConsignment(string $operatingMode, string $field): string
    {
        if ($operatingMode === '') {
            return $field;
        }
        if (self::getCapabilities($operatingMode)['consignment']) {
            return '1';
        }

        return '0';
    }

    public function getPayoutCadence(): string
    {
        return RowValue::string($this->row()['payout_cadence'] ?? null);
    }

    public function isRentPrepaid(): bool
    {
        return $this->flag('rent_prepaid_from_prior_sales');
    }

    public function isRentalsEnabled(): bool
    {
        return $this->flag('booth_rentals_enabled');
    }

    public function isSecondSignatureRequired(): bool
    {
        return $this->flag('require_second_signature');
    }

    /**
     * @return array{consignment: bool, store: bool}
     */
    public function getShop(): array
    {
        return [
            'consignment' => $this->flag('consignment_enabled'),
            'store' => $this->flag('store_stock_enabled'),
        ];
    }

    /**
     * @return array{consignment: bool, store: bool, days?: int|null}
     */
    public function getPostedShop(string $flag, string $consignment, string $store, ?int $days = null): array
    {
        $current = $this->getShop();
        if ($flag !== '1') {
            return $current + ['days' => $days];
        }
        $enabled = $consignment === '1';

        return [
            'consignment' => $enabled,
            'store' => $store === '1',
            'days' => $this->getDaysWhenConsigned($days, $enabled ? '1' : ''),
        ];
    }

    public function getDaysWhenConsigned(?int $days, string $posted): ?int
    {
        if (!$this->flag('consignment_enabled') && $posted !== '1') {
            return null;
        }

        return $days;
    }

    public function getCycleDay(): int
    {
        $day = RowValue::integer($this->row()['rent_cycle_day'] ?? null);

        return $day >= 1 && $day <= 28 ? $day : 1;
    }

    public function isCycleFrozen(): bool
    {
        $rows = $this->statements->rows(
            "SELECT 1
             FROM journals AS posted
             WHERE posted.source_type = 'rent_charge'
               AND NOT posted.is_reversal
               AND NOT EXISTS (
                   SELECT 1
                   FROM journals AS reversal
                   WHERE reversal.reverses_journal_id = posted.id
               )
             LIMIT 1"
        );

        return $rows !== [];
    }

    public function save(MallPayoutWrite $write): void
    {
        $mode = in_array($write->operatingMode, ['consignor', 'booth_mall', 'both'], true)
            ? $write->operatingMode
            : 'both';
        $day = $write->cycleDay >= 1 && $write->cycleDay <= 28 ? $write->cycleDay : 1;
        $this->statements->change(
            'UPDATE mall
             SET operating_mode = ?, payout_cadence = ?, rent_prepaid_from_prior_sales = ?::boolean,
                 booth_rentals_enabled = ?::boolean, rent_cycle_day = ?,
                 consignment_enabled = ?::boolean, store_stock_enabled = ?::boolean,
                 require_second_signature = ?::boolean',
            [
                $mode,
                'monthly',
                PgBool::literal($write->rentPrepaid),
                PgBool::literal($write->rentalsEnabled),
                $day,
                PgBool::literal($write->consignmentEnabled),
                PgBool::literal($write->storeStockEnabled),
                PgBool::literal($write->requireSecondSignature),
            ]
        );
    }

    /**
     * @return array{enabled: bool, grace: int, first: int, next: int, effective: string}
     */
    public function getLateFee(): array
    {
        $days = RowValue::integer($this->row()['late_fee_grace_days'] ?? null);
        $effective = $this->row()['late_fee_effective_on'] ?? null;

        return [
            'enabled' => $this->flag('late_fees_enabled'),
            'grace' => $days >= 0 && $days <= 28 ? $days : 0,
            'first' => max(0, RowValue::integer($this->row()['late_fee_first_minor'] ?? null)),
            'next' => max(0, RowValue::integer($this->row()['late_fee_next_minor'] ?? null)),
            'effective' => is_string($effective) && preg_match('/^\d{4}-\d{2}-\d{2}/', $effective) === 1
                ? substr($effective, 0, 10)
                : '',
        ];
    }

    public function saveLateFees(MallLateFeeWrite $write): void
    {
        $days = $write->grace >= 0 && $write->grace <= 28 ? $write->grace : 0;
        $current = $this->getLateFee();
        $kept = $current['enabled'] && $current['effective'] !== '' ? $current['effective'] : null;
        $this->statements->change(
            'UPDATE mall
             SET late_fees_enabled = ?::boolean, late_fee_grace_days = ?,
                 late_fee_first_minor = ?, late_fee_next_minor = ?,
                 late_fee_effective_on = CASE WHEN ?::boolean THEN COALESCE(?::date, stall_business_date()) END',
            [
                PgBool::literal($write->enabled), $days, max(0, $write->first), max(0, $write->next),
                PgBool::literal($write->enabled), $kept,
            ]
        );
    }

    public function isDepositsEnabled(): bool
    {
        return $this->flag('booth_deposits_enabled');
    }

    /**
     * Booth deposits are a store switch. The database refuses turning it off
     * while a deposit is still held, and says which booth.
     */
    public function saveDeposits(bool $enabled): void
    {
        $this->statements->change(
            'UPDATE mall SET booth_deposits_enabled = ?::boolean WHERE booth_deposits_enabled IS DISTINCT FROM ?::boolean',
            [PgBool::literal($enabled), PgBool::literal($enabled)]
        );
    }

    private function flag(string $column): bool
    {
        $value = $this->row()[$column] ?? null;

        return $value === true || $value === 1 || $value === '1' || $value === 't' || $value === 'true';
    }

    /**
     * @return array<string, mixed>
     */
    private function row(): array
    {
        $rows = $this->statements->rows(
            'SELECT operating_mode, payout_cadence, rent_prepaid_from_prior_sales,
                    booth_rentals_enabled, rent_cycle_day, consignment_enabled, store_stock_enabled,
                    late_fees_enabled, late_fee_grace_days, late_fee_first_minor, late_fee_next_minor,
                    late_fee_effective_on, require_second_signature, booth_deposits_enabled
             FROM mall'
        );
        $row = $rows[0] ?? null;
        if (!is_array($row)) {
            throw new \RuntimeException('the mall has no payout settings');
        }

        return $row;
    }
}
