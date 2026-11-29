<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Unit\SignIn;

use PDO;
use PDOStatement;
use PerfectConsign\Bootstrap\SignInAccount;
use PerfectConsign\Bootstrap\SignInAlert;
use PerfectConsign\Shared\Mail\MailOutbox;
use PHPUnit\Framework\TestCase;

final class SignInAlertTest extends TestCase
{
    public function testTheAdminDoorMailsNobodyForAnAddressThatIsNoAdmin(): void
    {
        putenv('STALL_PLATFORM_ADMIN_EMAIL=ops@example.test');
        try {
            [$pdo, $filed] = $this->pdo(false);
            (new SignInAlert($pdo, new MailOutbox($pdo)))->send(SignInAccount::admin('victim@example.test'));
            self::assertSame([], $filed->addresses);
        } finally {
            putenv('STALL_PLATFORM_ADMIN_EMAIL');
        }
    }

    public function testTheAdminDoorAlertsAnAdminThatExistsAndThePlatformAdmin(): void
    {
        putenv('STALL_PLATFORM_ADMIN_EMAIL=ops@example.test');
        try {
            [$pdo, $filed] = $this->pdo(true);
            (new SignInAlert($pdo, new MailOutbox($pdo)))->send(SignInAccount::admin('Boss@Example.test'));
            self::assertSame(['boss@example.test', 'ops@example.test'], $filed->addresses);
            self::assertSame(['boss@example.test'], $filed->adminLookups);
        } finally {
            putenv('STALL_PLATFORM_ADMIN_EMAIL');
        }
    }

    /**
     * @return array{0: PDO, 1: object{addresses: list<string>, adminLookups: list<string>}}
     */
    private function pdo(bool $adminExists): array
    {
        $filed = new class {
            /** @var list<string> */
            public array $addresses = [];

            /** @var list<string> */
            public array $adminLookups = [];
        };
        $pdo = $this->createStub(PDO::class);
        $pdo->method('prepare')->willReturnCallback(function (string $sql) use ($filed, $adminExists): PDOStatement {
            $statement = $this->createStub(PDOStatement::class);
            $statement->method('execute')->willReturnCallback(static function (?array $params = null) use ($sql, $filed): bool {
                $params ??= [];
                if (str_contains($sql, 'FROM platform.admins') && is_string($params[0] ?? null)) {
                    $filed->adminLookups[] = $params[0];
                }
                if (str_contains($sql, 'file_outbound_mail') && is_string($params[3] ?? null)) {
                    $filed->addresses[] = $params[3];
                }

                return true;
            });
            $statement->method('fetchColumn')->willReturnCallback(static function () use ($sql, $adminExists): mixed {
                if (str_contains($sql, 'FROM platform.admins')) {
                    return $adminExists ? 1 : false;
                }
                if (str_contains($sql, 'file_outbound_mail')) {
                    return '01900000-0000-7000-8000-0000000000ff';
                }

                return false;
            });

            return $statement;
        });

        return [$pdo, $filed];
    }
}
