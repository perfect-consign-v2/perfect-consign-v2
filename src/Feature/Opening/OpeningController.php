<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Opening;

use PerfectApp\Routing\Route;
use PerfectConsign\Bootstrap\JournalAudit;
use PerfectConsign\Bootstrap\MallApp;
use PerfectConsign\Feature\Party\PartyStore;
use PerfectConsign\Ledger\DatabaseRefusal;
use PerfectConsign\Ledger\LedgerStore;
use PerfectConsign\Ledger\PostedLines;
use PerfectConsign\Ledger\PostingFunctions;

final class OpeningController
{
    public function __construct(
        private readonly MallApp $app,
        private readonly LedgerStore $ledger,
        private readonly PostingFunctions $postings,
        private readonly OpeningStore $openings,
        private readonly PartyStore $parties,
        private readonly JournalAudit $audit,
    ) {
    }

    #[Route('/([a-z][a-z0-9-]{0,62})/opening', ['GET'])]
    public function form(string $slug): void
    {
        $this->render($slug, null);
    }

    #[Route('/([a-z][a-z0-9-]{0,62})/opening', ['POST'])]
    public function submit(string $slug): void
    {
        $this->app->checkCsrf();
        $tenant = $this->app->open($slug, true);
        $request = $this->app->request();
        $date = $request->field('posting_date');
        try {
            $journalId = $this->postings->post(
                $date,
                'post_opening(?::date, ?::jsonb)',
                [$date, PostedLines::entered(PostedLines::read($request, 6, true))],
                beforeCommit: $this->audit->on('opening.post'),
            );
        } catch (DatabaseRefusal $refusal) {
            $this->render($slug, $this->app->catchRefusal($refusal));
            return;
        } catch (\InvalidArgumentException $error) {
            $this->render($slug, $error->getMessage());
            return;
        }
        $this->app->redirect('/' . $tenant->slug . '/journals/' . $journalId, 'Opening posted.');
    }

    private function render(string $slug, ?string $error): void
    {
        $tenant = $this->app->open($slug, true);
        $this->app->show('Feature/Opening/opening', [
            'title' => 'Opening amounts',
            'displayName' => $tenant->displayName,
            'slug' => $tenant->slug,
            'allowed' => $this->openings->openingAllowed(),
            'accounts' => $this->ledger->postableAccounts(false),
            'vendors' => $this->parties->vendors(),
            'booths' => $this->parties->booths(),
            'error' => $error,
        ]);
    }
}
