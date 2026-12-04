<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Inventory;

use InvalidArgumentException;
use PerfectConsign\Bootstrap\JournalAudit;
use PerfectConsign\Ledger\Money;
use PerfectConsign\Ledger\PostingFunctions;
use PerfectConsign\Shared\Database\Statements;
use PerfectConsign\Shared\Scalar\RowValue;

final class ExpireDesk
{
    private const string QUEUE = 'SELECT item.id::text AS id, item.code, item.description, item.price_minor,
                       item.quantity, item.expires_on::text AS expires_on,
                       item.vendor_id::text AS vendor_id,
                       vendor.code AS vendor_code, vendor.name AS vendor_name,
                       vendor.expiry_action
                FROM expired_items AS item
                INNER JOIN vendors AS vendor ON vendor.id = item.vendor_id
                ORDER BY item.expires_on, lower(item.code), item.code';

    public function __construct(
        private readonly Statements $statements,
        private readonly PostingFunctions $postings,
        private readonly JournalAudit $audit,
    ) {
    }

    /**
     * @return list<array{
     *     id: string,
     *     code: string,
     *     description: string,
     *     price_minor: int,
     *     quantity: int,
     *     expires_on: string,
     *     vendor_id: string,
     *     vendor_code: string,
     *     vendor_name: string,
     *     expiry_action: string
     * }>
     */
    public function queue(): array
    {
        $rows = $this->statements->rows(self::QUEUE);
        $list = [];
        foreach ($rows as $row) {
            $list[] = [
                'id' => RowValue::string($row['id'] ?? null),
                'code' => RowValue::string($row['code'] ?? null),
                'description' => RowValue::string($row['description'] ?? null),
                'price_minor' => RowValue::integer($row['price_minor'] ?? null),
                'quantity' => RowValue::integer($row['quantity'] ?? null),
                'expires_on' => RowValue::string($row['expires_on'] ?? null),
                'vendor_id' => RowValue::string($row['vendor_id'] ?? null),
                'vendor_code' => RowValue::string($row['vendor_code'] ?? null),
                'vendor_name' => RowValue::string($row['vendor_name'] ?? null),
                'expiry_action' => $this->action(RowValue::string($row['expiry_action'] ?? null)),
            ];
        }

        return $list;
    }

    /** The database dates a return or a donation on the mall's today. */
    public function dispose(string $itemId, string $kind): void
    {
        if (!in_array($kind, ['return', 'donate'], true)) {
            throw new InvalidArgumentException('Choose return or donate.');
        }
        if (preg_match('/^[0-9a-fA-F-]{36}$/', $itemId) !== 1) {
            throw new InvalidArgumentException('Choose an item.');
        }
        $this->statements->change(
            'INSERT INTO item_dispositions (item_id, kind) VALUES (?::uuid, ?)',
            [$itemId, $kind]
        );
    }

    /**
     * The database writes the buy: post_expired_buy refuses a piece that is
     * not an expired consigned one, pays the consignor the owner's price, and
     * makes the piece store stock. The same form posts once.
     */
    public function buy(string $itemId, string $amountText, string $postedOn, #[\SensitiveParameter] string $token): string
    {
        if (preg_match('/^[0-9a-fA-F-]{36}$/', $itemId) !== 1) {
            throw new InvalidArgumentException('Choose an item.');
        }
        $amount = Money::parseMinor($amountText);

        return $this->postings->post(
            $postedOn,
            'post_expired_buy(?::uuid, ?, ?::date, ?)',
            [$itemId, $amount, $postedOn, $token],
            beforeCommit: function (string $journalId): void {
                $fresh = $this->statements->bound(
                    'SELECT (posting_xid = pg_current_xact_id())::text AS fresh FROM journals WHERE id = ?::uuid',
                    [$journalId]
                );
                if (RowValue::string($fresh[0]['fresh'] ?? null) === 'true') {
                    $this->audit->record('item_buy.expire', 'journal', $journalId);
                }
            },
        );
    }

    private function action(string $value): string
    {
        return in_array($value, ['return', 'donate', 'buy'], true) ? $value : 'return';
    }
}
