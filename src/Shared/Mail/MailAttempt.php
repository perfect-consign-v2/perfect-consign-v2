<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Mail;

use Psr\Log\LoggerInterface;

/**
 * One store letter from a worker job. An address the receiving server refused
 * is marked bounced and the attempt ends there; any other failure is thrown,
 * for the caller to file the letter for another try (MailFallback).
 */
final class MailAttempt
{
    public static function send(
        OutboundMail $mail,
        MailBounce $bounce,
        LoggerInterface $logger,
        string $email,
        string $subject,
        string $body,
        SenderIdentity $sender,
    ): void {
        try {
            $mail->deliver($email, $subject, $body, $sender);
        } catch (MailDeliveryFailed $failed) {
            $logger->error('mail was not delivered', MailDeliveryFailed::context($failed));
            if ($failed->permanent()) {
                $bounce->mark($email);

                return;
            }
            throw $failed;
        }
    }
}
