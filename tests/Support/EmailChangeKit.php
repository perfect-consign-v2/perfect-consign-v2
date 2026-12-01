<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Support;

use PerfectConsign\Bootstrap\DatabaseRole;
use PerfectConsign\Bootstrap\SignInDirectory;
use PerfectConsign\Feature\Mall\ReceiptMailSettings;
use PerfectConsign\Feature\Password\AccountMailbox;
use PerfectConsign\Feature\Password\EmailChangeLetter;
use PerfectConsign\Feature\Password\EmailChangeRequest;
use PerfectConsign\Feature\Password\EmailChanges;
use PerfectConsign\Feature\Password\OwnPassword;
use PerfectConsign\Feature\Password\RecoveryAddress;
use PerfectConsign\Feature\Password\SignInEmail;
use PerfectConsign\Shared\Database\Statements;
use PerfectConsign\Shared\Mail\GmailSender;
use PerfectConsign\Shared\Mail\LetterMailbox;
use PerfectConsign\Shared\Mail\OutboundMail;
use PerfectConsign\Shared\Mail\PlatformOperatorNotice;
use PDO;
use Psr\Log\NullLogger;

/** The real email-change wiring over a test connection and statements. */
final class EmailChangeKit
{
    public static function request(
        PDO $pdo,
        DatabaseRole $roles,
        Statements $statements,
        OwnPassword $passwords,
    ): EmailChangeRequest {
        $logger = new NullLogger();
        $mailbox = new LetterMailbox(
            new ReceiptMailSettings($statements),
            new OutboundMail($logger, new \PerfectConsign\Tests\Support\OpenMailGate()),
            new GmailSender(new PlatformOperatorNotice($logger), $logger),
        );

        return new EmailChangeRequest(
            $roles,
            $passwords,
            new RecoveryAddress(),
            new SignInDirectory($pdo),
            new EmailChanges($pdo),
            new EmailChangeLetter($roles, new AccountMailbox($mailbox, MailTestKit::platformMailbox($logger)), $logger, new \PerfectConsign\Shared\Mail\MailFallback(new \PerfectConsign\Shared\Database\Statements($pdo), new \Psr\Log\NullLogger())),
            new SignInEmail($pdo, $roles),
        );
    }
}
