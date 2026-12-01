<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Support;

use PerfectConsign\Bootstrap\DatabaseRole;
use PerfectConsign\Feature\Mall\ReceiptMailSettings;
use PerfectConsign\Feature\Password\ResetLetter;
use PerfectConsign\Feature\Password\AccountMailbox;
use PerfectConsign\Feature\Password\ResetTokens;
use PerfectConsign\Shared\Mail\GmailSender;
use PerfectConsign\Ledger\DatabaseRefusal;
use PerfectConsign\Shared\Mail\LetterMailbox;
use PerfectConsign\Shared\Mail\MailFallback;
use PerfectConsign\Shared\Mail\OutboundMail;
use PerfectConsign\Shared\Mail\PlatformMailbox;
use PerfectConsign\Shared\Mail\PlatformOperatorNotice;
use PerfectConsign\Shared\Database\Statements;
use PDO;
use Psr\Log\AbstractLogger;
use Psr\Log\LoggerInterface;
use Psr\Log\NullLogger;

final class MailTestKit
{
    public static function resetLetter(PDO $pdo, LoggerInterface $log): ResetLetter
    {
        $statements = new Statements($pdo);
        $mail = new OutboundMail($log, new \PerfectConsign\Tests\Support\OpenMailGate());
        $notices = new PlatformOperatorNotice($log);

        return new ResetLetter(
            $pdo,
            new DatabaseRole($pdo),
            new ResetTokens($pdo),
            new AccountMailbox(
                new LetterMailbox(new ReceiptMailSettings($statements), $mail, new GmailSender($notices, $log)),
                self::platformMailbox($log),
            ),
            $log,
            $notices,
        );
    }

    /**
     * A fallback whose outbox refuses every filing, as a database that is
     * down would: a failed first try reaches the caller as it was.
     */
    public static function refusingFallback(): MailFallback
    {
        return new MailFallback(new class (new PDO('sqlite::memory:')) extends Statements {
            public function bound(string $sql, array $params): array
            {
                throw new DatabaseRefusal('the outbox is not reachable');
            }
        }, new NullLogger());
    }

    public static function platformMailbox(LoggerInterface $log): PlatformMailbox
    {
        $notices = new PlatformOperatorNotice($log);

        return new PlatformMailbox(new OutboundMail($log, new \PerfectConsign\Tests\Support\OpenMailGate()), $notices);
    }

    public static function letterMailbox(Statements $statements, OutboundMail $mail, ?LoggerInterface $log = null): LetterMailbox
    {
        $log ??= new class extends AbstractLogger {
            public function log($level, string|\Stringable $message, array $context = []): void
            {
            }
        };
        $notices = new PlatformOperatorNotice($log);

        return new LetterMailbox(
            new ReceiptMailSettings($statements),
            $mail,
            new GmailSender($notices, $log),
        );
    }
}
