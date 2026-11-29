<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Vendor;

use PerfectApp\Routing\Route;
use PerfectApp\Session\Session;
use PerfectConsign\Bootstrap\MallApp;
use PerfectConsign\Feature\Mall\MallSettings;
use PerfectConsign\Ledger\DatabaseRefusal;
use PerfectConsign\Shared\Tenant\TenantRecord;

final class VendorEntryController
{
    public function __construct(
        private readonly MallApp $app,
        private readonly Session $session,
        private readonly VendorEntry $entry,
        private readonly VendorPortal $portal,
        private readonly MallSettings $mall,
    ) {
    }

    #[Route('/([a-z][a-z0-9-]{0,62})/consignor/enter', ['GET'])]
    public function form(string $slug): void
    {
        $tenant = $this->requirePortal($slug);
        $this->app->show('Feature/Vendor/enter', [
            'title' => 'Consignor sign in',
            'displayName' => $tenant->displayName,
            'slug' => $tenant->slug,
            'error' => null,
        ]);
    }

    #[Route('/([a-z][a-z0-9-]{0,62})/consignor/enter', ['POST'])]
    public function submit(string $slug): void
    {
        $tenant = $this->requirePortal($slug);
        $this->app->checkCsrf();
        $this->entry->request($tenant, $this->app->request()->field('email'), $this->app->request()->origin);
        $this->app->redirect('/' . $slug . '/consignor/enter', VendorEntry::SENT);
    }

    #[Route('/([a-z][a-z0-9-]{0,62})/consignor/enter/([0-9a-f]{64})', ['GET'])]
    public function confirm(string $slug, #[\SensitiveParameter] string $token): void
    {
        $tenant = $this->requirePortal($slug);
        $this->app->show('Feature/Vendor/confirm', [
            'title' => 'Open your account',
            'displayName' => $tenant->displayName,
            'slug' => $tenant->slug,
            'token' => $token,
        ]);
    }

    #[Route('/([a-z][a-z0-9-]{0,62})/consignor/enter/([0-9a-f]{64})', ['POST'])]
    public function redeem(string $slug, #[\SensitiveParameter] string $token): void
    {
        $tenant = $this->requirePortal($slug);
        $this->app->checkCsrf();
        $vendorId = $this->entry->open($tenant, hash('sha256', $token));
        if ($vendorId === '') {
            $this->app->redirect('/' . $slug . '/consignor/enter', 'That link has expired.');
        }
        $this->session->regenerateId(true);
        $this->session->set('csrf', bin2hex(random_bytes(16)));
        $now = (string) time();
        $this->session->set($this->key($slug), $vendorId);
        $this->session->set($this->seenKey($slug), $now);
        $this->session->set($this->startedKey($slug), $now);
        $this->app->redirect('/' . $slug . '/consignor');
    }

    #[Route('/([a-z][a-z0-9-]{0,62})/consignor', ['GET'])]
    public function home(string $slug): void
    {
        $tenant = $this->requirePortal($slug);
        $vendorId = $this->vendor($slug);
        $showInventory = $this->inventoryOpen($tenant);
        $page = $this->portal->page($tenant, $vendorId);
        if (!$showInventory) {
            $page['items'] = [];
            $page['expiring'] = [];
        }
        $this->app->show('Feature/Vendor/consignor', [
            'title' => 'Your account',
            'displayName' => $tenant->displayName,
            'slug' => $tenant->slug,
            'page' => $page,
            'showInventory' => $showInventory,
        ]);
    }

    #[Route('/([a-z][a-z0-9-]{0,62})/consignor/preference', ['POST'])]
    public function preference(string $slug): void
    {
        $tenant = $this->requirePortal($slug);
        $this->app->checkCsrf();
        try {
            $this->portal->prefer($tenant, $this->vendor($slug), $this->app->request()->field('payout_mode'));
        } catch (DatabaseRefusal $refusal) {
            $this->app->redirect('/' . $slug . '/consignor', null, $this->app->catchRefusal($refusal));
        } catch (\InvalidArgumentException $error) {
            $this->app->redirect('/' . $slug . '/consignor', null, $error->getMessage());
        }
        $this->app->redirect('/' . $slug . '/consignor', 'Payout preference saved.');
    }

    #[Route('/([a-z][a-z0-9-]{0,62})/consignor/logout', ['POST'])]
    public function logout(string $slug): void
    {
        $this->app->checkCsrf();
        $tenant = $this->app->open($slug, false);
        $open = $this->entry->readingAsPoster(
            $tenant,
            fn (): bool => (new VendorPortalAccess($this->mall))->portalEnabled(),
        );
        $this->clear($slug);
        if (!$open) {
            $this->app->redirect('/', null, 'The vendor portal is off.');
        }
        $this->app->redirect('/' . $slug . '/consignor/enter', 'Signed out.');
    }

    private function requirePortal(string $slug): TenantRecord
    {
        $tenant = $this->app->open($slug, false);
        $open = $this->entry->readingAsPoster(
            $tenant,
            fn (): bool => (new VendorPortalAccess($this->mall))->portalEnabled(),
        );
        if (!$open) {
            $this->clear($slug);
            $this->app->notFound();
        }

        return $tenant;
    }

    private function inventoryOpen(TenantRecord $tenant): bool
    {
        return $this->entry->readingAsPoster(
            $tenant,
            fn (): bool => (new VendorPortalAccess($this->mall))->inventoryEnabled(),
        );
    }

    private function vendor(string $slug): string
    {
        $vendorId = $this->session->get($this->key($slug));
        if (!is_string($vendorId) || preg_match('/^[0-9a-fA-F-]{36}$/', $vendorId) !== 1) {
            $this->clear($slug);
            $this->app->redirect('/' . $slug . '/consignor/enter');
        }
        $tenant = $this->app->open($slug, false);
        if ($this->stale($slug) || !$this->entry->isActive($tenant, $vendorId)) {
            $this->clear($slug);
            $this->app->redirect('/' . $slug . '/consignor/enter');
        }
        $this->session->set($this->seenKey($slug), (string) time());

        return $vendorId;
    }

    private function stale(string $slug): bool
    {
        $now = time();

        return $this->older($this->startedKey($slug), $now, 28800)
            || $this->older($this->seenKey($slug), $now, 3600);
    }

    private function older(string $key, int $now, int $limit): bool
    {
        $value = $this->session->get($key);
        if (!is_string($value) || ctype_digit($value) !== true) {
            return true;
        }

        return $now - (int) $value >= $limit;
    }

    private function clear(string $slug): void
    {
        $this->session->delete($this->key($slug));
        $this->session->delete($this->seenKey($slug));
        $this->session->delete($this->startedKey($slug));
    }

    private function key(string $slug): string
    {
        return 'consignor:' . $slug;
    }

    private function seenKey(string $slug): string
    {
        return 'consignor_seen:' . $slug;
    }

    private function startedKey(string $slug): string
    {
        return 'consignor_started:' . $slug;
    }
}
