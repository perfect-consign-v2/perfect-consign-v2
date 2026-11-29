<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Http;

use PerfectConsign\Feature\Admin\AdminPath;
use Psr\Log\LoggerInterface;

/**
 * How many probe hits start a ban, and for how long, are rules in
 * platform.probe_rules. Only requests shaped like a probe, and paths no
 * route knows, count. A missing record or a page someone's role cannot open
 * never counts. Someone signed in is never counted and never refused. A
 * banned address still reaches the sign-in door (SignInDoor) unless it also
 * sends a scanner user-agent, so one shared address cannot lock out a store.
 * Counting a hit or storing a ban is bookkeeping: when the store refuses it,
 * the failure goes to the app log ($errors) and the request carries on, so a
 * probe can never turn its own 404 into a server error.
 */
final class ProbeShield
{
    public function __construct(
        private readonly ProbeBanStore $bans,
        private readonly LoggerInterface $logger,
        private readonly LoggerInterface $errors,
    ) {
    }

    public function blocked(Request $request, bool $signedIn): bool
    {
        $probe = AdminPath::isPublicAdmin($request->path) || ProbeShape::matches($request);
        if ($signedIn) {
            return $probe;
        }
        if ($request->address !== '' && $this->bans->banned($request->address)) {
            return !SignInDoor::matches($request) || ScannerAgent::matches($request->trace->userAgent);
        }
        if (ScannerAgent::matches($request->trace->userAgent)) {
            $this->ban($request);

            return true;
        }
        if ($probe) {
            $this->hit($request);
        }

        return $probe;
    }

    public function finished(Request $request, int $status, bool $routeMissed, bool $signedIn): void
    {
        if ($signedIn || !$routeMissed || $status !== 404) {
            return;
        }
        $this->hit($request);
    }

    private function hit(Request $request): void
    {
        if ($request->address === '') {
            return;
        }
        try {
            $banned = $this->bans->hit($request->address, $request->trace->userAgent, $request->path);
        } catch (\PDOException | \RuntimeException $error) {
            $this->storeFailed('the probe hit was not stored', $request, $error);

            return;
        }
        if ($banned) {
            $this->logger->info('probe banned', MissLog::context($request, 'streak'));
        }
    }

    private function ban(Request $request): void
    {
        if ($request->address === '') {
            return;
        }
        try {
            $banned = $this->bans->insertBan($request->address, 'scanner', $request->trace->userAgent, $request->path);
        } catch (\PDOException | \RuntimeException $error) {
            $this->storeFailed('the probe ban was not stored', $request, $error);

            return;
        }
        if ($banned) {
            $this->logger->info('probe banned', MissLog::context($request, 'scanner'));
        }
    }

    private function storeFailed(string $message, Request $request, \Throwable $error): void
    {
        $this->errors->error($message, [
            'address' => $request->address,
            'path' => $request->path,
            'error' => $error->getMessage(),
        ]);
    }
}
