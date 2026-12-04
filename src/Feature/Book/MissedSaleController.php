<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Book;

use InvalidArgumentException;
use PerfectApp\Routing\Route;
use PerfectConsign\Bootstrap\Backdate;
use PerfectConsign\Bootstrap\MallApp;
use PerfectConsign\Ledger\DatabaseRefusal;
use PerfectConsign\Ledger\Money;
use PerfectConsign\Shared\Http\View;

final class MissedSaleController
{
    public function __construct(
        private readonly MallApp $app,
        private readonly MissedSale $sales,
        private readonly Backdate $backdate,
    ) {
    }

    #[Route('/([a-z][a-z0-9-]{0,62})/missed-sale', ['GET'])]
    public function form(string $slug): void
    {
        $tenant = $this->app->open($slug, true);
        $this->app->show('Feature/Book/missed-sale', $this->page($tenant->displayName, $tenant->slug, null, null));
    }

    #[Route('/([a-z][a-z0-9-]{0,62})/missed-sale', ['POST'])]
    public function submit(string $slug): void
    {
        $this->app->checkCsrf();
        $tenant = $this->app->open($slug, true);
        $request = $this->app->request();
        $tagCode = $request->field('item_code');
        try {
            $price = Money::parseMinor($request->field('price'));
            if ($request->field('post') !== '1') {
                $quote = $this->sales->quote($tagCode, $price);
                $this->app->show('Feature/Book/missed-sale', $this->page($tenant->displayName, $tenant->slug, null, $quote));

                return;
            }
            // The database checks everything again, and a second press of the
            // same form returns the entry it already posted.
            $date = $request->field('posting_date');
            $token = $this->formToken();
            $journalId = $this->backdate->dated(
                $date,
                $request->field('backdate_reason'),
                fn (): string => $this->sales->record($tagCode, $price, $date, $request->field('memo'), $token),
            );
        } catch (DatabaseRefusal $refusal) {
            $this->app->show('Feature/Book/missed-sale', $this->page($tenant->displayName, $tenant->slug, $this->app->catchRefusal($refusal), null));

            return;
        } catch (InvalidArgumentException $error) {
            $this->app->show('Feature/Book/missed-sale', $this->page($tenant->displayName, $tenant->slug, $error->getMessage(), null));

            return;
        }
        $this->app->redirect('/' . $slug . '/journals/' . $journalId, 'Posted: the vendor is paid for the piece that was not rung up.');
    }

    /**
     * @param array{piece: string, vendor: string, share: int}|null $quote
     * @return array{title: string, displayName: string, slug: string, error: ?string, quote: ?array{piece: string, vendor: string, share: string}, itemCode: string, price: string, memo: string, postingDate: string, formToken: string}
     */
    private function page(string $displayName, string $slug, ?string $error, ?array $quote): array
    {
        $request = $this->app->request();

        return [
            'title' => 'Sold but not rung up',
            'displayName' => $displayName,
            'slug' => $slug,
            'error' => $error,
            'quote' => $quote === null ? null : [
                'piece' => $quote['piece'],
                'vendor' => $quote['vendor'],
                'share' => View::money($quote['share']),
            ],
            'itemCode' => $request->field('item_code'),
            'price' => $request->field('price'),
            'memo' => $request->field('memo'),
            'postingDate' => $request->field('posting_date'),
            'backdateReason' => $request->field('backdate_reason'),
            'formToken' => $this->formToken(),
        ];
    }

    private function formToken(): string
    {
        $token = $this->app->request()->field('form_token');
        if (preg_match('/^[0-9a-f]{32}$/', $token) === 1) {
            return $token;
        }

        return bin2hex(random_bytes(16));
    }
}
