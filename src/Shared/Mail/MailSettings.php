<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Mail;

use PerfectConsign\Shared\Http\AppEnvironment;
use Psr\Log\LoggerInterface;

/**
 * The one reading of the mail settings in the environment.
 *
 * STALL_MAIL_TRANSPORT picks how every mail leaves: `smtp` (STALL_SMTP_HOST,
 * STALL_SMTP_PORT, STALL_SMTP_USERNAME, STALL_SMTP_PASSWORD) or `file`
 * (STALL_MAIL_FILE). `postmark` is kept for go-live and is not built yet, so
 * it counts as not set up. When STALL_MAIL_TRANSPORT is empty, a set
 * STALL_MAIL_FILE means `file`, and otherwise complete SMTP settings mean
 * `smtp`, so a computer set up before the setting existed keeps working.
 *
 * STALL_MAIL_FROM is the address every mail leaves from, the platform's and
 * every store's. SMTP needs it; the file writes it when it is set.
 *
 * STALL_MAIL_FILE also gets a copy of every mail a safety check stopped,
 * whatever the transport, marked "Not sent".
 */
final class MailSettings
{
    public const NOT_SET_UP = 'smtp is not configured';

    public const TRANSPORTS = ['smtp', 'file'];

    public function transportName(): ?string
    {
        $chosen = strtolower($this->text('STALL_MAIL_TRANSPORT'));
        if ($chosen === '') {
            if ($this->file() !== '') {
                return 'file';
            }

            return $this->smtp() !== null ? 'smtp' : null;
        }

        return in_array($chosen, self::TRANSPORTS, true) ? $chosen : null;
    }

    public function configured(): bool
    {
        return match ($this->transportName()) {
            'file' => $this->file() !== '',
            'smtp' => $this->smtp() !== null,
            default => false,
        };
    }

    public function transport(LoggerInterface $logger): MailTransport
    {
        $name = $this->transportName();
        if ($name === 'file' && $this->file() !== '') {
            return new FileTransport($this->file(), $this->from());
        }
        $account = $this->smtp();
        if ($name === 'smtp' && $account !== null) {
            return new SmtpTransport($account, $logger);
        }

        throw new \RuntimeException(self::NOT_SET_UP);
    }

    /**
     * The file a stopped mail is copied to, or null when STALL_MAIL_FILE is not set.
     */
    public function noteFile(): ?FileTransport
    {
        $file = $this->file();

        return $file === '' ? null : new FileTransport($file, $this->from());
    }

    public function file(): string
    {
        $file = getenv('STALL_MAIL_FILE');

        return is_string($file) ? $file : '';
    }

    public function from(): string
    {
        return strtolower($this->text('STALL_MAIL_FROM'));
    }

    /**
     * True only on the live site. Everywhere else mail goes only to the dev recipient list.
     */
    public function production(): bool
    {
        return AppEnvironment::currentProductionLike();
    }

    /**
     * @return array{host: string, port: int, username: string, password: string, from: string}|null
     */
    public function smtp(): ?array
    {
        $host = $this->text('STALL_SMTP_HOST');
        $username = $this->text('STALL_SMTP_USERNAME');
        $password = $this->raw('STALL_SMTP_PASSWORD');
        $from = $this->from();
        if ($username === '' || $password === '' || $from === '') {
            return null;
        }
        if (preg_match('/^[A-Za-z0-9.-]+$/', $host) !== 1 || !MailAddress::deliverable($from)) {
            return null;
        }
        $port = $this->port();
        if ($port === null) {
            return null;
        }

        return [
            'host' => $host,
            'port' => $port,
            'username' => $username,
            'password' => $password,
            'from' => $from,
        ];
    }

    private function text(string $name): string
    {
        return trim($this->raw($name));
    }

    private function raw(string $name): string
    {
        $value = getenv($name);

        return is_string($value) ? $value : '';
    }

    private function port(): ?int
    {
        $port = getenv('STALL_SMTP_PORT');
        if (!is_string($port) || $port === '') {
            return 587;
        }
        if (ctype_digit($port) !== true) {
            return null;
        }
        $number = (int) $port;
        if ($number < 1 || $number > 65535) {
            return null;
        }

        return $number;
    }
}
