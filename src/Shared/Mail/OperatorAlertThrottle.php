<?php

declare(strict_types=1);

namespace PerfectConsign\Shared\Mail;

/**
 * Holds back repeats of one operator alert. An alert is named by a
 * fingerprint (its subject and where it came from, never per-request detail);
 * the first one in a window is sent and the rest inside WINDOW_SECONDS are
 * only counted, and the next one sent says how many were held back.
 *
 * The state is one small file per fingerprint under var/alerts, locked with
 * flock, not a database row: the alert that floods hardest is the one sent
 * when the database cannot be reached, and a flood of alerts through the
 * platform Gmail account can get that account suspended, which would stop
 * every platform mail, alerts included.
 */
final class OperatorAlertThrottle
{
    public const WINDOW_SECONDS = 900;

    private readonly string $directory;

    /**
     * The state lives in STALL_ALERT_DIR when that is set (the test run gives
     * each test its own), otherwise under var/alerts.
     */
    public function __construct(
        ?string $directory = null,
        private readonly int $windowSeconds = self::WINDOW_SECONDS,
    ) {
        $configured = getenv('STALL_ALERT_DIR');
        $this->directory = $directory
            ?? (is_string($configured) && $configured !== '' ? $configured : __DIR__ . '/../../../var/alerts');
    }

    /**
     * Null when an alert with this fingerprint went out inside the window:
     * this one is counted and must not be sent. Otherwise the number of
     * alerts held back since the last one sent, and this one is now the last
     * one sent. Throws when the state cannot be read or written.
     */
    public function admit(string $fingerprint, int $now): ?int
    {
        $handle = $this->open($fingerprint);
        try {
            if (!flock($handle, LOCK_EX)) {
                throw new \RuntimeException('the operator alert state could not be locked');
            }
            [$sentAt, $held] = $this->read($handle);
            if ($sentAt !== null && $now - $sentAt < $this->windowSeconds) {
                $this->write($handle, $sentAt, $held + 1);

                return null;
            }
            $this->write($handle, $now, 0);

            return $held;
        } finally {
            flock($handle, LOCK_UN);
            fclose($handle);
        }
    }

    /**
     * @return resource
     */
    private function open(string $fingerprint)
    {
        if (!is_dir($this->directory) && !mkdir($this->directory, 0700, true) && !is_dir($this->directory)) {
            throw new \RuntimeException('the operator alert directory could not be created');
        }
        $path = $this->directory . DIRECTORY_SEPARATOR . hash('sha256', $fingerprint) . '.state';
        $handle = fopen($path, 'c+');
        if ($handle === false) {
            throw new \RuntimeException('the operator alert state could not be opened');
        }

        return $handle;
    }

    /**
     * @param resource $handle
     * @return array{0: int|null, 1: int}
     */
    private function read($handle): array
    {
        if (!rewind($handle)) {
            throw new \RuntimeException('the operator alert state could not be read');
        }
        $text = stream_get_contents($handle);
        if ($text === false) {
            throw new \RuntimeException('the operator alert state could not be read');
        }
        if (preg_match('/\A(\d{1,19}) (\d{1,19})\z/', trim($text), $match) !== 1) {
            return [null, 0];
        }

        return [(int) $match[1], (int) $match[2]];
    }

    /**
     * @param resource $handle
     */
    private function write($handle, int $sentAt, int $held): void
    {
        $line = $sentAt . ' ' . $held . "\n";
        if (!ftruncate($handle, 0) || !rewind($handle) || fwrite($handle, $line) !== strlen($line) || !fflush($handle)) {
            throw new \RuntimeException('the operator alert state could not be written');
        }
    }
}
