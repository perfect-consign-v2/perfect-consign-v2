<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Http;

use PerfectConsign\Tests\Support\FormClient;
use PerfectConsign\Tests\Support\ProbeMall;
use PerfectConsign\Tests\Support\WebTestCase;

/**
 * Settings → Mail: a store's mail normally goes to everyone; while it goes
 * only to the owner (a store moving from PC1), mail to anyone else is stopped
 * by the database and listed here with its address and subject.
 */
final class HeldMailHttpTest extends WebTestCase
{
    private const SLUG = ProbeMall::SLUG;

    private FormClient $owner;

    protected function setUp(): void
    {
        parent::setUp();
        $this->owner = self::client();
        self::assertSees("Today's sales", $this->owner->signIn(self::SLUG, ProbeMall::USERNAME, ProbeMall::PASSWORD));
    }

    protected function tearDown(): void
    {
        ProbeMall::mailOwnerOnly(false);
        parent::tearDown();
    }

    public function testTheOwnerSeesWhoGetsMailAndWhatWasHeld(): void
    {
        ProbeMall::mailOwnerOnly(false);
        $normal = $this->owner->get('/' . self::SLUG . '/settings/mail');
        self::assertSees("This store's email goes out to everyone it is meant for.", $normal);
        self::assertStringNotContainsString('Email that was not sent', $normal->body);

        ProbeMall::mailOwnerOnly(true);
        $empty = $this->owner->get('/' . self::SLUG . '/settings/mail');
        self::assertSees("For now, this store's email goes only to you.", $empty);
        self::assertSees('No email has been held yet.', $empty);

        $tag = bin2hex(random_bytes(3));
        ProbeMall::holdMail('mae' . $tag . '@mae.example.test', 'Your weekly sales ' . $tag);
        $held = $this->owner->get('/' . self::SLUG . '/settings/mail');
        self::assertSees('Email that was not sent', $held);
        self::assertSees('mae' . $tag . '@mae.example.test', $held);
        self::assertSees('Your weekly sales ' . $tag, $held);
        self::assertStringNotContainsString('No email has been held yet.', $held->body);
    }
}
