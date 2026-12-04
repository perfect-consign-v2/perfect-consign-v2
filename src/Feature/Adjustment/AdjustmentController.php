<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Adjustment;

use PerfectApp\Routing\Route;
use PerfectConsign\Bootstrap\Backdate;
use PerfectConsign\Bootstrap\JournalAudit;
use PerfectConsign\Bootstrap\MallApp;
use PerfectConsign\Ledger\DatabaseRefusal;
use PerfectConsign\Ledger\LedgerStore;
use PerfectConsign\Ledger\PostedLines;
use PerfectConsign\Ledger\PostingFunctions;

final class AdjustmentController
{
    public function __construct(
        private readonly MallApp $app,
        private readonly LedgerStore $ledger,
        private readonly PostingFunctions $postings,
        private readonly JournalAudit $audit,
        private readonly Backdate $backdate,
    ) {
    }

    #[Route('/([a-z][a-z0-9-]{0,62})/adjustment', ['GET'])]
    public function form(string $slug): void
    {
        $tenant = $this->app->open($slug, true);
        $this->app->show('Feature/Adjustment/adjustment', [
            'title' => 'Fix a mistake',
            'displayName' => $tenant->displayName,
            'slug' => $tenant->slug,
            'accounts' => $this->ledger->postableAccounts(true),
        ]);
    }

    #[Route('/([a-z][a-z0-9-]{0,62})/adjustment', ['POST'])]
    public function submit(string $slug): void
    {
        $this->app->checkCsrf();
        $tenant = $this->app->open($slug, true);
        $request = $this->app->request();
        $date = $request->field('posting_date');
        try {
            $lines = PostedLines::entered(PostedLines::read($request, 4, false));
            $journalId = $this->backdate->dated($date, $request->field('backdate_reason'), fn (): string => $this->postings->post(
                'post_adjustment(?, ?, ?::date, ?::jsonb)',
                [$request->field('source_reference'), $request->field('description'), $date, $lines],
                beforeCommit: $this->audit->on('adjustment.post'),
            ));
        } catch (DatabaseRefusal $refusal) {
            $this->app->show('Feature/Adjustment/adjustment', [
                'title' => 'Fix a mistake',
                'displayName' => $tenant->displayName,
                'slug' => $tenant->slug,
                'accounts' => $this->ledger->postableAccounts(true),
                'error' => $this->app->catchRefusal($refusal),
            ]);
            return;
        } catch (\InvalidArgumentException $error) {
            $this->app->show('Feature/Adjustment/adjustment', [
                'title' => 'Fix a mistake',
                'displayName' => $tenant->displayName,
                'slug' => $tenant->slug,
                'accounts' => $this->ledger->postableAccounts(true),
                'error' => $error->getMessage(),
            ]);
            return;
        }
        $this->app->redirect('/' . $slug . '/journals/' . $journalId, 'Adjustment posted.');
    }
}
