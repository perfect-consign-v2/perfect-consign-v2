<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Password;

use PerfectConsign\Bootstrap\DatabaseRole;
use PerfectConsign\Bootstrap\SignInGate;
use PerfectConsign\Feature\Password\CurrentPasswordCheck;
use PerfectConsign\Feature\Password\OwnPassword;
use PerfectConsign\Feature\Password\PasswordChoice;
use PerfectConsign\Feature\Password\RecoveryAddress;
use PerfectConsign\Shared\Tenant\TenantRecord;
use PerfectConsign\Tests\Support\ScriptPdo;
use PerfectConsign\Tests\Support\SignInTestKit;
use PDO;
use PDOStatement;
use PHPUnit\Framework\TestCase;

final class OwnPasswordConfirmTest extends TestCase
{
    private const ACCOUNT = '01900000-0000-7000-8000-0000000000c1';

    /** @var list<string> */
    private array $executed = [];

    /** @var list<list<mixed>> */
    private array $updates = [];

    public function testAnOwnerConfirmsWithTheStoredPasswordAndTheRoleComesBack(): void
    {
        $own = $this->own($this->hash('current-pass'), '4');

        $own->confirmOwner($this->tenant(), self::ACCOUNT, 'ada', 'current-pass');

        self::assertSame('SET ROLE stall_poster', end($this->executed));
        self::assertContains('RESET ROLE', $this->executed);
        try {
            $own->confirmOwner($this->tenant(), self::ACCOUNT, 'ada', 'wrong-pass');
            self::fail('a wrong owner password was confirmed');
        } catch (\InvalidArgumentException $error) {
            self::assertSame('That password is wrong.', $error->getMessage());
        }
        self::assertSame('SET ROLE stall_poster', end($this->executed));
    }

    public function testAnOwnerWithoutAStoredPasswordIsNotFound(): void
    {
        $own = $this->own(false, '4');

        try {
            $own->confirmOwner($this->tenant(), self::ACCOUNT, 'ada', 'current-pass');
            self::fail('a missing owner row was confirmed');
        } catch (\InvalidArgumentException $error) {
            self::assertSame('That sign-in was not found.', $error->getMessage());
        }
        self::assertSame('SET ROLE stall_poster', end($this->executed));
    }

    public function testAStaffMemberConfirmsAgainstTheMallStaffRow(): void
    {
        $own = $this->own($this->hash('staff-pass'), '4');

        $own->confirmStaff($this->tenant(), self::ACCOUNT, 'cal', 'staff-pass');

        try {
            $own->confirmStaff($this->tenant(), self::ACCOUNT, 'cal', 'other-pass');
            self::fail('a wrong staff password was confirmed');
        } catch (\InvalidArgumentException $error) {
            self::assertSame('That password is wrong.', $error->getMessage());
        }
        try {
            $own->confirmStaff($this->tenant(), self::ACCOUNT, 'Cal Name', 'staff-pass');
            self::fail('a name that cannot sign in was confirmed');
        } catch (\InvalidArgumentException $error) {
            self::assertSame('That sign-in was not found.', $error->getMessage());
        }
    }

    public function testAStaffConfirmInABrokenSchemaIsRefused(): void
    {
        $own = $this->own($this->hash('staff-pass'), '4');
        $broken = new TenantRecord(self::ACCOUNT, 'demo', 'public', 'stall_poster', 'Demo Mall');

        $this->expectException(\RuntimeException::class);
        $this->expectExceptionMessage('the mall schema is not usable');
        $own->confirmStaff($broken, self::ACCOUNT, 'cal', 'staff-pass');
    }

    public function testALockedStoreAccountCannotConfirm(): void
    {
        $locked = new ScriptPdo();
        $locked->onPrepare('sign_in_begin', [['verdict' => 'locked_pair', 'trusted' => 'f', 'alerted' => 'f']]);
        $own = $this->own($this->hash('current-pass'), '4', new CurrentPasswordCheck(SignInTestKit::gate($locked)));

        $this->expectExceptionMessage(SignInGate::LOCKED);
        $own->confirmOwner($this->tenant(), self::ACCOUNT, 'ada', 'current-pass');
    }

    public function testAnOwnerChangeWritesTheNewHashAndReturnsTheNextVersion(): void
    {
        $own = $this->own($this->hash('current-pass'), 5);

        self::assertSame('5', $own->changeOwner($this->tenant(), self::ACCOUNT, 'next-pass1', 'next-pass1'));

        self::assertCount(1, $this->updates);
        [$written, $account, $tenant] = $this->updates[0];
        self::assertIsString($written);
        self::assertTrue(password_verify('next-pass1', $written));
        self::assertSame(self::ACCOUNT, $account);
        self::assertSame($this->tenant()->id, $tenant);
        self::assertSame('SET ROLE stall_poster', end($this->executed));
    }

    public function testAnOwnerChangeWithNoRowLeftIsNotFound(): void
    {
        $own = $this->own($this->hash('current-pass'), false);

        try {
            $own->changeOwner($this->tenant(), self::ACCOUNT, 'next-pass1', 'next-pass1');
            self::fail('a vanished owner row took a new password');
        } catch (\InvalidArgumentException $error) {
            self::assertSame('That sign-in was not found.', $error->getMessage());
        }
        self::assertSame('SET ROLE stall_poster', end($this->executed));
    }

    private function hash(string $password): string
    {
        $hash = password_hash($password, PASSWORD_DEFAULT);
        self::assertNotFalse($hash);

        return $hash;
    }

    private function own(string|false $storedHash, int|string|false $version, ?CurrentPasswordCheck $check = null): OwnPassword
    {
        $select = $this->createStub(PDOStatement::class);
        $select->method('execute')->willReturn(true);
        $select->method('fetchColumn')->willReturn($storedHash);
        $update = $this->createStub(PDOStatement::class);
        $update->method('execute')->willReturnCallback(function (?array $params = null): bool {
            $this->updates[] = array_values($params ?? []);

            return true;
        });
        $update->method('fetchColumn')->willReturn($version);
        $pdo = $this->createStub(PDO::class);
        $pdo->method('exec')->willReturnCallback(function (string $sql): int {
            $this->executed[] = $sql;

            return 0;
        });
        $pdo->method('prepare')->willReturnCallback(
            static fn (string $sql): PDOStatement => str_starts_with(trim($sql), 'UPDATE') ? $update : $select,
        );

        return new OwnPassword(
            $pdo,
            new DatabaseRole($pdo),
            new PasswordChoice(),
            $check ?? new CurrentPasswordCheck(SignInTestKit::gate(SignInTestKit::openPdo())),
        );
    }

    private function tenant(): TenantRecord
    {
        return new TenantRecord(
            '01900000-0000-7000-8000-0000000000f1',
            'demo',
            'tenant_00000000000000000000000000000000',
            'stall_poster',
            'Demo Mall',
        );
    }
}
