<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Shared\Mail;

use PerfectConsign\Shared\Mail\MailDeliveryFailed;
use PerfectConsign\Shared\Mail\OperatorAlertThrottle;
use PerfectConsign\Shared\Mail\PlatformOperatorNotice;
use PHPUnit\Framework\TestCase;
use Psr\Log\AbstractLogger;

final class PlatformOperatorNoticeTest extends TestCase
{
    public function testAMailFailureIsLoggedAndEmailedToThePlatformAdmin(): void
    {
        $path = tempnam(sys_get_temp_dir(), 'pc-op-');
        if ($path === false) {
            self::fail('the mail file could not be created');
        }
        $previousFile = getenv('STALL_MAIL_FILE');
        $previousAdmin = getenv('STALL_PLATFORM_ADMIN_EMAIL');
        putenv('STALL_MAIL_FILE=' . $path);
        putenv('STALL_PLATFORM_ADMIN_EMAIL=ops@example.test');
        $log = new class extends AbstractLogger {
            /** @var list<string> */
            public array $errors = [];

            /** @var list<array<string, mixed>> */
            public array $contexts = [];

            public function log($level, string|\Stringable $message, array $context = []): void
            {
                if ($level === 'error') {
                    $this->errors[] = (string) $message;
                    $this->contexts[] = $context;
                }
            }
        };
        try {
            $notices = new PlatformOperatorNotice($log, $this->throttle());
            $notices->mailFailed(
                'password reset mail was refused',
                new MailDeliveryFailed(535, 'auth', 'Username and Password not accepted'),
                [
                    'slug' => 'mall',
                ],
            );
            $text = file_get_contents($path);
            self::assertIsString($text);
            self::assertStringContainsString('To: ops@example.test', $text);
            self::assertStringContainsString('Subject: Perfect Consign: mail delivery failed', $text);
            self::assertStringContainsString('Purpose: password reset mail was refused', $text);
            self::assertStringContainsString('SMTP status: 535', $text);
            self::assertStringContainsString('SMTP reply: Username and Password not accepted', $text);
            self::assertContains('password reset mail was refused', $log->errors);
            self::assertSame('Username and Password not accepted', $log->contexts[0]['reply'] ?? null);
        } finally {
            if (is_string($previousFile) && $previousFile !== '') {
                putenv('STALL_MAIL_FILE=' . $previousFile);
            } else {
                putenv('STALL_MAIL_FILE');
            }
            if (is_string($previousAdmin) && $previousAdmin !== '') {
                putenv('STALL_PLATFORM_ADMIN_EMAIL=' . $previousAdmin);
            } else {
                putenv('STALL_PLATFORM_ADMIN_EMAIL');
            }
            if (is_file($path)) {
                unlink($path);
            }
        }
    }

    public function testMailFailureSkipsReservedContextKeysInTheEmail(): void
    {
        $path = tempnam(sys_get_temp_dir(), 'pc-op-ctx-');
        if ($path === false) {
            self::fail('the mail file could not be created');
        }
        $previousFile = getenv('STALL_MAIL_FILE');
        $previousAdmin = getenv('STALL_PLATFORM_ADMIN_EMAIL');
        putenv('STALL_MAIL_FILE=' . $path);
        putenv('STALL_PLATFORM_ADMIN_EMAIL=ops@example.test');
        $log = new class extends AbstractLogger {
            public function log($level, string|\Stringable $message, array $context = []): void
            {
            }
        };
        try {
            (new PlatformOperatorNotice($log, $this->throttle()))->mailFailed('test purpose', new \RuntimeException('boom'), [
                'message' => 'hidden',
                'status' => 'hidden',
                'stage' => 'hidden',
                'reply' => 'hidden',
                'slug' => 'mall',
            ]);
            $text = file_get_contents($path);
            self::assertIsString($text);
            self::assertStringContainsString('slug: mall', $text);
            self::assertStringNotContainsString('hidden', $text);
        } finally {
            if (is_string($previousFile) && $previousFile !== '') {
                putenv('STALL_MAIL_FILE=' . $previousFile);
            } else {
                putenv('STALL_MAIL_FILE');
            }
            if (is_string($previousAdmin) && $previousAdmin !== '') {
                putenv('STALL_PLATFORM_ADMIN_EMAIL=' . $previousAdmin);
            } else {
                putenv('STALL_PLATFORM_ADMIN_EMAIL');
            }
            if (is_file($path)) {
                unlink($path);
            }
        }
    }

    public function testInvalidPlatformAdminEmailSkipsAlert(): void
    {
        $path = tempnam(sys_get_temp_dir(), 'pc-op-admin-');
        if ($path === false) {
            self::fail('the mail file could not be created');
        }
        $previousFile = getenv('STALL_MAIL_FILE');
        $previousAdmin = getenv('STALL_PLATFORM_ADMIN_EMAIL');
        putenv('STALL_MAIL_FILE=' . $path);
        putenv('STALL_PLATFORM_ADMIN_EMAIL=not-an-email');
        $log = new class extends AbstractLogger {
            public function log($level, string|\Stringable $message, array $context = []): void
            {
            }
        };
        try {
            (new PlatformOperatorNotice($log, $this->throttle()))->serverFailed('summary only', []);
            self::assertSame('', file_get_contents($path));
        } finally {
            if (is_string($previousFile) && $previousFile !== '') {
                putenv('STALL_MAIL_FILE=' . $previousFile);
            } else {
                putenv('STALL_MAIL_FILE');
            }
            if (is_string($previousAdmin) && $previousAdmin !== '') {
                putenv('STALL_PLATFORM_ADMIN_EMAIL=' . $previousAdmin);
            } else {
                putenv('STALL_PLATFORM_ADMIN_EMAIL');
            }
            if (is_file($path)) {
                unlink($path);
            }
        }
    }

    public function testAServerFailureEmailsThePlatformAdmin(): void
    {
        $path = tempnam(sys_get_temp_dir(), 'pc-op-');
        if ($path === false) {
            self::fail('the mail file could not be created');
        }
        $previousFile = getenv('STALL_MAIL_FILE');
        $previousAdmin = getenv('STALL_PLATFORM_ADMIN_EMAIL');
        putenv('STALL_MAIL_FILE=' . $path);
        putenv('STALL_PLATFORM_ADMIN_EMAIL=ops@example.test');
        $log = new class extends AbstractLogger {
            public function log($level, string|\Stringable $message, array $context = []): void
            {
            }
        };
        try {
            (new PlatformOperatorNotice($log, $this->throttle()))->serverFailed('uncaught exception', [
                'path' => '/boom',
                'message' => 'nope',
            ]);
            $text = file_get_contents($path);
            self::assertIsString($text);
            self::assertStringContainsString('Subject: Perfect Consign: server error', $text);
            self::assertStringContainsString('path: /boom', $text);
            self::assertStringContainsString('message: nope', $text);
        } finally {
            if (is_string($previousFile) && $previousFile !== '') {
                putenv('STALL_MAIL_FILE=' . $previousFile);
            } else {
                putenv('STALL_MAIL_FILE');
            }
            if (is_string($previousAdmin) && $previousAdmin !== '') {
                putenv('STALL_PLATFORM_ADMIN_EMAIL=' . $previousAdmin);
            } else {
                putenv('STALL_PLATFORM_ADMIN_EMAIL');
            }
            if (is_file($path)) {
                unlink($path);
            }
        }
    }

    public function testARepeatedServerErrorIsMailedOnceAWindowAndCountsWhatWasHeld(): void
    {
        $path = tempnam(sys_get_temp_dir(), 'pc-op-flood-');
        if ($path === false) {
            self::fail('the mail file could not be created');
        }
        $previousFile = getenv('STALL_MAIL_FILE');
        $previousAdmin = getenv('STALL_PLATFORM_ADMIN_EMAIL');
        putenv('STALL_MAIL_FILE=' . $path);
        putenv('STALL_PLATFORM_ADMIN_EMAIL=ops@example.test');
        $log = new class extends AbstractLogger {
            /** @var list<string> */
            public array $infos = [];

            public function log($level, string|\Stringable $message, array $context = []): void
            {
                if ($level === 'info') {
                    $this->infos[] = (string) $message;
                }
            }
        };
        $directory = $this->directory();
        try {
            $notices = new PlatformOperatorNotice($log, new OperatorAlertThrottle($directory));
            for ($n = 0; $n < 50; $n++) {
                $notices->serverFailed('uncaught exception', [
                    'file' => '/src/Shared/Http/RequestUploads.php',
                    'line' => 23,
                    'request_id' => 'req-' . $n,
                    'message' => 'multi-file uploads are refused',
                ]);
            }
            $notices->serverFailed('uncaught exception', ['file' => '/src/Other.php', 'line' => 9]);
            $text = (string) file_get_contents($path);
            self::assertSame(2, substr_count($text, 'Subject: Perfect Consign: server error'));
            self::assertStringContainsString('request_id: req-0', $text);
            self::assertStringNotContainsString('request_id: req-1' . "
", $text);
            self::assertCount(49, $log->infos);

            $later = new OperatorAlertThrottle($directory, 0);
            self::assertSame(49, $later->admit('server|uncaught exception|/src/Shared/Http/RequestUploads.php|23', time()));
            self::assertSame(0, $later->admit('server|uncaught exception|/src/Shared/Http/RequestUploads.php|23', time()));
        } finally {
            if (is_string($previousFile) && $previousFile !== '') {
                putenv('STALL_MAIL_FILE=' . $previousFile);
            } else {
                putenv('STALL_MAIL_FILE');
            }
            if (is_string($previousAdmin) && $previousAdmin !== '') {
                putenv('STALL_PLATFORM_ADMIN_EMAIL=' . $previousAdmin);
            } else {
                putenv('STALL_PLATFORM_ADMIN_EMAIL');
            }
            if (is_file($path)) {
                unlink($path);
            }
        }
    }

    public function testTheThrottleSendsAgainAfterTheWindowAndSaysHowManyWereHeld(): void
    {
        $throttle = new OperatorAlertThrottle($this->directory(), 900);
        self::assertSame(0, $throttle->admit('mail|reset', 1000));
        self::assertNull($throttle->admit('mail|reset', 1001));
        self::assertNull($throttle->admit('mail|reset', 1899));
        self::assertSame(0, $throttle->admit('mail|other', 1899));
        self::assertSame(2, $throttle->admit('mail|reset', 1900));
        self::assertNull($throttle->admit('mail|reset', 1901));
    }

    public function testAThrottleThatCannotKeepStateRefusesInsteadOfFlooding(): void
    {
        $file = tempnam(sys_get_temp_dir(), 'pc-op-notdir-');
        if ($file === false) {
            self::fail('the blocker file could not be created');
        }
        set_error_handler(static function (int $severity, string $message, string $where, int $line): never {
            throw new \ErrorException($message, 0, $severity, $where, $line);
        });
        try {
            (new OperatorAlertThrottle($file . DIRECTORY_SEPARATOR . 'alerts'))->admit('x', 1);
            self::fail('a throttle without state admitted an alert');
        } catch (\ErrorException | \RuntimeException $error) {
            self::assertNotSame('', $error->getMessage());
        } finally {
            restore_error_handler();
            unlink($file);
        }
    }

    private function throttle(): OperatorAlertThrottle
    {
        return new OperatorAlertThrottle($this->directory());
    }

    private function directory(): string
    {
        return sys_get_temp_dir() . DIRECTORY_SEPARATOR . 'pc-alerts-' . bin2hex(random_bytes(6));
    }
}
