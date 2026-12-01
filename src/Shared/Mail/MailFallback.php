<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Mail;

use PerfectConsign\Shared\Database\Statements;
use Psr\Log\LoggerInterface;

/**
 * A store letter sent now, which is not lost when the first try fails.
 *
 * A try that fails for a passing reason (the mail server could not be reached,
 * timed out, or said to try later) files the letter in the outbox, and the
 * worker tries it again by platform.mail_rules; the person sees it as sent.
 * An address the receiving server refused goes on the do-not-send list and is
 * thrown again. Anything else is thrown again.
 *
 * A letter that holds a live sign-in or reset link is never filed: a stored
 * live link is a key left lying around. Send those with the mailbox directly.
 * Runs inside the store's role.
 */
final class MailFallback
{
    public function __construct(
        private readonly Statements $statements,
        private readonly LoggerInterface $logger,
    ) {
    }

    public function send(
        LetterSender $mailbox,
        string $slug,
        string $to,
        string $subject,
        string $body,
        string $purpose,
    ): void {
        try {
            $mailbox->send($to, $subject, $body, $purpose);
        } catch (\RuntimeException $failed) {
            $this->afterFailure($failed, $slug, $to, $subject, $body, $purpose);
        }
    }

    /**
     * A worker letter: the first try under the store's name, then the outbox
     * when that try fails for a passing reason. True when the letter was sent,
     * refused for good, or filed for another try; false when it could not even
     * be filed, which is logged and leaves the job waiting.
     */
    public function attempt(
        OutboundMail $mail,
        MailBounce $bounce,
        SenderIdentity $sender,
        string $slug,
        string $to,
        string $subject,
        string $body,
        string $purpose,
    ): bool {
        try {
            try {
                MailAttempt::send($mail, $bounce, $this->logger, $to, $subject, $body, $sender);
            } catch (\RuntimeException $failed) {
                $this->afterFailure($failed, $slug, $to, $subject, $body, $purpose);
            }
        } catch (\RuntimeException $failed) {
            $this->logger->error('a letter is still waiting', MailDeliveryFailed::context($failed, [
                'email' => $to,
                'error' => $failed->getMessage(),
            ]));

            return false;
        }

        return true;
    }

    /**
     * For a caller that made the first try itself. Throws $error again unless
     * the letter was filed for another try.
     */
    public function afterFailure(
        \Throwable $error,
        string $slug,
        string $to,
        string $subject,
        string $body,
        string $purpose,
    ): void {
        if ($error instanceof MailDeliveryFailed && $error->permanent()) {
            (new MailBounce($this->statements))->mark($to);
            throw $error;
        }
        if (!$error instanceof \RuntimeException || $error->getMessage() === MailSettings::NOT_SET_UP) {
            throw $error;
        }
        $this->logger->warning('mail will be tried again by the worker', MailDeliveryFailed::context($error, [
            'slug' => $slug,
            'purpose' => $purpose,
            'message' => $error->getMessage(),
        ]));
        try {
            $this->statements->bound(
                'SELECT platform.file_outbound_mail(?::text, ?::text, ?::text, ?::text, ?::text, ?::text) AS id',
                [$slug, MailOutbox::MAILBOX_MALL, $purpose, strtolower(trim($to)), $subject, $body]
            );
        } catch (\RuntimeException $filing) {
            $this->logger->error('mail could not be filed to try again', [
                'slug' => $slug,
                'purpose' => $purpose,
                'message' => $filing->getMessage(),
            ]);
            throw $error;
        }
    }
}
