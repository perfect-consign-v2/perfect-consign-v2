<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Mail;

use Psr\Log\LoggerInterface;

final class SmtpClient
{
    /** TLS 1.2 is the floor; STREAM_CRYPTO_METHOD_TLS_CLIENT would still allow 1.0 and 1.1. */
    public const TLS_METHODS = STREAM_CRYPTO_METHOD_TLSv1_2_CLIENT | STREAM_CRYPTO_METHOD_TLSv1_3_CLIENT;

    /** Raw bytes per RFC 2047 encoded word: 45 bytes is 60 base64 characters, 72 with the wrapper. */
    private const WORD_BYTES = 45;

    /**
     * @param null|\Closure(mixed): bool $crypto
     */
    public function __construct(
        private readonly string $host,
        private readonly int $port,
        private readonly string $username,
        #[\SensitiveParameter] private readonly string $password,
        private readonly string $from,
        private readonly LoggerInterface $logger,
        private readonly ?\Closure $crypto = null,
    ) {
    }

    /**
     * With a sender, the From header shows the sender's name and a Reply-To
     * names the sender's contact email; the address mail leaves from stays the
     * account's own. Without one, From is the bare address.
     */
    public function send(string $to, string $subject, string $body, ?SenderIdentity $sender = null): void
    {
        foreach ([$to, $this->from, $sender->replyTo ?? $to] as $address) {
            if (!MailAddress::deliverable($address)) {
                throw new \InvalidArgumentException('mail was refused');
            }
        }
        $from = $this->mailbox($sender !== null ? $sender->name : '', $this->from);
        $replyTo = $sender?->replyTo;
        $subject = $this->line($subject);
        $username = $this->line($this->username);
        $password = $this->line($this->password);
        $socket = $this->connect();
        try {
            $this->expect($socket, 220, 'greeting');
            $this->command($socket, 'EHLO perfectconsign', 250, 'ehlo');
            $this->command($socket, 'STARTTLS', 220, 'starttls');
            $crypto = $this->crypto;
            $secured = $crypto !== null
                ? $crypto($socket)
                : stream_socket_enable_crypto($socket, true, self::TLS_METHODS);
            if ($secured !== true) {
                throw new \RuntimeException('smtp send failed');
            }
            $this->command($socket, 'EHLO perfectconsign', 250, 'ehlo');
            $this->command($socket, 'AUTH LOGIN', 334, 'auth');
            $this->command($socket, base64_encode($username), 334, 'auth');
            $this->command($socket, base64_encode($password), 235, 'auth');
            $this->command($socket, 'MAIL FROM:<' . $this->from . '>', 250, 'mail');
            $this->command($socket, 'RCPT TO:<' . $to . '>', 250, 'rcpt');
            $this->command($socket, 'DATA', 354, 'data');
            $this->write($socket, $this->payload($from, $replyTo, $to, $subject, $body));
            $this->expect($socket, 250, 'data');
            $this->quit($socket);
        } finally {
            fclose($socket);
        }
    }

    /**
     * @return resource
     */
    private function connect(): mixed
    {
        $errno = 0;
        $error = '';
        $socket = stream_socket_client(
            'tcp://' . $this->host . ':' . $this->port,
            $errno,
            $error,
            15,
            STREAM_CLIENT_CONNECT,
            stream_context_create([
                'ssl' => [
                    'peer_name' => $this->host,
                    'verify_peer' => true,
                    'verify_peer_name' => true,
                    'SNI_enabled' => true,
                ],
            ])
        );
        if ($socket === false || $errno !== 0 || $error !== '') {
            throw new \RuntimeException('smtp send failed');
        }
        stream_set_timeout($socket, 15);

        return $socket;
    }

    /**
     * The server owns the message once it answers the end of DATA with 250 (RFC 5321 4.1.1.4).
     * Nothing after that may fail the send: a failed send is retried, and the retry would deliver
     * the message a second time. A refused or broken QUIT is logged and the send stands.
     */
    private function quit(mixed $socket): void
    {
        try {
            $this->command($socket, 'QUIT', 221, 'quit');
        } catch (\RuntimeException | \ErrorException $error) {
            $this->logger->warning('smtp quit failed after the message was accepted', MailDeliveryFailed::context($error, [
                'host' => $this->host,
                'message' => $error->getMessage(),
            ]));
        }
    }

    private function command(mixed $socket, string $command, int $expect, string $stage): void
    {
        $this->write($socket, $command . "\r\n");
        $this->expect($socket, $expect, $stage);
    }

    private function expect(mixed $socket, int $expect, string $stage): void
    {
        [$status, $reply] = $this->read($socket);
        if ($status === $expect) {
            return;
        }
        if ($status >= 400) {
            throw new MailDeliveryFailed($status, $stage, $reply);
        }

        throw new \RuntimeException('smtp send failed');
    }

    /**
     * @return array{0: int, 1: string}
     */
    private function read(mixed $socket): array
    {
        if (!is_resource($socket)) {
            throw new \RuntimeException('smtp send failed');
        }
        $parts = [];
        for ($line = 0; $line < 40; $line++) {
            $text = fgets($socket, 515);
            $match = [];
            if (!is_string($text)) {
                throw new \RuntimeException('smtp send failed');
            }
            $row = rtrim($text, "\r\n");
            if (preg_match('/^(\d{3})([\s-])(.*)$/', $row, $match) !== 1) {
                throw new \RuntimeException('smtp send failed');
            }
            $detail = trim($match[3]);
            if ($detail !== '') {
                $parts[] = $detail;
            }
            if ($match[2] === ' ') {
                return [(int) $match[1], implode(' ', $parts)];
            }
            if ($match[2] !== '-') {
                throw new \RuntimeException('smtp send failed');
            }
        }

        throw new \RuntimeException('smtp send failed');
    }

    private function write(mixed $socket, string $text): void
    {
        if (!is_resource($socket) || fwrite($socket, $text) === false) {
            throw new \RuntimeException('smtp send failed');
        }
    }

    private function line(string $value): string
    {
        return str_replace(["\r", "\n"], '', $value);
    }

    /**
     * An ASCII header is sent as it is. Anything else is UTF-8 sent as RFC 2047 "B" encoded words,
     * each holding whole characters, folded onto continuation lines.
     */
    private function header(string $value): string
    {
        if (preg_match('/^[\x20-\x7E]*$/', $value) === 1) {
            return $value;
        }
        $characters = [];
        if (preg_match_all('/./su', $value, $characters) === false) {
            throw new \InvalidArgumentException('mail was refused');
        }
        $words = [];
        $word = '';
        foreach ($characters[0] as $character) {
            if ($word !== '' && strlen($word . $character) > self::WORD_BYTES) {
                $words[] = $word;
                $word = '';
            }
            $word .= $character;
        }
        $words[] = $word;

        return implode("\r\n ", array_map(
            static fn (string $chunk): string => '=?UTF-8?B?' . base64_encode($chunk) . '?=',
            $words,
        ));
    }

    /**
     * `"Name" <address>` for an ASCII name, with quotes and backslashes escaped;
     * RFC 2047 encoded words for any other name. A name holding a line break or
     * any other control character is refused, so it can never start a header.
     */
    private function mailbox(string $name, string $address): string
    {
        if ($name === '') {
            return '<' . $address . '>';
        }
        if (preg_match('/[\x00-\x1F\x7F]/', $name) === 1) {
            throw new \InvalidArgumentException('mail was refused');
        }
        if (preg_match('/^[\x20-\x7E]*$/', $name) === 1) {
            return '"' . addcslashes($name, '"\\') . '" <' . $address . '>';
        }

        return $this->header($name) . ' <' . $address . '>';
    }

    private function payload(string $from, ?string $replyTo, string $to, string $subject, string $body): string
    {
        $text = str_replace(["\r\n", "\r"], "\n", $body);
        $stuffed = implode("\n", array_map(
            static fn (string $line): string => str_starts_with($line, '.') ? '.' . $line : $line,
            explode("\n", $text),
        ));

        $domain = 'localhost';
        if (preg_match('/@([A-Za-z0-9.-]+)\z/', $this->from, $match) === 1) {
            $domain = strtolower($match[1]);
        }
        $messageId = bin2hex(random_bytes(16)) . '@' . $domain;

        return 'Date: ' . gmdate('D, d M Y H:i:s O') . "\r\n"
            . 'Message-ID: <' . $messageId . ">\r\n"
            . 'From: ' . $from . "\r\n"
            . ($replyTo !== null ? 'Reply-To: <' . $replyTo . ">\r\n" : '')
            . 'To: <' . $to . ">\r\n"
            . 'Subject: ' . $this->header($subject) . "\r\n"
            . "MIME-Version: 1.0\r\n"
            . "Content-Type: text/plain; charset=utf-8\r\n"
            . "\r\n"
            . str_replace("\n", "\r\n", $stuffed)
            . "\r\n.\r\n";
    }
}
