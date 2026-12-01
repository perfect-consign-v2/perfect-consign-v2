<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Http;

use PerfectConsign\Tests\Support\FormClient;
use PerfectConsign\Tests\Support\ProbeMall;
use PerfectConsign\Tests\Support\WebTestCase;

final class StaffManagerCoverageTest extends WebTestCase
{
    private const SLUG = ProbeMall::SLUG;

    private FormClient $client;

    protected function setUp(): void
    {
        parent::setUp();
        $this->client = self::client();
        $this->client->signIn(self::SLUG, ProbeMall::USERNAME, ProbeMall::PASSWORD);
        $this->client->get('/' . self::SLUG . '/staff');
    }

    public function testAManagerIsAddedAndReplaced(): void
    {
        $page = $this->client->get('/' . self::SLUG . '/staff');
        self::assertSees('Staff', $page);
        self::assertSees('Add a person', $page);
        $username = 'm' . bin2hex(random_bytes(4));
        $refused = $this->client->post('/' . self::SLUG . '/staff', [
            'role' => 'manager',
            'display_name' => 'Manager',
            'username' => $username,
            'password' => 'short',
            'email' => $username . '@example.test',
        ]);
        self::assertSees('at least 8 characters', $refused);
        $added = $this->client->post('/' . self::SLUG . '/staff', [
            'role' => 'manager',
            'display_name' => 'Manager',
            'username' => $username,
            'password' => 'manager-pass',
            'email' => $username . '@example.test',
        ]);
        self::assertSees('Manager added.', $added);
        $id = $this->match(
            $added->body,
            '#\(' . preg_quote($username, '#') . '\).*?/staff/([0-9a-fA-F-]{36})/manager-password#s'
        );
        $saved = $this->client->post('/' . self::SLUG . '/staff/' . $id . '/manager-password', [
            'password' => 'manager-next',
            'email' => $username . '@example.test',
        ]);
        self::assertSees('Manager password saved.', $saved);
        $missing = $this->client->post('/' . self::SLUG . '/staff/00000000-0000-7000-8000-000000000099/manager-password', [
            'password' => 'manager-next',
            'email' => $username . '@example.test',
        ]);
        self::assertSees('Choose a manager.', $missing);

        $this->client->post('/' . self::SLUG . '/logout', []);
        $asManager = $this->client->signInByEmail($username . '@example.test', 'manager-next');
        self::assertSame(200, $asManager->status);
        self::assertSees('Manager', $asManager);
        self::assertSees('Sell', $asManager);
        self::assertSees('View payouts', $asManager);
        self::assertStringContainsString('nav-group-label">People</div>', $asManager->body);
        self::assertStringNotContainsString('nav-label">Staff</span>', $asManager->body);
        self::assertStringNotContainsString('>Settings<', $asManager->body);

        // A manager reads the seller and booth lists but never posts their money terms.
        $vendors = $this->client->get('/' . self::SLUG . '/vendors');
        self::assertSame(200, $vendors->status);
        self::assertStringNotContainsString('/' . self::SLUG . '/vendors/new"', $vendors->body);
        $booths = $this->client->get('/' . self::SLUG . '/booths');
        self::assertSame(200, $booths->status);
        self::assertStringNotContainsString('/' . self::SLUG . '/booths/new"', $booths->body);
        self::assertSame(404, $this->client->get('/' . self::SLUG . '/vendors/new')->status);
        self::assertSame(404, $this->client->post('/' . self::SLUG . '/vendors', ['code' => 'MGR'])->status);
        self::assertSame(404, $this->client->post('/' . self::SLUG . '/booths', ['code' => 'MGR'])->status);
        self::assertSame(404, $this->client->post('/' . self::SLUG . '/offers', ['name' => 'MGR'])->status);
        self::assertSame(
            404,
            $this->client->post('/' . self::SLUG . '/vendors/00000000-0000-7000-8000-000000000099/sign-in', [])->status,
        );
    }

    private function match(string $html, string $pattern): string
    {
        self::assertSame(1, preg_match($pattern, $html, $match), $pattern);

        return $match[1];
    }
}
