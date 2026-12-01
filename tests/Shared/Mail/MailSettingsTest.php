<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Shared\Mail;

use PerfectConsign\Shared\Mail\FileTransport;
use PerfectConsign\Shared\Mail\MailSettings;
use PerfectConsign\Shared\Mail\SmtpTransport;
use PerfectConsign\Tests\Support\TestEnv;
use PHPUnit\Framework\TestCase;
use Psr\Log\NullLogger;

final class MailSettingsTest extends TestCase
{
    private const CLEAR = [
        'STALL_MAIL_TRANSPORT' => null,
        'STALL_MAIL_FILE' => null,
        'STALL_MAIL_FROM' => null,
        'STALL_SMTP_HOST' => null,
        'STALL_SMTP_PORT' => null,
        'STALL_SMTP_USERNAME' => null,
        'STALL_SMTP_PASSWORD' => null,
    ];

    public function testNothingSetMeansMailIsNotSetUp(): void
    {
        TestEnv::with(self::CLEAR, static function (): void {
            $settings = new MailSettings();
            self::assertNull($settings->transportName());
            self::assertFalse($settings->configured());
        });
    }

    public function testTheTransportSettingPicksSmtp(): void
    {
        TestEnv::with(self::CLEAR, static function (): void {
            TestEnv::with([
                'STALL_MAIL_TRANSPORT' => 'smtp',
                'STALL_MAIL_FROM' => 'notifications@mail.example.test',
                'STALL_SMTP_HOST' => 'mail.example.test',
                'STALL_SMTP_USERNAME' => 'notifications',
                'STALL_SMTP_PASSWORD' => 'secret',
                'STALL_MAIL_FILE' => sys_get_temp_dir() . DIRECTORY_SEPARATOR . 'pc-mail-settings.txt',
            ], static function (): void {
                $settings = new MailSettings();
                self::assertSame('smtp', $settings->transportName());
                self::assertTrue($settings->configured());
                self::assertInstanceOf(SmtpTransport::class, $settings->transport(new NullLogger()));
                self::assertInstanceOf(FileTransport::class, $settings->noteFile());
            });
        });
    }

    public function testSmtpNeedsTheFromAddress(): void
    {
        TestEnv::with(self::CLEAR, static function (): void {
            TestEnv::with([
                'STALL_MAIL_TRANSPORT' => 'smtp',
                'STALL_SMTP_HOST' => 'mail.example.test',
                'STALL_SMTP_USERNAME' => 'notifications',
                'STALL_SMTP_PASSWORD' => 'secret',
            ], static function (): void {
                $settings = new MailSettings();
                self::assertFalse($settings->configured());
                try {
                    $settings->transport(new NullLogger());
                    self::fail('smtp ran without a from address');
                } catch (\RuntimeException $error) {
                    self::assertSame(MailSettings::NOT_SET_UP, $error->getMessage());
                }
            });
        });
    }

    public function testPostmarkIsNotBuiltYetSoItIsNotSetUp(): void
    {
        TestEnv::with(self::CLEAR, static function (): void {
            TestEnv::with(['STALL_MAIL_TRANSPORT' => 'postmark'], static function (): void {
                self::assertNull((new MailSettings())->transportName());
                self::assertFalse((new MailSettings())->configured());
            });
        });
    }

    public function testAnEmptyTransportFallsBackToTheMailFile(): void
    {
        TestEnv::with(self::CLEAR, static function (): void {
            TestEnv::with(['STALL_MAIL_FILE' => sys_get_temp_dir() . DIRECTORY_SEPARATOR . 'pc-mail-settings.txt'], static function (): void {
                $settings = new MailSettings();
                self::assertSame('file', $settings->transportName());
                self::assertInstanceOf(FileTransport::class, $settings->transport(new NullLogger()));
            });
        });
    }

    public function testTheFileTransportWithoutAFileIsNotSetUp(): void
    {
        TestEnv::with(self::CLEAR, static function (): void {
            TestEnv::with(['STALL_MAIL_TRANSPORT' => 'file'], static function (): void {
                self::assertFalse((new MailSettings())->configured());
            });
        });
    }
}
