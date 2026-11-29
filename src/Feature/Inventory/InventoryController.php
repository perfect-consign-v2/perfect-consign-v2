<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Inventory;

use PerfectApp\Routing\Route;
use PerfectConsign\Bootstrap\MallApp;
use PerfectConsign\Feature\Mall\MallSettings;
use PerfectConsign\Ledger\DatabaseRefusal;

final class InventoryController
{
    public function __construct(
        private readonly MallApp $app,
        private readonly InventoryStore $items,
        private readonly ItemQueries $queries,
        private readonly ItemForm $forms,
        private readonly ItemWriter $writer,
        private readonly MallSettings $mall,
        private readonly LabelCatalog $stocks,
        private readonly ItemPhotoController $photos,
        private readonly ItemCountDesk $countDesk,
    ) {
    }

    #[Route('/([a-z][a-z0-9-]{0,62})/inventory', ['GET'])]
    public function show(string $slug): void
    {
        $this->list($slug, null);
    }

    #[Route('/([a-z][a-z0-9-]{0,62})/inventory/new', ['GET'])]
    public function create(string $slug): void
    {
        $this->app->open($slug, true);
        $this->form($slug, $this->forms->blank(
            $this->app->request()->query('vendor'),
            $this->app->request()->query('intake'),
        ), null, $this->savedItem());
    }

    #[Route('/([a-z][a-z0-9-]{0,62})/inventory', ['POST'])]
    public function add(string $slug): void
    {
        $this->app->checkCsrf();
        $this->change($slug, null);
    }

    #[Route('/([a-z][a-z0-9-]{0,62})/inventory/([0-9a-fA-F-]{36})/edit', ['GET'])]
    public function edit(string $slug, string $id): void
    {
        $this->app->open($slug, true);
        $item = $this->items->find($id);
        if ($item === null) {
            $this->app->notFound();
        }
        $this->form($slug, $this->forms->stored($item), null);
    }

    #[Route('/([a-z][a-z0-9-]{0,62})/inventory/([0-9a-fA-F-]{36})', ['POST'])]
    public function save(string $slug, string $id): void
    {
        $this->app->checkCsrf();
        $this->app->open($slug, true);
        $stored = $this->items->find($id);
        $draft = $this->draft($id);
        if ($this->countDesk->asks($stored, $draft['quantity'], $this->app->request()->field('quantity_reason'))) {
            $this->form($slug, $this->forms->posted($draft), null, '', $stored);

            return;
        }
        $this->change($slug, $id);
    }

    #[Route('/([a-z][a-z0-9-]{0,62})/inventory/([0-9a-fA-F-]{36})/delete', ['POST'])]
    public function remove(string $slug, string $id): void
    {
        $this->app->checkCsrf();
        $this->app->open($slug, true);
        $error = null;
        try {
            $this->items->remove($id);
        } catch (DatabaseRefusal $refusal) {
            $error = $this->app->catchRefusal($refusal);
        } catch (\InvalidArgumentException $errorValue) {
            $error = $errorValue->getMessage();
        }
        if ($error === null) {
            $this->app->redirect('/' . $slug . '/inventory', 'Item deleted.');
        }
        $this->list($slug, $error);
    }

    private function change(string $slug, ?string $id): void
    {
        $this->app->open($slug, true);
        $draft = $this->draft($id);
        $error = null;
        $saved = '';
        $photo = null;
        try {
            $terms = $this->countDesk->keptTerms($draft['store_take'], $draft['tax_exempt'], $this->stored($id));
            $draft['store_take'] = $terms['store_take'];
            $draft['tax_exempt'] = $terms['tax_exempt'];
            if ($id === null) {
                $photo = $this->photos->accepted($this->app->request()->upload('photo'));
            }
            $saved = $this->write($id, $this->writer->entry($draft));
        } catch (DatabaseRefusal $refusal) {
            $error = $this->app->catchRefusal($refusal);
        } catch (\InvalidArgumentException $errorValue) {
            $error = $errorValue->getMessage();
        }
        if ($error !== null || $saved === '') {
            $this->form($slug, $this->forms->posted($draft), $error ?? 'That item was not saved.');

            return;
        }
        if ($id === null) {
            $warning = $photo !== null && !$this->photos->keep($saved, $photo)
                ? 'The item was created. The photo was not saved.'
                : null;
            $intake = $this->forms->date($draft['intake_on']) ?? $this->mall->today();
            $this->app->redirect(
                '/' . $slug . '/inventory/new?' . http_build_query([
                    'vendor' => $draft['vendor_id'],
                    'intake' => $intake,
                    'print' => $saved,
                ]),
                'Item created.',
                $warning
            );
        }
        $this->app->redirect('/' . $slug . '/inventory/' . $saved . '/edit', 'Item saved.');
    }

    /**
     * @return array<string, mixed>|null the stored item, or null for a new one
     */
    private function stored(?string $id): ?array
    {
        return $id === null ? null : $this->items->find($id);
    }

    private function write(?string $id, ItemEntry $item): string
    {
        if ($id === null) {
            return $this->items->add($item, $this->mall->today());
        }
        $this->items->save($id, $item, $this->mall->today(), $this->countDesk->recount($this->app->request()->field('quantity_reason'))->apply(...));

        return $id;
    }

    private function savedItem(): string
    {
        $id = $this->app->request()->query('print');
        if (preg_match('/^[0-9a-fA-F-]{36}$/', $id) !== 1 || $this->items->find($id) === null) {
            return '';
        }

        return $id;
    }

    /**
     * @return array{
     *     id: string,
     *     code: string,
     *     barcode: string,
     *     description: string,
     *     price: string,
     *     quantity: string,
     *     vendor_id: string,
     *     vendor_label: string,
     *     brand_id: string,
     *     brand_label: string,
     *     attributes: array<string, array{id: string, label: string}>,
     *     store_take: string,
     *     intake_on: string,
     *     expires_on: string,
     *     fill_expire: string,
     *     placement: string,
     *     tax_exempt: string
     * }
     */
    private function draft(?string $id): array
    {
        return [
            'id' => $id ?? '',
            'code' => $this->app->request()->field('code'),
            'barcode' => $this->app->request()->field('barcode'),
            'description' => $this->app->request()->field('description'),
            'price' => $this->app->request()->field('price'),
            'quantity' => $this->app->request()->field('quantity'),
            'vendor_id' => $this->app->request()->field('vendor_id'),
            'vendor_label' => $this->app->request()->field('vendor_label'),
            'brand_id' => $this->app->request()->field('brand_id'),
            'brand_label' => $this->app->request()->field('brand_label'),
            'attributes' => $this->forms->postedAttributes(
                fn (string $name): string => $this->app->request()->field($name),
            ),
            'store_take' => $this->app->request()->field('store_take'),
            'intake_on' => $this->app->request()->field('intake_on'),
            'expires_on' => $this->app->request()->field('expires_on'),
            'fill_expire' => '',
            'placement' => $this->app->request()->field('placement'),
            'tax_exempt' => $this->app->request()->field('tax_exempt'),
        ];
    }

    private function list(string $slug, ?string $error): void
    {
        $tenant = $this->app->open($slug, true);
        $query = $this->app->request()->query('q');
        $stock = $this->stockFilter($this->app->request()->query('stock'));
        $confirm = $this->confirmPlacement($query, $stock);
        $this->app->show('Feature/Inventory/inventory', [
            'title' => 'Items',
            'displayName' => $tenant->displayName,
            'slug' => $tenant->slug,
            'query' => $query,
            'stock' => $stock,
            'available' => $this->queries->available(),
            'unsold' => $this->queries->unsold(),
            'sold' => $this->queries->sold(),
            'unprinted' => $this->queries->unprinted(),
            'total' => $this->queries->count(),
            'confirm' => $confirm['id'],
            'confirmIndex' => $confirm['index'],
            'labelStock' => $this->mall->getLabelStock(),
            'stocks' => $this->stocks->choices(),
            'error' => $error,
        ]);
    }

    /**
     * @return array{id: string, index: int}
     */
    private function confirmPlacement(string $query, string $stock): array
    {
        $raw = $this->app->request()->query('confirm');
        if (preg_match('/^[0-9a-fA-F-]{36}$/', $raw) !== 1) {
            return ['id' => '', 'index' => 0];
        }
        $id = strtolower($raw);
        $index = $this->queries->place($query, $stock, '', $this->mall->today(), $id);
        if ($index < 0 || isset($this->items->held([$id])[$id])) {
            return ['id' => '', 'index' => 0];
        }

        return ['id' => $id, 'index' => $index];
    }

    private function stockFilter(string $stock): string
    {
        return in_array($stock, ['available', 'out', 'sold', 'unprinted'], true) ? $stock : '';
    }

    /**
     * @param array{
     *     id: string,
     *     code: string,
     *     barcode: string,
     *     description: string,
     *     price: string,
     *     quantity: string,
     *     vendor_id: string,
     *     vendor_label: string,
     *     brand_id: string,
     *     brand_label: string,
     *     attributes: array<string, array{id: string, label: string}>,
     *     store_take: string,
     *     intake_on: string,
     *     expires_on: string,
     *     fill_expire: string,
     *     placement: string,
     *     tax_exempt: string
     * } $item
     * @param array<string, mixed>|null $asking the stored item, when a lower count needs its reason
     */
    private function form(string $slug, array $item, ?string $error, string $printId = '', ?array $asking = null): void
    {
        $tenant = $this->app->open($slug, true);
        $days = $this->mall->floorDays();
        $sold = $item['id'] !== '' && $this->items->sold($item['id']);
        $this->app->show('Feature/Inventory/inventory-form', $this->countDesk->view($item['id'], $asking, $asking !== null) + [
            'title' => $item['id'] !== '' ? 'Edit item' : 'New item',
            'displayName' => $tenant->displayName,
            'slug' => $tenant->slug,
            'item' => $this->forms->view($item),
            'floorDays' => $days === null ? '' : (string) $days,
            'vendorsUrl' => '/' . $tenant->slug . '/inventory/'
                . ($this->mall->isConsignmentOnly() ? 'consignors' : 'vendors') . '.json',
            'brandsUrl' => '/' . $tenant->slug . '/inventory/brands.json',
            'brandCreateUrl' => '/' . $tenant->slug . '/inventory/brands',
            'labelStock' => $this->mall->getLabelStock(),
            'stocks' => $this->stocks->choices(),
            'printId' => $printId,
            'sold' => $sold,
            'hasPhoto' => $item['id'] !== '' && $this->photos->has($item['id']),
            'photoRule' => $this->photos->rule(),
            'termsEditable' => $this->countDesk->termsEditable(),
            'error' => $error,
        ]);
    }
}
