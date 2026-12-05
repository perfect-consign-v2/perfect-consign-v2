<?php

declare(strict_types=1);

/**
 * What the load did not bring over as PC1 had it, and why, for the owner to
 * read. Written next to the copy (var/cutover/<pc1 store>/), which holds
 * people's details and stays out of git.
 */
final class CutoverReport
{
    /** @var array<string, list<string>> */
    private array $notes = [];

    /** @var array<string, array{label: string, count: int}> */
    private array $counts = [];

    public static function money(int $cents): string
    {
        return ($cents < 0 ? '-$' : '$') . number_format(abs($cents) / 100, 2);
    }

    public function note(string $section, string $line): void
    {
        $this->notes[$section][] = $line;
    }

    public function count(string $section, string $label): void
    {
        $this->counts[$section] ??= ['label' => $label, 'count' => 0];
        $this->counts[$section]['count']++;
    }

    /**
     * PC1 can give a vendor a standing discount at the register. PC2 does
     * this with a vendor sale (Offers); it is noted here for the owner.
     *
     * @param array<string, mixed> $consignor
     */
    public function notStandingDiscount(array $consignor, string $code): void
    {
        $kind = $consignor['default_pos_line_discount_type'] ?? null;
        $value = $consignor['default_pos_line_discount_value'] ?? null;
        if ($kind === null || (!is_int($value) && !is_float($value)) || $value == 0) {
            return;
        }
        $this->note('Standing discounts', 'Vendor ' . $code . ': ' . $value . ($kind === 'percent' ? '%' : ' off') . ' at the register in PC1.');
    }

    /**
     * PC1 keeps a customer's tax exemption; PC2 decides it on each sale.
     *
     * @param array<string, mixed> $party
     */
    public function customerExemption(array $party, string $name): void
    {
        if (($party['tax_exempt'] ?? false) !== true) {
            return;
        }
        $number = is_string($party['tax_exempt_number'] ?? null) ? $party['tax_exempt_number'] : 'no number';
        $this->note('Customer tax exemptions', $name . ' (' . $number . ')');
    }

    /**
     * @param array<string, mixed> $stay
     */
    public function pastStay(array $stay): void
    {
        $this->count('Past stays', 'PC1 booth stays that ended before the cut (history, not brought over yet)');
    }

    /**
     * @param array<string, mixed> $stay
     */
    public function rentFreeStay(array $stay): void
    {
        $this->note('Rent-free stays', 'PC1 stay ' . (is_string($stay['consignor_booth_assignment_id'] ?? null) ? $stay['consignor_booth_assignment_id'] : '?') . ' from ' . (is_string($stay['started_at'] ?? null) ? $stay['started_at'] : '?') . ' is rent-free ($0) and comes over rent-free.');
    }

    public function text(): string
    {
        $lines = [];
        foreach ($this->notes as $section => $notes) {
            $lines[] = '## ' . $section;
            foreach ($notes as $note) {
                $lines[] = '- ' . $note;
            }
            $lines[] = '';
        }
        foreach ($this->counts as $section => $count) {
            $lines[] = '## ' . $section;
            $lines[] = '- ' . $count['count'] . ' ' . $count['label'];
            $lines[] = '';
        }

        return implode("\n", $lines);
    }

    public function write(string $directory): string
    {
        $path = $directory . '/load-report-' . gmdate('Ymd\THis\Z') . '.md';
        if (file_put_contents($path, $this->text()) === false) {
            throw new RuntimeException('could not write the load report');
        }
        chmod($path, 0600);

        return $path;
    }
}
