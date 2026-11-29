<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Password;

use PerfectConsign\Bootstrap\SignInGate;
use PerfectConsign\Feature\Password\CurrentPasswordCheck;
use PerfectConsign\Tests\Support\ScriptPdo;
use PerfectConsign\Tests\Support\SignInTestKit;
use PHPUnit\Framework\TestCase;

final class CurrentPasswordCheckTest extends TestCase
{
    private const TENANT = '01900000-0000-7000-8000-000000000001';

    public function testTheRightPasswordPassesAndAWrongOneIsRefused(): void
    {
        $hash = password_hash('right-pass', PASSWORD_DEFAULT);
        $check = new CurrentPasswordCheck(SignInTestKit::gate(SignInTestKit::openPdo()));
        $check->confirm(self::TENANT, 'owner', 'right-pass', $hash);

        $this->expectExceptionMessage('That password is wrong.');
        $check->confirm(self::TENANT, 'owner', 'wrong-pass', $hash);
    }

    public function testALockedAccountIsRefusedWithoutCheckingThePassword(): void
    {
        $pdo = new ScriptPdo();
        $pdo->onPrepare('sign_in_begin', [['verdict' => 'locked_pair', 'trusted' => 'f', 'alerted' => 'f']]);
        $check = new CurrentPasswordCheck(SignInTestKit::gate($pdo));

        $this->expectExceptionMessage(SignInGate::LOCKED);
        $check->confirm(self::TENANT, 'owner', 'right-pass', password_hash('right-pass', PASSWORD_DEFAULT));
    }

    public function testANameThatCannotSignInIsRefusedBeforeTheGate(): void
    {
        $check = new CurrentPasswordCheck(SignInTestKit::gate(new ScriptPdo()));

        $this->expectExceptionMessage('That sign-in was not found.');
        $check->confirm(self::TENANT, 'Owner Name', 'x', 'y');
    }
}
