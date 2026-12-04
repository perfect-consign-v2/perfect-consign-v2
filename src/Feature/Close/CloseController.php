<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Close;

use PerfectApp\Routing\Route;
use PerfectConsign\Bootstrap\JournalAudit;
use PerfectConsign\Bootstrap\MallApp;
use PerfectConsign\Feature\Mall\MallSettings;
use PerfectConsign\Ledger\DatabaseRefusal;
use PerfectConsign\Ledger\LedgerStore;
use PerfectConsign\Ledger\PostingFunctions;

final class CloseController
{
    public function __construct(
        private readonly MallApp $app,
        private readonly LedgerStore $ledger,
        private readonly PostingFunctions $postings,
        private readonly MallSettings $mall,
        private readonly JournalAudit $audit,
    ) {
    }

    #[Route('/([a-z][a-z0-9-]{0,62})/close', ['GET'])]
    public function form(string $slug): void
    {
        $this->render($slug, null);
    }

    #[Route('/([a-z][a-z0-9-]{0,62})/close', ['POST'])]
    public function submit(string $slug): void
    {
        $this->app->checkCsrf();
        $this->app->open($slug, true);
        $periodId = $this->app->request()->field('period_id');
        $posted = $this->app->request()->field('ends_on');
        $date = $posted !== '' ? $posted : $this->mall->today();
        try {
            $journalId = $this->postings->postOrNothing(
                $date,
                'post_period_close(?::uuid, ?::date)',
                [$periodId, $posted === '' ? null : $posted],
                function () use ($periodId): void {
                    $this->audit->record('year.close', 'period', $periodId);
                },
            );
        } catch (DatabaseRefusal $refusal) {
            $this->render($slug, $this->app->catchRefusal($refusal));
            return;
        }
        if ($journalId === null) {
            $this->app->redirect('/' . $slug . '/close', 'Period closed.');
        }
        $this->app->redirect('/' . $slug . '/journals/' . $journalId, 'Period closed.');
    }

    private function render(string $slug, ?string $error): void
    {
        $tenant = $this->app->open($slug, true);
        $this->app->show('Feature/Close/close', [
            'title' => 'Close the year',
            'displayName' => $tenant->displayName,
            'slug' => $tenant->slug,
            'periods' => $this->ledger->periods(),
            'error' => $error,
        ]);
    }
}
