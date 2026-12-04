<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Book;

use PerfectApp\Routing\Route;
use PerfectConsign\Bootstrap\ActiveRegister;
use PerfectConsign\Bootstrap\MallApp;
use PerfectConsign\Feature\Register\RegisterStore;
use PerfectConsign\Ledger\DatabaseRefusal;
use PerfectConsign\Ledger\LedgerStore;
use PerfectConsign\Ledger\PostingFunctions;
use PerfectConsign\Shared\Scalar\RowValue;
use PerfectConsign\Shared\Tenant\TenantRecord;

final class JournalController
{
    public function __construct(
        private readonly MallApp $app,
        private readonly LedgerStore $ledger,
        private readonly PostingFunctions $postings,
        private readonly JournalVoids $voids,
        private readonly RegisterStore $registers,
        private readonly ActiveRegister $drawers,
    ) {
    }

    #[Route('/([a-z][a-z0-9-]{0,62})/journals', ['GET'])]
    public function index(string $slug): void
    {
        $tenant = $this->app->open($slug, true);
        $this->app->show('Feature/Book/journals', [
            'title' => 'Money record',
            'displayName' => $tenant->displayName,
            'slug' => $tenant->slug,
            'journals' => $this->ledger->journals(),
        ]);
    }

    #[Route('/([a-z][a-z0-9-]{0,62})/journals/([0-9a-fA-F-]{36})', ['GET'])]
    public function show(string $slug, string $id): void
    {
        $tenant = $this->app->open($slug, true);
        $journal = $this->ledger->journal($id);
        if ($journal === null) {
            $this->app->notFound();
        }
        $this->app->show('Feature/Book/journal', [
            'title' => 'Posted entry',
            'displayName' => $tenant->displayName,
            'slug' => $tenant->slug,
            'journal' => $journal,
            'lines' => $this->ledger->lines($id),
            'canVoid' => $this->voids->voidable($id),
        ]);
    }

    #[Route('/([a-z][a-z0-9-]{0,62})/journals/([0-9a-fA-F-]{36})/void', ['POST'])]
    public function void(string $slug, string $id): void
    {
        $this->app->checkCsrf();
        $tenant = $this->app->open($slug, true);
        $journal = $this->ledger->journal($id);
        if ($journal === null || !$this->voids->voidable($id)) {
            $this->app->notFound();
        }
        try {
            $sessionId = $this->voids->onRegister($id)
                ? $this->registers->openSession($this->drawers->posted($slug, $this->app->request()->field('register_session_id'), true))
                : null;
            $posted = $this->app->request()->field('posting_date');
            $voidId = $this->postings->post(
                $posted !== '' ? $posted : RowValue::string($journal['posting_date'] ?? null),
                'void_journal(?::uuid, ?::date, ?::uuid)',
                [$id, $posted === '' ? null : $posted, $sessionId],
            );
        } catch (DatabaseRefusal $refusal) {
            $this->showRefusal($tenant, $journal, $id, $refusal);
            return;
        }
        $this->app->redirect('/' . $slug . '/journals/' . $voidId, 'Journal voided.');
    }

    /**
     * @param array<string, mixed> $journal
     */
    private function showRefusal(TenantRecord $tenant, array $journal, string $id, DatabaseRefusal $refusal): void
    {
        $this->app->show('Feature/Book/journal', [
            'title' => 'Posted entry',
            'displayName' => $tenant->displayName,
            'slug' => $tenant->slug,
            'journal' => $journal,
            'lines' => $this->ledger->lines($id),
            'canVoid' => true,
            'error' => $this->app->catchRefusal($refusal),
        ]);
    }
}
