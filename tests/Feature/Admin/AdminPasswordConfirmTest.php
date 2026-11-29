<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Admin;

use PerfectConsign\Bootstrap\SignInGate;
use PerfectConsign\Bootstrap\SignInLocked;
use PerfectConsign\Feature\Admin\AdminPasswordSave;
use PerfectConsign\Tests\Support\ScriptPdo;
use PerfectConsign\Tests\Support\SignInTestKit;
use PHPUnit\Framework\TestCase;

final class AdminPasswordConfirmTest extends TestCase
{
    public function testTheRightCurrentPasswordPassesAndAWrongOneIsRefused(): void
    {
        $hash = password_hash('current-pass', PASSWORD_DEFAULT);
        $open = SignInTestKit::openPdo();
        $save = new AdminPasswordSave($open, SignInTestKit::gate($open));

        $save->confirmCurrent('admin@example.test', 'current-pass', $hash);

        try {
            $save->confirmCurrent('admin@example.test', 'wrong-pass', $hash);
            self::fail('a wrong current password was accepted');
        } catch (\InvalidArgumentException $error) {
            self::assertSame('That password is wrong.', $error->getMessage());
        }
    }

    public function testALockedAdminIsRefusedWithTheLockedLine(): void
    {
        $pdo = new ScriptPdo();
        $pdo->onPrepare('sign_in_begin', [['verdict' => 'locked_pair', 'trusted' => 'f', 'alerted' => 'f']]);
        $save = new AdminPasswordSave($pdo, SignInTestKit::gate($pdo));

        try {
            $save->confirmCurrent('admin@example.test', 'current-pass', password_hash('current-pass', PASSWORD_DEFAULT));
            self::fail('a locked admin confirmed a password');
        } catch (\InvalidArgumentException $error) {
            self::assertSame(SignInGate::LOCKED, $error->getMessage());
            self::assertInstanceOf(SignInLocked::class, $error->getPrevious());
        }
    }
}
