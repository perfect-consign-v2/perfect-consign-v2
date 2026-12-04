<?php

declare(strict_types=1);

namespace PerfectConsign\Bootstrap;

use PerfectConsign\Shared\Database\Statements;

/**
 * A posting a person dated. The database takes the store's today as it is; an
 * earlier day only from the owner, with a reason it keeps (owner_backdate),
 * written in the same transaction as the posting so that it covers that
 * posting and nothing else. PHP decides nothing here: it passes the day, the
 * reason and who is signed in, and the database refuses what is not allowed.
 */
final class Backdate
{
    public function __construct(
        private readonly Statements $statements,
        private readonly Actor $actor,
    ) {
    }

    /**
     * @template T
     * @param callable(): T $post
     * @return T
     */
    public function dated(string $date, string $reason, callable $post): mixed
    {
        $result = null;
        $this->statements->transaction(function () use ($date, $reason, $post, &$result): void {
            // A day that is not a date is left to the posting function, which
            // says what is wrong with it in a plain sentence.
            $account = $this->actor->account();
            $this->statements->bound(
                'SELECT owner_backdate(?::date, ?, ?::uuid, ?)::text AS kept',
                [
                    preg_match('/^\d{4}-\d{2}-\d{2}$/', $date) === 1 ? $date : null,
                    $reason,
                    $account === '' ? null : $account,
                    $this->actor->username(),
                ],
            );
            $result = $post();
        });

        /** @var T $result */
        return $result;
    }
}
