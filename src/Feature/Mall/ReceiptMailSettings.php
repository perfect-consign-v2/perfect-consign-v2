<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Mall;

use PerfectConsign\Shared\Database\Statements;
use PerfectConsign\Shared\Mail\SenderIdentity;
use PerfectConsign\Shared\Scalar\RowValue;

final class ReceiptMailSettings
{
    public function __construct(private readonly Statements $statements)
    {
    }

    /**
     * Who the store's mail reads as coming from: the store's name, with replies
     * going to the store's contact email, or, when it has none, a closing line
     * saying how to reach the store. Runs inside the store's role.
     */
    public function sender(): SenderIdentity
    {
        $rows = $this->statements->rows('SELECT platform.store_mail_name(current_schema()) AS name, email, phone FROM mall');
        $row = $rows[0] ?? null;
        if (!is_array($row)) {
            throw new \RuntimeException('the store settings row is missing');
        }

        return SenderIdentity::store(
            RowValue::string($row['name'] ?? null),
            RowValue::optionalString($row['email'] ?? null),
            RowValue::optionalString($row['phone'] ?? null),
        );
    }
}
