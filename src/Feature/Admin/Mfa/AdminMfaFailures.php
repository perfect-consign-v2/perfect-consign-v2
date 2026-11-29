<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Admin\Mfa;

use PerfectConsign\Bootstrap\SignInFailureRetention;
use PerfectConsign\Bootstrap\SignInLocked;
use PerfectConsign\Feature\Admin\AdminAudit;
use PerfectConsign\Shared\Http\Request;
use PDO;
use Psr\Log\LoggerInterface;

/**
 * Authenticator-code limits for the platform admin: five wrong codes for one
 * admin from one client, forty from one client across admins, or twenty for
 * one admin from anywhere, inside fifteen minutes. guard() runs the check, the
 * code check, and the failure record in one transaction that holds an
 * advisory lock on the admin email and one on the client, so a parallel burst
 * waits its turn instead of passing the limit together.
 */
final class AdminMfaFailures
{
    public function __construct(
        private readonly PDO $pdo,
        private readonly Request $request,
        private readonly LoggerInterface $logger,
        private readonly AdminAudit $audit,
        private readonly SignInFailureRetention $retention,
    ) {
    }

    /**
     * Runs $work as one locked attempt for this admin email and this client.
     * $work must report a wrong code by recording it and returning, not by
     * throwing: a throw rolls the attempt back, failure row included.
     *
     * @template T
     * @param callable(): T $work
     * @return T
     */
    public function guard(string $email, callable $work): mixed
    {
        $own = !$this->pdo->inTransaction();
        if ($own) {
            $this->pdo->beginTransaction();
        }
        try {
            $lock = $this->pdo->prepare(
                'SELECT pg_advisory_xact_lock(87251, hashtext(?::text)), pg_advisory_xact_lock(87252, hashtext(?::text))'
            );
            $lock->execute([$email, $this->request->limitAddress()]);
            $this->assertOpen($email);
            $result = $work();
            if ($own) {
                $this->pdo->commit();
            }

            return $result;
        } catch (\Throwable $error) {
            if ($own && $this->pdo->inTransaction()) {
                $this->pdo->rollBack();
            }
            throw $error;
        }
    }

    private function assertOpen(string $email): void
    {
        if ($this->recentForPair($email) >= 5) {
            $this->locked($email, 'pair');
        }
        if ($this->recentForClient() >= 40) {
            $this->locked($email, 'client');
        }
        if ($this->recentForEmail($email) >= 20) {
            $this->locked($email, 'email');
        }
    }

    public function record(string $adminId, string $email): void
    {
        $this->retention->pruneAdminMfa($email);
        $failed = $this->pdo->prepare(
            'INSERT INTO platform.admin_mfa_failures (email, client_address) VALUES (?, ?)'
        );
        $failed->execute([$email, $this->request->limitAddress()]);
        $this->audit->record($adminId, $email, 'admin.mfa_refused', 'refused');
        $this->logger->info('platform admin authenticator refused', ['email' => $email]);
    }

    /**
     * @param array<string, string> $detail
     */
    public function replay(string $adminId, string $email, array $detail): void
    {
        $this->audit->record($adminId, $email, 'admin.mfa_refused', 'refused', null, null, $detail);
        $this->logger->info('platform admin authenticator replay refused', ['email' => $email]);
    }

    public function clearEmail(string $email): void
    {
        $clear = $this->pdo->prepare('DELETE FROM platform.admin_mfa_failures WHERE email = ?');
        $clear->execute([$email]);
    }

    private function locked(string $email, string $scope): never
    {
        $this->logger->info('platform admin authenticator locked', ['email' => $email, 'scope' => $scope]);
        throw new SignInLocked('Too many sign-in attempts. Try again in a few minutes.');
    }

    private function recentForPair(string $email): int
    {
        $recent = $this->pdo->prepare(
            "SELECT count(*)
             FROM platform.admin_mfa_failures
             WHERE email = ?
               AND client_address = ?
               AND failed_at > clock_timestamp() - interval '15 minutes'"
        );
        $recent->execute([$email, $this->request->limitAddress()]);

        return (int) $recent->fetchColumn();
    }

    private function recentForClient(): int
    {
        $recent = $this->pdo->prepare(
            "SELECT count(*)
             FROM platform.admin_mfa_failures
             WHERE client_address = ?
               AND failed_at > clock_timestamp() - interval '15 minutes'"
        );
        $recent->execute([$this->request->limitAddress()]);

        return (int) $recent->fetchColumn();
    }

    private function recentForEmail(string $email): int
    {
        $recent = $this->pdo->prepare(
            "SELECT count(*)
             FROM platform.admin_mfa_failures
             WHERE email = ?
               AND failed_at > clock_timestamp() - interval '15 minutes'"
        );
        $recent->execute([$email]);

        return (int) $recent->fetchColumn();
    }
}
