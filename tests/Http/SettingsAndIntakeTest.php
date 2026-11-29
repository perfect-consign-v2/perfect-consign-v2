<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Http;

use PerfectConsign\Tests\Support\FormClient;
use PerfectConsign\Tests\Support\HtmlPage;
use PerfectConsign\Tests\Support\ItemListBody;
use PerfectConsign\Tests\Support\ProbeMall;
use PerfectConsign\Tests\Support\WebTestCase;

final class SettingsAndIntakeTest extends WebTestCase
{
    private FormClient $client;

    protected function setUp(): void
    {
        parent::setUp();
        $this->client = self::client();
        $signedIn = $this->client->signIn(ProbeMall::SLUG, ProbeMall::USERNAME, ProbeMall::PASSWORD);
        self::assertSees("Today's sales", $signedIn);
    }

    public function testMoneyBuildingAndReceiptSaveOnTheirOwn(): void
    {
        $slug = ProbeMall::SLUG;
        $money = [
            'settings_part' => 'money',
            'default_store_take' => 'nope',
            'tax_rate' => '0',
            'operating_mode' => 'both',
        ];
        self::assertSees('store take is a percent from 0 to 100', $this->client->post('/' . $slug . '/settings/money', $money));
        $money['default_store_take'] = '10';
        $money['tax_rate'] = 'nope';
        self::assertSees('tax rate is a percent from 0 to 100', $this->client->post('/' . $slug . '/settings/money', $money));
        $money['tax_rate'] = '8.5';
        $money['cash_round_minor'] = '5';
        $money['booth_rentals_enabled'] = '1';
        $money['rent_cycle_day'] = '1';
        $money['late_fee_grace_days'] = '0';
        self::assertSees('Money saved.', $this->client->post('/' . $slug . '/settings/money', $money));
        $afterMoney = $this->client->get('/' . $slug . '/settings/money');
        self::assertSees('value="5" selected', $afterMoney);
        self::assertDoesNotMatchRegularExpression('/id="cash_round_minor"[\s\S]*?value="0"[^>]*selected/', $afterMoney->body);

        $building = [
            'settings_part' => 'building',
            'time_zone' => 'America/Los_Angeles',
            'booth_width_ft' => '0',
            'booth_depth_ft' => '10',
            'floor_width_ft' => '120',
            'floor_depth_ft' => '90',
            'floor_days' => '',
            'label_stock' => $this->labelStock(),
            'use_color' => '1',
            'use_brand' => '1',
            'vendor_portal_enabled' => '1',
        ];
        self::assertSees('booth size is whole feet', $this->client->post('/' . $slug . '/settings/building', $building));
        $building['booth_width_ft'] = '10';
        self::assertSees('Building saved.', $this->client->post('/' . $slug . '/settings/building', $building));

        self::assertSees('Receipt saved.', $this->client->post('/' . $slug . '/settings/receipt', [
            'settings_part' => 'receipt',
            'receipt_footer' => 'Thanks for visiting.',
        ]));
        self::assertSees('receipt footer is 400 characters or less', $this->client->post('/' . $slug . '/settings/receipt', [
            'settings_part' => 'receipt',
            'receipt_footer' => str_repeat('Thanks. ', 80),
        ]));
        self::assertSees('that time zone is not an IANA name', $this->client->post('/' . $slug . '/settings/building', [
            'time_zone' => 'Not/AZone',
            'booth_width_ft' => '10',
            'booth_depth_ft' => '10',
            'floor_width_ft' => '120',
            'floor_depth_ft' => '90',
            'floor_days' => '',
            'label_stock' => $this->labelStock(),
        ]));
    }

    public function testCustomersAndSalesPagesOpen(): void
    {
        $slug = ProbeMall::SLUG;
        $customers = $this->client->get('/' . $slug . '/customers');
        self::assertSame(200, $customers->status);
        self::assertSees('Customers', $customers);
        self::assertSees('New customer', $customers);
        $phone = $this->client->get('/' . $slug . '/customers?phone=000');
        self::assertSees('No customer has that phone.', $phone);
        $form = $this->client->get('/' . $slug . '/customers/new');
        self::assertSame(200, $form->status);
        self::assertSees('New customer', $form);
        $tag = 'Cust' . bin2hex(random_bytes(3));
        self::assertSees(
            'Enter the customer name.',
            $this->client->post('/' . $slug . '/customers', [
                'customer_name' => '',
                'customer_phone' => '',
                'customer_email' => '',
            ]),
        );
        self::assertSees(
            'Enter a real email or leave it blank.',
            $this->client->post('/' . $slug . '/customers', [
                'customer_name' => $tag . ' Bad',
                'customer_phone' => '',
                'customer_email' => 'not-an-email',
            ]),
        );
        $created = $this->client->post('/' . $slug . '/customers', [
            'customer_name' => $tag . ' Buyer',
            'customer_phone' => '555-' . substr($tag, -4),
            'customer_email' => strtolower($tag) . '@example.test',
        ]);
        self::assertSees('Customer created.', $created);
        self::assertSees($tag . ' Buyer', $created);
        $partyId = $this->customerPartyId($created->body);
        self::assertNotSame('', $partyId);
        self::assertSame(404, $this->client->get('/' . $slug . '/customers/01900000-0000-7000-8000-00000000dead')->status);
        self::assertSees(
            'Enter a seller code.',
            $this->client->post('/' . $slug . '/customers/' . $partyId . '/vendor-role', [
                'code' => '',
            ]),
        );
        self::assertSees(
            'Enter a real email or leave it blank.',
            $this->client->post('/' . $slug . '/customers/' . $partyId, [
                'customer_name' => $tag . ' Buyer',
                'customer_phone' => '555-0000',
                'customer_email' => 'still-bad',
            ]),
        );
        $sellerCode = 'c' . substr($tag, -5);
        self::assertSees(
            'Vendor role added.',
            $this->client->post('/' . $slug . '/customers/' . $partyId . '/vendor-role', [
                'code' => $sellerCode,
            ]),
        );
        $sales = $this->client->get('/' . $slug . '/sales');
        self::assertSame(200, $sales->status);
        self::assertSees('Sales', $sales);
        $yesterday = $this->client->get('/' . $slug . '/sales?range=yesterday');
        self::assertSees('Yesterday', $yesterday);
    }

    public function testATagFileIsCheckedBeforeItIsBroughtIn(): void
    {
        $slug = ProbeMall::SLUG;
        $page = $this->client->get('/' . $slug . '/inventory/import');
        self::assertSees('Bring in tags', $page);
        self::assertSees('Choose a CSV file.', $this->client->post('/' . $slug . '/inventory/import', []));

        $bad = $this->file("name\n");
        self::assertSees(
            'The first row must be code, vendor, description, price, barcode, quantity.',
            $this->client->upload('/' . $slug . '/inventory/import', [], ['tags' => $bad]),
        );

        $code = 'c' . bin2hex(random_bytes(3));
        $created = $this->client->post('/' . $slug . '/vendors', [
            'payout_mode' => 'pay',
            'code' => $code,
            'first_name' => 'Cora',
            'last_name' => $code,
            'store_take' => '0',
        ]);
        self::assertSees('Vendor created.', $created);
        $missing = $this->file("code,vendor,description,price,barcode,quantity\nz1,missing-vendor,Coat,10.00,,\n");
        self::assertSees(
            'uses a vendor code that is not in this mall.',
            $this->client->upload('/' . $slug . '/inventory/import', [], ['tags' => $missing]),
        );
        $tag = 't' . bin2hex(random_bytes(3));
        $good = $this->file(
            "code,vendor,description,price,barcode,quantity\n"
            . $tag . ',' . $code . ',Imported coat,10.00,BC' . $tag . ",\n"
            . "\n",
        );
        self::assertSees('1 tag brought in.', $this->client->upload('/' . $slug . '/inventory/import', [], ['tags' => $good]));
        self::assertStringContainsString(
            $tag,
            ItemListBody::html($this->client, '/' . $slug . '/inventory?q=' . rawurlencode($tag)),
        );
    }

    public function testAPhotoCanBeAttachedToAnItem(): void
    {
        $slug = ProbeMall::SLUG;
        $code = 'p' . bin2hex(random_bytes(3));
        $this->client->post('/' . $slug . '/vendors', [
            'payout_mode' => 'pay',
            'code' => $code,
            'first_name' => 'Pat',
            'last_name' => $code,
            'store_take' => '0',
        ]);
        $directory = $this->client->get('/' . $slug . '/vendors');
        $vendorId = HtmlPage::taggedId($directory->body, 'tr', 'vendor', $code);
        $tag = 't' . bin2hex(random_bytes(3));
        $created = $this->client->post('/' . $slug . '/inventory', [
            'code' => $tag,
            'description' => 'Photo ' . $tag,
            'vendor_id' => $vendorId,
            'brand_id' => '',
            'price' => '4.00',
            'barcode' => 'BC-' . $tag,
            'intake_on' => '2026-09-01',
        ]);
        self::assertSees('Item created.', $created);
        $list = ItemListBody::html($this->client, '/' . $slug . '/inventory?q=' . rawurlencode($tag));
        $itemId = HtmlPage::taggedId($list, 'tr', 'item', 'Photo ' . $tag);
        $photo = '/' . $slug . '/inventory/' . $itemId . '/photo';
        self::assertSame(404, $this->client->get($photo)->status);
        self::assertSees('Choose a photo.', $this->client->post($photo, []));

        $text = $this->file('not-a-photo');
        self::assertSees('Use a JPEG, PNG, or WebP photo.', $this->client->upload($photo, [], ['photo' => $text]));

        $pngBytes = base64_decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
            true,
        );
        self::assertNotFalse($pngBytes);
        $png = $this->file($pngBytes);
        self::assertSees('Photo saved.', $this->client->upload($photo, [], ['photo' => $png]));
        $stored = $this->client->get($photo);
        self::assertSame(200, $stored->status);
        self::assertStringStartsWith("\x89PNG", $stored->body);
        self::assertSame(404, $this->client->post('/' . $slug . '/inventory/01900000-0000-7000-8000-0000000000e1/photo', [])->status);
        $badIntake = $this->client->post('/' . $slug . '/inventory', [
            'code' => 'x' . bin2hex(random_bytes(3)),
            'description' => 'No intake',
            'vendor_id' => $vendorId,
            'brand_id' => '',
            'price' => '4.00',
            'barcode' => '',
            'intake_on' => 'not-a-day',
        ]);
        self::assertSees('Enter an intake date.', $badIntake);
        $expired = $this->client->post('/' . $slug . '/inventory', [
            'code' => 'x' . bin2hex(random_bytes(3)),
            'description' => 'Expired',
            'vendor_id' => $vendorId,
            'brand_id' => '',
            'price' => '4.00',
            'barcode' => '',
            'intake_on' => '2026-09-01',
            'expires_on' => '2026-08-01',
        ]);
        self::assertSees('The expire date is before the intake date.', $expired);
    }

    private function customerPartyId(string $body): string
    {
        if (preg_match('#/customers/([0-9a-fA-F-]{36})#', $body, $match) !== 1) {
            return '';
        }

        return $match[1];
    }

    private function labelStock(): string
    {
        $page = $this->client->get('/' . ProbeMall::SLUG . '/settings/building');
        $matched = preg_match('/id="label_stock"[^>]*>.*?<option value="([^"]+)"/s', $page->body, $stock);
        self::assertSame(1, $matched);

        return $stock[1];
    }

    private function file(string $contents): string
    {
        $path = tempnam(sys_get_temp_dir(), 'pc-upload-');
        self::assertNotFalse($path);
        $written = file_put_contents($path, $contents);
        self::assertNotFalse($written);

        return $path;
    }
}
