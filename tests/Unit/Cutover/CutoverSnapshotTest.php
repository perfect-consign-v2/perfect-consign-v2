<?php

declare(strict_types=1);

namespace PerfectConsign\Tests\Unit\Cutover;

use CutoverSnapshot;
use PerfectConsign\Tests\Support\CutoverCopy;
use PHPUnit\Framework\TestCase;
use RuntimeException;

/**
 * A copy of PC1 is used only whole and unchanged: a file edited, cut short
 * or swapped after the extract stops the rebuild before any row is used, the
 * manifest can only name files inside the copy, and the newest copy is the
 * one a rebuild takes.
 */
final class CutoverSnapshotTest extends TestCase
{
    private string $parent;

    public static function setUpBeforeClass(): void
    {
        CutoverCopy::loadLoader();
    }

    protected function setUp(): void
    {
        $this->parent = sys_get_temp_dir() . '/cutover-snapshot-' . bin2hex(random_bytes(4));
    }

    protected function tearDown(): void
    {
        CutoverCopy::remove($this->parent);
    }

    public function testAWholeCopyReadsBackRowForRow(): void
    {
        $directory = $this->copy()->write($this->parent);
        $copy = CutoverSnapshot::open($directory);
        self::assertSame(CutoverCopy::SCHEMA, $copy->schema());
        self::assertSame('2026-12-04 00:00:00+00', $copy->readAt());
        self::assertSame(['brand_id' => 'b1', 'brand_name' => 'Pyrex', 'is_active' => true], $copy->rows('brands')[0]);
        self::assertSame([], $copy->rows('sales'));
        self::assertSame('Becca\'s Bargains', $copy->rows('tenants', true)[0]['tenant_name'] ?? null);
        self::assertSame(['b1', 'b2'], array_keys($copy->byKey('brands', 'brand_id')));
    }

    public function testAnEditedFileStopsTheRebuild(): void
    {
        $directory = $this->copy()->write($this->parent);
        $file = $directory . '/tables/' . CutoverCopy::SCHEMA . '.brands.ndjson';
        file_put_contents($file, str_replace('Pyrex', 'Pyrez', (string) file_get_contents($file)));
        $this->expectException(RuntimeException::class);
        $this->expectExceptionMessage('the copy of ' . CutoverCopy::SCHEMA . '.brands does not match its manifest; take a new copy');
        CutoverSnapshot::open($directory);
    }

    public function testACopyMissingRowsStopsTheRebuild(): void
    {
        $directory = $this->copy()->write($this->parent);
        $this->rewriteManifest($directory, static function (array $manifest): array {
            $manifest['tables'][CutoverCopy::SCHEMA . '.brands']['rows'] = 3;

            return $manifest;
        });
        $copy = CutoverSnapshot::open($directory);
        $this->expectException(RuntimeException::class);
        $this->expectExceptionMessage('the copy of ' . CutoverCopy::SCHEMA . '.brands has 2 rows, not 3');
        $copy->rows('brands');
    }

    public function testTheManifestCannotNameAFileOutsideTheCopy(): void
    {
        $directory = $this->copy()->write($this->parent);
        $this->rewriteManifest($directory, static function (array $manifest): array {
            $manifest['tables'][CutoverCopy::SCHEMA . '.brands']['file'] = 'tables/../../../etc/passwd.ndjson';

            return $manifest;
        });
        $this->expectException(RuntimeException::class);
        $this->expectExceptionMessage('the manifest names an unexpected file');
        CutoverSnapshot::open($directory);
    }

    public function testATableTheCopyDoesNotHaveIsNotTreatedAsEmpty(): void
    {
        $copy = CutoverSnapshot::open($this->copy()->write($this->parent));
        $this->expectException(RuntimeException::class);
        $this->expectExceptionMessage('the copy has no table ' . CutoverCopy::SCHEMA . '.gift_cards');
        $copy->rows('gift_cards');
    }

    public function testAKeyThatIsNotUniqueStops(): void
    {
        $copy = CutoverSnapshot::open($this->copy()->store('brands', [
            ['brand_id' => 'b1', 'brand_name' => 'Pyrex', 'is_active' => true],
            ['brand_id' => 'b1', 'brand_name' => 'Corelle', 'is_active' => true],
        ])->write($this->parent));
        $this->expectException(RuntimeException::class);
        $this->expectExceptionMessage('PC1 brands.brand_id is not a unique key');
        $copy->byKey('brands', 'brand_id');
    }

    public function testTheNewestCopyIsTheOneARebuildTakes(): void
    {
        $root = $this->parent;
        $store = $root . '/var/cutover/test-store';
        $this->copy()->write($store, '20261201T000000Z');
        $this->copy()->store('brands', [])->write($store, '20261204T000000Z');
        $copy = CutoverSnapshot::latest($root, 'test-store');
        self::assertStringEndsWith('snapshot-20261204T000000Z', $copy->directory());
        self::assertSame([], $copy->rows('brands'));
    }

    public function testAStoreNameThatCouldLeaveTheFolderIsRefused(): void
    {
        $this->expectException(RuntimeException::class);
        $this->expectExceptionMessage('that is not a PC1 store name');
        CutoverSnapshot::latest($this->parent, '../../etc');
    }

    private function copy(): CutoverCopy
    {
        return (new CutoverCopy())
            ->store('brands', [
                ['brand_id' => 'b1', 'brand_name' => 'Pyrex', 'is_active' => true],
                ['brand_id' => 'b2', 'brand_name' => 'Corelle', 'is_active' => false],
            ])
            ->public('tenants', [['tenant_id' => 't1', 'tenant_name' => 'Becca\'s Bargains']]);
    }

    /**
     * @param callable(array<string, mixed>): array<string, mixed> $change
     */
    private function rewriteManifest(string $directory, callable $change): void
    {
        $manifest = json_decode((string) file_get_contents($directory . '/manifest.json'), true, 64, JSON_THROW_ON_ERROR);
        self::assertIsArray($manifest);
        /** @var array<string, mixed> $manifest */
        file_put_contents($directory . '/manifest.json', json_encode($change($manifest), JSON_THROW_ON_ERROR));
    }
}
