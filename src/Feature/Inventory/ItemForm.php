<?php

declare(strict_types=1);

namespace PerfectConsign\Feature\Inventory;

use PerfectConsign\Feature\Catalog\NameList;
use PerfectConsign\Feature\Catalog\NameListStore;
use PerfectConsign\Feature\Mall\MallGuard;
use PerfectConsign\Feature\Mall\MallSettings;
use PerfectConsign\Shared\Http\View;
use PerfectConsign\Shared\Scalar\RowValue;

final class ItemForm
{
    public function __construct(
        private readonly IntakeCatalog $catalog,
        private readonly NameListStore $lists,
        private readonly MallSettings $mall,
        private readonly StoreTake $take,
    ) {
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
    public function blank(string $vendorId, string $intake): array
    {
        return $this->posted([
            'id' => '',
            'code' => '',
            'barcode' => '',
            'description' => '',
            'price' => '',
            'quantity' => '',
            'vendor_id' => $vendorId,
            'vendor_label' => '',
            'brand_id' => '',
            'brand_label' => '',
            'attributes' => $this->emptyAttributes(),
            'store_take' => '',
            'intake_on' => $this->date($intake) ?? $this->mall->today(),
            'expires_on' => '',
            'fill_expire' => '1',
            'placement' => '',
            'tax_exempt' => '',
        ]);
    }

    /**
     * @param array<string, mixed> $row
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
    public function stored(array $row): array
    {
        $saved = $row['commission_bps'] ?? null;
        $brandId = $row['brand_id'] ?? null;
        $brandName = $row['brand_name'] ?? null;
        $expires = $row['expires_on'] ?? null;

        return [
            'id' => RowValue::string($row['id'] ?? null),
            'code' => RowValue::string($row['code'] ?? null),
            'barcode' => RowValue::string($row['barcode'] ?? null),
            'description' => RowValue::string($row['description'] ?? null),
            'price' => View::money(View::minor($row['price_minor'] ?? null)),
            'quantity' => (string) RowValue::integer($row['quantity'] ?? null),
            // A store piece names no vendor.
            'vendor_id' => RowValue::optionalString($row['vendor_id'] ?? null) ?? '',
            'vendor_label' => $this->catalog->storedVendorLabel($row['vendor_code'] ?? null, $row['vendor_name'] ?? null),
            'placement' => RowValue::string($row['placement'] ?? null),
            'brand_id' => is_string($brandId) ? $brandId : '',
            'brand_label' => is_string($brandName) ? $brandName : '',
            'attributes' => $this->storedAttributes($row),
            'store_take' => $this->take->format($saved === null
                ? RowValue::integer($row['vendor_take_bps'] ?? null)
                : RowValue::integer($saved)),
            'intake_on' => RowValue::string($row['intake_on'] ?? null),
            'expires_on' => is_string($expires) ? $expires : '',
            'fill_expire' => '',
            'tax_exempt' => MallGuard::flag($row['tax_exempt'] ?? null) ? '1' : '',
        ];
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
     * } $draft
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
    public function posted(array $draft): array
    {
        $vendor = $this->chosenVendor($draft['vendor_id']);
        $draft['vendor_id'] = $vendor['id'];
        if ($vendor['label'] !== '') {
            $draft['vendor_label'] = $vendor['label'];
        }
        if ($draft['quantity'] === '') {
            $draft['quantity'] = '1';
        }
        if ($draft['store_take'] === '') {
            $draft['store_take'] = $vendor['take'];
        }
        $brand = $this->chosenBrand($draft['brand_id'], $draft['brand_label']);
        $draft['brand_id'] = $brand['id'];
        $draft['brand_label'] = $brand['label'];
        $draft['attributes'] = $this->chosenAttributes($draft['attributes']);
        if ($draft['fill_expire'] === '1' && $draft['expires_on'] === '') {
            $draft['expires_on'] = $this->expectedExpire($draft['intake_on']);
        }

        return $draft;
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
     *     default_take: string,
     *     overridden: bool,
     *     intake_on: string,
     *     expires_on: string,
     *     expire_dirty: bool,
     *     placement: string,
     *     tax_exempt: bool
     * }
     */
    public function view(array $item): array
    {
        $vendor = $this->chosenVendor($item['vendor_id']);
        $basis = $item['store_take'] === '' ? null : $this->take->fromPercent($item['store_take']);
        $defaultBasis = $this->take->fromPercent($vendor['take']);

        return [
            'id' => $item['id'],
            'code' => $item['code'],
            'barcode' => $item['barcode'],
            'description' => $item['description'],
            'price' => $item['price'],
            'quantity' => $item['quantity'],
            'vendor_id' => $item['vendor_id'],
            'vendor_label' => $item['vendor_label'],
            'brand_id' => $item['brand_id'],
            'brand_label' => $item['brand_label'],
            'attributes' => $item['attributes'],
            'store_take' => $item['store_take'],
            'default_take' => $vendor['take'],
            'overridden' => $basis !== null && $basis !== $defaultBasis,
            'intake_on' => $item['intake_on'],
            'expires_on' => $item['expires_on'],
            'expire_dirty' => $item['expires_on'] !== $this->expectedExpire($item['intake_on']),
            'tax_exempt' => $item['tax_exempt'] === '1' || $item['tax_exempt'] === 'true',
            'placement' => $item['placement'],
        ];
    }

    public function date(string $value): ?string
    {
        $date = \DateTimeImmutable::createFromFormat('!Y-m-d', $value);
        if ($date === false || $date->format('Y-m-d') !== $value) {
            return null;
        }

        return $value;
    }

    /**
     * @return array{id: string, label: string, take: string}
     */
    private function chosenVendor(string $vendorId): array
    {
        $id = $this->uuid($vendorId);
        $vendor = $id === '' ? null : $this->catalog->vendor($id);
        if ($vendor === null) {
            return ['id' => '', 'label' => '', 'take' => $this->take->format($this->mall->storeTake())];
        }

        return [
            'id' => $id,
            'label' => $this->catalog->label(
                RowValue::string($vendor['code'] ?? null),
                RowValue::string($vendor['name'] ?? null),
            ),
            'take' => $this->take->format(RowValue::integer($vendor['take_bps'] ?? null)),
        ];
    }

    /**
     * @return array{id: string, label: string}
     */
    private function chosenBrand(string $brandId, string $label): array
    {
        $id = $this->uuid($brandId);
        if ($id === '') {
            return ['id' => '', 'label' => $label];
        }
        $brand = $this->catalog->brand($id);
        if ($brand === null) {
            return ['id' => '', 'label' => $label];
        }

        return ['id' => $id, 'label' => RowValue::string($brand['name'] ?? null)];
    }

    /**
     * @param callable(string): string $field
     * @return array<string, array{id: string, label: string}>
     */
    public function postedAttributes(callable $field): array
    {
        $fields = [];
        foreach (NameList::all() as $list) {
            $fields[$list->key] = [
                'id' => $field($list->key . '_id'),
                'label' => $field($list->key . '_label'),
            ];
        }

        return $fields;
    }

    /**
     * @param array<string, mixed> $item
     * @return array<string, mixed>
     */
    public function fillNames(array $item): array
    {
        foreach (NameList::all() as $list) {
            $name = $item[$list->key . '_name'] ?? null;
            $item[$list->key . '_name'] = is_string($name) ? $name : '';
        }

        return $item;
    }

    /**
     * @return array<string, array{id: string, label: string}>
     */
    private function emptyAttributes(): array
    {
        $fields = [];
        foreach (NameList::all() as $list) {
            $fields[$list->key] = ['id' => '', 'label' => ''];
        }

        return $fields;
    }

    /**
     * @param array<string, mixed> $row
     * @return array<string, array{id: string, label: string}>
     */
    private function storedAttributes(array $row): array
    {
        $fields = [];
        foreach (NameList::all() as $list) {
            $id = $row[$list->itemColumn] ?? null;
            $name = $row[$list->key . '_name'] ?? null;
            $fields[$list->key] = [
                'id' => is_string($id) ? $id : '',
                'label' => is_string($name) ? $name : '',
            ];
        }

        return $fields;
    }

    /**
     * @param array<string, array{id: string, label: string}> $posted
     * @return array<string, array{id: string, label: string}>
     */
    private function chosenAttributes(array $posted): array
    {
        $fields = [];
        foreach (NameList::all() as $list) {
            $field = $posted[$list->key] ?? ['id' => '', 'label' => ''];
            $id = $this->uuid($field['id']);
            if ($id === '') {
                $fields[$list->key] = ['id' => '', 'label' => $field['label']];
                continue;
            }
            $row = $this->lists->named($list, $id);
            $fields[$list->key] = [
                'id' => $row === null ? '' : $id,
                'label' => $row === null ? $field['label'] : RowValue::string($row['name'] ?? null),
            ];
        }

        return $fields;
    }

    private function expectedExpire(string $intake): string
    {
        $days = $this->mall->floorDays();
        if ($days === null || $this->date($intake) === null) {
            return '';
        }

        return $this->shift($intake, $days);
    }

    private function shift(string $day, int $days): string
    {
        $date = new \DateTimeImmutable($day);

        return $date->modify('+' . $days . ' days')->format('Y-m-d');
    }

    private function uuid(string $value): string
    {
        if (preg_match('/^[0-9a-fA-F-]{36}$/', $value) !== 1) {
            return '';
        }

        return $value;
    }
}
