<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Support;

use PerfectConsign\Feature\Mall\ReceiptMailSettings;
use PerfectConsign\Shared\Database\Statements;
use PerfectConsign\Shared\Jobs\DigestJob;
use PerfectConsign\Shared\Jobs\JobAttention;
use PerfectConsign\Shared\Jobs\JobDispatch;
use PerfectConsign\Shared\Jobs\JobQueue;
use PerfectConsign\Shared\Jobs\JobRunner;
use PerfectConsign\Shared\Jobs\JobSchedule;
use PerfectConsign\Shared\Jobs\LateFeeJob;
use PerfectConsign\Shared\Jobs\MarkdownJob;
use PerfectConsign\Shared\Jobs\OutboundMailJob;
use PerfectConsign\Shared\Jobs\ProbeBanDigestJob;
use PerfectConsign\Shared\Jobs\ReconcileJob;
use PerfectConsign\Shared\Jobs\SaleNoticeJob;
use PerfectConsign\Shared\Jobs\VendorLetterJob;
use PerfectConsign\Shared\Jobs\WorkerRuns;
use PerfectConsign\Shared\Log\PrivateLog;
use PerfectConsign\Shared\Mail\GmailSender;
use PerfectConsign\Shared\Mail\LetterMailbox;
use PerfectConsign\Shared\Mail\MailBounce;
use PerfectConsign\Shared\Mail\MailOutbox;
use PerfectConsign\Shared\Mail\MailProgress;
use PerfectConsign\Shared\Mail\OutboundMail;
use PerfectConsign\Shared\Mail\PlatformMailbox;
use PerfectConsign\Shared\Mail\PlatformOperatorNotice;
use PDO;
use RuntimeException;

final class MailWorker
{
    public static function flush(): void
    {
        $host = getenv('STALL_DB_HOST');
        $port = getenv('STALL_DB_PORT');
        $name = getenv('STALL_DB_NAME');
        $password = getenv('STALL_WORKER_PASSWORD');
        if (!is_string($host) || $host === '' || !is_string($port) || $port === '' || !is_string($name) || $name === '' || !is_string($password) || $password === '') {
            throw new RuntimeException('STALL_DB_HOST, STALL_DB_PORT, STALL_DB_NAME, and STALL_WORKER_PASSWORD are required');
        }
        $previousMail = getenv('STALL_MAIL_FILE');
        putenv('STALL_MAIL_FILE=' . ProbeServer::mailFile());
        try {
            $pdo = new PDO(
                'pgsql:host=' . $host . ';port=' . $port . ';dbname=' . $name,
                'stall_worker',
                $password,
                [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION]
            );
            $logger = PrivateLog::logger(dirname(__DIR__, 2), 'app.log');
            $queue = new JobQueue();
            $mail = new OutboundMail($logger, new \PerfectConsign\Tests\Support\OpenMailGate());
            $notices = new PlatformOperatorNotice($logger);
            $gmail = new GmailSender($notices, $logger);
            $statements = new Statements($pdo);
            $bounce = new MailBounce($statements);
            $mailbox = new LetterMailbox(new ReceiptMailSettings($statements), $mail, $gmail);
            $runner = new JobRunner(
                $pdo,
                $queue,
                $logger,
                new JobSchedule($pdo, $queue, $logger),
                new JobDispatch(
                    new LateFeeJob($pdo),
                    new DigestJob($pdo, $mail, $bounce, $logger, new MailProgress()),
                    new ReconcileJob($pdo),
                    new SaleNoticeJob($statements, $mail, $bounce, $logger, new MailProgress()),
                    new VendorLetterJob($statements, $mailbox, $bounce, $logger),
                    new MarkdownJob($pdo),
                    new OutboundMailJob(
                        new MailOutbox($pdo),
                        $mailbox,
                        new PlatformMailbox($mail, $notices),
                        new \PerfectConsign\Shared\Mail\PlatformOperatorNotice(new \Psr\Log\NullLogger()),
                    ),
                    new ProbeBanDigestJob($pdo, new MailOutbox($pdo)),
                    new \PerfectConsign\Shared\Jobs\PlatformJobs($pdo, new \PerfectConsign\Shared\Jobs\StoreProvisionJob($pdo, new MailOutbox($pdo), dirname(__DIR__, 2) . '/sql', (string) getenv('STALL_PUBLIC_ORIGIN'))),
                ),
                new WorkerRuns($pdo),
                new JobAttention($pdo, $mail, $notices),
            );
            $runner->pass('test-mail');
        } finally {
            if (is_string($previousMail) && $previousMail !== '') {
                putenv('STALL_MAIL_FILE=' . $previousMail);
            } else {
                putenv('STALL_MAIL_FILE');
            }
        }
    }
}
