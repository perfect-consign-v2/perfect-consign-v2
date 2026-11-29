<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Support;

use PHPUnit\Event\Test\Prepared;
use PHPUnit\Event\Test\PreparedSubscriber;
use PHPUnit\Runner\Extension\Extension;
use PHPUnit\Runner\Extension\Facade;
use PHPUnit\Runner\Extension\ParameterCollection;
use PHPUnit\TextUI\Configuration\Configuration;

/**
 * Each test starts with no operator alert held back, so one test's alert
 * never makes another test's alert look like a repeat.
 */
final class FreshAlertState implements Extension
{
    public function bootstrap(Configuration $configuration, Facade $facade, ParameterCollection $parameters): void
    {
        $facade->registerSubscriber(new class implements PreparedSubscriber {
            public function notify(Prepared $event): void
            {
                $directory = getenv('STALL_ALERT_DIR');
                if (!is_string($directory) || $directory === '' || !is_dir($directory)) {
                    return;
                }
                foreach (glob($directory . DIRECTORY_SEPARATOR . '*.state') ?: [] as $file) {
                    unlink($file);
                }
            }
        });
    }
}
