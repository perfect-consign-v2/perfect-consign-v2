<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Pos;

use PerfectConsign\Ledger\LedgerStore;
use PerfectConsign\Ledger\PostedLines;

final class SaleJournal
{
    /**
     * @param array{price: int, commission: int, tax: int, discount: int, store_discount: int, placement?: string, cost?: int} $item
     * @param array{account_id: string, debit: int, credit: int, subledger_type: ?string, subledger_ref: ?string} $credit
     * @return list<array{account_id: string, debit: int, credit: int, subledger_type: ?string, subledger_ref: ?string}>
     */
    public static function giveBack(
        LedgerStore $ledger,
        array $item,
        string $vendorId,
        array $credit,
        int $openPayable = 0,
    ): array {
        $price = $item['price'];
        $commission = $item['commission'];
        $tax = $item['tax'];
        $discount = $item['discount'];
        $storeDiscount = $item['store_discount'];
        $placement = $item['placement'] ?? 'consigned';
        $cost = $item['cost'] ?? 0;
        $lines = [];
        if ($placement === 'store') {
            $lines = self::storeReturn($ledger, $price, $discount, $cost);
        } elseif ($commission > 0) {
            $lines[] = PostedLines::entry($ledger->roleAccount('commission_revenue'), $commission, 0, null, null);
        }
        if ($tax > 0) {
            $lines[] = PostedLines::entry($ledger->roleAccount('sales_tax_payable'), $tax, 0, null, null);
        }
        if ($storeDiscount > 0) {
            $lines[] = PostedLines::entry($ledger->roleAccount('promotion_expense'), 0, $storeDiscount, null, null);
        }
        $owed = $price - $discount - $commission;
        if ($placement !== 'store' && $owed > 0) {
            $againstPayable = min($owed, max(0, $openPayable));
            $clawback = $owed - $againstPayable;
            if ($againstPayable > 0) {
                $lines[] = PostedLines::entry($ledger->roleAccount('vendor_payable'), $againstPayable, 0, 'vendor', $vendorId);
            }
            if ($clawback > 0) {
                $lines[] = PostedLines::entry($ledger->roleAccount('vendor_receivable'), $clawback, 0, 'vendor', $vendorId);
            }
        }
        $lines[] = $credit;

        return $lines;
    }

    /**
     * @return list<array{account_id: string, debit: int, credit: int, subledger_type: ?string, subledger_ref: ?string}>
     */
    private static function storeReturn(LedgerStore $ledger, int $price, int $discount, int $cost): array
    {
        $lines = [];
        $net = $price - $discount;
        if ($net > 0) {
            $lines[] = PostedLines::entry($ledger->roleAccount('store_sales'), $net, 0, null, null);
        }
        if ($cost > 0) {
            $lines[] = PostedLines::entry($ledger->roleAccount('inventory'), $cost, 0, null, null);
            $lines[] = PostedLines::entry($ledger->roleAccount('cost_of_goods'), 0, $cost, null, null);
        }

        return $lines;
    }
}
