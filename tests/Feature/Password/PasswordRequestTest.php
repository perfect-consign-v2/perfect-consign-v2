<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Password;

use PDO;
use PDOStatement;
use PerfectConsign\Bootstrap\DatabaseRole;
use PerfectConsign\Feature\Password\LoginAccounts;
use PerfectConsign\Feature\Password\PasswordChoice;
use PerfectConsign\Feature\Password\PasswordRecovery;
use PerfectConsign\Feature\Password\ResetLetter;
use PerfectConsign\Feature\Password\ResetRequests;
use PerfectConsign\Feature\Password\ResetTokens;
use PerfectConsign\Shared\Http\Request;
use PerfectConsign\Shared\Mail\OutboundMail;
use PerfectConsign\Shared\Tenant\TenantRecord;
use PHPUnit\Framework\TestCase;
use Psr\Log\AbstractLogger;
use ReflectionMethod;

final class PasswordRequestTest extends TestCase
{
    public function testARealAccountReachesTheStoreMailbox(): void
    {
        $log = $this->logger();
        $recovery = $this->recovery($this->requestPdo($this->ownerRow()), $log);

        self::assertTrue($recovery->request($this->tenant(), 'owner', 'https://example.test'));
        self::assertSame('no mailbox can send the password reset', $log->message);
    }

    public function testABlankOrUnknownAccountDoesNotAskTheMailbox(): void
    {
        $idle = $this->createMock(PDO::class);
        $idle->expects($this->never())->method('prepare');
        $log = $this->logger();
        $recovery = $this->recovery($idle, $log);

        self::assertTrue($recovery->request($this->tenant(), '   ', 'https://example.test'));
        self::assertTrue($recovery->request($this->tenant(), 'Bob!', 'https://example.test'));
        self::assertSame('', $log->message);

        $missing = $this->logger();
        self::assertTrue($this->recovery($this->requestPdo(false), $missing)->request($this->tenant(), 'owner', 'https://example.test'));
        self::assertSame('', $missing->message);
    }

    public function testFiveResetsInTheWindowAreRefused(): void
    {
        $count = $this->createStub(PDOStatement::class);
        $count->method('fetchColumn')->willReturn(5);
        $lock = $this->createStub(PDOStatement::class);
        $pdo = $this->createMock(PDO::class);
        $pdo->expects($this->once())->method('exec')->willReturn(1);
        $pdo->expects($this->exactly(2))->method('prepare')->willReturnOnConsecutiveCalls($lock, $count);
        self::assertFalse((new ResetRequests($pdo, $this->httpRequest()))->allow($this->tenant(), 'owner'));

        $lock = $this->createStub(PDOStatement::class);
        $again = $this->createStub(PDOStatement::class);
        $again->method('fetchColumn')->willReturn(4);
        $spray = $this->createStub(PDOStatement::class);
        $spray->method('fetchColumn')->willReturn(0);
        $insert = $this->createStub(PDOStatement::class);
        $open = $this->createStub(PDO::class);
        $open->method('exec')->willReturn(1);
        $open->method('prepare')->willReturnOnConsecutiveCalls($lock, $again, $spray, $insert);
        self::assertTrue((new ResetRequests($open, $this->httpRequest()))->allow($this->tenant(), 'owner'));
    }

    public function testAStaffRowThatIsNotARecordIsRefused(): void
    {
        $statement = $this->createStub(PDOStatement::class);
        $statement->method('fetch')->willReturn(false);
        $pdo = $this->createStub(PDO::class);
        $pdo->method('prepare')->willReturn($statement);
        $pdo->method('exec')->willReturn(1);
        $accounts = new LoginAccounts($pdo, new DatabaseRole($pdo));
        $staff = new ReflectionMethod(LoginAccounts::class, 'staff');

        self::assertNull($staff->invoke($accounts, $this->tenant(), 'ada'));
    }

    private function requestPdo(mixed $owner): PDO
    {
        $count = $this->createStub(PDOStatement::class);
        $count->method('fetchColumn')->willReturn(0);
        $insert = $this->createStub(PDOStatement::class);
        $found = $this->createStub(PDOStatement::class);
        $found->method('fetch')->willReturn($owner);
        $staff = $this->createStub(PDOStatement::class);
        $staff->method('fetch')->willReturn(false);
        $mailbox = $this->createStub(PDOStatement::class);
        $mailbox->method('fetch')->willReturn([
            'email' => 'shop@example.test',
        ]);
        $lock = $this->createStub(PDOStatement::class);
        $spray = $this->createStub(PDOStatement::class);
        $spray->method('fetchColumn')->willReturn(0);
        $pdo = $this->createStub(PDO::class);
        $pdo->method('prepare')->willReturnOnConsecutiveCalls($lock, $count, $spray, $insert, $found, $staff);
        $pdo->method('query')->willReturn($mailbox);
        $pdo->method('exec')->willReturn(1);

        return $pdo;
    }

    private function httpRequest(): Request
    {
        return new Request('POST', '/forgot', [], [], '', 'https://example.test', '127.0.0.1');
    }

    /**
     * @return array{id: string, email: string}
     */
    private function ownerRow(): array
    {
        return [
            'id' => '01900000-0000-7000-8000-0000000000c1',
            'email' => 'owner@example.test',
        ];
    }

    private function recovery(PDO $pdo, AbstractLogger $log): PasswordRecovery
    {
        return new PasswordRecovery(
            $pdo,
            new DatabaseRole($pdo),
            new LoginAccounts($pdo, new DatabaseRole($pdo)),
            new ResetTokens($pdo),
            new ResetRequests($pdo, $this->httpRequest()),
            new PasswordChoice(),
            \PerfectConsign\Tests\Support\MailTestKit::resetLetter($pdo, $log),
            \PerfectConsign\Tests\Support\SignInTestKit::gate($pdo),
        );
    }

    private function logger(): AbstractLogger
    {
        return new class extends AbstractLogger {
            public string $message = '';

            public function log($level, string|\Stringable $message, array $context = []): void
            {
                $this->message = (string) $message;
            }
        };
    }

    private function tenant(): TenantRecord
    {
        return new TenantRecord(
            '01900000-0000-7000-8000-0000000000c1',
            'demo',
            'tenant_00000000000000000000000000000000',
            'stall_poster',
            'Demo Mall',
        );
    }
}
