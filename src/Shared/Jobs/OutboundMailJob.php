<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Jobs;

use PerfectConsign\Shared\Mail\LetterMailbox;
use PerfectConsign\Shared\Mail\MailDeliveryFailed;
use PerfectConsign\Shared\Mail\MailOutbox;
use PerfectConsign\Shared\Mail\PlatformMailbox;
use PerfectConsign\Shared\Mail\PlatformOperatorNotice;
use RuntimeException;

/**
 * Sends one mail from the outbox. A mail a safety check stopped, or whose
 * address the receiving server refused, is closed with the reason and never
 * tried again; a refused address also goes on the do-not-send list. A try that
 * fails for a passing reason files the next try by platform.mail_rules, and
 * the job itself ends without an error. The platform admin is told once mail
 * has been failing for longer than the rules allow, and when a mail is given up.
 */
final class OutboundMailJob
{
    public function __construct(
        private readonly MailOutbox $outbox,
        private readonly LetterMailbox $mailbox,
        private readonly PlatformMailbox $platform,
        private readonly PlatformOperatorNotice $notices,
    ) {
    }

    public function send(string $mailId): void
    {
        $row = $this->outbox->open($mailId);
        if ($row === null) {
            throw new RuntimeException('a mail is missing');
        }
        if ($row['sent_at'] !== '' || $row['closed_at'] !== '') {
            return;
        }
        if (!in_array($row['mailbox'], [MailOutbox::MAILBOX_MALL, MailOutbox::MAILBOX_PLATFORM], true)) {
            throw new RuntimeException('the mailbox is not a mailbox');
        }
        try {
            $held = $this->deliver($row);
        } catch (MailDeliveryFailed $failed) {
            $failed->permanent() ? $this->refused($row) : $this->later($row, $failed);

            return;
        } catch (RuntimeException $failed) {
            $this->later($row, $failed);

            return;
        }
        if ($held !== null) {
            $this->outbox->close($row['id'], $held);

            return;
        }
        $this->outbox->markSent($row['id']);
    }

    /**
     * @param array{mailbox: string, purpose: string, address: string, subject: string, body: string} $row
     * @return string|null why the mail was stopped, or null when it was sent
     */
    private function deliver(array $row): ?string
    {
        return $row['mailbox'] === MailOutbox::MAILBOX_MALL
            ? $this->mailbox->send($row['address'], $row['subject'], $row['body'], $row['purpose'])
            : $this->platform->attempt($row['address'], $row['subject'], $row['body']);
    }

    /**
     * @param array{id: string, address: string} $row
     */
    private function refused(array $row): void
    {
        $this->outbox->suppress($row['address'], 'outbound mail ' . $row['id']);
        $this->outbox->close($row['id'], MailOutbox::REFUSED);
    }

    /**
     * @param array{id: string, tenant: string, mailbox: string, purpose: string, address: string} $row
     */
    private function later(array $row, RuntimeException $failed): void
    {
        $next = $this->outbox->retry($row['id'], $failed->getMessage());
        $context = [
            'tenant' => $row['tenant'],
            'mailbox' => $row['mailbox'],
            'mail_purpose' => $row['purpose'],
        ];
        if ($next['gave_up']) {
            $this->notices->mailFailed('a mail kept failing until its retry time ran out and was not sent', $failed, $context);

            return;
        }
        if ($next['alert']) {
            $this->notices->mailFailed('mail has been failing for a while and is being tried again', $failed, $context);
        }
    }
}
