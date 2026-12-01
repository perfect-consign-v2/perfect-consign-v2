<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Shared\Mail;

use PerfectConsign\Shared\Mail\MailDeliveryFailed;
use PerfectConsign\Shared\Mail\SmtpClient;
use PHPUnit\Framework\TestCase;
use Psr\Log\AbstractLogger;
use Psr\Log\LogLevel;
use Psr\Log\NullLogger;
use ReflectionMethod;

final class SmtpStageTest extends TestCase
{
    public function testALoginFailureIsNotARecipientBounce(): void
    {
        $failed = $this->stage('auth', 18771);
        self::assertSame(535, $failed->status());
        self::assertSame('auth', $failed->stage());
        self::assertSame('Username and Password not accepted', $failed->reply());
        self::assertFalse($failed->permanent());
    }

    public function testARecipientRejectionIsABounce(): void
    {
        $failed = $this->stage('rcpt', 18772);
        self::assertSame(550, $failed->status());
        self::assertSame('rcpt', $failed->stage());
        self::assertSame('no such user', $failed->reply());
        self::assertTrue($failed->permanent());
    }

    public function testAFourHundredGreetingIsADeliveryFailure(): void
    {
        $failed = $this->stage('greeting', 18774);
        self::assertSame(400, $failed->status());
        self::assertSame('greeting', $failed->stage());
        self::assertSame('no', $failed->reply());
    }

    public function testATemporaryRecipientFailureIsRetried(): void
    {
        $failed = $this->stage('later', 18773);
        self::assertSame(421, $failed->status());
        self::assertSame('rcpt', $failed->stage());
        self::assertSame('try later', $failed->reply());
        self::assertFalse($failed->permanent());
    }

    public function testAMultiLineRefusalKeepsTheServerText(): void
    {
        $failed = $this->stage('lines', 18775);
        self::assertSame(550, $failed->status());
        self::assertSame('greeting', $failed->stage());
        self::assertSame(
            '5.4.5 Daily user sending limit exceeded. 5.4.5 See the sending limits page',
            $failed->reply(),
        );
    }

    public function testMessageIdDomainComesFromFromAddress(): void
    {
        $payload = new ReflectionMethod(SmtpClient::class, 'payload');
        $client = new SmtpClient('127.0.0.1', 587, 'shop@example.test', 'secret', 'shop@example.test', new NullLogger());
        $text = $payload->invoke($client, '<shop@example.test>', null, 'ada@example.test', 'Sold', "line\n");
        self::assertIsString($text);
        self::assertMatchesRegularExpression('/Message-ID: <[0-9a-f]{32}@example\.test>/', $text);

        $fallback = new SmtpClient('127.0.0.1', 587, 'shop', 'secret', 'shop', new NullLogger());
        $plain = $payload->invoke($fallback, '<shop>', null, 'ada@example.test', 'Sold', 'line');
        self::assertIsString($plain);
        self::assertMatchesRegularExpression('/Message-ID: <[0-9a-f]{32}@localhost>/', $plain);
    }

    public function testARefusedEndOfDataIsRetriedNotBounced(): void
    {
        $failed = $this->stage('data', 18776);
        self::assertSame(451, $failed->status());
        self::assertSame('data', $failed->stage());
        self::assertFalse($failed->permanent());
    }

    public function testARefusedQuitAfterTheMessageWasAcceptedIsASend(): void
    {
        $log = new TestLogger();
        $this->accepted('quit', 18777, 'Sold today', $log);
        self::assertSame(['smtp quit failed after the message was accepted'], $log->warnings());
    }

    public function testAHangUpAfterTheMessageWasAcceptedIsASend(): void
    {
        $log = new TestLogger();
        $this->accepted('hangup', 18778, 'Sold today', $log);
        self::assertSame(['smtp quit failed after the message was accepted'], $log->warnings());
    }

    public function testAnAsciiSubjectIsSentAsItIs(): void
    {
        $log = new TestLogger();
        $message = $this->accepted('accept', 18779, 'Sold today', $log);
        self::assertSame([], $log->warnings());
        self::assertStringContainsString("\r\nSubject: Sold today\r\n", $message);
    }

    public function testANonAsciiSubjectIsEncodedWordsOfWholeCharacters(): void
    {
        $subject = str_repeat('Café crème — ', 6) . '✓';
        $message = $this->accepted('accept', 18780, $subject, new TestLogger());
        self::assertSame(1, preg_match('/\r\nSubject: (.*?)\r\nMIME-Version/s', $message, $match));
        $folded = $match[1];
        $words = explode("\r\n ", $folded);
        self::assertGreaterThan(1, count($words));
        $decoded = '';
        foreach ($words as $word) {
            self::assertLessThanOrEqual(75, strlen($word));
            self::assertSame(1, preg_match('/^=\?UTF-8\?B\?([A-Za-z0-9+\/=]+)\?=$/', $word, $part));
            $chunk = base64_decode($part[1], true);
            self::assertIsString($chunk);
            self::assertSame(1, preg_match('//u', $chunk), 'an encoded word split a character');
            $decoded .= $chunk;
        }
        self::assertSame($subject, $decoded);
    }

    public function testASubjectThatIsNotUtf8IsRefused(): void
    {
        $payload = new ReflectionMethod(SmtpClient::class, 'payload');
        $client = new SmtpClient('127.0.0.1', 587, 'shop@example.test', 'secret', 'shop@example.test', new NullLogger());
        $this->expectException(\InvalidArgumentException::class);
        $this->expectExceptionMessage('mail was refused');
        $payload->invoke($client, '<shop@example.test>', null, 'ada@example.test', "Caf\xE9", 'line');
    }

    public function testAStoreSenderShowsItsNameAndRepliesGoToTheStore(): void
    {
        $mailbox = new ReflectionMethod(SmtpClient::class, 'mailbox');
        $payload = new ReflectionMethod(SmtpClient::class, 'payload');
        $client = new SmtpClient('127.0.0.1', 587, 'notifications', 'secret', 'notifications@mail.example.test', new NullLogger());
        $from = $mailbox->invoke($client, 'Cedar "Old" Consign\\Shop', 'notifications@mail.example.test');
        self::assertSame('"Cedar \\"Old\\" Consign\\\\Shop" <notifications@mail.example.test>', $from);
        $text = $payload->invoke($client, $from, 'desk@cedar-consign.test', 'ada@example.test', 'Receipt 4', 'line');
        self::assertIsString($text);
        self::assertStringContainsString("\r\nFrom: \"Cedar \\\"Old\\\" Consign\\\\Shop\" <notifications@mail.example.test>\r\n", $text);
        self::assertStringContainsString("\r\nReply-To: <desk@cedar-consign.test>\r\nTo: <ada@example.test>\r\n", $text);
    }

    public function testANonAsciiStoreNameIsAnEncodedWord(): void
    {
        $mailbox = new ReflectionMethod(SmtpClient::class, 'mailbox');
        $client = new SmtpClient('127.0.0.1', 587, 'notifications', 'secret', 'notifications@mail.example.test', new NullLogger());
        $from = $mailbox->invoke($client, 'Café Consign', 'notifications@mail.example.test');
        self::assertSame('=?UTF-8?B?' . base64_encode('Café Consign') . '?= <notifications@mail.example.test>', $from);
    }

    public function testAStoreNameThatCouldStartAHeaderIsRefused(): void
    {
        $mailbox = new ReflectionMethod(SmtpClient::class, 'mailbox');
        $client = new SmtpClient('127.0.0.1', 587, 'notifications', 'secret', 'notifications@mail.example.test', new NullLogger());
        $this->expectException(\InvalidArgumentException::class);
        $this->expectExceptionMessage('mail was refused');
        $mailbox->invoke($client, "Cedar\r\nBcc: eve@evil.test", 'notifications@mail.example.test');
    }

    public function testNoSenderKeepsTheBareAddress(): void
    {
        $mailbox = new ReflectionMethod(SmtpClient::class, 'mailbox');
        $client = new SmtpClient('127.0.0.1', 587, 'notifications', 'secret', 'notifications@mail.example.test', new NullLogger());
        self::assertSame('<notifications@mail.example.test>', $mailbox->invoke($client, '', 'notifications@mail.example.test'));
    }

    public function testTheTlsFloorIsOneTwo(): void
    {
        self::assertSame(
            STREAM_CRYPTO_METHOD_TLSv1_2_CLIENT | STREAM_CRYPTO_METHOD_TLSv1_3_CLIENT,
            SmtpClient::TLS_METHODS,
        );
        $clientBit = STREAM_CRYPTO_METHOD_TLSv1_0_CLIENT & STREAM_CRYPTO_METHOD_TLSv1_2_CLIENT;
        $old = (STREAM_CRYPTO_METHOD_TLSv1_0_CLIENT | STREAM_CRYPTO_METHOD_TLSv1_1_CLIENT) & ~$clientBit;
        self::assertSame(0, SmtpClient::TLS_METHODS & $old);
    }

    private function stage(string $mode, int $port): MailDeliveryFailed
    {
        [$process, $pipes] = $this->start($mode, $port, null);
        try {
            $client = new SmtpClient('127.0.0.1', $port, 'shop@example.test', 'secret', 'shop@example.test', new NullLogger(), static fn (mixed $socket): bool => true);
            $client->send('ada@example.test', 'Sold today', 'one line');
            self::fail('the smtp stand-in accepted the message');
        } catch (MailDeliveryFailed $failed) {
            return $failed;
        } finally {
            $this->stop($process, $pipes);
        }
    }

    private function accepted(string $mode, int $port, string $subject, TestLogger $log): string
    {
        $file = tempnam(sys_get_temp_dir(), 'pc-smtp-message');
        self::assertIsString($file);
        [$process, $pipes] = $this->start($mode, $port, $file);
        try {
            $client = new SmtpClient('127.0.0.1', $port, 'shop@example.test', 'secret', 'shop@example.test', $log, static fn (mixed $socket): bool => true);
            $client->send('ada@example.test', $subject, 'one line');
        } finally {
            $this->stop($process, $pipes);
        }
        $message = file_get_contents($file);
        unlink($file);
        self::assertIsString($message);
        self::assertNotSame('', $message);

        return $message;
    }

    /**
     * @return array{0: resource, 1: array<int, resource>}
     */
    private function start(string $mode, int $port, ?string $messageFile): array
    {
        $command = [PHP_BINARY, dirname(__DIR__, 2) . DIRECTORY_SEPARATOR . 'Support' . DIRECTORY_SEPARATOR . 'fake-smtp.php', $mode, (string) $port];
        $env = getenv();
        if ($messageFile !== null) {
            $env['FAKE_SMTP_MESSAGE'] = $messageFile;
        }
        $process = proc_open($command, [1 => ['pipe', 'w'], 2 => ['pipe', 'w']], $pipes, null, $env);
        if (!is_resource($process)) {
            self::fail('the smtp stand-in did not start');
        }
        $ready = fgets($pipes[1]);
        if ($ready !== "listening\n") {
            self::fail('the smtp stand-in did not listen on port ' . $port);
        }

        return [$process, $pipes];
    }

    /**
     * @param resource $process
     * @param array<int, resource> $pipes
     */
    private function stop(mixed $process, array $pipes): void
    {
        foreach ($pipes as $pipe) {
            if (is_resource($pipe)) {
                stream_get_contents($pipe);
                fclose($pipe);
            }
        }
        proc_close($process);
    }
}

final class TestLogger extends AbstractLogger
{
    /** @var list<string> */
    private array $warnings = [];

    public function log($level, string|\Stringable $message, array $context = []): void
    {
        if ($level === LogLevel::WARNING) {
            $this->warnings[] = (string) $message;
        }
    }

    /**
     * @return list<string>
     */
    public function warnings(): array
    {
        return $this->warnings;
    }
}
