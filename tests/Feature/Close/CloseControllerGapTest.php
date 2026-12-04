<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Feature\Close;

use PerfectConsign\Feature\Close\CloseController;
use PerfectConsign\Ledger\DatabaseRefusal;
use PerfectConsign\Ledger\PostingFunctions;
use PerfectConsign\Shared\Http\Request;
use PerfectConsign\Tests\Feature\Coverage\CapturesPage;
use PerfectConsign\Tests\Feature\Coverage\MallDoor;
use PerfectConsign\Tests\Support\QuietAudit;
use PHPUnit\Framework\TestCase;

/**
 * The close itself (its lines, the quiet close, the date rule) is proved by
 * sql/prove_post_period_close.sql. The page only asks and says what happened.
 */
final class CloseControllerGapTest extends TestCase
{
    use CapturesPage;

    public function testAnEmptyPeriodClosesWithoutAJournal(): void
    {
        $door = MallDoor::open($this, $this->post());
        $asked = [];
        $this->capture(function () use ($door, &$asked): void {
            $this->controller($door, null, $asked)->submit(MallDoor::SLUG);
        });

        self::assertSame('Period closed.', $door->bag['notice'] ?? null);
        self::assertSame(['2026-12-31', 'post_period_close(?::uuid, ?::date)', [MallDoor::RUN, '2026-12-31']], $asked);
    }

    public function testMovementPostsAClosingJournal(): void
    {
        $door = MallDoor::open($this, $this->post());
        $asked = [];
        $this->capture(function () use ($door, &$asked): void {
            $this->controller($door, MallDoor::JOURNAL, $asked)->submit(MallDoor::SLUG);
        });

        self::assertSame('Period closed.', $door->bag['notice'] ?? null);
    }

    public function testARefusedCloseShowsTheReason(): void
    {
        $door = MallDoor::open($this, $this->post());
        $postings = $this->createStub(PostingFunctions::class);
        $postings->method('postOrNothing')->willThrowException(new DatabaseRefusal('That period is already closed.'));
        $controller = new CloseController($door->app, $door->ledger, $postings, $door->mall, QuietAudit::journal($door->statements, $door->actor));
        $html = $this->capture(static function () use ($controller): void {
            $controller->submit(MallDoor::SLUG);
        });

        self::assertStringContainsString('That period is already closed.', $html);
    }

    private function post(): Request
    {
        return new Request('POST', '/' . MallDoor::SLUG . '/close', [], [
            'csrf' => 'csrf-token',
            'period_id' => MallDoor::RUN,
            'ends_on' => '2026-12-31',
        ]);
    }

    /**
     * @param list<mixed> $asked
     */
    private function controller(MallDoor $door, ?string $journal, array &$asked): CloseController
    {
        $postings = $this->createStub(PostingFunctions::class);
        $postings->method('postOrNothing')->willReturnCallback(
            static function (string $date, string $call, array $values, ?callable $beforeCommit = null) use ($journal, &$asked): ?string {
                $asked = [$date, $call, $values];
                if ($beforeCommit !== null) {
                    $beforeCommit($journal);
                }

                return $journal;
            },
        );

        return new CloseController($door->app, $door->ledger, $postings, $door->mall, QuietAudit::journal($door->statements, $door->actor));
    }
}
