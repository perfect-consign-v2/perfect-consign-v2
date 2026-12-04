<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Tax;

use PerfectApp\Routing\Route;
use PerfectConsign\Bootstrap\Backdate;
use PerfectConsign\Bootstrap\JournalAudit;
use PerfectConsign\Bootstrap\MallApp;
use PerfectConsign\Ledger\DatabaseRefusal;
use PerfectConsign\Ledger\Money;
use PerfectConsign\Ledger\PostingFunctions;

final class TaxController
{
    public function __construct(
        private readonly MallApp $app,
        private readonly PostingFunctions $postings,
        private readonly TaxStore $tax,
        private readonly JournalAudit $audit,
        private readonly Backdate $backdate,
    ) {
    }

    #[Route('/([a-z][a-z0-9-]{0,62})/tax', ['GET'])]
    public function form(string $slug): void
    {
        $this->render($slug, null);
    }

    #[Route('/([a-z][a-z0-9-]{0,62})/tax', ['POST'])]
    public function submit(string $slug): void
    {
        $this->app->checkCsrf();
        $tenant = $this->app->open($slug, true);
        $reference = $this->app->request()->field('source_reference');
        $date = $this->app->request()->field('posting_date');
        try {
            $amount = Money::parseMinor($this->app->request()->field('amount'));
            $journalId = $this->backdate->dated($date, $this->app->request()->field('backdate_reason'), fn (): string => $this->postings->post(
                'post_tax_payment(?, ?, ?::date)',
                [$reference, $amount, $date],
                beforeCommit: function () use ($tenant): void {
                    $this->audit->record('tax.save', 'mall', $tenant->id);
                },
            ));
        } catch (DatabaseRefusal $refusal) {
            $this->render($slug, $this->app->catchRefusal($refusal));
            return;
        } catch (\InvalidArgumentException $error) {
            $this->render($slug, $error->getMessage());
            return;
        }
        $this->app->redirect('/' . $slug . '/journals/' . $journalId, 'Tax payment posted.');
    }

    private function render(string $slug, ?string $error): void
    {
        $tenant = $this->app->open($slug, true);
        $this->app->show('Feature/Tax/tax', [
            'title' => 'Sales tax',
            'amount' => $this->app->request()->query('amount'),
            'displayName' => $tenant->displayName,
            'slug' => $tenant->slug,
            'openTax' => $this->tax->openTax(),
            'error' => $error,
        ]);
    }
}
