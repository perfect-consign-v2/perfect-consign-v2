<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Party;

use PerfectApp\Routing\Route;
use PerfectConsign\Bootstrap\JournalAudit;
use PerfectConsign\Bootstrap\MallApp;
use PerfectConsign\Feature\Staff\StaffStore;
use PerfectConsign\Ledger\DatabaseRefusal;

final class VendorSignInController
{
    public function __construct(
        private readonly MallApp $app,
        private readonly StaffStore $staff,
        private readonly VendorPage $pages,
        private readonly SellerPaths $sellerPaths,
        private readonly JournalAudit $audit,
    ) {
    }

    #[Route('/([a-z][a-z0-9-]{0,62})/(?:vendors|consignors)/([0-9a-fA-F-]{36})/sign-in', ['POST'])]
    public function add(string $slug, string $id): void
    {
        $this->app->checkCsrf();
        $this->app->open($slug, true);
        $request = $this->app->request();
        $replaced = false;
        try {
            // The vendor's portal login and its audit row commit together.
            $this->audit->within(function () use ($request, $id, &$replaced): void {
                $replaced = $this->staff->saveVendor(
                    $request->field('username'),
                    $request->field('display_name'),
                    $request->raw('password'),
                    $request->field('email'),
                    $id,
                );
                $this->audit->record('vendor.sign_in', 'vendor', $id);
            });
        } catch (DatabaseRefusal $refusal) {
            $this->pages->show($slug, $id, $this->app->catchRefusal($refusal));

            return;
        } catch (\InvalidArgumentException $error) {
            $this->pages->show($slug, $id, $error->getMessage());

            return;
        }
        $notice = $replaced ? 'Vendor sign-in saved.' : 'Vendor sign-in added.';
        $this->app->redirect($this->sellerPaths->record($slug, $id), $notice);
    }
}
