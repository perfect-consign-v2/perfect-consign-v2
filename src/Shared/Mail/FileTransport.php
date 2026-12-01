<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Mail;

/**
 * Writes each mail to STALL_MAIL_FILE instead of sending it, for a computer
 * that has no mail server. A mail a safety check stopped is written there too,
 * marked "Not sent", so a developer can still read it.
 */
final class FileTransport implements MailTransport
{
    public function __construct(
        private readonly string $path,
        private readonly string $from,
    ) {
    }

    public function name(): string
    {
        return 'file';
    }

    public function send(MailMessage $message): void
    {
        $this->write($message, '');
    }

    public function note(MailMessage $message, string $reason): void
    {
        $this->write($message, $reason);
    }

    private function write(MailMessage $message, string $reason): void
    {
        if ($this->path === '' || is_dir($this->path)) {
            throw new \RuntimeException('mail file write failed');
        }
        $from = '"' . addcslashes($message->sender->name, "\"\\") . '"';
        if ($this->from !== '') {
            $from .= ' <' . $this->from . '>';
        }
        $text = 'From: ' . $from . "\n";
        if ($message->sender->replyTo !== null) {
            $text .= 'Reply-To: <' . $message->sender->replyTo . ">\n";
        }
        if ($reason !== '') {
            $text .= 'Not sent: ' . $reason . "\n";
        }
        $text .= 'To: ' . $message->to . "\nSubject: " . $message->subject . "\n\n" . $message->body . "\n";
        if (file_put_contents($this->path, $text, FILE_APPEND) === false) {
            throw new \RuntimeException('mail file write failed');
        }
    }
}
